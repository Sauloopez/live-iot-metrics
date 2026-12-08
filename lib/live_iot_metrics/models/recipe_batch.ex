defmodule LiveMetrics.Models.RecipeBatch do
  alias LiveMetrics.Models.{AreaBatch, BatchSensor, Recipes}
  alias LiveMetrics.Repo
  use LiveMetrics.BaseSchema
  import Ecto.Query
  import Ecto.Changeset

  @kinds ~w(continuous spot)

  schema "recipe_batch" do
    field :name, :string
    field :started_at, :utc_datetime_usec
    field :ended_at, :utc_datetime_usec
    # Final quality index (0–100), stored when the batch is finished (LiveMetrics.Quality)
    field :quality_index, :float
    # "continuous": tracked over time, quality from the whole history.
    # "spot": quality check of a stored biopreparation, quality from a stable window
    # (LiveMetrics.Quality.Spot)
    field :kind, :string, default: "continuous"

    belongs_to :recipe, Recipes, foreign_key: :recipe_id
    has_many :batch_sensors, BatchSensor
    has_one :area_batch, AreaBatch, foreign_key: :batch_id
  end

  def changeset(recipe_batch, attrs) do
    recipe_batch
    |> cast(attrs, [:name, :started_at, :ended_at, :recipe_id, :kind])
    |> validate_required([:name, :started_at, :recipe_id])
    |> validate_inclusion(:kind, @kinds)
    |> cast_assoc(:area_batch, required: true)
  end

  def find_all_active_by_area(area_id) do
    area_id |> by_area_query() |> where([u], is_nil(u.ended_at)) |> Repo.all()
  end

  @doc "Every batch of the area: active ones first (newest first), then the finished ones."
  def find_all_by_area(area_id) do
    area_id
    |> by_area_query()
    |> order_by([u],
      desc: is_nil(u.ended_at),
      desc_nulls_last: u.ended_at,
      desc: u.started_at
    )
    |> Repo.all()
  end

  defp by_area_query(area_id) do
    from u in __MODULE__,
      join: b in assoc(u, :area_batch),
      on: u.id == b.batch_id,
      join: r in assoc(u, :recipe),
      on: u.recipe_id == r.id,
      left_join: s in assoc(u, :batch_sensors),
      on: u.id == s.recipe_batch_id,
      left_join: bs in assoc(s, :sensor),
      on: bs.id == s.sensor_id,
      where: b.area_id == ^area_id,
      preload: [recipe: r, batch_sensors: {s, sensor: bs}]
  end

  @doc """
  Finishes an active batch: stops tracking every sensor, sets `ended_at` and stores the final
  quality index. Finishing a finished batch does nothing.
  """
  def finish(batch, now \\ DateTime.utc_now())

  def finish(%__MODULE__{ended_at: nil} = batch, now) do
    Repo.transaction(fn ->
      from(bs in BatchSensor, where: bs.recipe_batch_id == ^batch.id and is_nil(bs.ended_at))
      |> Repo.update_all(set: [ended_at: DateTime.truncate(now, :second)])

      ended = batch |> change(ended_at: now) |> Repo.update!()
      index = ended.id |> find_by_id() |> LiveMetrics.Quality.final_index(now)
      ended |> change(quality_index: index) |> Repo.update!()
    end)
  end

  def finish(%__MODULE__{} = batch, _now), do: {:ok, batch}

  @doc "Stores a recomputed quality index (after the recipe parameters were tuned)."
  def put_quality_index(%__MODULE__{quality_index: index} = batch, index), do: {:ok, batch}

  def put_quality_index(%__MODULE__{} = batch, index) do
    batch |> change(quality_index: index) |> Repo.update()
  end

  # Left join: batches whose area link is missing must still open, so they can be deleted
  def find_by_id(batch_id) do
    Repo.one(
      from u in __MODULE__,
        left_join: b in assoc(u, :area_batch),
        on: u.id == b.batch_id,
        join: r in assoc(u, :recipe),
        on: u.recipe_id == r.id,
        left_join: s in assoc(u, :batch_sensors),
        on: u.id == s.recipe_batch_id,
        left_join: bs in assoc(s, :sensor),
        on: bs.id == s.sensor_id,
        left_join: nd in assoc(bs, :node),
        on: nd.id == bs.node_id,
        where: u.id == ^batch_id,
        preload: [
          recipe: {r, :property_ranges},
          batch_sensors: {s, sensor: {bs, node: nd}}
        ]
    )
  end

  @doc "Every batch (active or ended) created from the recipe, with its area if any."
  def list_by_recipe(recipe_id) do
    Repo.all(
      from b in __MODULE__,
        left_join: ab in assoc(b, :area_batch),
        left_join: a in assoc(ab, :area),
        where: b.recipe_id == ^recipe_id,
        order_by: [desc: b.started_at],
        preload: [area_batch: {ab, area: a}]
    )
  end

  def create(recipe_batch, attrs) do
    recipe_batch
    |> changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Deletes the batch with its area link and tracked sensors (cascaded by the database).
  Sensor readings belong to the sensors, so they are kept.
  """
  def delete(%__MODULE__{} = recipe_batch), do: Repo.delete(recipe_batch)

  @doc "Whether the batch is a spot quality check."
  def spot?(%__MODULE__{kind: "spot"}), do: true
  def spot?(_batch), do: false
end
