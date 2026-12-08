defmodule LiveMetrics.Repo.Migrations.AddQualityToPropertyRanges do
  use Ecto.Migration

  # Parameters of the quality subindex of each property (LiveMetrics.Quality.ICB). They are
  # only filled for recipes that measure quality (recipes.quality_enabled); the ranges of a
  # monitoring-only recipe keep them NULL.
  #   curve   "bell" (optimum between min and max), "decreasing" (less is better, threshold
  #           at max) or "increasing" (more is better, threshold at min)
  #   k1, k2  steepness of the rising and falling sides (k1 alone for a single sigmoid);
  #           NULL uses a default for the property type
  #   weight  share of the property in the index; 0 leaves it out
  def change do
    alter table(:property_range) do
      add :curve, :string
      add :k1, :float
      add :k2, :float
      add :weight, :float
    end
  end
end
