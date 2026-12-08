defmodule LiveMetricsWeb.Components.NodeModal do
  alias LiveMetrics.Health.{NodeHealth, NodeStatusReport}
  alias LiveMetrics.Models.{Nodes, Sensor}
  use LiveMetricsWeb, :live_component

  @impl true
  def update(%{node_id: node_id} = assigns, socket) do
    node = Nodes.find_with_sensors(node_id)

    {:ok,
     socket
     |> assign(assigns)
     |> assign(:node, node)
     |> assign(:reports, NodeStatusReport.recent(node.mac, 10))}
  end

  attr :node_id, :any, required: true

  @impl true
  def render(assigns) do
    ~H"""
    <dialog id="node-modal" class="modal modal-open">
      <div class="modal-box max-w-3xl">
        <h3 class="font-bold text-lg">
          <.icon name="hero-cpu-chip" class="w-5 h-5 inline-block mr-1 text-secondary" />
          {@node.name}
        </h3>
        <p class="font-mono text-sm text-base-content/60 mb-4">{@node.mac}</p>

        <div class="grid grid-cols-1 md:grid-cols-2 gap-3 text-sm bg-base-200 rounded-box p-4 mb-6">
          <div class="flex justify-between">
            <span class="text-base-content/60">Created</span>
            <span class="font-mono">{Calendar.strftime(@node.inserted_at, "%Y-%m-%d %H:%M")}</span>
          </div>
          <div class="flex justify-between">
            <span class="text-base-content/60">Description</span>
            <span>{@node.description || "-"}</span>
          </div>
        </div>

        <div
          id="node-modal-recording"
          class={[
            "flex flex-wrap items-center justify-between gap-3 rounded-box border p-4 mb-2",
            if(@node.active, do: "border-base-300", else: "border-warning/40 bg-warning/5")
          ]}
        >
          <div class="text-sm">
            <%= if @node.active do %>
              <p class="font-semibold">Recording data</p>
              <p class="text-base-content/60">
                Deactivate the node to ignore all of its data, also from sensors it reports later.
              </p>
            <% else %>
              <p class="font-semibold text-warning">Data ignored</p>
              <p class="text-base-content/60">
                Nothing this node sends is stored. Sensors it reports for the first time start
                inactive.
              </p>
            <% end %>
          </div>
          <button
            id="toggle-node"
            type="button"
            class={[
              "btn btn-sm",
              if(@node.active, do: "btn-warning btn-outline", else: "btn-success")
            ]}
            phx-click="toggle_node"
            phx-target={@myself}
            data-confirm={@node.active && "Stop recording data from every sensor of this node?"}
          >
            <%= if @node.active do %>
              <.icon name="hero-pause-circle" class="w-4 h-4" /> Deactivate node
            <% else %>
              <.icon name="hero-play-circle" class="w-4 h-4" /> Activate node
            <% end %>
          </button>
        </div>

        <div class="divider">Health</div>

        <p
          :if={@reports == []}
          id="node-health-empty"
          class="text-center text-base-content/60 py-2 text-sm"
        >
          No status reports yet. Nodes with local storage report it when connected over USB.
        </p>
        <div :if={@reports != []} class="overflow-x-auto mb-4">
          <.table id="node-health-reports" rows={@reports}>
            <:col :let={r} label="Reported (UTC)">
              <span class="font-mono text-xs">
                {Calendar.strftime(r.reported_at, "%Y-%m-%d %H:%M")}
              </span>
            </:col>
            <:col :let={r} label="Via">
              {r.transport}
              <span :if={r.gateway_mac} class="text-base-content/50 text-xs">
                · {r.gateway_mac}
              </span>
            </:col>
            <:col :let={r} label="Battery">
              <span class="tabular-nums">{r.battery_percent}% · {r.battery_mv} mV</span>
            </:col>
            <:col :let={r} label="Storage">
              <span class="tabular-nums">
                {round(NodeHealth.storage_ratio(r) * 100)}% · {r.pending || 0} pending
              </span>
            </:col>
            <:col :let={r} label="Boots">{r.boot_count}</:col>
            <:col :let={r} label="Clock">
              {if r.clock_valid, do: "ok", else: "not set"}
            </:col>
          </.table>
        </div>

        <div class="divider">Sensors</div>

        <%= if Enum.empty?(@node.sensors) do %>
          <p class="text-center text-base-content/60 py-4">This node has no sensors.</p>
        <% else %>
          <.table id="node-modal-sensors" rows={Enum.sort_by(@node.sensors, & &1.node_sensor_id)}>
            <:col :let={sensor} label="ID">{sensor.node_sensor_id}</:col>
            <:col :let={sensor} label="Type">
              <.icon name="hero-signal" class="w-4 h-4 inline-block mr-1 text-accent" />
              <span class="capitalize">{sensor.sensor_type}</span>
            </:col>
            <:col :let={sensor} label="Precision">{sensor.precision}</:col>
            <:col :let={sensor} label="Status">
              <%= if sensor.active do %>
                <span class="badge badge-success badge-outline badge-sm">Active</span>
              <% else %>
                <span class="badge badge-ghost badge-sm">
                  Inactive since {Calendar.strftime(sensor.inactivated_at, "%Y-%m-%d %H:%M")}
                </span>
              <% end %>
            </:col>
            <:action :let={sensor}>
              <%= if sensor.active do %>
                <button
                  id={"toggle-sensor-#{sensor.id}"}
                  class="btn btn-xs btn-error btn-outline"
                  phx-click="toggle_sensor"
                  phx-value-sensor-id={sensor.id}
                  phx-target={@myself}
                  data-confirm="Stop recording data from this sensor?"
                >
                  Deactivate
                </button>
              <% else %>
                <button
                  id={"toggle-sensor-#{sensor.id}"}
                  class="btn btn-xs btn-success btn-outline"
                  phx-click="toggle_sensor"
                  phx-value-sensor-id={sensor.id}
                  phx-target={@myself}
                >
                  Activate
                </button>
              <% end %>
            </:action>
          </.table>
        <% end %>

        <div class="modal-action mt-6">
          <button type="button" class="btn" phx-click="close_node_modal">Close</button>
        </div>
      </div>
      <form method="dialog" class="modal-backdrop" phx-click="close_node_modal">
        <button>close</button>
      </form>
    </dialog>
    """
  end

  @impl true
  def handle_event("toggle_node", _params, socket) do
    node = socket.assigns.node

    case Nodes.set_active(node, not node.active) do
      {:ok, _node} -> {:noreply, assign(socket, :node, Nodes.find_with_sensors(node.id))}
      {:error, _reason} -> {:noreply, socket}
    end
  end

  def handle_event("toggle_sensor", %{"sensor-id" => sensor_id}, socket) do
    sensor = Enum.find(socket.assigns.node.sensors, &(&1.id == sensor_id))

    result = if sensor.active, do: Sensor.deactivate(sensor), else: Sensor.activate(sensor)

    case result do
      {:ok, updated_sensor} ->
        sensors =
          Enum.map(socket.assigns.node.sensors, fn
            s when s.id == sensor_id -> updated_sensor
            s -> s
          end)

        {:noreply, assign(socket, :node, %{socket.assigns.node | sensors: sensors})}

      {:error, _changeset} ->
        {:noreply, socket}
    end
  end
end
