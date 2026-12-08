defmodule LiveMetrics.Repo.Migrations.AddQualityIndexToRecipeBatch do
  use Ecto.Migration

  # Final quality index (0–100) computed when the batch is finished, so the dashboard can list
  # finished batches without recomputing their history
  def change do
    alter table(:recipe_batch) do
      add :quality_index, :float
    end
  end
end
