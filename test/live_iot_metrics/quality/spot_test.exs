defmodule LiveMetrics.Quality.SpotTest do
  # Not async: some tests insert readings (TimescaleDB chunk creation deadlocks concurrently)
  use LiveMetrics.DataCase, async: false

  import LiveMetrics.Fixtures

  alias LiveMetrics.Models.{RecipeBatch, SensorReading}
  alias LiveMetrics.Quality.Spot

  @start ~U[2026-11-01 00:00:00.000000Z]

  # One reading per second from `@start + offset`
  defp series(values, offset \\ 0) do
    values
    |> Enum.with_index()
    |> Enum.map(fn {value, i} ->
      %{time: DateTime.add(@start, offset + i, :second), value: value}
    end)
  end

  describe "analyze/2" do
    test "no readings is no data" do
      assert %{status: :no_data, measurement: nil} = Spot.analyze([], 0.05)
    end

    test "a drifting probe is still stabilizing" do
      readings = series(Enum.map(0..14, &(5.0 + &1 * 0.1)))
      result = Spot.analyze(readings, 0.05)

      assert result.status == :stabilizing
      assert result.measurement.stable? == false
      # Latest window: the last 11 readings (10 s inclusive)
      assert result.samples == 11
    end

    test "after settling, the measurement is the average of the latest stable window" do
      drifting = Enum.map(0..9, &(5.0 + &1 * 0.2))
      settled = List.duplicate(6.8, 12)
      result = Spot.analyze(series(drifting ++ settled), 0.05)

      assert result.status == :stable
      assert result.measurement.stable?
      assert_in_delta result.measurement.value, 6.8, 1.0e-9
      assert result.since == @start
    end

    test "keeps the latest stable window when the probe moves again" do
      settled = List.duplicate(7.0, 12)
      moved = [6.0, 5.0, 4.0]
      result = Spot.analyze(series(settled ++ moved), 0.05)

      assert result.status == :stabilizing
      assert result.measurement.stable?
      assert_in_delta result.measurement.value, 7.0, 1.0e-9
    end

    test "too few readings in the window are never stable" do
      # One reading every 5 s: at most 3 in a window only by chance of the boundary
      readings = for i <- 0..5, do: %{time: DateTime.add(@start, i * 6, :second), value: 7.0}
      assert Spot.analyze(readings, 0.05).status == :stabilizing
    end
  end

  test "tolerance by type, else 1% of the range" do
    assert Spot.tolerance("ph", 6.0, 7.5) == 0.05
    assert Spot.tolerance("orp", -350, -150) == 5.0
    assert_in_delta Spot.tolerance("co2", 400, 1400), 10.0, 1.0e-9
  end

  describe "batch_measurement/2" do
    setup do
      recipe =
        recipe_fixture(quality_enabled: true, ranges: [{"ph", 6.0, 7.5}, {"temperature", 22, 32}])

      batch = batch_fixture(area_fixture(), recipe, started_at: @start)
      node = node_fixture()
      ph = sensor_fixture(node, node_sensor_id: 1, sensor_type: "ph")
      temp = sensor_fixture(node, node_sensor_id: 2, sensor_type: "temperature")

      for sensor <- [ph, temp] do
        bs = batch_sensor_fixture(batch, sensor)

        bs
        |> Ecto.Changeset.change(started_at: DateTime.truncate(@start, :second))
        |> Repo.update!()
      end

      %{batch: batch, ph: ph, temp: temp}
    end

    defp insert(sensor, readings) do
      Repo.insert_all(SensorReading, Enum.map(readings, &Map.put(&1, :sensor_id, sensor.id)))
    end

    defp rows(values, offset \\ 0) do
      Enum.map(series(values, offset), &%{value: &1.value, reading_time: &1.time})
    end

    test "ready once every weighted sensor is stable", %{batch: batch, ph: ph, temp: temp} do
      insert(ph, rows(List.duplicate(6.8, 15)))
      insert(temp, rows(Enum.map(0..14, &(20.0 + &1))))
      at = DateTime.add(@start, 15, :second)

      result = batch |> reload() |> Spot.batch_measurement(at)
      refute result.ready?
      assert is_number(result.quality.index)

      insert(temp, rows(List.duplicate(27.0, 12), 15))
      result = batch |> reload() |> Spot.batch_measurement(DateTime.add(@start, 27, :second))

      assert result.ready?
      assert result.quality.missing == []
      # Both values in the middle of their range
      assert result.quality.index > 90
    end

    test "flags a sensor that does not settle in time", %{batch: batch, ph: ph} do
      insert(ph, rows(Enum.map(0..129, &(5.0 + rem(&1, 2) * 0.5))))
      result = batch |> reload() |> Spot.batch_measurement(DateTime.add(@start, 130, :second))

      analysis = Enum.find_value(result.sensors, fn {_id, a} -> a.samples > 0 && a end)
      assert analysis.timed_out?
      refute result.ready?
    end
  end

  defp reload(batch), do: RecipeBatch.find_by_id(batch.id)
end
