defmodule LiveMetrics.Repo.Migrations.CreateSensors do
  use Ecto.Migration

  # Sensors of each node. `node_sensor_id` is the sensor number on the node. The readings of
  # an inactive sensor are not stored (see insert_reading_in_batch).
  def change do
    create table("sensors", primary_key: false) do
      add :id, :binary_id, primary_key: true, autogenerate: true
      add :node_id, references("nodes", on_delete: :delete_all, type: :binary_id), null: false
      add :node_sensor_id, :integer
      add :sensor_type, :string
      add :precision, :float, check: "precision > 0 AND precision < 1"
      timestamps(type: :timestamptz, default: fragment("now()"))
      add :active, :boolean, default: true, null: false
      add :inactivated_at, :timestamptz
    end

    create index("sensors", :node_id)
    create unique_index("sensors", [:node_id, :node_sensor_id])
  end
end
