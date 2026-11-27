defmodule LiveMetrics.QualityTest do
  # Not async: inserting readings creates TimescaleDB chunks inside the sandbox transaction,
  # and concurrent chunk creation deadlocks
  use LiveMetrics.DataCase, async: false

  import LiveMetrics.Fixtures

  alias LiveMetrics.Models.{BatchSensor, RecipeBatch, SensorReading}
  alias LiveMetrics.Quality
  alias LiveMetrics.Quality.ICB
  alias LiveMetrics.Repo

  @start ~U[2026-11-01 00:00:00.000000Z]

  # Readings at `start + offset seconds`
  defp insert_readings(sensor, points) do
    rows =
      Enum.map(points, fn {offset, value} ->
        %{sensor_id: sensor.id, value: value, reading_time: DateTime.add(@start, offset, :second)}
      end)

    Repo.insert_all(SensorReading, rows)
  end

  setup do
    recipe =
      recipe_fixture(
        name: "Biol",
        quality_enabled: true,
        ranges: [{"ph", 6.0, 7.5}, {"ec", 0.0, 6.0}]
      )

    # Literature parameters: EC is a decreasing sigmoid
    [ph_range, ec_range] = Enum.sort_by(recipe.property_ranges, & &1.sensor_type, :desc)

    ec_range
    |> Ecto.Changeset.change(curve: "decreasing", k1: 1.2, weight: 0.35)
    |> Repo.update!()

    ph_range |> Ecto.Changeset.change(k1: 4.0, k2: 4.0, weight: 0.25) |> Repo.update!()

    batch = batch_fixture(area_fixture(), recipe, name: "Biol 1", started_at: @start)
    node = node_fixture()
    ph = sensor_fixture(node, node_sensor_id: 1, sensor_type: "ph")
    ec = sensor_fixture(node, node_sensor_id: 2, sensor_type: "ec")

    for {sensor, min, max} <- [{ph, 6.0, 7.5}, {ec, 0.0, 6.0}] do
      {:ok, _} =
        BatchSensor.create(%{
          recipe_batch_id: batch.id,
          sensor_id: sensor.id,
          min_value: min,
          max_value: max,
          started_at: DateTime.truncate(@start, :second)
        })
    end

    %{batch: batch, ph: ph, ec: ec}
  end

  test "buckets: about 300 per batch, never shorter than a minute" do
    assert Quality.bucket_seconds(@start, DateTime.add(@start, 600)) == 60
    assert Quality.bucket_seconds(@start, DateTime.add(@start, 30 * 86_400)) == 8640
  end

  test "history groups each sensor in shared buckets with stats", %{batch: batch, ph: ph, ec: ec} do
    # pH: two readings in the first minute, one in the second; EC only in the second minute
    insert_readings(ph, [{0, 6.5}, {30, 7.0}, {70, 8.5}])
    insert_readings(ec, [{65, 2.0}])

    batch = RecipeBatch.find_by_id(batch.id)
    history = Quality.batch_history(batch, DateTime.add(@start, 120))
    assert history.bucket_seconds == 60

    ph_bs = Enum.find(batch.batch_sensors, &(&1.sensor_id == ph.id))
    %{series: series, stats: stats} = history.sensors[ph_bs.id]

    assert [%{value: avg1, count: 2, min: 6.5, max: 7.0}, %{value: 8.5, count: 1}] = series
    assert_in_delta avg1, 6.75, 1.0e-9
    assert stats.count == 3
    assert stats.max == 8.5
    # Two of three readings inside 6–7.5
    assert stats.in_range_pct == 66.7

    # First bucket: only pH (partial); second: both, pH carried by its own new average
    assert [first, second] = history.quality.series
    refute first.complete?
    assert second.complete?

    ranges = batch.recipe.property_ranges
    assert first.value == ICB.compute(%{"ph" => 6.75}, ranges).index
    assert second.value == ICB.compute(%{"ph" => 8.5, "ec" => 2.0}, ranges).index
    assert history.quality.final.index == second.value
  end

  test "values are carried forward until the next measurement", %{batch: batch, ph: ph, ec: ec} do
    insert_readings(ec, [{5, 2.0}])
    insert_readings(ph, [{65, 6.75}])

    history =
      batch.id |> RecipeBatch.find_by_id() |> Quality.batch_history(DateTime.add(@start, 120))

    # The EC of the first minute still counts in the second one
    assert %{complete?: true} = List.last(history.quality.series)
    assert history.quality.final.missing == []
  end

  test "finishing stops every sensor and stores the final index", %{batch: batch, ph: ph, ec: ec} do
    insert_readings(ph, [{10, 6.75}])
    insert_readings(ec, [{20, 3.0}])
    now = DateTime.add(@start, 3600)

    assert {:ok, finished} = RecipeBatch.finish(batch, now)
    assert finished.ended_at == now

    ranges = RecipeBatch.find_by_id(batch.id).recipe.property_ranges
    assert finished.quality_index == ICB.compute(%{"ph" => 6.75, "ec" => 3.0}, ranges).index

    assert Repo.all(BatchSensor) |> Enum.all?(&(&1.ended_at == DateTime.truncate(now, :second)))

    # Finishing again changes nothing
    assert {:ok, ^finished} = RecipeBatch.finish(finished, DateTime.add(now, 60))
  end

  test "a recipe that does not measure quality has no index", %{batch: batch, ph: ph, ec: ec} do
    insert_readings(ph, [{10, 6.75}])
    insert_readings(ec, [{20, 3.0}])

    batch.recipe_id
    |> LiveMetrics.Models.Recipes.find_by_id()
    |> Ecto.Changeset.change(quality_enabled: false)
    |> Repo.update!()

    batch = RecipeBatch.find_by_id(batch.id)
    history = Quality.batch_history(batch, DateTime.add(@start, 60))

    assert history.quality == nil
    # The sensor history is still there
    assert Enum.all?(Map.values(history.sensors), &(&1.stats.count == 1))
    assert {:ok, %{quality_index: nil}} = RecipeBatch.finish(batch, DateTime.add(@start, 60))
  end

  test "a batch without weighted measurements finishes without an index", %{batch: batch} do
    assert {:ok, %{quality_index: nil}} = RecipeBatch.finish(batch, DateTime.add(@start, 60))
  end
end
