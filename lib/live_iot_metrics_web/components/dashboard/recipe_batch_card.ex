defmodule LiveIotMetricsWeb.Dashboard.RecipeBatchCard do
  alias LiveMetrics.Models.RecipeBatch
  alias LiveMetricsWeb.Components.QualityComponents
  use LiveMetricsWeb, :html

  attr :recipe_batch, RecipeBatch, required: true, doc: "The recipe batch entry"

  def card(assigns) do
    batch = assigns.recipe_batch
    finished? = not is_nil(batch.ended_at)
    is_new = not finished? and DateTime.diff(DateTime.utc_now(), batch.started_at, :day) < 1
    date_format = "%Y-%m-%d"

    assigns =
      assigns
      |> assign(:finished?, finished?)
      |> assign(:spot?, RecipeBatch.spot?(batch))
      |> assign(:is_new, is_new)
      |> assign(:started_str, Calendar.strftime(batch.started_at, date_format))
      |> assign(:ended_str, finished? && Calendar.strftime(batch.ended_at, date_format))
      |> assign(:days, duration_days(batch))

    ~H"""
    <div
      id={"batch-card-#{@recipe_batch.id}"}
      class={[
        "card w-full bg-base-100 card-md shadow-sm border transition-shadow hover:shadow-md",
        if(@finished?, do: "border-base-300", else: "border-base-200")
      ]}
    >
      <div class="card-body space-y-3">
        <div class="flex items-start justify-between gap-2">
          <h2 class="card-title text-primary leading-tight">{@recipe_batch.name}</h2>
          <div class="flex flex-col items-end gap-1 shrink-0">
            <%= if @finished? do %>
              <span
                id={"batch-status-#{@recipe_batch.id}"}
                class="badge badge-neutral badge-sm gap-1"
              >
                <.icon name="hero-check-circle-mini" class="w-3.5 h-3.5" /> Finished
              </span>
            <% else %>
              <span
                id={"batch-status-#{@recipe_batch.id}"}
                class="badge badge-success badge-sm gap-1 text-white"
              >
                <span class="inline-block w-1.5 h-1.5 rounded-full bg-white animate-pulse"></span>
                Active
              </span>
            <% end %>
            <span
              :if={@spot?}
              id={"batch-kind-#{@recipe_batch.id}"}
              class="badge badge-info badge-soft badge-sm gap-1"
            >
              <.icon name="hero-beaker-mini" class="w-3.5 h-3.5" /> Spot check
            </span>
            <span :if={@is_new} class="badge badge-secondary badge-sm">New</span>
          </div>
        </div>

        <h3 class="text-secondary">{@recipe_batch.recipe.name}</h3>

        <div class="text-xs bg-base-200 p-3 rounded-box space-y-1 font-mono text-base-content/80">
          <div class="flex justify-between">
            <span class="font-bold text-base-content/60">Started:</span>
            <span>{@started_str}</span>
          </div>
          <div :if={@finished?} class="flex justify-between">
            <span class="font-bold text-base-content/60">Ended:</span>
            <span>{@ended_str}</span>
          </div>
          <div class="flex justify-between">
            <span class="font-bold text-base-content/60">Duration:</span>
            <span>{@days} day(s)</span>
          </div>
        </div>

        <div
          :if={@finished? and @recipe_batch.recipe.quality_enabled}
          class="flex items-center justify-between"
        >
          <span class="text-[11px] font-bold text-base-content/50 uppercase">
            {if @spot?, do: "Measured quality", else: "Final quality"}
          </span>
          <QualityComponents.quality_badge
            id={"batch-quality-#{@recipe_batch.id}"}
            index={@recipe_batch.quality_index}
          />
        </div>

        <div class="space-y-1">
          <span class="text-[11px] font-bold text-base-content/50 uppercase block">
            {if @finished?, do: "Tracked sensors", else: "Active sensors"}
          </span>
          <div class="grid grid-cols-3 gap-1">
            <%= for batch_sensor <- @recipe_batch.batch_sensors, batch_sensor.sensor do %>
              <div class={[
                "badge badge-outline text-[10px] w-full truncate justify-center",
                if(@finished?, do: "badge-neutral", else: "badge-primary")
              ]}>
                {batch_sensor.sensor.sensor_type}
              </div>
            <% end %>
          </div>
        </div>

        <div class="justify-end card-actions pt-2">
          <.link
            id={"open-batch-#{@recipe_batch.id}"}
            class={["btn btn-sm", if(@finished?, do: "btn-outline", else: "btn-primary")]}
            navigate={
              if(@spot? and not @finished?,
                do: ~p"/quality-check/#{@recipe_batch.id}",
                else: ~p"/recipe-batch/#{@recipe_batch.id}"
              )
            }
          >
            <%= if @finished? do %>
              <.icon name="hero-chart-bar-mini" class="w-4 h-4" /> View history
            <% else %>
              Open reading
            <% end %>
          </.link>
        </div>
      </div>
    </div>
    """
  end

  defp duration_days(batch) do
    to = batch.ended_at || DateTime.utc_now()
    max(DateTime.diff(to, batch.started_at, :day), 0)
  end
end
