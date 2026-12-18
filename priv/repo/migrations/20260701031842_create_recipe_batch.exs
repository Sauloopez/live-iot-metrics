defmodule LiveMetrics.Repo.Migrations.CreateRecipeBatch do
  use Ecto.Migration

  # Batches of a recipe.
  #   quality_index  final quality index (0–100), so the dashboard lists finished batches
  #                  without recomputing their history
  #   kind           "continuous": tracked over days, quality from the whole history;
  #                  "spot": a quality check of a stored biopreparation, quality from a
  #                  stable window
  def change do
    create table("recipe_batch", primary_key: false) do
      add :id, :binary_id, primary_key: true, autogenerate: true
      add :recipe_id, references("recipes", on_delete: :delete_all, type: :binary_id), null: false
      add :name, :string
      add :started_at, :timestamptz
      add :ended_at, :timestamptz, null: true
      add :quality_index, :float
      add :kind, :string, null: false, default: "continuous"
    end
  end
end
