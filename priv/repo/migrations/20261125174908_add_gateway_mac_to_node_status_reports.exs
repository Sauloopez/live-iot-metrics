defmodule LiveMetrics.Repo.Migrations.AddGatewayMacToNodeStatusReports do
  use Ecto.Migration

  # LoRa field nodes report through a LoRa gateway node: which one (`gw` of the status)
  def change do
    alter table(:node_status_reports) do
      add :gateway_mac, :string
    end
  end
end
