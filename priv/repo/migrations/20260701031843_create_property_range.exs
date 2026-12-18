defmodule LiveMetrics.Repo.Migrations.CreatePropertyRange do
  use Ecto.Migration

  # Expected range of each measured property of a recipe, plus the parameters of its quality
  # subindex (LiveMetrics.Quality.ICB). The quality parameters are only filled for recipes
  # that measure quality (recipes.quality_enabled); a monitoring-only recipe keeps them NULL.
  #   curve   "bell" (optimum between min and max), "decreasing" (less is better, threshold
  #           at max) or "increasing" (more is better, threshold at min)
  #   k1, k2  steepness of the rising and falling sides (k1 alone for a single sigmoid);
  #           NULL uses a default for the property type
  #   weight  share of the property in the index; 0 leaves it out
  def change do
    create table("property_range", primary_key: false) do
      add :id, :binary_id, primary_key: true, autogenerate: true
      add :recipe_id, references("recipes", on_delete: :delete_all, type: :binary_id), null: false
      add :sensor_type, :string
      add :min_value, :float
      add :max_value, :float
      add :curve, :string
      add :k1, :float
      add :k2, :float
      add :weight, :float
    end

    create index("property_range", :recipe_id)
  end
end
