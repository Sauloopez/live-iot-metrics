defmodule LiveMetrics.Repo.Migrations.CreateBatchSensors do
  use Ecto.Migration

  # Sensors tracked by a batch between `started_at` and `ended_at`, with the expected range of
  # their property copied from the recipe
  def change do
    create table("batch_sensors", primary_key: false) do
      add :id, :binary_id, primary_key: true, autogenerate: true

      add :recipe_batch_id, references("recipe_batch", on_delete: :delete_all, type: :binary_id),
        null: false

      add :sensor_id, references("sensors", on_delete: :delete_all, type: :binary_id), null: false

      add :started_at, :timestamptz, null: false, default: fragment("now()")
      add :ended_at, :timestamptz, null: true
      add :min_value, :float
      add :max_value, :float
    end

    create index("batch_sensors", :recipe_batch_id)
    create index("batch_sensors", :sensor_id)

    # A sensor can only be tracked by one batch at a time
    create(
      unique_index("batch_sensors", [:sensor_id],
        where: "ended_at IS NULL",
        name: :active_sensor_per_batch
      )
    )
  end
end
