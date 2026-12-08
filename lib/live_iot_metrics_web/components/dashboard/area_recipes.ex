defmodule LiveIotMetricsWeb.Dashboard.AreaRecipes do
  alias LiveIotMetricsWeb.Dashboard.RecipeBatchCard
  use LiveMetricsWeb, :html

  attr :id, :string, required: true
  attr :area_recipes, :list, required: true
  slot :empty, doc: "shown when there are no batches"

  def grid(assigns) do
    ~H"""
    <div
      :if={@area_recipes == []}
      id={"#{@id}-empty"}
      class="rounded-box border border-dashed border-base-300 p-6 text-center text-sm text-base-content/60"
    >
      {render_slot(@empty)}
    </div>
    <div
      :if={@area_recipes != []}
      id={@id}
      class="grid grid-cols-1 md:grid-cols-2 xl:grid-cols-3 2xl:grid-cols-4 gap-4"
    >
      <%= for batch <- @area_recipes do %>
        <RecipeBatchCard.card recipe_batch={batch} />
      <% end %>
    </div>
    """
  end
end
