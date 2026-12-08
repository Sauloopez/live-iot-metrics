defmodule LiveMetricsWeb.DashboardLive do
  alias LiveIotMetricsWeb.Dashboard.StartBatchModal
  alias LiveMetrics.Models.RecipeBatch
  alias LiveIotMetricsWeb.Dashboard.AreaRecipes
  use LiveMetricsWeb, :live_view

  alias LiveMetrics.Models.Area
  alias LiveMetricsWeb.Components.AddAreaModal
  alias LiveMetricsWeb.Components.AreasTabs

  @impl true
  def mount(_params, _session, socket) do
    areas = Area.find_all_sorted_by_name()

    active_area = List.first(areas)
    active_area_id = active_area |> maybe_get_id()
    batches = get_batches_in_area(active_area_id)

    socket =
      socket
      |> assign(:areas, areas)
      |> assign(:active_area_id, active_area_id)
      |> assign(:show_add_area_modal, false)
      |> assign(:show_add_node_modal, false)
      |> assign(:show_start_batch_modal, false)
      |> assign_batches(batches)

    {:ok, socket}
  end

  defp get_batches_in_area(area_id) do
    case area_id do
      nil -> []
      id -> RecipeBatch.find_all_by_area(id)
    end
  end

  defp assign_batches(socket, batches) do
    {active, finished} = Enum.split_with(batches, &is_nil(&1.ended_at))

    socket
    |> assign(:active_batches, active)
    |> assign(:finished_batches, finished)
  end

  @impl true
  def handle_event("select_area", %{"id" => id}, socket) do
    socket =
      socket
      |> assign(:active_area_id, id)
      |> assign_batches(get_batches_in_area(id))

    {:noreply, socket}
  end

  def handle_event("show_add_area", _, socket) do
    {:noreply, assign(socket, :show_add_area_modal, true)}
  end

  def handle_event("close_add_area", _, socket) do
    {:noreply, assign(socket, :show_add_area_modal, false)}
  end

  def handle_event("on_start_batch", _params, socket) do
    {:noreply, assign(socket, :show_start_batch_modal, true)}
  end

  def handle_event("close_start_batch", _, socket) do
    {:noreply, assign(socket, :show_start_batch_modal, false)}
  end

  def handle_info({:batch_created, _}, socket) do
    socket =
      socket
      |> assign_batches(get_batches_in_area(socket.assigns.active_area_id))
      |> assign(:show_start_batch_modal, false)
      |> put_flash(:info, "Reading started successfully")

    {:noreply, socket}
  end

  @impl true
  def handle_info({:area_created, area}, socket) do
    new_areas = Enum.sort_by([area | socket.assigns.areas], & &1.name)

    socket =
      socket
      |> assign(:areas, new_areas)
      |> assign(:active_area_id, area.id)
      |> assign_batches([])
      |> assign(:show_add_area_modal, false)
      |> put_flash(:info, "Area added successfully")

    {:noreply, socket}
  end

  def handle_info({:area_creation_failed, message}, socket) do
    {:noreply, put_flash(socket, :error, message)}
  end

  defp maybe_get_id(nil), do: nil
  defp maybe_get_id(struct), do: struct.id

  @impl true
  def render(assigns) do
    ~H"""
    <LiveMetricsWeb.Layouts.app flash={@flash}>
      <div class="">
        <div class="flex justify-between items-center mb-10">
          <h1 class="text-3xl font-bold text-primary">Dashboard</h1>
          <button id="btn-add-area" phx-click="show_add_area" class="btn btn-primary btn-sm">
            <.icon name="hero-plus" class="w-4 h-4 mr-2" /> Add Area
          </button>
        </div>

        <%= if Enum.empty?(@areas) do %>
          <div id="no-areas" class="hero bg-base-200 rounded-box py-12">
            <div class="hero-content text-center">
              <div class="max-w-md">
                <h1 class="text-2xl font-bold">No Areas Yet</h1>
                <p class="py-6">Get started by creating your first tracking area.</p>
                <button id="btn-create-first-area" phx-click="show_add_area" class="btn btn-primary">
                  Create Area
                </button>
              </div>
            </div>
          </div>
        <% else %>
          <AreasTabs.tabs areas={@areas} active_area_id={@active_area_id} />
          <%= if @active_area_id do %>
            <div class="bg-base-200 rounded-box p-6 space-y-6 mt-4">
              <div class="flex justify-end gap-2">
                <.link
                  id="btn-quality-check"
                  navigate={~p"/areas/#{@active_area_id}/quality-check"}
                  class="btn btn-secondary btn-outline btn-sm"
                >
                  <.icon name="hero-beaker" class="w-4 h-4 mr-1" /> Quality check
                </.link>
                <button id="btn-start-batch" phx-click="on_start_batch" class="btn btn-primary btn-sm">
                  <.icon name="hero-plus" class="w-4 h-4 mr-2" />Start reading
                </button>
              </div>
              <div class="flex justify-between items-center flex-wrap gap-4">
                <h2 class="text-xl font-bold flex items-center gap-2">
                  Active readings
                  <span id="active-count" class="badge badge-success badge-soft badge-sm">
                    {length(@active_batches)}
                  </span>
                </h2>
              </div>
              <AreaRecipes.grid id="area-batches" area_recipes={@active_batches}>
                <:empty>No active readings in this area.</:empty>
              </AreaRecipes.grid>

              <div class="flex justify-between items-center flex-wrap gap-4 pt-2">
                <h2 class="text-xl font-bold flex items-center gap-2">
                  Finished readings
                  <span id="finished-count" class="badge badge-neutral badge-soft badge-sm">
                    {length(@finished_batches)}
                  </span>
                </h2>
              </div>
              <AreaRecipes.grid id="finished-batches" area_recipes={@finished_batches}>
                <:empty>No finished readings yet.</:empty>
              </AreaRecipes.grid>
            </div>
            <%= if @show_start_batch_modal do %>
              <.live_component
                id="start-batch-modal"
                area_id={@active_area_id}
                module={StartBatchModal}
              />
            <% end %>
          <% end %>
        <% end %>
        <%= if @show_add_area_modal do %>
          <.live_component id="add-area-modal" module={AddAreaModal} />
        <% end %>
      </div>
    </LiveMetricsWeb.Layouts.app>
    """
  end
end
