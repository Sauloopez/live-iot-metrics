defmodule LiveMetrics.Repo.Migrations.CreateNodeSyncGaps do
  use Ecto.Migration

  # Runs of measurements a node declared lost (SKIP frame) that the server did not have
  def change do
    create table(:node_sync_gaps) do
      add :mac, :string, null: false
      add :from_seq, :bigint, null: false
      add :to_seq, :bigint, null: false
      add :lost, :integer, null: false

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:node_sync_gaps, [:mac])
  end
end
