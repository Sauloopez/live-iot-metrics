defmodule LiveMetrics.Models.Sensor do
  alias LiveMetrics.Repo
  use LiveMetrics.BaseSchema
  import Ecto.Changeset
  import Ecto.Query

  schema "sensors" do
    belongs_to :node, LiveMetrics.Models.Nodes
    field :node_sensor_id, :integer
    field :sensor_type, :string
    field :precision, :float
    field :active, :boolean, default: true
    field :inactivated_at, :utc_datetime_usec

    timestamps()
  end

  @doc false
  def changeset(node, attrs) do
    node
    |> cast(attrs, [:node_id, :node_sensor_id, :sensor_type, :precision])
    |> validate_required([:node_id, :node_sensor_id, :sensor_type, :precision])
  end

  def update_or_create(node, sensor_id, sensor_type, precision) do
    sensor =
      Repo.get_by(LiveMetrics.Models.Sensor, node_sensor_id: sensor_id, node_id: node.id) ||
        %LiveMetrics.Models.Sensor{}

    sensor
    |> changeset(%{
      node_id: node.id,
      node_sensor_id: sensor_id,
      sensor_type: sensor_type,
      precision: precision
    })
    |> Repo.insert_or_update()
  end

  @doc "Distinct sensor types reported by the nodes, sorted by name."
  def distinct_types do
    from(s in __MODULE__, distinct: true, select: s.sensor_type, order_by: s.sensor_type)
    |> Repo.all()
  end

  def deactivate(sensor) do
    sensor
    |> change(active: false, inactivated_at: DateTime.utc_now())
    |> Repo.update()
  end

  def activate(sensor) do
    sensor
    |> change(active: true, inactivated_at: nil)
    |> Repo.update()
  end

  @doc "Number of stored readings of each sensor: `%{sensor_id => count}`."
  def reading_counts([]), do: %{}

  def reading_counts(sensor_ids) do
    from(r in LiveMetrics.Models.SensorReading,
      where: r.sensor_id in ^sensor_ids,
      group_by: r.sensor_id,
      select: {r.sensor_id, count()}
    )
    |> Repo.all()
    |> Map.new()
  end

  @doc "Ids of the sensors tracked by a reading that has not finished."
  def tracked_ids([]), do: MapSet.new()

  def tracked_ids(sensor_ids) do
    from(bs in LiveMetrics.Models.BatchSensor,
      where: bs.sensor_id in ^sensor_ids and is_nil(bs.ended_at),
      distinct: true,
      select: bs.sensor_id
    )
    |> Repo.all()
    |> MapSet.new()
  end

  @doc """
  Deletes the sensor with its readings and its tracking in finished readings. A sensor tracked
  by an active reading is kept (`{:error, :tracked}`): detach it first. If the node still has
  the sensor configured, it is registered again with its next measurement.
  """
  def delete(%__MODULE__{} = sensor) do
    if MapSet.member?(tracked_ids([sensor.id]), sensor.id) do
      {:error, :tracked}
    else
      Repo.delete(sensor)
    end
  end
end
