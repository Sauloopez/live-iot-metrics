defmodule LiveMetrics.Quality.ICBTest do
  use ExUnit.Case, async: true

  alias LiveMetrics.Quality.ICB

  # Starting parameters of an anaerobic biol (literature)
  @ph %{
    sensor_type: "ph",
    curve: "bell",
    min_value: 6.0,
    max_value: 7.5,
    k1: 4.0,
    k2: 4.0,
    weight: 0.25
  }
  @ec %{
    sensor_type: "ec",
    curve: "decreasing",
    min_value: 0.0,
    max_value: 6.0,
    k1: 1.2,
    k2: nil,
    weight: 0.35
  }
  @orp %{
    sensor_type: "orp",
    curve: "bell",
    min_value: -350.0,
    max_value: -150.0,
    k1: 0.03,
    k2: 0.03,
    weight: 0.25
  }
  @t %{
    sensor_type: "temperature",
    curve: "bell",
    min_value: 22.0,
    max_value: 32.0,
    k1: 0.8,
    k2: 0.8,
    weight: 0.15
  }
  @ranges [@ph, @ec, @orp, @t]

  defp logistic(z), do: 1 / (1 + :math.exp(-z))

  describe "subindex/2" do
    test "bell: high in the middle, about 0.5 at each limit" do
      # Product of two sigmoids: 1/(1+e^-3) squared in the middle of 6–7.5 with k = 4
      assert_in_delta ICB.subindex(@ph, 6.75), logistic(3) * logistic(3), 1.0e-9
      assert_in_delta ICB.subindex(@ph, 6.0), 0.5 * logistic(6), 1.0e-9
      assert_in_delta ICB.subindex(@ph, 7.5), logistic(6) * 0.5, 1.0e-9
      assert ICB.subindex(@ph, 4.0) < 0.001
      assert ICB.subindex(@ph, 9.5) < 0.001
    end

    test "decreasing: 0.5 at the threshold (max), falls as the value grows" do
      assert_in_delta ICB.subindex(@ec, 6.0), 0.5, 1.0e-9
      assert_in_delta ICB.subindex(@ec, 2.0), logistic(1.2 * 4), 1.0e-9
      assert_in_delta ICB.subindex(@ec, 10.0), 1 - logistic(1.2 * 4), 1.0e-9
    end

    test "increasing: 0.5 at the threshold (min), grows with the value" do
      range = %{@ec | curve: "increasing", min_value: 3.0}
      assert_in_delta ICB.subindex(range, 3.0), 0.5, 1.0e-9
      assert ICB.subindex(range, 8.0) > 0.99
      assert ICB.subindex(range, -2.0) < 0.01
    end

    test "values far outside never overflow :math.exp" do
      assert ICB.subindex(@ph, 1.0e6) < 1.0e-20
      assert ICB.subindex(@orp, -1.0e6) < 1.0e-20
      assert ICB.subindex(@ec, -1.0e6) > 0.999
    end

    test "missing steepness uses the defaults of the type" do
      assert ICB.subindex(%{@ph | k1: nil, k2: nil}, 6.75) == ICB.subindex(@ph, 6.75)
      assert ICB.subindex(%{@ec | k1: nil}, 2.0) == ICB.subindex(@ec, 2.0)
    end

    test "unknown types scale the steepness with the width of the range" do
      range = %{
        sensor_type: "light",
        curve: "bell",
        min_value: 0.0,
        max_value: 100.0,
        k1: nil,
        k2: nil
      }

      # k = 10 / width: a quarter of the range inside a limit is ~0.92 on that side
      assert_in_delta ICB.subindex(range, 50.0), logistic(5) * logistic(5), 1.0e-9
    end
  end

  describe "compute/2" do
    test "weighted mean of the subindices, 0–100 with one decimal" do
      values = %{"ph" => 6.8, "ec" => 3.1, "orp" => -260.0, "temperature" => 28.0}
      result = ICB.compute(values, @ranges)

      expected =
        100 *
          (0.25 * ICB.subindex(@ph, 6.8) + 0.35 * ICB.subindex(@ec, 3.1) +
             0.25 * ICB.subindex(@orp, -260.0) + 0.15 * ICB.subindex(@t, 28.0))

      assert result.index == Float.round(expected, 1)
      assert result.missing == []
      assert length(result.parts) == 4
      assert_in_delta Enum.sum(Enum.map(result.parts, & &1.contribution)), expected, 1.0e-9
      assert_in_delta Enum.sum(Enum.map(result.parts, & &1.share)), 1.0, 1.0e-9
    end

    test "weights are relative" do
      values = %{"ph" => 7.0, "ec" => 8.0}
      equal = Enum.map([@ph, @ec], &%{&1 | weight: 1.0})
      doubled = Enum.map([@ph, @ec], &%{&1 | weight: 2.0})

      assert ICB.compute(values, equal).index == ICB.compute(values, doubled).index
    end

    test "a property without a value is left out and reported" do
      result = ICB.compute(%{"ph" => 6.75}, [@ph, @ec])

      assert result.missing == ["ec"]
      assert result.index == Float.round(100 * ICB.subindex(@ph, 6.75), 1)
    end

    test "weight 0 leaves a property out of the index" do
      result = ICB.compute(%{"ph" => 6.75, "ec" => 50.0}, [@ph, %{@ec | weight: 0.0}])

      assert Enum.map(result.parts, & &1.sensor_type) == ["ph"]
      assert result.missing == []
    end

    test "nil without any weighted value" do
      assert %{index: nil, parts: [], missing: ["ph"]} = ICB.compute(%{}, [@ph])
    end
  end
end
