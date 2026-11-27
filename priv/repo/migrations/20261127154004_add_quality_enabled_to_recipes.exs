defmodule LiveMetrics.Repo.Migrations.AddQualityEnabledToRecipes do
  use Ecto.Migration

  # Whether the readings of a recipe compute the quality index (ICB). Off by default: many
  # definitions only monitor (Tundra nodes, greenhouses) and measure no quality.
  def change do
    alter table(:recipes) do
      add :quality_enabled, :boolean, null: false, default: false
    end
  end
end
