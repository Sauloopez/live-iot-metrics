defmodule LiveMetrics.Quality.Spot do
  @moduledoc """
  Spot quality check: the sensors are inserted in a stored biopreparation for a short time and
  the quality index (ICB) comes from one stable window of readings per sensor.

  Probes need time to settle after being inserted (a pH electrode about 30–60 s), so the
  first readings are not used. A sensor is **stable** when the readings of the last
  10 seconds are at least 3 and their spread (max − min) is within the tolerance of
  its type. The measured value of a sensor is the average of its latest stable window; if it
  never settled, the average of its latest window (flagged as not stable).

  | Type                         | Tolerance |
  | ---------------------------- | --------- |
  | pH                           | 0.05      |
  | EC (dS/m)                    | 0.05      |
  | ORP (mV)                     | 5         |
  | Temperature (°C)             | 0.2       |
  | Humidity / moisture (%)      | 1         |
  | Other                        | 1 % of the range of the definition |

  The node must send a reading at least every ~3 s for the window to hold enough samples
  (sensor `interval` of 1000 ms).
  """

  alias LiveMetrics.Models.SensorReading
  alias LiveMetrics.Quality.ICB

  @window_seconds 10
  @min_samples 3
  # A sensor that does not settle within this time is flagged (the check can still finish)
  @timeout_seconds 120
  # Only the latest readings matter; bounds the work if a check is left open
  @lookback_seconds 900

  @tolerances %{
    "ph" => 0.05,
    "ec" => 0.05,
    "conductivity" => 0.05,
    "electrical_conductivity" => 0.05,
    "orp" => 5.0,
    "redox" => 5.0,
    "temperature" => 0.2,
    "water_temperature" => 0.2,
    "liquid_temperature" => 0.2,
    "air_temperature" => 0.2,
    "air_humidity" => 1.0,
    "humidity" => 1.0,
    "soil_moisture" => 1.0,
    "moisture" => 1.0
  }

  def window_seconds, do: @window_seconds
  def min_samples, do: @min_samples
  def timeout_seconds, do: @timeout_seconds

  @doc "Largest spread (max − min) of a stable window for a sensor type and its range."
  def tolerance(sensor_type, range_min, range_max) do
    case Map.get(@tolerances, sensor_type) do
      nil when is_number(range_min) and is_number(range_max) and range_max > range_min ->
        (range_max - range_min) * 0.01

      nil ->
        0.01

      tolerance ->
        tolerance
    end
  end

  @doc """
  Stability of a sensor from its readings (`[%{time, value}]`, oldest first).

  Returns `status` (`:no_data`, `:stabilizing` or `:stable`, from the latest window),
  `samples`, `spread` and `value` (average) of the latest window, `since` (first reading),
  `last_at` (latest reading) and `measurement`: the latest stable window, else the latest
  window, as `%{value, from, to, samples, spread, stable?}`.
  """
  def analyze([], _tolerance) do
    %{
      status: :no_data,
      samples: 0,
      spread: nil,
      value: nil,
      since: nil,
      last_at: nil,
      measurement: nil
    }
  end

  def analyze(readings, tolerance) do
    windows = windows(readings)
    [latest | _] = windows
    measured = Enum.find(windows, &stable?(&1, tolerance)) || latest

    %{
      status: if(stable?(latest, tolerance), do: :stable, else: :stabilizing),
      samples: latest.samples,
      spread: latest.spread,
      value: latest.value,
      since: hd(readings).time,
      last_at: latest.to,
      measurement: Map.put(measured, :stable?, stable?(measured, tolerance))
    }
  end

  @doc """
  Spot measurement of a batch at `at`: the analysis of every tracked sensor and the quality
  index from their measured values.

      %{
        at: DateTime,
        sensors: %{batch_sensor_id => analysis (see analyze/2) + tolerance + timed_out?},
        quality: ICB.compute/2 result,
        ready?: every weighted property has a stable measurement
      }
  """
  def batch_measurement(batch, at \\ DateTime.utc_now()) do
    ranges = Enum.filter(batch.recipe.property_ranges || [], &(ICB.weight(&1) > 0))
    weighted_types = MapSet.new(ranges, & &1.sensor_type)
    tracked = Enum.filter(batch.batch_sensors, & &1.sensor)

    sensors =
      Map.new(tracked, fn bs ->
        {from, to} = window(bs, batch, at)
        tolerance = tolerance(bs.sensor.sensor_type, bs.min_value, bs.max_value)

        analysis =
          bs.sensor_id
          |> SensorReading.list_between(from, to)
          |> analyze(tolerance)

        {bs.id,
         analysis
         |> Map.put(:tolerance, tolerance)
         |> Map.put(:timed_out?, timed_out?(analysis, at))}
      end)

    values =
      tracked
      |> Enum.filter(&sensors[&1.id].measurement)
      |> Enum.group_by(& &1.sensor.sensor_type, &sensors[&1.id].measurement.value)
      |> Map.new(fn {type, values} -> {type, Enum.sum(values) / length(values)} end)

    quality = ICB.compute(values, ranges)

    weighted_stable? =
      tracked
      |> Enum.filter(&MapSet.member?(weighted_types, &1.sensor.sensor_type))
      |> Enum.all?(&match?(%{measurement: %{stable?: true}}, sensors[&1.id]))

    %{
      at: at,
      sensors: sensors,
      quality: quality,
      ready?: quality.index != nil and quality.missing == [] and weighted_stable?
    }
  end

  # Windows ending at every reading, newest first: the readings of the previous
  # @window_seconds up to it
  defp windows(readings) do
    readings |> Enum.reverse() |> windows([])
  end

  defp windows([], acc), do: Enum.reverse(acc)

  defp windows([newest | _] = rev, acc) do
    start = DateTime.add(newest.time, -@window_seconds, :second)
    in_window = Enum.take_while(rev, &(DateTime.compare(&1.time, start) != :lt))
    values = Enum.map(in_window, & &1.value)

    window = %{
      from: List.last(in_window).time,
      to: newest.time,
      samples: length(values),
      spread: Enum.max(values) - Enum.min(values),
      value: Enum.sum(values) / length(values)
    }

    windows(tl(rev), [window | acc])
  end

  defp stable?(window, tolerance),
    do: window.samples >= @min_samples and window.spread <= tolerance

  defp timed_out?(%{status: :stable}, _at), do: false
  defp timed_out?(%{since: nil}, _at), do: false
  defp timed_out?(%{since: since}, at), do: DateTime.diff(at, since) > @timeout_seconds

  defp window(batch_sensor, batch, at) do
    to =
      if batch_sensor.ended_at && DateTime.compare(batch_sensor.ended_at, at) == :lt,
        do: batch_sensor.ended_at,
        else: at

    from =
      [batch.started_at, batch_sensor.started_at, DateTime.add(to, -@lookback_seconds, :second)]
      |> Enum.reject(&is_nil/1)
      |> Enum.max(DateTime)

    {from, to}
  end
end
