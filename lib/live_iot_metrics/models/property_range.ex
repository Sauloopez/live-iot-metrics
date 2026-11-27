defmodule LiveMetrics.Models.PropertyRange do
  use LiveMetrics.BaseSchema
  import Ecto.Changeset

  schema "property_range" do
    field :sensor_type, :string
    field :min_value, :float
    field :max_value, :float

    # Quality subindex of the property (LiveMetrics.Quality.ICB). Only set when the recipe
    # measures quality; nil for monitoring-only recipes.
    field :curve, :string
    field :k1, :float
    field :k2, :float
    field :weight, :float

    belongs_to :recipe, LiveMetrics.Models.Recipes, foreign_key: :recipe_id
  end

  @quality_fields [:curve, :k1, :k2, :weight]

  @doc """
  `quality?` is the recipe's `quality_enabled`: the quality parameters are required and
  validated only then; otherwise they are cleared, so a monitoring-only recipe stores none.
  """
  def changeset(property_range, attrs, quality? \\ false) do
    property_range
    |> cast(attrs, [:sensor_type, :min_value, :max_value | @quality_fields])
    |> update_change(:sensor_type, &normalize_sensor_type/1)
    |> validate_required([:sensor_type, :min_value, :max_value])
    |> quality_params(quality?)
    |> validate_format(:sensor_type, ~r/^[a-z0-9_]+$/,
      message: "use lowercase letters, numbers and underscores"
    )
    |> validate_min_max()
  end

  defp quality_params(changeset, true) do
    changeset
    |> validate_required([:curve, :weight])
    |> validate_inclusion(:curve, LiveMetrics.Quality.ICB.curves())
    |> validate_number(:k1, greater_than: 0)
    |> validate_number(:k2, greater_than: 0)
    |> validate_number(:weight, greater_than_or_equal_to: 0)
  end

  defp quality_params(changeset, _quality?) do
    Enum.reduce(@quality_fields, changeset, &put_change(&2, &1, nil))
  end

  # Nodes report types in lowercase (the CoAP server downcases them), so ranges must match
  defp normalize_sensor_type(type) when is_binary(type) do
    type |> String.trim() |> String.downcase()
  end

  defp normalize_sensor_type(type), do: type

  defp validate_min_max(changeset) do
    min = get_field(changeset, :min_value)
    max = get_field(changeset, :max_value)

    if min && max && min >= max do
      add_error(changeset, :min_value, "The min value must be minor of the max")
    else
      changeset
    end
  end
end
