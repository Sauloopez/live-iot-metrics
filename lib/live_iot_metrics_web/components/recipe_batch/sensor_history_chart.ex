defmodule LiveIotMetricsWeb.SensorHistoryChart do
  @moduledoc """
  Whole history of a tracked sensor in a finished batch: the average of every time bucket
  (`LiveMetrics.Quality.sensor_series/5`), a summary of the raw readings and a table with
  min / avg / max per bucket. Uses the same chart hook as the live chart, without live data.
  """
  use LiveMetricsWeb, :html

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :series, :list, required: true, doc: "[%{time, value, min, max, count}]"
  attr :stats, :map, required: true
  attr :range_min, :any, default: nil
  attr :range_max, :any, default: nil
  attr :bucket_seconds, :integer, required: true

  def history_chart(assigns) do
    assigns =
      assign(
        assigns,
        :points,
        Enum.map(assigns.series, &%{time: DateTime.to_iso8601(&1.time), value: &1.value})
      )

    ~H"""
    <div id={@id} class="chart-wrapper viz-root w-full space-y-2">
      <div class="flex items-center justify-between gap-2">
        <div class="flex items-center gap-2 text-base-content/60">
          <.icon name="hero-clock-mini" class="w-4 h-4" />
          <span class="text-xs font-semibold uppercase tracking-wide">
            Full history · {bucket_label(@bucket_seconds)} averages
          </span>
        </div>
        <span :if={@stats.count == 0} class="badge badge-ghost badge-sm">No data</span>
      </div>

      <div
        :if={@stats.count > 0}
        id={"#{@id}-stats"}
        class="grid grid-cols-2 sm:grid-cols-5 gap-2 text-center"
      >
        <.stat label="Readings" value={@stats.count} />
        <.stat label="Min" value={format(@stats.min)} />
        <.stat label="Average" value={format(@stats.avg)} />
        <.stat label="Max" value={format(@stats.max)} />
        <.stat
          :if={@stats.in_range_pct}
          label="In range"
          value={"#{@stats.in_range_pct}%"}
          tone={in_range_tone(@stats.in_range_pct)}
        />
      </div>

      <div class="relative bg-base-100 border border-base-300 rounded-box p-3">
        <div
          id={"#{@id}-canvas"}
          phx-hook="ChartHook"
          phx-update="ignore"
          data-chart-id={@id}
          data-label={@label}
          data-min={@range_min}
          data-max={@range_max}
          data-history="true"
          data-readings={Jason.encode!(@points)}
          class="relative w-full h-64"
        >
        </div>
        <div
          :if={@points == []}
          class="absolute inset-0 flex items-center justify-center text-sm text-base-content/40 pointer-events-none"
        >
          No measurements in this reading
        </div>
      </div>

      <details :if={@series != []} id={"#{@id}-table"} class="group">
        <summary class="cursor-pointer select-none text-xs text-base-content/60 hover:text-base-content transition-colors">
          View data ({length(@series)} intervals)
        </summary>
        <div class="mt-2 max-h-64 overflow-y-auto rounded-box border border-base-300">
          <table class="table table-xs table-pin-rows">
            <thead>
              <tr>
                <th>Interval start (UTC)</th>
                <th class="text-right">Min</th>
                <th class="text-right">Avg</th>
                <th class="text-right">Max</th>
                <th class="text-right">Readings</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={point <- Enum.reverse(@series)}>
                <td class="font-mono">{Calendar.strftime(point.time, "%Y-%m-%d %H:%M")}</td>
                <td class="font-mono text-right tabular-nums">{format(point.min)}</td>
                <td class={[
                  "font-mono text-right tabular-nums",
                  out_of_range?(point.value, @range_min, @range_max) && "text-error"
                ]}>
                  {format(point.value)}
                </td>
                <td class="font-mono text-right tabular-nums">{format(point.max)}</td>
                <td class="font-mono text-right tabular-nums">{point.count}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </details>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :value, :any, required: true
  attr :tone, :atom, default: nil

  defp stat(assigns) do
    ~H"""
    <div class="bg-base-100 border border-base-300 rounded-box px-2 py-1.5">
      <p class="text-[10px] uppercase tracking-wide text-base-content/50">{@label}</p>
      <p class={[
        "font-mono font-semibold tabular-nums",
        @tone == :good && "text-success",
        @tone == :warn && "text-warning",
        @tone == :bad && "text-error"
      ]}>
        {@value}
      </p>
    </div>
    """
  end

  defp in_range_tone(pct) when pct >= 90, do: :good
  defp in_range_tone(pct) when pct >= 70, do: :warn
  defp in_range_tone(_pct), do: :bad

  defp out_of_range?(value, min, max) when is_number(value) and is_number(min) and is_number(max),
    do: value < min or value > max

  defp out_of_range?(_value, _min, _max), do: false

  @doc false
  def bucket_label(seconds) when seconds < 3600, do: "#{div(seconds, 60)} min"
  def bucket_label(seconds) when rem(seconds, 3600) == 0, do: "#{div(seconds, 3600)} h"
  def bucket_label(seconds), do: "#{Float.round(seconds / 3600, 1)} h"

  defp format(value) when is_float(value), do: :erlang.float_to_binary(value, decimals: 2)
  defp format(nil), do: "–"
  defp format(value), do: to_string(value)
end
