defmodule LiveMetricsWeb.QualityCheckLiveTest do
  # Not async: inserting readings creates TimescaleDB chunks inside the sandbox transaction,
  # and concurrent chunk creation deadlocks
  use LiveMetricsWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import LiveMetrics.Fixtures

  alias LiveMetrics.Models.{RecipeBatch, SensorReading}
  alias LiveMetrics.{QualityCheck, Repo}

  setup do
    recipe =
      recipe_fixture(name: "Biol", quality_enabled: true, ranges: [{"ph", 6.0, 7.5}])

    area = area_fixture(name: "Storage")
    node = node_fixture(name: "Probe node")
    ph = sensor_fixture(node, node_sensor_id: 1, sensor_type: "ph")
    co2 = sensor_fixture(node, node_sensor_id: 2, sensor_type: "co2")
    %{recipe: recipe, area: area, node: node, ph: ph, co2: co2}
  end

  describe "setup" do
    test "offers the sensors with a range in a definition that measures quality", %{
      conn: conn,
      area: area,
      ph: ph,
      co2: co2
    } do
      plain = recipe_fixture(name: "Greenhouse", ranges: [{"co2", 400, 1200}])
      {:ok, view, _html} = live(conn, ~p"/areas/#{area.id}/quality-check")

      refute has_element?(view, "#quality-check-form option[value='#{plain.id}']")
      assert has_element?(view, "#check-sensor-option-#{co2.id} input[disabled]")
      # Nothing is selected up front: starting deletes readings of the selected sensors
      refute has_element?(view, "#check-sensor-option-#{ph.id} input[checked]")
    end

    test "without definitions that measure quality points to creating one", %{conn: conn} do
      area = area_fixture()
      Repo.update_all(LiveMetrics.Models.Recipes, set: [quality_enabled: false])
      {:ok, view, _html} = live(conn, ~p"/areas/#{area.id}/quality-check")
      assert has_element?(view, "#no-quality-recipes")
    end

    test "start confirms how many unassigned readings are deleted, then opens the check", %{
      conn: conn,
      area: area,
      ph: ph
    } do
      readings_fixture(ph, [7.0, 7.2, 7.1])
      {:ok, view, _html} = live(conn, ~p"/areas/#{area.id}/quality-check")

      view
      |> form("#quality-check-form", check: %{name: "Stored biol", sensor_ids: [ph.id]})
      |> render_submit()

      assert has_element?(view, "#start-check-orphans", "3 reading(s)")

      {:ok, check, _html} =
        view
        |> element("#start-check-dialog-confirm")
        |> render_click()
        |> follow_redirect(conn)

      assert Repo.aggregate(SensorReading, :count) == 0
      [batch] = Repo.all(RecipeBatch)
      assert batch.kind == "spot"
      assert batch.name == "Stored biol"
      assert has_element?(check, "#check-status")
    end

    test "nothing selected is not started", %{conn: conn, area: area} do
      {:ok, view, _html} = live(conn, ~p"/areas/#{area.id}/quality-check")

      view |> form("#quality-check-form") |> render_submit()
      refute has_element?(view, "#start-check-dialog")
    end

    test "a node can be selected and unselected at once", %{
      conn: conn,
      area: area,
      node: node,
      ph: ph
    } do
      {:ok, view, _html} = live(conn, ~p"/areas/#{area.id}/quality-check")

      view |> element("#check-node-toggle-#{node.id}") |> render_click()
      assert has_element?(view, "#check-sensor-option-#{ph.id} input[checked]")

      view |> element("#check-node-toggle-#{node.id}") |> render_click()
      refute has_element?(view, "#check-sensor-option-#{ph.id} input[checked]")
    end

    test "an unknown area goes back to the dashboard", %{conn: conn} do
      assert {:error, {:live_redirect, %{to: "/"}}} =
               live(conn, ~p"/areas/#{Ecto.UUID.generate()}/quality-check")
    end
  end

  describe "a running check" do
    setup %{recipe: recipe, area: area, ph: ph} do
      start = DateTime.add(DateTime.utc_now(), -30)
      {:ok, batch, _} = QualityCheck.start(area.id, recipe, [ph], %{}, start)
      [batch_sensor] = RecipeBatch.find_by_id(batch.id).batch_sensors
      %{batch: batch, batch_sensor: batch_sensor, start: start}
    end

    defp insert(sensor, start, values) do
      rows =
        values
        |> Enum.with_index(1)
        |> Enum.map(fn {v, i} ->
          %{sensor_id: sensor.id, value: v, reading_time: DateTime.add(start, i, :second)}
        end)

      Repo.insert_all(SensorReading, rows)
    end

    test "shows each sensor settling and the index once stable", %{
      conn: conn,
      batch: batch,
      batch_sensor: bs,
      ph: ph,
      start: start
    } do
      {:ok, view, _html} = live(conn, ~p"/quality-check/#{batch.id}")
      assert has_element?(view, "#check-sensor-#{bs.id}-status", "Waiting for data")
      assert has_element?(view, "#check-quality-empty")

      insert(ph, start, Enum.map(1..12, &(5.0 + &1 * 0.1)))
      send(view.pid, :tick)
      assert has_element?(view, "#check-sensor-#{bs.id}-status", "Stabilizing")

      insert(ph, DateTime.add(start, 12, :second), List.duplicate(6.75, 12))
      send(view.pid, :tick)
      assert has_element?(view, "#check-sensor-#{bs.id}-status", "Stable")
      assert has_element?(view, "#check-status.alert-success")
      assert has_element?(view, "#check-quality-value", "90.7")
    end

    test "too few readings ask for a shorter interval", %{
      conn: conn,
      batch: batch,
      batch_sensor: bs,
      ph: ph,
      start: start
    } do
      insert(ph, DateTime.add(start, 20, :second), [7.0])
      {:ok, view, _html} = live(conn, ~p"/quality-check/#{batch.id}")
      assert has_element?(view, "#check-sensor-#{bs.id}-slow")
    end

    test "clearing deletes the readings and measures again", %{
      conn: conn,
      batch: batch,
      batch_sensor: bs,
      ph: ph,
      start: start
    } do
      insert(ph, start, List.duplicate(4.0, 12))
      {:ok, view, _html} = live(conn, ~p"/quality-check/#{batch.id}")
      assert has_element?(view, "#check-sensor-#{bs.id}-status", "Stable")

      view |> element("#btn-clear-readings") |> render_click()
      view |> element("#clear-readings-dialog-confirm") |> render_click()

      assert render(view) =~ "12 readings cleared"
      assert has_element?(view, "#check-sensor-#{bs.id}-status", "Waiting for data")
      assert Repo.aggregate(SensorReading, :count) == 0
    end

    test "finishing stores the index and shows the result", %{
      conn: conn,
      batch: batch,
      ph: ph,
      start: start
    } do
      insert(ph, start, List.duplicate(6.75, 12))
      {:ok, view, _html} = live(conn, ~p"/quality-check/#{batch.id}")

      view |> element("#btn-finish-check") |> render_click()
      refute has_element?(view, "#finish-check-unstable")

      {:ok, detail, html} =
        view
        |> element("#finish-check-dialog-confirm")
        |> render_click()
        |> follow_redirect(conn, ~p"/recipe-batch/#{batch.id}")

      assert html =~ "ICB 90.7"
      assert has_element?(detail, "#batch-kind", "Spot check")
      assert has_element?(detail, "#batch-quality-value", "90.7")
      assert_in_delta RecipeBatch.find_by_id(batch.id).quality_index, 90.7, 0.1
    end

    test "a finished check opens the reading details", %{conn: conn, batch: batch} do
      {:ok, _} = RecipeBatch.finish(RecipeBatch.find_by_id(batch.id))
      to = "/recipe-batch/#{batch.id}"
      assert {:error, {:live_redirect, %{to: ^to}}} = live(conn, ~p"/quality-check/#{batch.id}")
    end
  end
end
