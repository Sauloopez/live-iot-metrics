defmodule LiveMetrics.SeedsTest do
  @moduledoc """
  The seeded recipes load, can be seeded twice, and their quality index rates the products
  reported in the literature as good and a failed process as poor.
  """
  use LiveMetrics.DataCase, async: true

  import ExUnit.CaptureIO

  alias LiveMetrics.Models.Recipes
  alias LiveMetrics.Quality.ICB

  @seeds Path.expand("../../priv/repo/seeds.exs", __DIR__)

  defp seed, do: capture_io(fn -> Code.eval_file(@seeds) end)

  defp index(name, values) do
    recipe = Recipes |> Repo.get_by!(name: name) |> Repo.preload(:property_ranges)
    ICB.compute(values, recipe.property_ranges).index
  end

  setup do
    seed()
    :ok
  end

  test "seeds the recipes once, with the quality index enabled" do
    assert seed() =~ "already exists"

    recipes = Repo.all(Recipes) |> Repo.preload(:property_ranges)
    assert length(recipes) == 4
    assert Enum.all?(recipes, & &1.quality_enabled)
    assert Enum.all?(recipes, &(length(&1.property_ranges) >= 3))
  end

  test "a bovine biol with the values of Cano-Hernández et al. (2016) rates high" do
    good = %{"ph" => 7.2, "ec" => 8.94, "orp" => -308.0, "temperature" => 22.4}
    assert index("Biol bovino (biodigestor)", good) >= 85

    # Oxidised (the digester let air in) and acidic: the fermentation failed
    failed = %{"ph" => 5.0, "ec" => 8.94, "orp" => 100.0, "temperature" => 22.4}
    assert index("Biol bovino (biodigestor)", failed) < 50
  end

  test "a mature bocashi (Medina Saavedra et al., 2024) rates high and a hot pile low" do
    mature = %{"ph" => 7.0, "ec" => 0.29, "temperature" => 34.0, "moisture" => 30.0}
    assert index("Bocashi", mature) >= 90

    # Day 2 of the process: still thermophilic and saltier, not ready
    hot = %{"ph" => 6.0, "ec" => 2.77, "temperature" => 63.0}
    assert index("Bocashi", hot) < 50
  end
end
