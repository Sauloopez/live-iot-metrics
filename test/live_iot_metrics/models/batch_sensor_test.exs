defmodule LiveMetrics.Models.BatchSensorTest do
  # Not async: inserting readings creates TimescaleDB chunks inside the sandbox transaction
  use LiveMetrics.DataCase, async: false

  import LiveMetrics.Fixtures

  alias LiveMetrics.Models.{BatchSensor, SensorReading}
  alias LiveMetrics.Repo

  setup do
    recipe = recipe_fixture(ranges: [{"temperature", 10, 70}])
    batch = batch_fixture(area_fixture(), recipe)
    node = node_fixture()
    sensor = sensor_fixture(node, node_sensor_id: 1, sensor_type: "temperature")
    %{batch: batch, sensor: sensor, now: DateTime.utc_now() |> DateTime.truncate(:second)}
  end

  defp at(now, minutes_ago), do: DateTime.add(now, -minutes_ago * 60, :second)

  # sensor_readings stores microseconds; tracking windows store seconds
  defp usec(datetime), do: %{datetime | microsecond: {0, 6}}

  defp insert_readings(sensor, now, minutes_ago_list) do
    rows =
      for minutes_ago <- minutes_ago_list,
          do: %{sensor_id: sensor.id, value: 25.0, reading_time: usec(at(now, minutes_ago))}

    Repo.insert_all(SensorReading, rows)
  end

  describe "unassigned_readings/1" do
    test "a sensor never tracked has all its readings unassigned", %{sensor: sensor, now: now} do
      insert_readings(sensor, now, [30, 20, 10])

      assert %{count: 3, first_at: first_at} =
               BatchSensor.unassigned_readings([sensor.id])[sensor.id]

      assert DateTime.compare(first_at, at(now, 30)) == :eq
    end

    test "only readings after the last ended window are unassigned", %{
      batch: batch,
      sensor: sensor,
      now: now
    } do
      insert_readings(sensor, now, [30, 20, 10, 5])
      batch_sensor_fixture(batch, sensor, ended_at: at(now, 15))

      assert %{count: 2, first_at: first_at} =
               BatchSensor.unassigned_readings([sensor.id])[sensor.id]

      assert DateTime.compare(first_at, at(now, 10)) == :eq
    end

    test "a sensor tracked by an active batch has none", %{batch: batch, sensor: sensor, now: now} do
      insert_readings(sensor, now, [30, 20])
      batch_sensor_fixture(batch, sensor)

      assert BatchSensor.unassigned_readings([sensor.id]) == %{}
    end

    test "sensors without readings are left out", %{sensor: sensor} do
      assert BatchSensor.unassigned_readings([sensor.id]) == %{}
      assert BatchSensor.unassigned_readings([]) == %{}
    end
  end
end
