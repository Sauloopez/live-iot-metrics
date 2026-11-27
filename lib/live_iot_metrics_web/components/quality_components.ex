defmodule LiveMetricsWeb.Components.QualityComponents do
  @moduledoc """
  Display helpers for the quality index of a batch (ICB, 0–100).

  The color bands (≥ 80 high, ≥ 60 medium, below low) only guide the eye; they are not
  part of the index and can be moved once the recipes are validated.
  """
  use LiveMetricsWeb, :html

  @high 80
  @medium 60

  @doc "Badge tone for an index value."
  def tone(index) when is_number(index) and index >= @high, do: :high
  def tone(index) when is_number(index) and index >= @medium, do: :medium
  def tone(index) when is_number(index), do: :low
  def tone(_index), do: :none

  def label(:high), do: "High"
  def label(:medium), do: "Medium"
  def label(:low), do: "Low"
  def label(:none), do: "No index"

  attr :id, :string, default: nil
  attr :index, :any, required: true, doc: "ICB value (0–100) or nil"
  attr :class, :any, default: nil

  def quality_badge(assigns) do
    assigns = assign(assigns, :tone, tone(assigns.index))

    ~H"""
    <span
      id={@id}
      title="Quality index of the biopreparation (ICB, 0–100)"
      class={[
        "badge badge-sm gap-1 font-semibold tabular-nums",
        @tone == :high && "badge-success",
        @tone == :medium && "badge-warning",
        @tone == :low && "badge-error",
        @tone == :none && "badge-ghost",
        @class
      ]}
    >
      <.icon name="hero-beaker-mini" class="w-3.5 h-3.5" />
      <%= if @tone == :none do %>
        No index
      <% else %>
        ICB {:erlang.float_to_binary(@index * 1.0, decimals: 1)}
      <% end %>
    </span>
    """
  end

  attr :id, :string, required: true
  attr :quality, :map, required: true, doc: "LiveMetrics.Quality.batch_history/2 :quality"
  attr :finished?, :boolean, required: true

  @doc "Quality index of a batch: value, subindices and evolution over time."
  def quality_card(assigns) do
    final = assigns.quality.final

    assigns =
      assigns
      |> assign(:final, final)
      |> assign(:tone, tone(final.index))
      |> assign(
        :points,
        assigns.quality.series
        |> Enum.filter(&is_number(&1.value))
        |> Enum.map(&%{time: DateTime.to_iso8601(&1.time), value: &1.value})
      )

    ~H"""
    <div id={@id} class="card bg-base-200 shadow-xl border border-base-300">
      <div class="card-body">
        <div class="flex items-center justify-between gap-2">
          <h2 class="card-title text-primary">
            <.icon name="hero-beaker" class="w-6 h-6" /> Biopreparation quality
          </h2>
          <span class="text-xs text-base-content/60">
            {if @finished?, do: "Final index", else: "Current index (latest measurements)"}
          </span>
        </div>
        <div class="divider mt-0 mb-2"></div>

        <%= if is_nil(@final.index) do %>
          <div id={"#{@id}-empty"} class="text-sm text-base-content/60 py-4">
            No measurements of the properties weighted in the definition yet. The index uses the
            properties with a weight above 0 (edit the reading definition to set them).
          </div>
        <% else %>
          <div class="grid grid-cols-1 lg:grid-cols-3 gap-6">
            <div class="flex flex-col items-center justify-center gap-2">
              <div
                class={[
                  "radial-progress text-3xl font-bold tabular-nums",
                  @tone == :high && "text-success",
                  @tone == :medium && "text-warning",
                  @tone == :low && "text-error"
                ]}
                style={"--value:#{round(@final.index)}; --size:9rem; --thickness:0.7rem;"}
                role="progressbar"
                aria-valuenow={@final.index}
                aria-valuemin="0"
                aria-valuemax="100"
              >
                <span id={"#{@id}-value"}>{format1(@final.index)}</span>
              </div>
              <span class={[
                "badge",
                @tone == :high && "badge-success",
                @tone == :medium && "badge-warning",
                @tone == :low && "badge-error"
              ]}>
                {label(@tone)} quality
              </span>
              <p
                :if={@final.missing != []}
                id={"#{@id}-partial"}
                class="text-xs text-warning text-center"
              >
                <.icon name="hero-exclamation-triangle-mini" class="w-3.5 h-3.5" />
                Partial: no measurements of {Enum.join(@final.missing, ", ")}
              </p>
            </div>

            <div class="lg:col-span-2 overflow-x-auto">
              <table id={"#{@id}-parts"} class="table table-sm">
                <thead>
                  <tr>
                    <th>Property</th>
                    <th class="text-right">Value</th>
                    <th>Subindex</th>
                    <th class="text-right">Weight</th>
                    <th class="text-right">Points</th>
                  </tr>
                </thead>
                <tbody>
                  <tr :for={part <- @final.parts} id={"#{@id}-part-#{part.sensor_type}"}>
                    <td class="font-mono">{part.sensor_type}</td>
                    <td class="font-mono text-right tabular-nums">{format2(part.value)}</td>
                    <td class="min-w-32">
                      <div class="flex items-center gap-2">
                        <progress
                          class={[
                            "progress w-20",
                            part.subindex >= 0.8 && "progress-success",
                            (part.subindex >= 0.6 and part.subindex < 0.8) && "progress-warning",
                            part.subindex < 0.6 && "progress-error"
                          ]}
                          value={round(part.subindex * 100)}
                          max="100"
                        >
                        </progress>
                        <span class="font-mono text-xs tabular-nums">{format2(part.subindex)}</span>
                      </div>
                    </td>
                    <td class="font-mono text-right tabular-nums">{round(part.share * 100)}%</td>
                    <td class="font-mono text-right tabular-nums">{format1(part.contribution)}</td>
                  </tr>
                </tbody>
              </table>
              <p class="text-[11px] text-base-content/50 mt-2">
                ICB = 100 · Σ wᵢ·Sᵢ / Σ wᵢ. Each subindex Sᵢ (0–1) comes from the sigmoid curve of
                the property in the reading definition.
              </p>
            </div>
          </div>

          <div :if={length(@points) > 1} class="viz-root mt-4">
            <span class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
              Index over time
            </span>
            <div class="relative bg-base-100 border border-base-300 rounded-box p-3 mt-2">
              <div
                id={"#{@id}-chart"}
                phx-hook="ChartHook"
                phx-update="ignore"
                data-chart-id={"#{@id}-chart"}
                data-label="ICB"
                data-history="true"
                data-readings={Jason.encode!(@points)}
                class="relative w-full h-56"
              >
              </div>
            </div>
          </div>
        <% end %>
      </div>
    </div>
    """
  end

  defp format1(value) when is_number(value), do: :erlang.float_to_binary(value * 1.0, decimals: 1)
  defp format2(value) when is_number(value), do: :erlang.float_to_binary(value * 1.0, decimals: 2)
end
