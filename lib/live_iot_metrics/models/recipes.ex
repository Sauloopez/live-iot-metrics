defmodule LiveMetrics.Models.Recipes do
  require Logger
  alias LiveMetrics.Repo
  use LiveMetrics.BaseSchema
  import Ecto.Changeset
  import Ecto.Query

  schema "recipes" do
    field :name, :string
    field :description, :string
    # Readings compute the quality index (ICB) with the quality parameters of the ranges
    field :quality_enabled, :boolean, default: false

    has_many :batches, LiveMetrics.Models.RecipeBatch, foreign_key: :recipe_id

    has_many :property_ranges, LiveMetrics.Models.PropertyRange,
      foreign_key: :recipe_id,
      on_replace: :delete
  end

  def changeset(recipe, attrs) do
    recipe
    |> cast(attrs, [:name, :description, :quality_enabled])
    |> validate_required([:name])
    |> validate_length(:name, max: 255)
    |> validate_length(:description, max: 5000)
    |> cast_property_ranges()
  end

  # Ranges get the recipe's quality flag: their quality parameters are only kept with it
  defp cast_property_ranges(changeset) do
    quality? = get_field(changeset, :quality_enabled) == true

    cast_assoc(changeset, :property_ranges,
      required: true,
      with: &LiveMetrics.Models.PropertyRange.changeset(&1, &2, quality?)
    )
  end

  def find_all() do
    __MODULE__
    |> Repo.all()
    |> Repo.preload(:property_ranges)
  end

  def create(attrs) do
    %__MODULE__{}
    |> changeset(attrs)
    |> Repo.insert()
  end

  def find_by_id(id) do
    __MODULE__
    |> Repo.get(id)
    |> Repo.preload(:property_ranges)
  end

  def update(recipe, attrs) do
    recipe
    |> changeset(attrs)
    |> Repo.update()
  end

  @doc "Number of production batches (active or ended) created from the recipe."
  def count_batches(%__MODULE__{id: id}) do
    from(b in LiveMetrics.Models.RecipeBatch, where: b.recipe_id == ^id)
    |> Repo.aggregate(:count)
  end

  @doc """
  Deletes the recipe and its ranges. Recipes used by batches are kept: the database would
  cascade the delete to every batch, so those batches must be deleted explicitly first.
  """
  def delete(%__MODULE__{} = recipe) do
    case count_batches(recipe) do
      0 -> Repo.delete(recipe)
      count -> {:error, {:in_use, count}}
    end
  end

  @doc "Recipes that measure quality, by name, with their ranges."
  def find_quality_enabled do
    from(r in __MODULE__, where: r.quality_enabled, order_by: r.name, preload: :property_ranges)
    |> Repo.all()
  end

  def find_select_options() do
    from(r in __MODULE__, select: {r.name, r.id})
    |> Repo.all()
  end
end
