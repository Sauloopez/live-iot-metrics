defmodule LiveMetrics.Repo.Migrations.AddShutdownFieldsToNodeStatusReports do
  use Ecto.Migration

  # `st.dr` and `pw.lp` of the node status (docs/tundra/SERIAL_API.md)
  def change do
    alter table(:node_status_reports) do
      add :dropped_values, :integer
      add :low_power, :boolean
    end
  end
end
