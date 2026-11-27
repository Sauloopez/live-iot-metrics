defmodule LiveMetrics.Quality.ICB do
  @moduledoc """
  Índice de Calidad del Biopreparado (ICB, 0–100) built from sigmoidal subindices.

  Each property range of a recipe defines one subindex `S(x)` between 0 and 1:

    * `"bell"` (optimum in between, e.g. pH, ORP, temperature): the product of a rising and a
      falling sigmoid centred on the range limits `a = min_value` and `b = max_value`

          S(x) = 1 / (1 + e^(-k1 (x - a))) · 1 / (1 + e^(k2 (x - b)))

    * `"decreasing"` (less is better, e.g. EC for phytotoxicity): one sigmoid with its
      threshold at `c = max_value`

          S(x) = 1 / (1 + e^(k1 (x - c)))

    * `"increasing"` (more is better): the mirror image, threshold at `c = min_value`

          S(x) = 1 / (1 + e^(-k1 (x - c)))

  At a limit the subindex is about 0.5; the steepness `k` sets how fast it drops beyond it.

  The index is the weighted mean of the subindices of the properties with a value:

      ICB = 100 · Σ wᵢ Sᵢ / Σ wᵢ

  Weights do not need to add up to 1 (`0.25, 0.35, 0.25, 0.15` and `1, 1, 1, 1` both work)
  and a property without a measurement is left out instead of counting as zero; it is listed
  in `missing` so the result can be flagged as partial. A weight of 0 leaves a property out
  of the index.
  """

  alias LiveMetrics.Quality.Defaults

  @curves ~w(bell decreasing increasing)

  # :math.exp/1 raises past ~709; beyond ±50 the sigmoid is already 0 or 1 in float precision
  @max_exponent 50.0

  def curves, do: @curves

  @doc "Simple decreasing sigmoid: 1 at x ≪ c, 0.5 at c, 0 at x ≫ c (for k > 0)."
  def sigmoid(x, k, c), do: 1.0 / (1.0 + safe_exp(k * (x - c)))

  @doc "Bell: product of a rising sigmoid at `a` and a falling sigmoid at `b`."
  def bell(x, a, b, k1, k2) do
    rising = 1.0 / (1.0 + safe_exp(-k1 * (x - a)))
    falling = 1.0 / (1.0 + safe_exp(k2 * (x - b)))
    rising * falling
  end

  @doc """
  Subindex (0–1) of value `x` for a property range (a `PropertyRange` or a map with
  `curve`, `min_value`, `max_value`, `k1` and `k2`). Missing steepness uses the default of
  the property type (`LiveMetrics.Quality.Defaults`).
  """
  def subindex(range, x) when is_number(x) do
    {k1, k2} = Defaults.steepness(range)
    a = range.min_value * 1.0
    b = range.max_value * 1.0

    case curve(range) do
      "decreasing" -> sigmoid(x, k1, b)
      "increasing" -> sigmoid(x, -k1, a)
      _bell -> bell(x, a, b, k1, k2)
    end
  end

  @doc """
  Computes the index for `values` (`%{sensor_type => value}`) with the recipe `ranges`.

  Returns `%{index: 0–100 rounded to one decimal | nil, parts: [...], missing: [types]}`.
  Each part has the `sensor_type`, its `value`, `subindex`, `weight`, normalised `share` of
  the index and `contribution` (index points). `index` is nil when no weighted property has
  a value.
  """
  def compute(values, ranges) when is_map(values) do
    weighted = Enum.filter(ranges, &(weight(&1) > 0))

    {measured, missing} = Enum.split_with(weighted, &is_number(Map.get(values, &1.sensor_type)))
    total_weight = Enum.reduce(measured, 0.0, &(weight(&1) + &2))

    parts =
      Enum.map(measured, fn range ->
        value = Map.fetch!(values, range.sensor_type)
        s = subindex(range, value)
        share = weight(range) / total_weight

        %{
          sensor_type: range.sensor_type,
          value: value,
          subindex: s,
          weight: weight(range),
          share: share,
          contribution: s * share * 100
        }
      end)

    index =
      case parts do
        [] -> nil
        parts -> parts |> Enum.reduce(0.0, &(&1.contribution + &2)) |> Float.round(1)
      end

    %{index: index, parts: parts, missing: Enum.map(missing, & &1.sensor_type)}
  end

  @doc "Weight of a range in the index (nil counts as 0)."
  def weight(%{weight: w}) when is_number(w), do: w * 1.0
  def weight(_range), do: 0.0

  defp curve(%{curve: curve}) when curve in @curves, do: curve
  defp curve(_range), do: "bell"

  defp safe_exp(z), do: :math.exp(z |> min(@max_exponent) |> max(-@max_exponent))
end
