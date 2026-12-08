defmodule LiveMetrics.QualityCheckTest do
  # Not async: inserting readings creates TimescaleDB chunks inside the sandbox transaction,
  # and concurrent chunk creation deadlocks
  use LiveMetrics.DataCase, async: false

  import LiveMetrics.Fixtures

  alias LiveMetrics.Models.{BatchSensor, RecipeBatch, SensorReading}
  alias LiveMetrics.QualityCheck

  setup do
    recipe = recipe_fixture(quality_enabled: true, ranges: [{"ph", 6.0, 7.5}])
    area = area_fixture()
    node = node_fixture()
    ph = sensor_fixture(node, node_sensor_id: 1, sensor_type: "ph")
    co2 = sensor_fixture(node, node_sensor_id: 2, sensor_type: "co2")
    %{recipe: recipe, area: area, ph: ph, co2: co2}
  end

  defp count(sensor),
    do: Repo.aggregate(from(r in SensorReading, where: r.sensor_id == ^sensor.id), :count)

  test "start deletes only the readings that belong to no batch, then tracks the sensors", %{
    recipe: recipe,
    area: area,
    ph: ph,
    co2: co2
  } do
    # A finished batch owns some readings of the sensor: they are kept
    old = batch_fixture(area, recipe, started_at: DateTime.add(DateTime.utc_now(), -7200))
    owned = DateTime.add(DateTime.utc_now(), -5000)

    Repo.insert!(%BatchSensor{
      recipe_batch_id: old.id,
      sensor_id: ph.id,
      min_value: 6.0,
      max_value: 7.5,
      started_at: DateTime.add(DateTime.utc_now(), -6000) |> DateTime.truncate(:second),
      ended_at: DateTime.add(DateTime.utc_now(), -4000) |> DateTime.truncate(:second)
    })

    Repo.insert_all(SensorReading, [%{sensor_id: ph.id, value: 6.5, reading_time: owned}])
    readings_fixture(ph, [7.0, 7.1])
    readings_fixture(co2, [400.0])

    assert QualityCheck.orphan_count([ph]) == 2

    assert {:ok, batch, 2} = QualityCheck.start(area.id, recipe, [ph, co2], %{"name" => ""})

    assert count(ph) == 1
    # Not tracked (no range in the definition): untouched
    assert count(co2) == 1

    batch = RecipeBatch.find_by_id(batch.id)
    assert batch.kind == "spot"
    assert batch.name =~ "Quality check"
    assert [%{sensor_id: sensor_id, min_value: 6.0, max_value: 7.5}] = batch.batch_sensors
    assert sensor_id == ph.id
  end

  test "needs a definition that measures quality and a sensor with a range", %{
    area: area,
    ph: ph,
    co2: co2,
    recipe: recipe
  } do
    plain = recipe_fixture(ranges: [{"ph", 6.0, 7.5}])
    assert {:error, :quality_disabled} = QualityCheck.start(area.id, plain, [ph])
    assert {:error, :no_sensors} = QualityCheck.start(area.id, recipe, [co2])
  end

  test "clearing deletes the readings of the check; finishing stores the spot index", %{
    recipe: recipe,
    area: area,
    ph: ph
  } do
    start = DateTime.add(DateTime.utc_now(), -60)
    {:ok, batch, 0} = QualityCheck.start(area.id, recipe, [ph], %{"name" => "Stored biol"}, start)

    insert = fn value ->
      rows =
        for i <- 1..12 do
          %{sensor_id: ph.id, value: value, reading_time: DateTime.add(start, i, :second)}
        end

      Repo.insert_all(SensorReading, rows)
    end

    insert.(4.0)
    batch = RecipeBatch.find_by_id(batch.id)
    assert QualityCheck.clear_readings(batch) == 12
    assert count(ph) == 0

    insert.(6.75)
    {:ok, finished} = RecipeBatch.finish(RecipeBatch.find_by_id(batch.id))

    assert finished.ended_at
    # Only the readings after clearing count: pH 6.75, in the middle of 6.0–7.5 (k = 4)
    assert_in_delta finished.quality_index, 90.7, 0.1
  end
end
