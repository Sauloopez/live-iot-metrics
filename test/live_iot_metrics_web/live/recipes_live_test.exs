defmodule LiveMetricsWeb.RecipesLiveTest do
  use LiveMetricsWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import LiveMetrics.Fixtures

  alias LiveMetrics.Models.Recipes

  test "lists recipes with their ranges", %{conn: conn} do
    recipe = recipe_fixture(name: "Basil", ranges: [{"light", 30, 90}])
    {:ok, view, _html} = live(conn, ~p"/recipes")

    assert has_element?(view, "#recipes_table", "Basil")
    assert has_element?(view, "#recipes_table", "light")
    assert has_element?(view, "#edit-recipe-#{recipe.id}")
  end

  test "add and edit open the definition page", %{conn: conn} do
    recipe = recipe_fixture(name: "Basil", ranges: [{"light", 30, 90}])
    {:ok, view, _html} = live(conn, ~p"/recipes")

    assert {:error, {:live_redirect, %{to: "/recipes/new"}}} =
             view |> element("#btn-add-recipe") |> render_click()

    # Navigating ends the view: open the list again
    {:ok, view, _html} = live(conn, ~p"/recipes")
    edit_path = "/recipes/#{recipe.id}/edit"

    assert {:error, {:live_redirect, %{to: ^edit_path}}} =
             view |> element("#edit-recipe-#{recipe.id}") |> render_click()
  end

  test "only definitions that measure quality are flagged", %{conn: conn} do
    monitoring = recipe_fixture(name: "Greenhouse")
    biol = recipe_fixture(name: "Biol", quality_enabled: true)
    {:ok, view, _html} = live(conn, ~p"/recipes")

    assert has_element?(view, "#recipe-quality-#{biol.id}", "Quality index")
    refute has_element?(view, "#recipe-quality-#{monitoring.id}")
  end

  describe "deleting" do
    test "asks for confirmation and deletes on confirm", %{conn: conn} do
      recipe = recipe_fixture(name: "Basil")
      {:ok, view, _html} = live(conn, ~p"/recipes")

      view |> element("#delete-recipe-#{recipe.id}") |> render_click()
      assert has_element?(view, "#delete-recipe-dialog", "Basil")
      # Nothing is deleted until the user confirms
      assert Recipes.find_by_id(recipe.id)

      view |> element("#delete-recipe-dialog-confirm") |> render_click()

      refute has_element?(view, "#delete-recipe-dialog")
      refute has_element?(view, "#edit-recipe-#{recipe.id}")
      assert render(view) =~ "Definition &quot;Basil&quot; deleted"
      assert Recipes.find_by_id(recipe.id) == nil
    end

    test "cancel keeps the recipe", %{conn: conn} do
      recipe = recipe_fixture()
      {:ok, view, _html} = live(conn, ~p"/recipes")

      view |> element("#delete-recipe-#{recipe.id}") |> render_click()
      view |> element("#delete-recipe-dialog-cancel") |> render_click()

      refute has_element?(view, "#delete-recipe-dialog")
      assert has_element?(view, "#edit-recipe-#{recipe.id}")
    end

    test "Escape closes the dialog", %{conn: conn} do
      recipe = recipe_fixture()
      {:ok, view, _html} = live(conn, ~p"/recipes")

      view |> element("#delete-recipe-#{recipe.id}") |> render_click()

      view |> element("#delete-recipe-dialog") |> render_keydown(%{"key" => "Escape"})

      refute has_element?(view, "#delete-recipe-dialog")
    end

    test "a recipe used by batches can not be deleted", %{conn: conn} do
      recipe = recipe_fixture()
      batch_fixture(area_fixture(), recipe)
      {:ok, view, _html} = live(conn, ~p"/recipes")

      view |> element("#delete-recipe-#{recipe.id}") |> render_click()

      assert has_element?(view, "#delete-recipe-dialog", "used by 1 reading")
      refute has_element?(view, "#delete-recipe-dialog-confirm")
    end
  end

  test "the blocked dialog lists the batches using the recipe, even without an area", %{
    conn: conn
  } do
    recipe = recipe_fixture(name: "My first recipe")
    batch = batch_fixture(area_fixture(), recipe, name: "First batch")
    LiveMetrics.Repo.delete_all(LiveMetrics.Models.AreaBatch)
    {:ok, view, _html} = live(conn, ~p"/recipes")

    view |> element("#delete-recipe-#{recipe.id}") |> render_click()

    assert has_element?(view, "#recipe-batch-in-use-#{batch.id}", "First batch")
    assert has_element?(view, "#recipe-batch-in-use-#{batch.id}", "No area")

    # The batch opens, can be deleted, and then the recipe can be deleted too
    {:ok, batch_view, _html} =
      view |> element("#open-recipe-batch-#{batch.id}") |> render_click() |> follow_redirect(conn)

    batch_view |> element("#btn-delete-batch") |> render_click()
    batch_view |> element("#delete-batch-dialog-confirm") |> render_click()

    assert {:ok, _} = Recipes.delete(recipe)
  end
end
