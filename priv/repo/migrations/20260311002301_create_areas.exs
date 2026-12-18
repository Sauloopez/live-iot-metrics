defmodule LiveMetrics.Repo.Migrations.CreateAreas do
  use Ecto.Migration

  # Production areas (rooms, greenhouses) that group the batches
  def change do
    create table("areas", primary_key: false) do
      add :id, :binary_id, primary_key: true, autogenerate: true
      add :name, :string
      # Free text: varchar(255) is too short
      add :description, :text
      timestamps(type: :timestamptz, default: fragment("now()"))
    end

    create unique_index("areas", :name)
  end
end
