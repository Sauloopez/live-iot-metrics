defmodule LiveMetrics.Models.SensorReading do
  use Ecto.Schema
  import Ecto.Changeset
  import Ecto.Query

  alias LiveMetrics.Models.BatchSensor
  alias LiveMetrics.Repo

  @primary_key false
  schema "sensor_readings" do
    belongs_to :sensor, LiveMetrics.Models.Sensor, type: :binary_id
    field :value, :float
    field :reading_time, :utc_datetime_usec
  end

  @doc false
  def changeset(sensor_reading, attrs) do
    sensor_reading
    |> cast(attrs, [:sensor_id, :value, :reading_time])
    |> validate_required([:sensor_id, :value, :reading_time])
  end

  @doc """
  Readings of the sensors that belong to no batch: outside the tracking window
  (`started_at`..`ended_at`) of every batch sensor of the same sensor.
  """
  def orphans_query(sensor_ids) do
    from r in __MODULE__,
      as: :reading,
      where: r.sensor_id in ^sensor_ids,
      where:
        not exists(
          from bs in BatchSensor,
            where:
              bs.sensor_id == parent_as(:reading).sensor_id and
                parent_as(:reading).reading_time >= bs.started_at and
                (is_nil(bs.ended_at) or parent_as(:reading).reading_time <= bs.ended_at)
        )
  end

  @doc "Number of readings of the sensors that belong to no batch."
  def count_orphans([]), do: 0
  def count_orphans(sensor_ids), do: sensor_ids |> orphans_query() |> Repo.aggregate(:count)

  @doc "Deletes the readings of the sensors that belong to no batch. Returns how many."
  def delete_orphans([]), do: 0

  def delete_orphans(sensor_ids) do
    {count, _} = sensor_ids |> orphans_query() |> Repo.delete_all()
    count
  end

  @doc "Deletes the readings of the sensors between `from` and `to` (inclusive). Returns how many."
  def delete_between([], _from, _to), do: 0

  def delete_between(sensor_ids, from, to) do
    {count, _} =
      from(r in __MODULE__,
        where: r.sensor_id in ^sensor_ids and r.reading_time >= ^from and r.reading_time <= ^to
      )
      |> Repo.delete_all()

    count
  end

  @doc "Readings of a sensor between `from` and `to` (inclusive), oldest first."
  def list_between(sensor_id, from, to) do
    from(r in __MODULE__,
      where: r.sensor_id == ^sensor_id and r.reading_time >= ^from and r.reading_time <= ^to,
      order_by: r.reading_time,
      select: %{time: r.reading_time, value: r.value}
    )
    |> Repo.all()
  end
end
