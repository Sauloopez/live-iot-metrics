defmodule LiveMetricsWeb.RecipeBatchLiveTest do
  # Not async: inserting readings creates TimescaleDB chunks inside the sandbox transaction,
  # and concurrent chunk creation deadlocks
  use LiveMetricsWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import LiveMetrics.Fixtures

  alias LiveMetrics.Models.BatchSensor

  setup do
    recipe = recipe_fixture(name: "Basil", ranges: [{"light", 30, 90}, {"soil_moisture", 20, 80}])
    batch = batch_fixture(area_fixture(), recipe, name: "Basil batch")
    node = node_fixture(name: "Greenhouse node")
    light = sensor_fixture(node, node_sensor_id: 1, sensor_type: "light")
    %{recipe: recipe, batch: batch, node: node, light: light}
  end

  defp reading(sensor, value) do
    %{
      "sensor_id" => sensor.id,
      "value" => value,
      "reading_time" => DateTime.utc_now() |> DateTime.to_iso8601()
    }
  end

  test "an unknown batch shows not found", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/recipe-batch/#{Ecto.UUID.generate()}")
    assert has_element?(view, "#batch-not-found")
  end

  test "attaches a node, tracking only sensors with a recipe range", %{
    conn: conn,
    batch: batch,
    node: node,
    light: light
  } do
    unknown = sensor_fixture(node, node_sensor_id: 2, sensor_type: "co2")
    {:ok, view, _html} = live(conn, ~p"/recipe-batch/#{batch.id}")

    view |> element("#btn-attach-node") |> render_click()
    view |> form("#select-node-form", %{node_id: node.id}) |> render_change()

    # Sensors without a matching recipe range can not be selected
    assert has_element?(view, "#attach-node-form input[value='#{unknown.id}'][disabled]")
    assert has_element?(view, "#attach-node-form input[value='#{light.id}'][checked]")

    view |> form("#attach-node-form", %{sensor_ids: [light.id]}) |> render_submit()

    assert render(view) =~ "Node attached to reading"
    assert has_element?(view, "#tracked-node-#{node.id}", "Greenhouse node")

    assert [%{sensor_id: sensor_id, min_value: 30.0, max_value: 90.0}] =
             LiveMetrics.Repo.all(BatchSensor)

    assert sensor_id == light.id
  end

  describe "attaching a node with readings that belong to no batch" do
    setup %{light: light} do
      first_at = DateTime.utc_now() |> DateTime.add(-3600, :second) |> DateTime.truncate(:second)

      reading_time = %{first_at | microsecond: {0, 6}}

      LiveMetrics.Repo.insert_all(LiveMetrics.Models.SensorReading, [
        %{sensor_id: light.id, value: 40.0, reading_time: reading_time},
        %{sensor_id: light.id, value: 45.0, reading_time: DateTime.add(reading_time, 60, :second)}
      ])

      %{first_at: first_at}
    end

    defp open_attach_modal(conn, batch, node) do
      {:ok, view, _html} = live(conn, ~p"/recipe-batch/#{batch.id}")
      view |> element("#btn-attach-node") |> render_click()
      view |> form("#select-node-form", %{node_id: node.id}) |> render_change()
      view
    end

    test "offers them and, when accepted, tracking starts at the first one", %{
      conn: conn,
      batch: batch,
      node: node,
      light: light,
      first_at: first_at
    } do
      view = open_attach_modal(conn, batch, node)

      assert has_element?(view, "#unassigned-readings", "2")
      refute has_element?(view, "#include-unassigned[checked]")

      view
      |> form("#attach-node-form", %{sensor_ids: [light.id], include_unassigned: "true"})
      |> render_submit()

      assert [%{started_at: started_at}] = LiveMetrics.Repo.all(BatchSensor)
      assert DateTime.compare(started_at, first_at) == :eq
    end

    test "when not accepted, tracking starts now", %{
      conn: conn,
      batch: batch,
      node: node,
      light: light,
      first_at: first_at
    } do
      view = open_attach_modal(conn, batch, node)
      view |> form("#attach-node-form", %{sensor_ids: [light.id]}) |> render_submit()

      assert [%{started_at: started_at}] = LiveMetrics.Repo.all(BatchSensor)
      assert DateTime.diff(started_at, first_at) >= 3600
    end
  end

  test "a node without unassigned readings shows no notice", %{
    conn: conn,
    batch: batch,
    node: node
  } do
    {:ok, view, _html} = live(conn, ~p"/recipe-batch/#{batch.id}")
    view |> element("#btn-attach-node") |> render_click()
    view |> form("#select-node-form", %{node_id: node.id}) |> render_change()

    assert has_element?(view, "#attach-node-form")
    refute has_element?(view, "#unassigned-readings")
  end

  describe "with a tracked sensor" do
    setup %{batch: batch, light: light} do
      readings_fixture(light, [40.0, 50.0, 60.0])
      %{batch_sensor: batch_sensor_fixture(batch, light, min_value: 30.0, max_value: 90.0)}
    end

    test "shows the chart with history and range status", %{
      conn: conn,
      batch: batch,
      batch_sensor: batch_sensor
    } do
      {:ok, view, _html} = live(conn, ~p"/recipe-batch/#{batch.id}")
      chart = "#chart-wrapper-sensor-chart-#{batch_sensor.id}"

      assert has_element?(view, "#{chart} [phx-hook=ChartHook][data-min='30.0'][data-max='90.0']")
      assert has_element?(view, "#{chart} [id^=chart-status-]", "In range")
      assert has_element?(view, "#chart-table-sensor-chart-#{batch_sensor.id} tbody tr", "60.00")
    end

    test "live readings go to the active chart and update the status", %{
      conn: conn,
      batch: batch,
      batch_sensor: batch_sensor,
      light: light
    } do
      {:ok, view, _html} = live(conn, ~p"/recipe-batch/#{batch.id}")
      chart_id = "sensor-chart-#{batch_sensor.id}"

      send(view.pid, {:new_reading, reading(light, 95.5)})

      assert_push_event(view, "new-data", %{chart_id: ^chart_id, value: 95.5})
      assert has_element?(view, "#chart-wrapper-#{chart_id} [id^=chart-status-]", "Out of range")
    end

    test "detach stops the chart, and a re-attached sensor gets its own live chart", %{
      conn: conn,
      batch: batch,
      batch_sensor: old,
      node: node,
      light: light
    } do
      {:ok, view, _html} = live(conn, ~p"/recipe-batch/#{batch.id}")

      view |> element("#detach-node-#{node.id}") |> render_click()
      assert has_element?(view, "#chart-wrapper-sensor-chart-#{old.id}", "Stopped")

      # Attach the same sensor again: two charts for one sensor, distinct ids
      new = batch_sensor_fixture(batch, light)
      {:ok, view, _html} = live(conn, ~p"/recipe-batch/#{batch.id}")
      assert has_element?(view, "#chart-wrapper-sensor-chart-#{old.id}")
      assert has_element?(view, "#chart-wrapper-sensor-chart-#{new.id}")

      send(view.pid, {:new_reading, reading(light, 70.0)})

      new_chart = "sensor-chart-#{new.id}"
      assert_push_event(view, "new-data", %{chart_id: ^new_chart})
      old_chart = "sensor-chart-#{old.id}"
      refute_push_event(view, "new-data", %{chart_id: ^old_chart})
    end
  end

  # Turns quality on for the batch's recipe, every range a bell with weight 1
  defp enable_quality(batch) do
    recipe = LiveMetrics.Models.Recipes.find_by_id(batch.recipe_id)
    recipe |> Ecto.Changeset.change(quality_enabled: true) |> LiveMetrics.Repo.update!()

    for range <- recipe.property_ranges do
      range |> Ecto.Changeset.change(curve: "bell", weight: 1.0) |> LiveMetrics.Repo.update!()
    end
  end

  describe "finishing the batch" do
    # Readings only count inside the tracking window: the batch and the tracking start an
    # hour before the readings
    setup %{batch: batch, light: light} do
      hour_ago = DateTime.add(DateTime.utc_now(), -3600)
      batch |> Ecto.Changeset.change(started_at: hour_ago) |> LiveMetrics.Repo.update!()
      batch_sensor = batch_sensor_fixture(batch, light, min_value: 30.0, max_value: 90.0)

      batch_sensor =
        batch_sensor
        |> Ecto.Changeset.change(started_at: DateTime.truncate(hour_ago, :second))
        |> LiveMetrics.Repo.update!()

      readings_fixture(light, [40.0, 50.0, 60.0])
      %{batch_sensor: batch_sensor}
    end

    test "a definition that does not measure quality shows no index", %{
      conn: conn,
      batch: batch
    } do
      {:ok, view, _html} = live(conn, ~p"/recipe-batch/#{batch.id}")

      refute has_element?(view, "#batch-quality")

      view |> element("#btn-finish-batch") |> render_click()
      view |> element("#finish-batch-dialog-confirm") |> render_click()

      refute has_element?(view, "#batch-quality")
      assert LiveMetrics.Models.RecipeBatch.find_by_id(batch.id).quality_index == nil
    end

    test "an active batch shows its current quality index", %{conn: conn, batch: batch} do
      enable_quality(batch)
      {:ok, view, _html} = live(conn, ~p"/recipe-batch/#{batch.id}")

      assert has_element?(view, "#batch-status", "Active")
      assert has_element?(view, "#batch-quality", "Current index")
      # Light is weighted (default weight 1); soil moisture has no measurements yet
      assert has_element?(view, "#batch-quality-part-light")
      assert has_element?(view, "#batch-quality-partial", "soil_moisture")
    end

    test "asks for confirmation, then shows the whole history and the final index", %{
      conn: conn,
      batch: batch,
      batch_sensor: batch_sensor
    } do
      enable_quality(batch)
      {:ok, view, _html} = live(conn, ~p"/recipe-batch/#{batch.id}")

      view |> element("#btn-finish-batch") |> render_click()
      assert has_element?(view, "#finish-batch-dialog", "Basil batch")

      view |> element("#finish-batch-dialog-confirm") |> render_click()

      assert render(view) =~ "Reading finished"
      assert has_element?(view, "#batch-status", "Finished")
      assert has_element?(view, "#batch-quality", "Final index")
      refute has_element?(view, "#btn-finish-batch")
      refute has_element?(view, "#btn-attach-node")

      # Full history instead of the live chart
      refute has_element?(view, "#chart-wrapper-sensor-chart-#{batch_sensor.id}")
      history = "#sensor-history-#{batch_sensor.id}"
      assert has_element?(view, "#{history}-canvas[phx-hook=ChartHook][data-history=true]")
      assert has_element?(view, "#{history}-stats", "3")
      assert has_element?(view, "#{history}-stats", "100.0%")
      assert has_element?(view, "#{history}-table tbody tr")

      finished = LiveMetrics.Models.RecipeBatch.find_by_id(batch.id)
      assert finished.ended_at
      assert is_float(finished.quality_index)
      assert Enum.all?(finished.batch_sensors, & &1.ended_at)
    end

    test "cancel keeps the batch active", %{conn: conn, batch: batch} do
      {:ok, view, _html} = live(conn, ~p"/recipe-batch/#{batch.id}")

      view |> element("#btn-finish-batch") |> render_click()
      view |> element("#finish-batch-dialog-cancel") |> render_click()

      refute has_element?(view, "#finish-batch-dialog")
      assert has_element?(view, "#batch-status", "Active")
    end
  end

  describe "deleting the batch" do
    test "asks for confirmation, deletes and goes back to the dashboard", %{
      conn: conn,
      batch: batch,
      light: light
    } do
      batch_sensor_fixture(batch, light)
      readings_fixture(light, [40.0])
      {:ok, view, _html} = live(conn, ~p"/recipe-batch/#{batch.id}")

      view |> element("#btn-delete-batch") |> render_click()
      assert has_element?(view, "#delete-batch-dialog", "Basil batch")
      assert has_element?(view, "#delete-batch-dialog", "1 sensor tracking record")

      {:ok, dashboard, html} =
        view
        |> element("#delete-batch-dialog-confirm")
        |> render_click()
        |> follow_redirect(conn, ~p"/")

      assert html =~ "Reading &quot;Basil batch&quot; deleted"
      refute has_element?(dashboard, "#batch-card-#{batch.id}")
      assert LiveMetrics.Models.RecipeBatch.find_by_id(batch.id) == nil
      assert LiveMetrics.Repo.aggregate(LiveMetrics.Models.SensorReading, :count) == 1
    end

    test "cancel keeps the batch", %{conn: conn, batch: batch} do
      {:ok, view, _html} = live(conn, ~p"/recipe-batch/#{batch.id}")

      view |> element("#btn-delete-batch") |> render_click()
      view |> element("#delete-batch-dialog-cancel") |> render_click()

      refute has_element?(view, "#delete-batch-dialog")
      assert LiveMetrics.Models.RecipeBatch.find_by_id(batch.id)
    end

    test "is not offered when the batch does not exist", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/recipe-batch/#{Ecto.UUID.generate()}")
      refute has_element?(view, "#btn-delete-batch")
    end
  end
end
