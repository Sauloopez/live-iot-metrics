defmodule LiveMetricsWeb.RecipeFormLive do
  @moduledoc """
  Create (`/recipes/new`) or edit (`/recipes/:id/edit`) a reading definition: its sensor
  ranges and, only when the definition measures quality, the parameters of the quality
  index (ICB) of each range. Monitoring-only definitions (e.g. Tundra nodes) leave the
  quality section off and never see it.
  """
  use LiveMetricsWeb, :live_view

  alias LiveMetrics.Models.{PropertyRange, Recipes, Sensor}
  alias LiveMetrics.Quality.Defaults

  # Types used by the firmware presets (see the README mounting examples)
  @common_sensor_types ~w(ph ec orp temperature air_temperature air_humidity light soil_moisture water_temperature simulated)

  @curve_options [
    {"Bell: optimum between min and max", "bell"},
    {"Decreasing: less is better (threshold at max)", "decreasing"},
    {"Increasing: more is better (threshold at min)", "increasing"}
  ]

  # Parameters of a range when quality is switched on and it has none yet
  @quality_start %{"curve" => "bell", "weight" => "1"}

  @impl true
  def mount(params, _session, socket) do
    case load_recipe(socket.assigns.live_action, params) do
      nil ->
        {:ok,
         socket
         |> put_flash(:error, "Reading definition not found")
         |> push_navigate(to: ~p"/recipes")}

      recipe ->
        {:ok,
         socket
         |> assign(:recipe, recipe)
         |> assign(:page_title, page_title(recipe))
         |> assign(:curve_options, @curve_options)
         |> assign(:sensor_types, Enum.uniq(@common_sensor_types ++ Sensor.distinct_types()))
         |> assign_form(Recipes.changeset(recipe, %{}))}
    end
  end

  defp load_recipe(:new, _params), do: %Recipes{property_ranges: [%PropertyRange{}]}
  defp load_recipe(:edit, %{"id" => id}), do: Recipes.find_by_id(id)

  defp page_title(%Recipes{id: nil}), do: "New reading definition"
  defp page_title(_recipe), do: "Edit reading definition"

  defp assign_form(socket, changeset) do
    socket
    |> assign(:form, to_form(changeset, as: :recipe))
    |> assign(:quality?, Ecto.Changeset.get_field(changeset, :quality_enabled) == true)
  end

  @impl true
  def handle_event("validate", %{"recipe" => params}, socket) do
    changeset =
      socket.assigns.recipe
      |> Recipes.changeset(with_quality_defaults(params))
      |> Map.put(:action, :validate)

    {:noreply, assign_form(socket, changeset)}
  end

  def handle_event("save", %{"recipe" => params}, socket) do
    result =
      if socket.assigns.recipe.id,
        do: Recipes.update(socket.assigns.recipe, params),
        else: Recipes.create(params)

    case result do
      {:ok, recipe} ->
        {:noreply,
         socket
         |> put_flash(:info, "Definition \"#{recipe.name}\" saved")
         |> push_navigate(to: ~p"/recipes")}

      {:error, changeset} ->
        {:noreply, assign_form(socket, changeset)}
    end
  end

  def handle_event("add_range", _params, socket) do
    new_range = %{"sensor_type" => "", "min_value" => nil, "max_value" => nil}

    new_range =
      if socket.assigns.quality?, do: Map.merge(new_range, @quality_start), else: new_range

    update_ranges(socket, &(&1 ++ [new_range]))
  end

  def handle_event("remove_range", %{"index" => index}, socket) do
    update_ranges(socket, &List.delete_at(&1, String.to_integer(index)))
  end

  defp update_ranges(socket, fun) do
    params = socket.assigns.form.params
    ranges = fun.(current_ranges(socket))

    changeset =
      socket.assigns.recipe
      |> Recipes.changeset(Map.put(params, "property_ranges", ranges))
      |> Map.put(:action, :validate)

    {:noreply, assign_form(socket, changeset)}
  end

  defp current_ranges(socket) do
    case Map.get(socket.assigns.form.params, "property_ranges") do
      ranges when is_map(ranges) ->
        ranges
        |> Enum.sort_by(fn {index, _} -> String.to_integer(index) end)
        |> Enum.map(&elem(&1, 1))

      ranges when is_list(ranges) ->
        ranges

      nil ->
        Enum.map(socket.assigns.recipe.property_ranges || [], fn r ->
          %{
            "id" => r.id,
            "sensor_type" => r.sensor_type,
            "min_value" => r.min_value,
            "max_value" => r.max_value,
            "curve" => r.curve,
            "k1" => r.k1,
            "k2" => r.k2,
            "weight" => r.weight
          }
        end)
    end
  end

  # With quality on, a range without parameters starts as a bell with weight 1, and a known
  # sensor type without its own steepness gets the literature defaults
  # (LiveMetrics.Quality.Defaults). With quality off nothing is added: the ranges of a
  # monitoring-only recipe store no quality parameters.
  defp with_quality_defaults(%{"quality_enabled" => "true", "property_ranges" => ranges} = params)
       when is_map(ranges) do
    %{
      params
      | "property_ranges" => Map.new(ranges, fn {i, range} -> {i, quality_start(range)} end)
    }
  end

  defp with_quality_defaults(params), do: params

  defp quality_start(range) do
    range =
      Enum.reduce(@quality_start, range, fn {key, value}, acc ->
        if blank?(acc[key]), do: Map.put(acc, key, value), else: acc
      end)

    type = range |> Map.get("sensor_type", "") |> String.trim() |> String.downcase()

    defaults = Defaults.for_type(type)

    if defaults && blank?(range["k1"]) do
      Map.merge(range, %{
        "curve" => defaults.curve,
        "k1" => to_string(defaults.k1),
        "k2" => if(defaults.k2, do: to_string(defaults.k2), else: "")
      })
    else
      range
    end
  end

  defp blank?(value), do: value in [nil, ""]

  defp bell?(range_field), do: range_field[:curve].value not in ["decreasing", "increasing"]

  @impl true
  def render(assigns) do
    ~H"""
    <LiveMetricsWeb.Layouts.app flash={@flash}>
      <div class="max-w-5xl space-y-6">
        <div class="flex items-center gap-4">
          <.link navigate={~p"/recipes"} class="btn btn-sm btn-ghost">
            <.icon name="hero-arrow-left" class="w-4 h-4 mr-2" /> Back
          </.link>
          <h1 class="text-3xl font-bold text-primary">{@page_title}</h1>
        </div>

        <.form for={@form} id="recipe-form" phx-change="validate" phx-submit="save" class="space-y-6">
          <section class="card bg-base-200 border border-base-300">
            <div class="card-body grid grid-cols-1 md:grid-cols-2 gap-4">
              <.input field={@form[:name]} type="text" label="Name" placeholder="e.g. Biol anaerobio" />
              <.input
                field={@form[:description]}
                type="textarea"
                label="Description"
                class="textarea textarea-bordered h-24 w-full"
                placeholder="What is measured and why…"
              />
            </div>
          </section>

          <section
            id="quality-toggle"
            class={[
              "card border transition-colors",
              if(@quality?, do: "bg-primary/5 border-primary/40", else: "bg-base-200 border-base-300")
            ]}
          >
            <div class="card-body py-4">
              <.input
                field={@form[:quality_enabled]}
                type="checkbox"
                label="Measure the quality of the biopreparation (ICB)"
              />
              <p class="text-xs text-base-content/60 -mt-1 ml-7">
                Readings of this definition get a quality index from 0 to 100. Leave it off for
                definitions that only monitor (greenhouses, field nodes): the index and its
                parameters are hidden everywhere.
              </p>
            </div>
          </section>

          <section class="card bg-base-200 border border-base-300">
            <div class="card-body space-y-3">
              <div>
                <h2 class="card-title text-base">Sensor ranges</h2>
                <p class="text-xs text-base-content/60">
                  Type must match the sensor <span class="font-mono">type</span>
                  configured on the node. Pick a suggestion or write a new one.
                </p>
              </div>
              <datalist id="recipe-sensor-types">
                <option :for={type <- @sensor_types} value={type} />
              </datalist>

              <.inputs_for :let={range} field={@form[:property_ranges]}>
                <div
                  id={"range-#{range.index}"}
                  class="bg-base-100 border border-base-300 rounded-box p-4 space-y-3"
                >
                  <.input field={range[:id]} type="hidden" />
                  <div class="flex flex-col md:flex-row gap-3 md:items-end">
                    <div class="w-full">
                      <.input
                        field={range[:sensor_type]}
                        type="text"
                        label="Sensor type"
                        list="recipe-sensor-types"
                        placeholder="e.g. ph"
                        autocomplete="off"
                        class="input input-bordered w-full font-mono"
                      />
                    </div>
                    <div class="w-full">
                      <.input
                        field={range[:min_value]}
                        type="number"
                        step="any"
                        label="Min"
                        placeholder="0.0"
                      />
                    </div>
                    <div class="w-full">
                      <.input
                        field={range[:max_value]}
                        type="number"
                        step="any"
                        label="Max"
                        placeholder="100.0"
                      />
                    </div>
                    <button
                      id={"remove-range-#{range.index}"}
                      type="button"
                      class="btn btn-ghost btn-square btn-sm text-error md:mb-2"
                      phx-click="remove_range"
                      phx-value-index={range.index}
                      aria-label="Remove range"
                    >
                      <.icon name="hero-trash" class="w-4 h-4" />
                    </button>
                  </div>

                  <%!-- Kept in the form while hidden so switching quality off and on keeps the values --%>
                  <div
                    id={"quality-params-#{range.index}"}
                    class={[
                      "grid grid-cols-2 md:grid-cols-4 gap-3 border-t border-dashed border-base-300 pt-3",
                      not @quality? && "hidden"
                    ]}
                  >
                    <div class="col-span-2 md:col-span-1">
                      <.input
                        field={range[:curve]}
                        type="select"
                        label="Quality curve"
                        options={@curve_options}
                      />
                    </div>
                    <.input
                      field={range[:k1]}
                      type="number"
                      step="any"
                      label={if bell?(range), do: "k1 (rising)", else: "k (steepness)"}
                      placeholder="default"
                    />
                    <%= if bell?(range) do %>
                      <.input
                        field={range[:k2]}
                        type="number"
                        step="any"
                        label="k2 (falling)"
                        placeholder="default"
                      />
                    <% else %>
                      <div></div>
                    <% end %>
                    <.input
                      field={range[:weight]}
                      type="number"
                      step="any"
                      min="0"
                      label="Weight in the index"
                      placeholder="1"
                    />
                  </div>
                </div>
              </.inputs_for>

              <p :if={@quality?} id="quality-help" class="text-xs text-base-content/60">
                Each property gives a subindex from 0 to 1 with its curve (about 0.5 at a limit;
                <span class="font-mono">k</span>
                sets how fast it drops past it) and the index is the
                weighted mean, 0–100. Weights are relative (0.25/0.35/… or 1/1/… both work); 0 leaves
                the property out. Known types (ph, ec, orp, temperature) get starting values from the
                literature.
              </p>

              <div>
                <button
                  id="btn-add-range"
                  type="button"
                  class="btn btn-outline btn-sm"
                  phx-click="add_range"
                >
                  <.icon name="hero-plus" class="w-4 h-4" /> Add sensor range
                </button>
              </div>
            </div>
          </section>

          <div class="flex justify-end gap-2">
            <.link navigate={~p"/recipes"} class="btn btn-ghost">Cancel</.link>
            <button
              id="btn-save-recipe"
              type="submit"
              class="btn btn-primary"
              phx-disable-with="Saving…"
            >
              Save definition
            </button>
          </div>
        </.form>
      </div>
    </LiveMetricsWeb.Layouts.app>
    """
  end
end
