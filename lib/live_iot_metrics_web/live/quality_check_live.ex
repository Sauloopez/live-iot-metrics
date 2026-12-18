defmodule LiveMetricsWeb.QualityCheckLive do
  @moduledoc """
  Spot quality check of a stored biopreparation (`LiveMetrics.QualityCheck`).

    * `/areas/:area_id/quality-check` (`:new`): pick a definition that measures quality and
      the sensors to insert, then start. Starting deletes the readings of those sensors
      that belong to no batch.
    * `/quality-check/:id` (`:show`): live readings, the stability of every sensor and the
      quality index of their stable windows; clear the readings to measure again, or finish.
  """
  use LiveMetricsWeb, :live_view

  alias LiveMetrics.Metrics.Processor
  alias LiveMetrics.Models.{Area, Nodes, RecipeBatch, Recipes}
  alias LiveMetrics.QualityCheck
  alias LiveMetrics.Quality.Spot
  alias LiveMetricsWeb.Components.{ConfirmDialog, QualityComponents}

  @tick_ms 1000

  @impl true
  def mount(params, _session, socket) do
    case socket.assigns.live_action do
      :new -> mount_new(params, socket)
      :show -> mount_show(params, socket)
    end
  end

  # --- Setup ---------------------------------------------------------------------------

  defp mount_new(%{"area_id" => area_id}, socket) do
    case Ecto.UUID.cast(area_id) do
      {:ok, id} -> mount_new_area(LiveMetrics.Repo.get(Area, id), socket)
      :error -> mount_new_area(nil, socket)
    end
  end

  defp mount_new_area(nil, socket) do
    {:ok, socket |> put_flash(:error, "Area not found") |> push_navigate(to: ~p"/")}
  end

  defp mount_new_area(area, socket) do
    recipes = Recipes.find_quality_enabled()
    nodes = Nodes.find_available() |> LiveMetrics.Repo.preload(:sensors)
    recipe = List.first(recipes)

    {:ok,
     socket
     |> assign(:page_title, "Quality check")
     |> assign(:area, area)
     |> assign(:recipes, recipes)
     |> assign(:nodes, nodes)
     |> assign(:confirm_start, nil)
     |> select_recipe(recipe, %{"name" => ""})}
  end

  # Nothing is selected up front: starting deletes the unassigned readings of the selected
  # sensors, so only the probes actually inserted must be picked
  defp select_recipe(socket, recipe, params) do
    socket
    |> assign(:recipe, recipe)
    |> assign_new(:selected, fn -> MapSet.new() end)
    |> assign_setup_form(params)
  end

  defp eligible_ids(node, recipe),
    do: node.sensors |> Enum.filter(&eligible?(&1, recipe)) |> MapSet.new(& &1.id)

  defp assign_setup_form(socket, params) do
    recipe_id = socket.assigns.recipe && socket.assigns.recipe.id

    assign(
      socket,
      :form,
      to_form(%{"name" => params["name"] || "", "recipe_id" => recipe_id}, as: :check)
    )
  end

  defp eligible?(_sensor, nil), do: false

  defp eligible?(sensor, recipe) do
    sensor.active and Enum.any?(recipe.property_ranges, &(&1.sensor_type == sensor.sensor_type))
  end

  defp selected_sensors(socket) do
    socket.assigns.nodes
    |> Enum.flat_map(& &1.sensors)
    |> Enum.filter(
      &(MapSet.member?(socket.assigns.selected, &1.id) and eligible?(&1, socket.assigns.recipe))
    )
  end

  # --- Live check ------------------------------------------------------------------------

  defp mount_show(%{"id" => id}, socket) do
    batch =
      case Ecto.UUID.cast(id) do
        {:ok, id} -> RecipeBatch.find_by_id(id)
        :error -> nil
      end

    cond do
      is_nil(batch) ->
        {:ok, socket |> put_flash(:error, "Quality check not found") |> push_navigate(to: ~p"/")}

      not RecipeBatch.spot?(batch) or not is_nil(batch.ended_at) ->
        {:ok, push_navigate(socket, to: ~p"/recipe-batch/#{batch.id}")}

      true ->
        if connected?(socket) do
          Processor.subscribe()
          schedule_tick()
        end

        {:ok,
         socket
         |> assign(:page_title, batch.name)
         |> assign(:batch, batch)
         |> assign(:generation, 0)
         |> assign(:confirm, nil)
         |> assign_measurement()}
    end
  end

  defp assign_measurement(socket) do
    assign(socket, :measurement, Spot.batch_measurement(socket.assigns.batch))
  end

  defp schedule_tick, do: Process.send_after(self(), :tick, @tick_ms)

  defp tracked(batch), do: Enum.filter(batch.batch_sensors, &(&1.sensor && is_nil(&1.ended_at)))

  defp chart_id(batch_sensor, generation), do: "check-chart-#{batch_sensor.id}-#{generation}"

  # --- Events ----------------------------------------------------------------------------

  @impl true
  def handle_event("validate", %{"check" => params}, socket) do
    recipe_id = params["recipe_id"]

    if socket.assigns.recipe && socket.assigns.recipe.id == recipe_id do
      ids = params |> Map.get("sensor_ids", []) |> List.wrap() |> MapSet.new()
      {:noreply, socket |> assign(:selected, ids) |> assign_setup_form(params)}
    else
      recipe = Enum.find(socket.assigns.recipes, &(&1.id == recipe_id))
      {:noreply, select_recipe(socket, recipe, params)}
    end
  end

  def handle_event("toggle_node", %{"id" => node_id}, socket) do
    node = Enum.find(socket.assigns.nodes, &(&1.id == node_id))
    ids = eligible_ids(node, socket.assigns.recipe)

    selected =
      if MapSet.subset?(ids, socket.assigns.selected),
        do: MapSet.difference(socket.assigns.selected, ids),
        else: MapSet.union(socket.assigns.selected, ids)

    {:noreply, assign(socket, :selected, selected)}
  end

  def handle_event("ask_start", %{"check" => params}, socket) do
    ids = params |> Map.get("sensor_ids", []) |> List.wrap() |> MapSet.new()
    socket = socket |> assign(:selected, ids) |> assign_setup_form(params)

    case selected_sensors(socket) do
      [] ->
        {:noreply, put_flash(socket, :error, "Select at least one sensor to insert")}

      sensors ->
        {:noreply,
         assign(socket, :confirm_start, %{
           sensors: sensors,
           orphans: QualityCheck.orphan_count(sensors),
           name: params["name"]
         })}
    end
  end

  def handle_event("cancel_start", _params, socket) do
    {:noreply, assign(socket, :confirm_start, nil)}
  end

  def handle_event("start", _params, socket) do
    %{sensors: sensors, name: name} = socket.assigns.confirm_start

    case QualityCheck.start(socket.assigns.area.id, socket.assigns.recipe, sensors, %{
           "name" => name
         }) do
      {:ok, batch, deleted} ->
        {:noreply,
         socket
         |> put_flash(:info, "Quality check started (#{deleted} unassigned readings deleted)")
         |> push_navigate(to: ~p"/quality-check/#{batch.id}")}

      {:error, _reason} ->
        {:noreply,
         socket
         |> assign(:confirm_start, nil)
         |> put_flash(:error, "Could not start the quality check")}
    end
  end

  def handle_event("ask", %{"action" => action}, socket) when action in ~w(clear finish) do
    {:noreply, assign(socket, :confirm, action)}
  end

  def handle_event("cancel", _params, socket) do
    {:noreply, assign(socket, :confirm, nil)}
  end

  def handle_event("clear", _params, socket) do
    deleted = QualityCheck.clear_readings(socket.assigns.batch)

    {:noreply,
     socket
     |> assign(:confirm, nil)
     |> update(:generation, &(&1 + 1))
     |> assign_measurement()
     |> put_flash(:info, "#{deleted} readings cleared, measuring again")}
  end

  def handle_event("finish", _params, socket) do
    case RecipeBatch.finish(socket.assigns.batch) do
      {:ok, batch} ->
        {:noreply,
         socket
         |> put_flash(:info, "Quality check finished: #{index_text(batch.quality_index)}")
         |> push_navigate(to: ~p"/recipe-batch/#{batch.id}")}

      {:error, _reason} ->
        {:noreply,
         socket
         |> assign(:confirm, nil)
         |> put_flash(:error, "Could not finish the quality check")}
    end
  end

  @impl true
  def handle_info(:tick, socket) do
    schedule_tick()
    {:noreply, assign_measurement(socket)}
  end

  def handle_info({:new_readings, readings}, socket) do
    by_sensor = Enum.group_by(readings, & &1.sensor_id)

    for batch_sensor <- tracked(socket.assigns.batch),
        sensor_readings = Map.get(by_sensor, batch_sensor.sensor_id) do
      send_update(LiveIotMetricsWeb.SensorLiveChart,
        id: chart_id(batch_sensor, socket.assigns.generation),
        new_readings: sensor_readings
      )
    end

    {:noreply, socket}
  end

  defp index_text(index) when is_number(index),
    do: "ICB " <> :erlang.float_to_binary(index * 1.0, decimals: 1)

  defp index_text(_index), do: "no index"

  # --- Render ----------------------------------------------------------------------------

  @impl true
  def render(%{live_action: :new} = assigns) do
    ~H"""
    <LiveMetricsWeb.Layouts.app flash={@flash}>
      <div class="max-w-5xl space-y-6">
        <div class="flex items-center gap-4">
          <.link navigate={~p"/"} class="btn btn-sm btn-ghost">
            <.icon name="hero-arrow-left" class="w-4 h-4 mr-2" /> Back
          </.link>
          <div>
            <h1 class="text-3xl font-bold text-primary">Quality check</h1>
            <p class="text-sm text-base-content/60">
              Insert the probes in a stored biopreparation of <span class="font-semibold">{@area.name}</span>: the
              index comes from a stable window of {Spot.window_seconds()} s per sensor.
            </p>
          </div>
        </div>

        <%= if @recipes == [] do %>
          <div id="no-quality-recipes" class="alert alert-info">
            <.icon name="hero-information-circle" class="w-6 h-6" />
            <span>
              No reading definition measures quality yet. Create one with
              "Measure the quality of the biopreparation" on.
            </span>
            <.link navigate={~p"/recipes/new"} class="btn btn-sm btn-primary">New definition</.link>
          </div>
        <% else %>
          <.form
            for={@form}
            id="quality-check-form"
            phx-change="validate"
            phx-submit="ask_start"
            class="space-y-6"
          >
            <section class="card bg-base-200 border border-base-300">
              <div class="card-body grid grid-cols-1 md:grid-cols-2 gap-4">
                <.input
                  field={@form[:recipe_id]}
                  type="select"
                  label="Definition"
                  options={Enum.map(@recipes, &{&1.name, &1.id})}
                />
                <.input
                  field={@form[:name]}
                  type="text"
                  label="Name (optional)"
                  placeholder={QualityCheck.default_name()}
                />
              </div>
            </section>

            <section class="card bg-base-200 border border-base-300">
              <div class="card-body space-y-3">
                <div>
                  <h2 class="card-title text-base">Sensors to insert</h2>
                  <p class="text-xs text-base-content/60">
                    Only nodes not tracked by an active reading. A sensor needs a range of its
                    type in the definition and must be active. Set its interval to 1000 ms on
                    the node so a window holds enough readings.
                  </p>
                </div>

                <div
                  :if={@nodes == []}
                  id="no-available-nodes"
                  class="rounded-box border border-dashed border-base-300 p-6 text-center text-sm text-base-content/60"
                >
                  No available nodes. Every node is tracked by an active reading.
                </div>

                <div
                  :for={node <- @nodes}
                  id={"check-node-#{node.id}"}
                  class="bg-base-100 border border-base-300 rounded-box p-4"
                >
                  <div class="flex items-center gap-2 mb-2">
                    <.icon name="hero-cpu-chip" class="w-5 h-5 text-secondary" />
                    <span class="font-semibold">{node.name}</span>
                    <span class="font-mono text-xs text-base-content/60">{node.mac}</span>
                    <span :if={not node.active} class="badge badge-ghost badge-sm">Inactive</span>
                    <% ids = eligible_ids(node, @recipe) %>
                    <button
                      :if={MapSet.size(ids) > 0}
                      id={"check-node-toggle-#{node.id}"}
                      type="button"
                      class="btn btn-ghost btn-xs ml-auto"
                      phx-click="toggle_node"
                      phx-value-id={node.id}
                    >
                      {if MapSet.subset?(ids, @selected), do: "Unselect node", else: "Select node"}
                    </button>
                  </div>
                  <p :if={node.sensors == []} class="text-sm text-base-content/50">No sensors.</p>
                  <div class="grid grid-cols-1 sm:grid-cols-2 gap-2">
                    <label
                      :for={sensor <- Enum.sort_by(node.sensors, & &1.node_sensor_id)}
                      id={"check-sensor-option-#{sensor.id}"}
                      class={[
                        "flex items-center gap-3 rounded-box border px-3 py-2 transition-colors",
                        if(eligible?(sensor, @recipe),
                          do: "border-base-300 hover:border-primary/50 cursor-pointer",
                          else: "border-base-200 opacity-50 cursor-not-allowed"
                        )
                      ]}
                    >
                      <input
                        type="checkbox"
                        name="check[sensor_ids][]"
                        value={sensor.id}
                        class="checkbox checkbox-primary checkbox-sm"
                        checked={eligible?(sensor, @recipe) and MapSet.member?(@selected, sensor.id)}
                        disabled={not eligible?(sensor, @recipe)}
                      />
                      <span class="font-mono text-sm">{sensor.sensor_type}</span>
                      <span class="ml-auto text-xs text-base-content/50">
                        <%= cond do %>
                          <% not sensor.active -> %>
                            Inactive
                          <% not eligible?(sensor, @recipe) -> %>
                            No range in definition
                          <% true -> %>
                            #{sensor.node_sensor_id}
                        <% end %>
                      </span>
                    </label>
                  </div>
                </div>
              </div>
            </section>

            <div class="flex justify-end gap-2">
              <.link navigate={~p"/"} class="btn btn-ghost">Cancel</.link>
              <button
                id="btn-start-check"
                type="submit"
                class="btn btn-primary"
                disabled={@nodes == []}
              >
                <.icon name="hero-play" class="w-4 h-4" /> Start
              </button>
            </div>
          </.form>
        <% end %>
      </div>

      <ConfirmDialog.confirm_dialog
        :if={@confirm_start}
        id="start-check-dialog"
        title="Start the quality check?"
        on_confirm="start"
        on_cancel="cancel_start"
        tone={if(@confirm_start.orphans > 0, do: :danger, else: :primary)}
        confirm_label="Start"
        confirm_icon="hero-play"
        busy_label="Starting…"
      >
        <p>
          {length(@confirm_start.sensors)} sensor(s) will be tracked by a new quality check of
          "{@recipe.name}".
        </p>
        <p id="start-check-orphans">
          <%= if @confirm_start.orphans > 0 do %>
            <span class="font-semibold text-error">{@confirm_start.orphans} reading(s)</span>
            of these sensors that belong to no reading will be deleted. This can not be undone.
          <% else %>
            These sensors have no readings outside of a reading: nothing is deleted.
          <% end %>
        </p>
      </ConfirmDialog.confirm_dialog>
    </LiveMetricsWeb.Layouts.app>
    """
  end

  def render(%{live_action: :show} = assigns) do
    assigns =
      assigns
      |> assign(:tracked, tracked(assigns.batch))
      |> assign(:elapsed, DateTime.diff(assigns.measurement.at, assigns.batch.started_at))

    ~H"""
    <LiveMetricsWeb.Layouts.app flash={@flash}>
      <div class="space-y-6">
        <div class="flex flex-wrap items-center gap-4">
          <.link navigate={~p"/"} class="btn btn-sm btn-ghost">
            <.icon name="hero-arrow-left" class="w-4 h-4 mr-2" /> Back
          </.link>
          <div>
            <h1 class="text-3xl font-bold text-primary">{@batch.name}</h1>
            <p class="text-sm text-base-content/60">
              <span class="badge badge-secondary badge-sm">{@batch.recipe.name}</span>
              <span class="ml-2 font-mono tabular-nums" id="check-elapsed">
                {format_elapsed(@elapsed)}
              </span>
            </p>
          </div>
          <div class="flex-1"></div>
          <button
            id="btn-clear-readings"
            type="button"
            class="btn btn-sm btn-outline"
            phx-click="ask"
            phx-value-action="clear"
          >
            <.icon name="hero-arrow-path" class="w-4 h-4" /> Clear readings
          </button>
          <button
            id="btn-finish-check"
            type="button"
            class="btn btn-sm btn-primary"
            phx-click="ask"
            phx-value-action="finish"
          >
            <.icon name="hero-flag" class="w-4 h-4" /> Finish
          </button>
        </div>

        <div
          id="check-status"
          class={[
            "alert transition-colors",
            if(@measurement.ready?, do: "alert-success", else: "alert-info")
          ]}
        >
          <%= if @measurement.ready? do %>
            <.icon name="hero-check-circle" class="w-6 h-6" />
            <span>
              Every sensor is stable. The index below is the measurement: finish before taking
              the probes out.
            </span>
          <% else %>
            <span class="loading loading-ring loading-md"></span>
            <span>
              Waiting for the sensors to settle: {Spot.window_seconds()} s of readings
              within the tolerance of each one.
            </span>
          <% end %>
        </div>

        <QualityComponents.quality_card
          id="check-quality"
          quality={%{series: [], final: @measurement.quality}}
          finished?={false}
        />

        <div class="grid grid-cols-1 lg:grid-cols-2 gap-4">
          <%= for bs <- @tracked do %>
            <% analysis = @measurement.sensors[bs.id] %>
            <div id={"check-sensor-#{bs.id}"} class="card bg-base-200 border border-base-300">
              <div class="card-body gap-3">
                <div class="flex items-center justify-between gap-2">
                  <div>
                    <span class="font-semibold font-mono">{bs.sensor.sensor_type}</span>
                    <span class="text-xs text-base-content/50 ml-1">
                      {bs.sensor.node && bs.sensor.node.name}
                    </span>
                  </div>
                  <.stability_badge id={"check-sensor-#{bs.id}-status"} analysis={analysis} />
                </div>

                <div class="grid grid-cols-3 gap-2 text-center">
                  <.figure
                    label="Measured"
                    value={analysis.measurement && format(analysis.measurement.value)}
                  />
                  <.figure
                    label={"Spread / #{format(analysis.tolerance)}"}
                    value={format(analysis.spread)}
                    warn={is_number(analysis.spread) and analysis.spread > analysis.tolerance}
                  />
                  <.figure
                    label={"Readings / #{Spot.window_seconds()} s"}
                    value={analysis.samples}
                    warn={analysis.status != :no_data and analysis.samples < Spot.min_samples()}
                  />
                </div>

                <p
                  :if={analysis.status != :no_data and analysis.samples < Spot.min_samples()}
                  id={"check-sensor-#{bs.id}-slow"}
                  class="text-xs text-warning"
                >
                  <.icon name="hero-exclamation-triangle-mini" class="w-3.5 h-3.5" />
                  Too few readings: set the sensor interval to 1000 ms on the node.
                </p>

                <.live_component
                  id={chart_id(bs, @generation)}
                  module={LiveIotMetricsWeb.SensorLiveChart}
                  sensor_id={bs.sensor.id}
                  interval={:last_minute}
                  label={bs.sensor.sensor_type}
                  range_min={bs.min_value}
                  range_max={bs.max_value}
                />
              </div>
            </div>
          <% end %>
        </div>
      </div>

      <ConfirmDialog.confirm_dialog
        :if={@confirm == "clear"}
        id="clear-readings-dialog"
        title="Clear the readings of this check?"
        on_confirm="clear"
        on_cancel="cancel"
        confirm_label="Clear"
        confirm_icon="hero-arrow-path"
        busy_label="Clearing…"
      >
        <p>
          Every reading of the tracked sensors since the check started is deleted and the
          sensors settle again from scratch. This can not be undone.
        </p>
      </ConfirmDialog.confirm_dialog>

      <ConfirmDialog.confirm_dialog
        :if={@confirm == "finish"}
        id="finish-check-dialog"
        title="Finish the quality check?"
        on_confirm="finish"
        on_cancel="cancel"
        tone={:primary}
        confirm_label="Finish"
        confirm_icon="hero-flag"
        busy_label="Finishing…"
      >
        <p>
          The index of the latest stable window of every sensor is stored as the quality of
          this check.
        </p>
        <p :if={not @measurement.ready?} id="finish-check-unstable" class="text-warning">
          Some sensors are not stable: their latest readings are used instead.
        </p>
      </ConfirmDialog.confirm_dialog>
    </LiveMetricsWeb.Layouts.app>
    """
  end

  attr :id, :string, required: true
  attr :analysis, :map, required: true

  defp stability_badge(assigns) do
    ~H"""
    <%= cond do %>
      <% @analysis.status == :stable -> %>
        <span id={@id} class="badge badge-success gap-1">
          <.icon name="hero-check-circle-mini" class="w-3.5 h-3.5" /> Stable
        </span>
      <% @analysis.status == :no_data -> %>
        <span id={@id} class="badge badge-ghost gap-1">Waiting for data</span>
      <% @analysis.timed_out? -> %>
        <span id={@id} class="badge badge-warning gap-1">
          <.icon name="hero-exclamation-triangle-mini" class="w-3.5 h-3.5" /> Not settling
        </span>
      <% true -> %>
        <span id={@id} class="badge badge-info badge-soft gap-1">
          <span class="loading loading-dots loading-xs"></span> Stabilizing
        </span>
    <% end %>
    """
  end

  attr :label, :string, required: true
  attr :value, :any, required: true
  attr :warn, :boolean, default: false

  defp figure(assigns) do
    ~H"""
    <div class="bg-base-100 border border-base-300 rounded-box px-2 py-1.5">
      <p class="text-[10px] uppercase tracking-wide text-base-content/50">{@label}</p>
      <p class={["font-mono font-semibold tabular-nums", @warn && "text-warning"]}>
        {@value || "–"}
      </p>
    </div>
    """
  end

  defp format(value) when is_float(value), do: :erlang.float_to_binary(value, decimals: 2)
  defp format(nil), do: nil
  defp format(value), do: to_string(value)

  defp format_elapsed(seconds) when seconds < 3600 do
    seconds = max(seconds, 0)
    :io_lib.format("~2..0B:~2..0B", [div(seconds, 60), rem(seconds, 60)]) |> to_string()
  end

  defp format_elapsed(seconds), do: "#{div(seconds, 3600)} h #{div(rem(seconds, 3600), 60)} min"
end
