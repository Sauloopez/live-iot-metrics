defmodule LiveMetrics.Repo.Migrations.CreateSensorReadings do
  use Ecto.Migration

  # Readings of every sensor: a TimescaleDB hypertable partitioned by `reading_time`
  def up do
    create table("sensor_readings", primary_key: false) do
      add :sensor_id, references("sensors", on_delete: :delete_all, type: :binary_id), null: false
      add :value, :float
      add :reading_time, :timestamptz
    end

    execute "SELECT create_hypertable('sensor_readings', 'reading_time');"

    create index("sensor_readings", [:sensor_id, :reading_time])
  end

  # Dropping the table drops the hypertable and its chunks
  def down do
    drop table("sensor_readings")
  end
end
