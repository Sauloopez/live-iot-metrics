defmodule LiveMetrics.Quality do
  @moduledoc """
  History and quality index (ICB) of a production batch.

  The readings of a batch can be many (a sensor every few seconds for weeks), so the history
  is grouped in time buckets: about `@target_points` per batch, never shorter than a minute.
  Buckets start at the batch start, so every sensor of the batch shares the same buckets and
  their averages can be combined into the index.

  The index at each bucket uses the latest known average of every property (carried forward
  until the next measurement): sensors measure at different intervals and a property that
  was measured a few minutes ago still describes the batch. The final index is the one at
  the end of the batch.
  """

  alias LiveMetrics.Quality.{ICB, Spot}
  alias LiveMetrics.Repo

  @target_points 300
  @min_bucket_seconds 60

  @doc "Bucket length in seconds for a batch spanning `from`..`to`."
  def bucket_seconds(from, to) do
    span = max(DateTime.diff(to, from, :second), 0)
    max(@min_bucket_seconds, ceil_div(span, @target_points))
  end

  @doc """
  History of a batch: one entry per tracked sensor and the quality index over time.

      %{
        from: DateTime, to: DateTime, bucket_seconds: integer,
        sensors: %{batch_sensor_id => %{series: [point], stats: stats}},
        quality: %{series: [%{time, value, complete?}], final: ICB.compute/2 result} | nil
      }

  `quality` is nil when the recipe does not measure quality. For a spot check
  (`kind: "spot"`) there is no series: `final` is the index of the stable window and `spot`
  holds the measurement (`LiveMetrics.Quality.Spot.batch_measurement/2`).

  A point is `%{time, value (average), min, max, count}`.
  """
  def batch_history(batch, now \\ DateTime.utc_now()) do
    from = batch.started_at
    to = batch.ended_at || now
    bucket = bucket_seconds(from, to)

    sensors =
      batch.batch_sensors
      |> Enum.filter(& &1.sensor)
      |> Map.new(fn bs ->
        {bs_from, bs_to} = window(bs, batch, to)

        {bs.id,
         %{
           series: sensor_series(bs.sensor_id, bs_from, bs_to, bucket, from),
           stats: sensor_stats(bs.sensor_id, bs_from, bs_to, bs.min_value, bs.max_value)
         }}
      end)

    %{
      from: from,
      to: to,
      bucket_seconds: bucket,
      sensors: sensors,
      quality: if(quality_enabled?(batch), do: quality(batch, sensors, to))
    }
  end

  @doc "Whether the batch's recipe measures quality (many definitions only monitor)."
  def quality_enabled?(%{recipe: %{quality_enabled: true}}), do: true
  def quality_enabled?(_batch), do: false

  @doc """
  Final quality index (0–100) of a batch; nil when its recipe measures no quality or there
  are no weighted measurements.
  """
  def final_index(batch, now \\ DateTime.utc_now()) do
    if quality_enabled?(batch) do
      batch |> batch_history(now) |> get_in([:quality, :final, :index])
    end
  end

  @doc "Average, min, max and count of a sensor's readings per bucket."
  def sensor_series(sensor_id, from, to, bucket_seconds, origin) do
    %{rows: rows} =
      Repo.query!(
        """
        SELECT date_bin($1::interval, reading_time, $2) AS bucket,
               avg(value), min(value), max(value), count(*)
        FROM sensor_readings
        WHERE sensor_id = $3 AND reading_time >= $4 AND reading_time <= $5
        GROUP BY bucket
        ORDER BY bucket
        """,
        [%Postgrex.Interval{secs: bucket_seconds}, origin, dump_uuid(sensor_id), from, to]
      )

    Enum.map(rows, fn [time, avg, min, max, count] ->
      %{time: time, value: avg, min: min, max: max, count: count}
    end)
  end

  @doc """
  Summary of a sensor's readings: count, min, max, average and the share of readings
  inside `range_min`..`range_max` (percent, nil without a range or readings).
  """
  def sensor_stats(sensor_id, from, to, range_min, range_max) do
    %{rows: [[count, min, max, avg, inside]]} =
      Repo.query!(
        """
        SELECT count(*), min(value), max(value), avg(value),
               count(*) FILTER (WHERE value >= $4 AND value <= $5)
        FROM sensor_readings
        WHERE sensor_id = $1 AND reading_time >= $2 AND reading_time <= $3
        """,
        [dump_uuid(sensor_id), from, to, range_min, range_max]
      )

    in_range =
      if count > 0 and is_number(range_min) and is_number(range_max),
        do: Float.round(inside * 100 / count, 1)

    %{count: count, min: min, max: max, avg: avg, in_range_pct: in_range}
  end

  defp quality(%{kind: "spot"} = batch, _sensors, to) do
    spot = Spot.batch_measurement(batch, to)
    %{series: [], final: spot.quality, spot: spot}
  end

  defp quality(batch, sensors, _to), do: quality_series(batch, sensors)

  # The index over time from the per-sensor series, by property type
  defp quality_series(batch, sensors) do
    ranges = Enum.filter(batch.recipe.property_ranges || [], &(ICB.weight(&1) > 0))
    types = MapSet.new(ranges, & &1.sensor_type)

    # %{type => %{bucket_time => [averages of the sensors of that type]}}
    by_type =
      for bs <- batch.batch_sensors,
          bs.sensor && MapSet.member?(types, bs.sensor.sensor_type),
          point <- sensors[bs.id].series,
          reduce: %{} do
        acc ->
          key = DateTime.to_unix(point.time, :microsecond)

          Map.update(
            acc,
            bs.sensor.sensor_type,
            %{key => [point.value]},
            &Map.update(&1, key, [point.value], fn values -> [point.value | values] end)
          )
      end

    events =
      for {type, buckets} <- by_type, {key, values} <- buckets do
        {key, type, Enum.sum(values) / length(values)}
      end
      |> Enum.group_by(fn {key, _type, _value} -> key end)
      |> Enum.sort_by(fn {key, _} -> key end)

    {series, latest} =
      Enum.map_reduce(events, %{}, fn {key, updates}, latest ->
        latest =
          Enum.reduce(updates, latest, fn {_, type, value}, acc -> Map.put(acc, type, value) end)

        result = ICB.compute(latest, ranges)

        point = %{
          time: DateTime.from_unix!(key, :microsecond),
          value: result.index,
          complete?: result.missing == []
        }

        {point, latest}
      end)

    %{series: series, final: ICB.compute(latest, ranges)}
  end

  # A sensor attached later or detached earlier only counts for its own tracking window
  defp window(batch_sensor, batch, batch_end) do
    from = latest(batch_sensor.started_at, batch.started_at)
    to = if batch_sensor.ended_at, do: earliest(batch_sensor.ended_at, batch_end), else: batch_end
    {from, to}
  end

  defp latest(nil, b), do: b
  defp latest(a, b), do: if(DateTime.compare(a, b) == :gt, do: a, else: b)

  defp earliest(a, b), do: if(DateTime.compare(a, b) == :lt, do: a, else: b)

  defp ceil_div(a, b), do: div(a + b - 1, b)

  defp dump_uuid(id), do: Ecto.UUID.dump!(id)
end
