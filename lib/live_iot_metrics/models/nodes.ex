defmodule LiveMetrics.Models.Nodes do
  use LiveMetrics.BaseSchema
  alias LiveMetrics.Repo
  alias LiveMetrics.Models.{Sensor, BatchSensor}
  import Ecto.Changeset
  import Ecto.Query

  schema "nodes" do
    has_many :sensors, LiveMetrics.Models.Sensor, foreign_key: :node_id
    field :name, :string
    field :mac, :string
    field :description, :string
    # A deactivated node ignores its data: all of its sensors, also the ones it reports later
    field :active, :boolean, default: true
    timestamps()
  end

  def changeset(node, attrs) do
    node
    |> cast(attrs, [:name, :description, :mac])
    |> validate_required([:name, :mac])
    |> validate_length(:name, max: 255)
    |> validate_length(:description, max: 5000)
    |> validate_format(:mac, ~r/^([0-9A-Fa-f]{2}[:-]){5}([0-9A-Fa-f]{2})$/)
  end

  @doc "Returns the node with `mac`, registering it (named after its MAC) if it is new."
  def ensure(mac) do
    mac = mac |> String.trim() |> String.upcase()

    case Repo.get_by(__MODULE__, mac: mac) do
      nil ->
        %__MODULE__{}
        |> changeset(%{name: mac, mac: mac})
        |> Repo.insert(on_conflict: :nothing)

        {:ok, Repo.get_by!(__MODULE__, mac: mac)}

      node ->
        {:ok, node}
    end
  end

  @doc "Nodes with no sensor currently being actively tracked by any batch."
  def find_available do
    actively_tracked_node_ids =
      from(s in Sensor,
        join: bs in BatchSensor,
        on: bs.sensor_id == s.id,
        where: is_nil(bs.ended_at),
        select: s.node_id
      )

    __MODULE__
    |> where([n], n.id not in subquery(actively_tracked_node_ids))
    |> order_by([n], n.name)
    |> Repo.all()
  end

  @doc """
  Activates or deactivates the node and every sensor of it. The data of inactive sensors is
  not stored (see the `insert_reading_in_batch` database function), and sensors the node
  reports for the first time inherit its state.
  """
  def set_active(%__MODULE__{} = node, active?) when is_boolean(active?) do
    inactivated_at = if active?, do: nil, else: DateTime.utc_now()

    Repo.transaction(fn ->
      from(s in Sensor, where: s.node_id == ^node.id and s.active != ^active?)
      |> Repo.update_all(set: [active: active?, inactivated_at: inactivated_at])

      node |> change(active: active?) |> Repo.update!()
    end)
  end

  def find_with_sensors(id) do
    __MODULE__
    |> Repo.get(id)
    |> Repo.preload(:sensors)
  end

  def find_all do
    __MODULE__
    |> order_by([n], n.name)
    |> Repo.all()
    |> Repo.preload(:sensors)
  end
end
