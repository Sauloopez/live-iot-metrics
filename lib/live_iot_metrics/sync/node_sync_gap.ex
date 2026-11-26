defmodule LiveMetrics.Sync.NodeSyncGap do
  @moduledoc """
  A run of measurements a node declared lost with a SKIP frame (its storage was full, or a
  LoRa gateway lost them) that the server did not have: `lost` measurements, from
  `from_seq` to `to_seq`. Declared runs the server already had leave no gap.
  """
  use Ecto.Schema
  import Ecto.Query

  alias LiveMetrics.Repo

  schema "node_sync_gaps" do
    field :mac, :string
    field :from_seq, :integer
    field :to_seq, :integer
    field :lost, :integer

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  @doc "Total lost measurements per MAC: `%{mac => count}`."
  def lost_by_mac(macs) do
    from(g in __MODULE__, where: g.mac in ^macs, group_by: g.mac, select: {g.mac, sum(g.lost)})
    |> Repo.all()
    |> Map.new()
  end

  @doc "Most recent gaps of a node, newest first."
  def recent(mac, limit \\ 10) do
    from(g in __MODULE__,
      where: g.mac == ^String.upcase(mac),
      order_by: [desc: g.inserted_at, desc: g.id],
      limit: ^limit
    )
    |> Repo.all()
  end
end
