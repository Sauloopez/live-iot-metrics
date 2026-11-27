defmodule LiveMetricsWeb.RecipesLive do
  alias LiveMetricsWeb.Components.ConfirmDialog
  alias LiveMetrics.Models.{RecipeBatch, Recipes}
  use LiveMetricsWeb, :live_view

  @impl true
  def mount(_, _, socket) do
    recipes = Recipes.find_all()

    socket =
      socket
      |> assign(:recipes, recipes)
      |> assign(:deleting, nil)

    {:ok, socket}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <LiveMetricsWeb.Layouts.app flash={@flash}>
      <div class="flex justify-between items-center mb-10">
        <h1 class="text-3xl font-bold text-primary">Reading definitions</h1>
        <.link id="btn-add-recipe" navigate={~p"/recipes/new"} class="btn btn-primary btn-sm">
          <.icon name="hero-plus" class="w-4 h-4 mr-2" /> Add definition
        </.link>
      </div>
      <.table id="recipes_table" rows={@recipes}>
        <:col :let={recipe} label="Name">
          <div class="flex flex-col gap-1">
            <span>{recipe.name}</span>
            <span
              :if={recipe.quality_enabled}
              id={"recipe-quality-#{recipe.id}"}
              class="badge badge-primary badge-soft badge-sm gap-1"
            >
              <.icon name="hero-beaker-mini" class="w-3.5 h-3.5" /> Quality index
            </span>
          </div>
        </:col>
        <:col :let={recipe} label="Ranges">
          <%= for range <- recipe.property_ranges do %>
            <div class="flex flex-wrap items-center gap-1 my-2">
              <div class="badge badge-primary">
                <span class="text-sm">{range.sensor_type}</span>
                <span class="text-sm">: {range.min_value} - {range.max_value}</span>
              </div>
              <span
                :if={recipe.quality_enabled}
                class="badge badge-ghost badge-sm"
                title="Quality curve and weight in the index (ICB)"
              >
                {range.curve} · w {range.weight}
              </span>
            </div>
          <% end %>
        </:col>
        <:col :let={recipe} label="Actions">
          <.link
            id={"edit-recipe-#{recipe.id}"}
            class="btn btn-sm btn-ghost"
            navigate={~p"/recipes/#{recipe.id}/edit"}
          >
            <.icon name="hero-pencil-square" class="w-4 h-4" /> Edit
          </.link>
          <.button
            id={"delete-recipe-#{recipe.id}"}
            type="button"
            class="btn btn-sm btn-ghost text-error"
            phx-click="ask_delete_recipe"
            phx-value-id={recipe.id}
          >
            <.icon name="hero-trash" class="w-4 h-4" /> Delete
          </.button>
        </:col>
      </.table>

      <ConfirmDialog.confirm_dialog
        :if={@deleting}
        id="delete-recipe-dialog"
        title={
          if @deleting.batch_count > 0,
            do: "Definition in use",
            else: "Delete definition \"#{@deleting.recipe.name}\"?"
        }
        on_confirm="delete_recipe"
        on_cancel="cancel_delete_recipe"
        blocked={@deleting.batch_count > 0}
      >
        <%= if @deleting.batch_count > 0 do %>
          <p>
            <span class="font-semibold">{@deleting.recipe.name}</span>
            is used by {@deleting.batch_count} reading(s).
            Delete those readings first; deleting the definition would remove them too.
          </p>
          <ul
            id="recipe-batches-in-use"
            class="divide-y divide-base-300 rounded-box border border-base-300"
          >
            <li
              :for={batch <- @deleting.batches}
              id={"recipe-batch-in-use-#{batch.id}"}
              class="flex items-center justify-between gap-3 px-3 py-2"
            >
              <div class="min-w-0">
                <p class="font-medium text-base-content truncate">{batch.name}</p>
                <p class="text-xs">
                  {Calendar.strftime(batch.started_at, "%Y-%m-%d")} ·
                  <%= if batch.area_batch && batch.area_batch.area do %>
                    {batch.area_batch.area.name}
                  <% else %>
                    <span class="text-warning">No area (not shown on the dashboard)</span>
                  <% end %>
                </p>
              </div>
              <div class="flex items-center gap-2 shrink-0">
                <span class={[
                  "badge badge-sm",
                  if(batch.ended_at, do: "badge-ghost", else: "badge-warning badge-soft")
                ]}>
                  {if batch.ended_at, do: "Ended", else: "Active"}
                </span>
                <.link
                  id={"open-recipe-batch-#{batch.id}"}
                  navigate={~p"/recipe-batch/#{batch.id}"}
                  class="btn btn-ghost btn-xs"
                >
                  Open <.icon name="hero-arrow-right" class="w-3 h-3" />
                </.link>
              </div>
            </li>
          </ul>
        <% else %>
          <p>
            Its {length(@deleting.recipe.property_ranges)} sensor range(s) will be deleted.
            This can not be undone.
          </p>
        <% end %>
      </ConfirmDialog.confirm_dialog>
    </LiveMetricsWeb.Layouts.app>
    """
  end

  @impl true
  def handle_event("ask_delete_recipe", %{"id" => id}, socket) do
    recipe = Recipes.find_by_id(id)
    batches = RecipeBatch.list_by_recipe(recipe.id)

    {:noreply,
     assign(socket, :deleting, %{recipe: recipe, batches: batches, batch_count: length(batches)})}
  end

  @impl true
  def handle_event("cancel_delete_recipe", _params, socket) do
    {:noreply, assign(socket, :deleting, nil)}
  end

  @impl true
  def handle_event("delete_recipe", _params, socket) do
    %{recipe: recipe} = socket.assigns.deleting

    socket =
      case Recipes.delete(recipe) do
        {:ok, _} ->
          put_flash(socket, :info, "Definition \"#{recipe.name}\" deleted")

        {:error, {:in_use, count}} ->
          put_flash(
            socket,
            :error,
            "Definition is used by #{count} reading(s) and was not deleted"
          )

        {:error, _changeset} ->
          put_flash(socket, :error, "Could not delete the definition")
      end

    {:noreply,
     socket
     |> assign(:deleting, nil)
     |> assign(:recipes, Recipes.find_all())}
  end
end
