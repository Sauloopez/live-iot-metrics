defmodule LiveMetrics.Repo.Migrations.CreateRecipes do
  use Ecto.Migration

  # Definitions of a biopreparation (or of what is monitored). `quality_enabled`: whether its
  # readings compute the quality index (ICB). Off by default: many definitions only monitor
  # (Tundra nodes, greenhouses) and measure no quality.
  def change do
    create table("recipes", primary_key: false) do
      add :id, :binary_id, primary_key: true, autogenerate: true
      add :name, :string
      # Free text: a recipe keeps its whole procedure
      add :description, :text
      add :started_at, :timestamptz
      add :ended_at, :timestamptz, null: true
      add :quality_enabled, :boolean, null: false, default: false
    end
  end
end
