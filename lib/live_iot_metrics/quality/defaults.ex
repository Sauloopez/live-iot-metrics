defmodule LiveMetrics.Quality.Defaults do
  @moduledoc """
  Starting parameters of the quality subindices by property type, taken from the literature
  for an anaerobic biol. They are starting points: each recipe keeps its own parameters and
  they are tuned with validation.

  | Property           | Curve      | k            |
  | ------------------ | ---------- | ------------ |
  | pH                 | bell       | k1 = k2 = 4  |
  | EC (dS/m)          | decreasing | k = 1.2      |
  | ORP (mV)           | bell       | k1 = k2 = 0.03 |
  | Temperature (°C)   | bell       | k1 = k2 = 0.8 |

  Other types get a bell whose steepness scales with the width of the range, so the
  subindex is ~0.92 a quarter of the range inside each limit.
  """

  @by_type %{
    "ph" => %{curve: "bell", k1: 4.0, k2: 4.0},
    "ec" => %{curve: "decreasing", k1: 1.2, k2: nil},
    "conductivity" => %{curve: "decreasing", k1: 1.2, k2: nil},
    "electrical_conductivity" => %{curve: "decreasing", k1: 1.2, k2: nil},
    "orp" => %{curve: "bell", k1: 0.03, k2: 0.03},
    "redox" => %{curve: "bell", k1: 0.03, k2: 0.03},
    "temperature" => %{curve: "bell", k1: 0.8, k2: 0.8},
    "water_temperature" => %{curve: "bell", k1: 0.8, k2: 0.8},
    "liquid_temperature" => %{curve: "bell", k1: 0.8, k2: 0.8},
    "air_temperature" => %{curve: "bell", k1: 0.8, k2: 0.8}
  }

  @doc "Suggested `%{curve, k1, k2}` for a sensor type, or nil if there is none."
  def for_type(type) when is_binary(type), do: Map.get(@by_type, type)
  def for_type(_type), do: nil

  @doc """
  `{k1, k2}` of a range: its own values, else the defaults of its type, else a steepness
  that scales with the width of the range.
  """
  def steepness(range) do
    fallback = for_type(range.sensor_type) || %{k1: nil, k2: nil}
    width_k = width_steepness(range)

    k1 = positive(range.k1) || positive(fallback.k1) || width_k
    k2 = positive(range.k2) || positive(fallback.k2) || k1
    {k1, k2}
  end

  # z = k · width / 4 = 2.5 → S ≈ 0.92 a quarter of the range inside the limit
  defp width_steepness(%{min_value: min, max_value: max})
       when is_number(min) and is_number(max) and max > min,
       do: 10.0 / (max - min)

  defp width_steepness(_range), do: 1.0

  defp positive(k) when is_number(k) and k > 0, do: k * 1.0
  defp positive(_k), do: nil
end
