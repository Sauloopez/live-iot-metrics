defmodule LiveMetrics.Repo.Migrations.AddKindToRecipeBatch do
  use Ecto.Migration

  # "continuous": tracked over days, quality from the whole history.
  # "spot": a quality check of a stored biopreparation, quality from a stable window.
  def change do
    alter table(:recipe_batch) do
      add :kind, :string, null: false, default: "continuous"
    end
  end
end
