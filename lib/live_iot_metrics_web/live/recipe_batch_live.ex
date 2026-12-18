defmodule LiveMetricsWeb.RecipeBatchLive do
  alias LiveMetrics.Models.{RecipeBatch, BatchSensor, Nodes}
  alias LiveMetrics.Metrics.Processor
  alias LiveMetrics.Quality
  alias LiveMetricsWeb.Components.{AttachNodeModal, ConfirmDialog, NodeModal, QualityComponents}
  alias LiveIotMetricsWeb.SensorHistoryChart
  use LiveMetricsWeb, :live_view

  # How often the quality index of an active batch is recomputed
  @quality_refresh_ms 60_000

  @impl true
  def mount(%{"id" => id}, _, socket) do
    if connected?(socket) do
      Processor.subscribe()
      Process.send_after(self(), :refresh_quality, @quality_refresh_ms)
    end

    socket =
      socket
      |> assign(:recipe_batch_id, id)
      |> assign(:show_attach_node_modal, false)
      |> assign(:managing_node_id, nil)
      |> assign(:confirm_delete?, false)
      |> assign(:confirm_finish?, false)
      |> assign_batch(RecipeBatch.find_by_id(id))

    {:ok, socket}
  end

  @impl true
  def handle_params(%{"id" => id}, _uri, socket) do
    if socket.assigns.recipe_batch_id != id do
      {:noreply,
       socket
       |> assign(:recipe_batch_id, id)
       |> assign_batch(RecipeBatch.find_by_id(id))}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_info({:new_readings, readings}, socket) do
    by_sensor = Enum.group_by(readings, & &1.sensor_id)

    # A sensor can appear more than once in a batch (detached and attached again),
    # so charts are keyed by batch sensor and only the active ones receive readings
    for batch_sensor <- socket.assigns.active_batch_sensors,
        sensor_readings = Map.get(by_sensor, batch_sensor.sensor_id) do
      send_update(LiveIotMetricsWeb.SensorLiveChart,
        id: "sensor-chart-#{batch_sensor.id}",
        new_readings: sensor_readings
      )
    end

    {:noreply, socket}
  end

  # Only active batches change; a finished one keeps its history
  @impl true
  def handle_info(:refresh_quality, socket) do
    batch = socket.assigns.batch

    if batch && is_nil(batch.ended_at) && Quality.quality_enabled?(batch) do
      Process.send_after(self(), :refresh_quality, @quality_refresh_ms)
      {:noreply, assign(socket, :history, Quality.batch_history(batch))}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_info({:nodes_attached, _batch_sensors}, socket) do
    socket =
      socket
      |> assign_batch(RecipeBatch.find_by_id(socket.assigns.recipe_batch_id))
      |> assign(:show_attach_node_modal, false)
      |> put_flash(:info, "Node attached to reading")

    {:noreply, socket}
  end

  @impl true
  def handle_event("ask_delete_batch", _params, socket) do
    {:noreply, assign(socket, :confirm_delete?, true)}
  end

  @impl true
  def handle_event("cancel_delete_batch", _params, socket) do
    {:noreply, assign(socket, :confirm_delete?, false)}
  end

  @impl true
  def handle_event("delete_batch", _params, socket) do
    batch = socket.assigns.batch

    case RecipeBatch.delete(batch) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Reading \"#{batch.name}\" deleted")
         |> push_navigate(to: ~p"/")}

      {:error, _changeset} ->
        {:noreply,
         socket
         |> assign(:confirm_delete?, false)
         |> put_flash(:error, "Could not delete the reading")}
    end
  end

  @impl true
  def handle_event("ask_finish_batch", _params, socket) do
    {:noreply, assign(socket, :confirm_finish?, true)}
  end

  @impl true
  def handle_event("cancel_finish_batch", _params, socket) do
    {:noreply, assign(socket, :confirm_finish?, false)}
  end

  @impl true
  def handle_event("finish_batch", _params, socket) do
    case RecipeBatch.finish(socket.assigns.batch) do
      {:ok, _batch} ->
        {:noreply,
         socket
         |> assign(:confirm_finish?, false)
         |> assign_batch(RecipeBatch.find_by_id(socket.assigns.recipe_batch_id))
         |> put_flash(:info, "Reading finished")}

      {:error, _reason} ->
        {:noreply,
         socket
         |> assign(:confirm_finish?, false)
         |> put_flash(:error, "Could not finish the reading")}
    end
  end

  @impl true
  def handle_event("show_attach_node", _params, socket) do
    {:noreply,
     socket
     |> assign(:available_nodes, Nodes.find_available())
     |> assign(:show_attach_node_modal, true)}
  end

  @impl true
  def handle_event("close_attach_node", _params, socket) do
    {:noreply, assign(socket, :show_attach_node_modal, false)}
  end

  @impl true
  def handle_event("manage_node", %{"node-id" => node_id}, socket) do
    {:noreply, assign(socket, :managing_node_id, node_id)}
  end

  @impl true
  def handle_event("close_node_modal", _params, socket) do
    {:noreply, assign(socket, :managing_node_id, nil)}
  end

  @impl true
  def handle_event("detach_node", %{"node-id" => node_id}, socket) do
    BatchSensor.end_tracking_for_node(socket.assigns.batch.id, node_id)

    socket =
      socket
      |> assign_batch(RecipeBatch.find_by_id(socket.assigns.recipe_batch_id))
      |> put_flash(:info, "Node detached from reading")

    {:noreply, socket}
  end

  defp assign_batch(socket, batch) do
    history = batch && Quality.batch_history(batch)
    batch = sync_quality_index(batch, history)

    socket
    |> assign(:batch, batch)
    |> assign(:history, history)
    |> assign(:active_batch_sensors, active_batch_sensors(batch))
    |> assign(:sensors_by_node, group_by_node(batch))
  end

  # The recipe parameters can be tuned after a batch ended: keep the stored index (shown on
  # the dashboard) equal to the one computed with the current parameters
  defp sync_quality_index(%RecipeBatch{ended_at: %DateTime{}} = batch, %{quality: %{} = quality}) do
    case RecipeBatch.put_quality_index(batch, quality.final.index) do
      {:ok, updated} -> %{updated | recipe: batch.recipe, batch_sensors: batch.batch_sensors}
      {:error, _changeset} -> batch
    end
  end

  defp sync_quality_index(batch, _history), do: batch

  defp active_batch_sensors(nil), do: []

  defp active_batch_sensors(batch) do
    Enum.filter(batch.batch_sensors, &(is_nil(&1.ended_at) and &1.sensor))
  end

  defp group_by_node(nil), do: []

  defp group_by_node(batch) do
    batch.batch_sensors
    |> Enum.filter(& &1.sensor)
    |> Enum.group_by(& &1.sensor.node)
    |> Enum.sort_by(fn {node, _} -> node && node.name end)
  end

  defp matching_range(nil, _sensor_type), do: nil

  defp matching_range(recipe, sensor_type) do
    Enum.find(recipe.property_ranges || [], &(&1.sensor_type == sensor_type))
  end

  @impl true
  def render(assigns) do
    ~H"""
    <LiveMetricsWeb.Layouts.app flash={@flash}>
      <div class="space-y-6">
        <div class="flex items-center gap-4">
          <.link navigate={~p"/"} class="btn btn-sm btn-ghost">
            <.icon name="hero-arrow-left" class="w-4 h-4 mr-2" /> Back
          </.link>
          <h1 class="text-3xl font-bold text-primary">Reading details</h1>
          <div class="flex-1"></div>
          <.link
            :if={@batch && is_nil(@batch.ended_at) && RecipeBatch.spot?(@batch)}
            id="btn-open-check"
            navigate={~p"/quality-check/#{@batch.id}"}
            class="btn btn-sm btn-secondary"
          >
            <.icon name="hero-beaker" class="w-4 h-4" /> Open quality check
          </.link>
          <.button
            :if={@batch && is_nil(@batch.ended_at)}
            id="btn-finish-batch"
            type="button"
            class="btn btn-sm btn-primary"
            phx-click="ask_finish_batch"
          >
            <.icon name="hero-flag" class="w-4 h-4" /> Finish reading
          </.button>
          <.button
            :if={@batch}
            id="btn-delete-batch"
            type="button"
            class="btn btn-sm btn-error btn-outline"
            phx-click="ask_delete_batch"
          >
            <.icon name="hero-trash" class="w-4 h-4" /> Delete reading
          </.button>
        </div>

        <%= if is_nil(@batch) do %>
          <div id="batch-not-found" class="alert alert-error shadow-lg mt-4">
            <div>
              <svg
                xmlns="http://www.w3.org/2000/svg"
                class="stroke-current flex-shrink-0 h-6 w-6"
                fill="none"
                viewBox="0 0 24 24"
              >
                <path
                  stroke-linecap="round"
                  stroke-linejoin="round"
                  stroke-width="2"
                  d="M10 14l2-2m0 0l2-2m-2 2l-2-2m2 2l2 2m7-2a9 9 0 11-18 0 9 9 0 0118 0z"
                />
              </svg>
              <span>Reading not found.</span>
            </div>
          </div>
        <% else %>
          <div class="grid grid-cols-1 md:grid-cols-2 gap-6">
            <div class="card bg-base-200 shadow-xl border border-base-300">
              <div class="card-body">
                <h2 class="card-title text-primary">
                  <.icon name="hero-clipboard-document-list" class="w-6 h-6" />
                  {@batch.name}
                </h2>
                <div class="divider mt-0 mb-2"></div>

                <div class="space-y-3">
                  <div class="flex justify-between items-center">
                    <span class="text-base-content/70">Definition</span>
                    <span class="font-semibold badge badge-secondary">{@batch.recipe.name}</span>
                  </div>

                  <div class="flex justify-between items-center">
                    <span class="text-base-content/70">Started</span>
                    <span class="font-mono text-sm">
                      {Calendar.strftime(@batch.started_at, "%Y-%m-%d %H:%M:%S")}
                    </span>
                  </div>

                  <div :if={RecipeBatch.spot?(@batch)} class="flex justify-between items-center">
                    <span class="text-base-content/70">Type</span>
                    <span id="batch-kind" class="badge badge-info badge-soft">Spot check</span>
                  </div>

                  <div class="flex justify-between items-center">
                    <span class="text-base-content/70">Status</span>
                    <%= if @batch.ended_at do %>
                      <div id="batch-status" class="badge badge-neutral">Finished</div>
                    <% else %>
                      <div id="batch-status" class="badge badge-success text-white">Active</div>
                    <% end %>
                  </div>

                  <%= if @batch.ended_at do %>
                    <div class="flex justify-between items-center">
                      <span class="text-base-content/70">Ended</span>
                      <span class="font-mono text-sm">
                        {Calendar.strftime(@batch.ended_at, "%Y-%m-%d %H:%M:%S")}
                      </span>
                    </div>
                  <% end %>
                </div>
              </div>
            </div>

            <div class="card bg-base-200 shadow-xl border border-base-300">
              <div class="card-body">
                <h2 class="card-title text-primary">
                  <.icon name="hero-information-circle" class="w-6 h-6" /> Definition description
                </h2>
                <div class="divider mt-0 mb-2"></div>
                <p class="text-base-content/80 whitespace-pre-wrap">{@batch.recipe.description}</p>
              </div>
            </div>
          </div>

          <QualityComponents.quality_card
            :if={@history.quality}
            id="batch-quality"
            quality={@history.quality}
            finished?={not is_nil(@batch.ended_at)}
          />

          <div class="card bg-base-200 shadow-xl border border-base-300 mt-6">
            <div class="card-body">
              <div class="flex justify-between items-center">
                <h2 class="card-title text-primary">
                  <.icon name="hero-cpu-chip" class="w-6 h-6" /> Tracked Nodes
                </h2>
                <button
                  :if={is_nil(@batch.ended_at)}
                  id="btn-attach-node"
                  phx-click="show_attach_node"
                  class="btn btn-primary btn-sm"
                >
                  <.icon name="hero-plus" class="w-4 h-4 mr-2" /> Attach Node
                </button>
              </div>
              <div class="divider mt-0 mb-4"></div>

              <%= if Enum.empty?(@sensors_by_node) do %>
                <div class="text-center py-8 text-base-content/60">
                  <p>No nodes are currently tracked for this reading.</p>
                </div>
              <% else %>
                <div class="space-y-6">
                  <%= for {node, batch_sensors} <- @sensors_by_node do %>
                    <div
                      id={"tracked-node-#{node && node.id}"}
                      class="card bg-base-100 border border-base-300"
                    >
                      <div class="card-body">
                        <div class="flex justify-between items-center">
                          <h3 class="font-bold text-lg">
                            <.icon
                              name="hero-cpu-chip"
                              class="w-5 h-5 inline-block mr-1 text-secondary"
                            />
                            {if node, do: node.name, else: "Unknown node"}
                            <span :if={node} class="font-mono text-xs text-base-content/60">
                              {node.mac}
                            </span>
                          </h3>
                          <div :if={node && is_nil(@batch.ended_at)} class="flex gap-2">
                            <button
                              phx-click="manage_node"
                              phx-value-node-id={node.id}
                              class="btn btn-ghost btn-outline btn-sm"
                            >
                              <.icon name="hero-cog-6-tooth" class="w-4 h-4 mr-1" /> Manage
                            </button>
                            <button
                              id={"detach-node-#{node.id}"}
                              phx-click="detach_node"
                              phx-value-node-id={node.id}
                              data-confirm="Stop tracking every sensor of this node for this reading?"
                              class="btn btn-error btn-outline btn-sm"
                            >
                              <.icon name="hero-link-slash" class="w-4 h-4 mr-1" /> Detach Node
                            </button>
                          </div>
                        </div>

                        <div class="grid grid-cols-1 lg:grid-cols-2 gap-4 mt-4">
                          <%= for sensor_assoc <- batch_sensors do %>
                            <% range = matching_range(@batch.recipe, sensor_assoc.sensor.sensor_type) %>
                            <div class="bg-base-200 rounded-box p-4">
                              <div class="flex justify-between items-center mb-2">
                                <span class="font-medium capitalize">
                                  <.icon
                                    name="hero-signal"
                                    class="w-4 h-4 inline-block mr-1 text-accent"
                                  />
                                  {sensor_assoc.sensor.sensor_type}
                                </span>
                                <%= if sensor_assoc.ended_at do %>
                                  <span class="badge badge-sm">Ended</span>
                                <% else %>
                                  <span class="badge badge-success badge-sm badge-outline">
                                    Tracking
                                  </span>
                                <% end %>
                              </div>

                              <div class="flex flex-wrap gap-2 text-xs mb-2">
                                <span class="badge badge-outline">
                                  Reading range: {sensor_assoc.min_value} - {sensor_assoc.max_value}
                                </span>
                                <span :if={range} class="badge badge-info badge-outline">
                                  Definition range: {range.min_value} - {range.max_value}
                                </span>
                              </div>

                              <%= if @batch.ended_at do %>
                                <% sensor_history = @history.sensors[sensor_assoc.id] %>
                                <SensorHistoryChart.history_chart
                                  id={"sensor-history-#{sensor_assoc.id}"}
                                  label={sensor_assoc.sensor.sensor_type}
                                  series={sensor_history.series}
                                  stats={sensor_history.stats}
                                  range_min={sensor_assoc.min_value}
                                  range_max={sensor_assoc.max_value}
                                  bucket_seconds={@history.bucket_seconds}
                                />
                              <% else %>
                                <.live_component
                                  id={"sensor-chart-#{sensor_assoc.id}"}
                                  module={LiveIotMetricsWeb.SensorLiveChart}
                                  sensor_id={sensor_assoc.sensor.id}
                                  interval={:last_hour}
                                  label={sensor_assoc.sensor.sensor_type}
                                  range_min={sensor_assoc.min_value}
                                  range_max={sensor_assoc.max_value}
                                  ended_at={sensor_assoc.ended_at}
                                />
                              <% end %>
                            </div>
                          <% end %>
                        </div>
                      </div>
                    </div>
                  <% end %>
                </div>
              <% end %>
            </div>
          </div>

          <%= if @show_attach_node_modal do %>
            <.live_component
              id="attach-node-modal"
              module={AttachNodeModal}
              available_nodes={@available_nodes}
              property_ranges={@batch.recipe.property_ranges}
              recipe_batch_id={@batch.id}
            />
          <% end %>

          <%= if @managing_node_id do %>
            <.live_component id="node-modal" module={NodeModal} node_id={@managing_node_id} />
          <% end %>
        <% end %>
      </div>
      <ConfirmDialog.confirm_dialog
        :if={@batch && @confirm_finish?}
        id="finish-batch-dialog"
        title={"Finish reading \"#{@batch.name}\"?"}
        on_confirm="finish_batch"
        on_cancel="cancel_finish_batch"
        tone={:primary}
        confirm_label="Finish"
        confirm_icon="hero-flag"
        busy_label="Finishing…"
      >
        <p>
          Every sensor stops being tracked for this reading and the final quality index is
          computed from its history.
        </p>
        <p>The reading moves to "Finished readings" and keeps its full history.</p>
      </ConfirmDialog.confirm_dialog>
      <ConfirmDialog.confirm_dialog
        :if={@batch && @confirm_delete?}
        id="delete-batch-dialog"
        title={"Delete reading \"#{@batch.name}\"?"}
        on_confirm="delete_batch"
        on_cancel="cancel_delete_batch"
      >
        <p>
          The reading and its {length(@batch.batch_sensors)} sensor tracking record(s) will be deleted.
          This can not be undone.
        </p>
        <p>Sensor measurements are kept: they belong to the sensors, not to the reading.</p>
      </ConfirmDialog.confirm_dialog>
    </LiveMetricsWeb.Layouts.app>
    """
  end
end
