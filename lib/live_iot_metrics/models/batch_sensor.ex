defmodule LiveMetrics.Models.BatchSensor do
  use LiveMetrics.BaseSchema
  alias LiveMetrics.Models.{RecipeBatch, Sensor, SensorReading}
  alias LiveMetrics.Repo

  import Ecto.Changeset
  import Ecto.Query

  schema "batch_sensors" do
    field :min_value, :float
    field :max_value, :float
    field :started_at, :utc_datetime
    field :ended_at, :utc_datetime

    belongs_to :recipe_batch, RecipeBatch, foreign_key: :recipe_batch_id
    belongs_to :sensor, Sensor
  end

  def changeset(batch_sensor, attrs) do
    batch_sensor
    |> cast(attrs, [:min_value, :max_value, :recipe_batch_id, :sensor_id, :started_at, :ended_at])
    |> validate_required([
      :min_value,
      :max_value,
      :recipe_batch_id,
      :sensor_id,
      :started_at
    ])
  end

  def create(attrs) do
    %__MODULE__{}
    |> changeset(attrs)
    |> Repo.insert()
  end

  def create_many(entries) do
    Repo.transaction(fn ->
      Enum.map(entries, fn attrs ->
        case create(attrs) do
          {:ok, batch_sensor} -> batch_sensor
          {:error, changeset} -> Repo.rollback(changeset)
        end
      end)
    end)
  end

  @doc """
  Readings of each sensor taken after its last tracking window ended (or ever, if it was never
  tracked): they belong to no batch yet. Typical of an isolated node, whose data is imported
  after it was measured. Sensors tracked by an active batch have none.

  Returns `%{sensor_id => %{count: n, first_at: first reading time}}`, only for sensors with
  readings.
  """
  def unassigned_readings([]), do: %{}

  def unassigned_readings(sensor_ids) do
    windows =
      from(bs in __MODULE__,
        where: bs.sensor_id in ^sensor_ids,
        group_by: bs.sensor_id,
        select: %{
          sensor_id: bs.sensor_id,
          last_ended_at: max(bs.ended_at),
          active: fragment("bool_or(? IS NULL)", bs.ended_at)
        }
      )

    from(r in SensorReading,
      left_join: w in subquery(windows),
      on: w.sensor_id == r.sensor_id,
      where: r.sensor_id in ^sensor_ids,
      where: is_nil(w.active) or not w.active,
      where: is_nil(w.last_ended_at) or r.reading_time > w.last_ended_at,
      group_by: r.sensor_id,
      select: {r.sensor_id, %{count: count(), first_at: min(r.reading_time)}}
    )
    |> Repo.all()
    |> Map.new()
  end

  def end_tracking_for_node(recipe_batch_id, node_id) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    from(bs in __MODULE__,
      join: s in assoc(bs, :sensor),
      where:
        bs.recipe_batch_id == ^recipe_batch_id and
          s.node_id == ^node_id and
          is_nil(bs.ended_at)
    )
    |> Repo.update_all(set: [ended_at: now])
  end
end
