defmodule LiveMetricsWeb.RecipeFormLiveTest do
  use LiveMetricsWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import LiveMetrics.Fixtures

  alias LiveMetrics.Models.Recipes

  defp recipe_params(name, type, min, max) do
    %{
      name: name,
      description: "Test",
      property_ranges: %{"0" => %{sensor_type: type, min_value: min, max_value: max}}
    }
  end

  test "creates a recipe with a free-text sensor type and goes back to the list", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/recipes/new")

    {:ok, list, html} =
      view
      |> form("#recipe-form", recipe: recipe_params("Soil", "  Soil_Moisture ", "40.5", "80"))
      |> render_submit()
      |> follow_redirect(conn, ~p"/recipes")

    assert html =~ "Definition &quot;Soil&quot; saved"
    assert has_element?(list, "#recipes_table", "Soil")

    assert [
             %{
               quality_enabled: false,
               property_ranges: [%{sensor_type: "soil_moisture", min_value: 40.5}]
             }
           ] =
             Recipes.find_all()
  end

  test "quality parameters are hidden until the definition measures quality", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/recipes/new")

    assert has_element?(view, "#quality-params-0.hidden")
    refute has_element?(view, "#quality-help")

    view
    |> form("#recipe-form", recipe: %{quality_enabled: "true"})
    |> render_change()

    refute has_element?(view, "#quality-params-0.hidden")
    assert has_element?(view, "#quality-help")
  end

  test "with quality on, known types get the literature parameters and weights are saved", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, ~p"/recipes/new")

    view
    |> form("#recipe-form",
      recipe: %{
        name: "Biol",
        quality_enabled: "true",
        property_ranges: %{"0" => %{sensor_type: "ec", min_value: "0", max_value: "6"}}
      }
    )
    |> render_change()

    # EC: decreasing sigmoid, k = 1.2, no second steepness
    assert has_element?(
             view,
             "#recipe-form select[name$='[curve]'] option[value=decreasing][selected]"
           )

    assert has_element?(view, "#recipe-form input[name$='[k1]'][value='1.2']")
    refute has_element?(view, "#recipe-form input[name$='[k2]']")

    view
    |> form("#recipe-form",
      recipe: %{
        name: "Biol",
        quality_enabled: "true",
        property_ranges: %{
          "0" => %{sensor_type: "ec", min_value: "0", max_value: "6", weight: "0.35"}
        }
      }
    )
    |> render_submit()

    assert [
             %{
               quality_enabled: true,
               property_ranges: [%{curve: "decreasing", k1: 1.2, weight: 0.35}]
             }
           ] = Recipes.find_all()
  end

  test "a definition that does not measure quality stores no quality parameters", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, ~p"/recipes/new")

    # Even if the hidden fields arrive with values
    view
    |> form("#recipe-form",
      recipe: %{
        name: "Greenhouse",
        property_ranges: %{
          "0" => %{sensor_type: "light", min_value: "0", max_value: "90", weight: "-1", k1: "0"}
        }
      }
    )
    |> render_submit()

    assert [%{quality_enabled: false, property_ranges: [range]}] = Recipes.find_all()
    assert %{curve: nil, k1: nil, k2: nil, weight: nil} = range
  end

  test "switching quality on fills the parameters of existing ranges", %{conn: conn} do
    recipe = recipe_fixture(name: "Basil", ranges: [{"light", 30, 90}])
    {:ok, view, _html} = live(conn, ~p"/recipes/#{recipe.id}/edit")

    view |> form("#recipe-form", recipe: %{quality_enabled: "true"}) |> render_change()

    assert has_element?(view, "#recipe-form select[name$='[curve]'] option[value=bell][selected]")
    assert has_element?(view, "#recipe-form input[name$='[weight]'][value='1.0']")

    view |> form("#recipe-form", recipe: %{quality_enabled: "true"}) |> render_submit()

    assert %{quality_enabled: true, property_ranges: [%{curve: "bell", weight: 1.0}]} =
             Recipes.find_by_id(recipe.id)
  end

  test "switching quality off clears the stored parameters", %{conn: conn} do
    recipe = recipe_fixture(name: "Biol", quality_enabled: true, ranges: [{"ph", 6.0, 7.5}])
    {:ok, view, _html} = live(conn, ~p"/recipes/#{recipe.id}/edit")

    view |> form("#recipe-form", recipe: %{quality_enabled: "false"}) |> render_submit()

    assert %{quality_enabled: false, property_ranges: [%{curve: nil, weight: nil}]} =
             Recipes.find_by_id(recipe.id)
  end

  test "with quality off, no literature parameters are filled in", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/recipes/new")

    view
    |> form("#recipe-form", recipe: recipe_params("Monitor", "ec", "0", "6"))
    |> render_change()

    refute has_element?(view, "#recipe-form input[name$='[k1]'][value='1.2']")
  end

  test "rejects negative weights and non positive steepness", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/recipes/new")

    html =
      view
      |> form("#recipe-form",
        recipe: %{
          name: "Biol",
          quality_enabled: "true",
          property_ranges: %{
            "0" => %{sensor_type: "light", min_value: "0", max_value: "6", weight: "-1", k1: "0"}
          }
        }
      )
      |> render_change()

    assert html =~ "must be greater than or equal to 0"
    assert html =~ "must be greater than 0"
  end

  test "shows validation errors for invalid types and ranges", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/recipes/new")

    html =
      view
      |> form("#recipe-form", recipe: recipe_params("Bad", "bad type!", "90", "30"))
      |> render_change()

    assert html =~ "use lowercase letters, numbers and underscores"
    assert html =~ "The min value must be minor of the max"
  end

  test "suggests preset types and the ones reported by nodes", %{conn: conn} do
    sensor_fixture(node_fixture(), sensor_type: "co2")
    {:ok, view, _html} = live(conn, ~p"/recipes/new")

    assert has_element?(view, "#recipe-sensor-types option[value='soil_moisture']")
    assert has_element?(view, "#recipe-sensor-types option[value='co2']")
  end

  test "editing keeps the stored types and saves changes", %{conn: conn} do
    recipe = recipe_fixture(name: "Basil", ranges: [{"air_humidity", 40, 70}])
    {:ok, view, _html} = live(conn, ~p"/recipes/#{recipe.id}/edit")

    # Regression: types outside a fixed list used to render as "Pick a type..."
    assert has_element?(
             view,
             "#recipe-form input[name='recipe[property_ranges][0][sensor_type]'][value='air_humidity']"
           )

    view
    |> form("#recipe-form", recipe: %{property_ranges: %{"0" => %{max_value: "75"}}})
    |> render_submit()

    assert [%{max_value: 75.0}] = Recipes.find_by_id(recipe.id).property_ranges
  end

  test "editing a definition that measures quality shows its parameters", %{conn: conn} do
    recipe = recipe_fixture(name: "Biol", quality_enabled: true, ranges: [{"ph", 6.0, 7.5}])
    {:ok, view, _html} = live(conn, ~p"/recipes/#{recipe.id}/edit")

    assert has_element?(view, "#recipe-form input[name$='[quality_enabled]'][checked]")
    refute has_element?(view, "#quality-params-0.hidden")
  end

  test "adds and removes range rows", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/recipes/new")

    view |> element("#btn-add-range") |> render_click()
    assert has_element?(view, "input[name='recipe[property_ranges][1][sensor_type]']")

    view |> element("#remove-range-1") |> render_click()
    refute has_element?(view, "input[name='recipe[property_ranges][1][sensor_type]']")
  end

  test "an unknown definition goes back to the list", %{conn: conn} do
    assert {:error, {:live_redirect, %{to: "/recipes", flash: %{"error" => _}}}} =
             live(conn, ~p"/recipes/#{Ecto.UUID.generate()}/edit")
  end
end
