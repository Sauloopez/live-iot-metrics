defmodule LiveMetrics.Metrics.Processor do
  @moduledoc """
  Single entry point to store sensor readings and announce them to the open views.

  Readings are stored with the `insert_reading_in_batch` database function, which registers
  the node and its sensors when needed, skips inactive sensors and returns the readings it
  stored. The recent ones (within `@live_window`, the widest range of a live chart) are
  broadcast on the `"sensor_readings"` PubSub topic as one `{:new_readings, [%SensorReading{}]}`
  message per batch. Older readings, such as most of a synchronization of stored
  measurements, are stored but not broadcast: no live chart would show them.

  Each entry is a map with `mac`, `sensor_id` (the sensor number on the node), `sensor_type`,
  `precision`, `value` and `reading_time`.
  """
  require Logger

  alias LiveMetrics.Models.SensorReading
  alias LiveMetrics.Repo

  @topic "sensor_readings"
  # Widest range of a live chart (SensorLiveChart, :last_hour)
  @live_window "1 hour"
  @insert_sql """
  SELECT * FROM insert_reading_in_batch($1)
  WHERE reading_time >= now() - interval '#{@live_window}'
  """

  @doc "Subscribes the caller to `{:new_readings, readings}` messages."
  def subscribe, do: Phoenix.PubSub.subscribe(LiveMetrics.PubSub, @topic)

  @doc "Stores a batch and broadcasts its recent readings (CoAP `/metrics`)."
  @spec process_batch([map()]) :: {:ok, [%SensorReading{}]} | {:error, term()}
  def process_batch(entries) do
    case insert(entries) do
      {:ok, readings} ->
        Logger.info("Stored a batch of #{length(entries)} readings")
        broadcast(readings)
        {:ok, readings}

      {:error, reason} = error ->
        Logger.error("Error inserting batch into Postgres: #{inspect(reason)}")
        error
    end
  end

  @doc """
  Stores a batch without broadcasting it and returns its recent readings. Meant for callers
  inside a transaction, which broadcast with `broadcast/1` once it commits so no view shows a
  reading that is rolled back.
  """
  @spec insert([map()]) :: {:ok, [%SensorReading{}]} | {:error, term()}
  def insert([]), do: {:ok, []}

  def insert(entries) do
    with {:ok, result} <- Repo.query(@insert_sql, [entries]), do: {:ok, load(result)}
  end

  @doc "Raising version of `insert/1`, so a failure rolls back the surrounding transaction."
  @spec insert!([map()]) :: [%SensorReading{}]
  def insert!([]), do: []
  def insert!(entries), do: @insert_sql |> Repo.query!([entries]) |> load()

  @doc "Announces readings returned by `insert/1` to the subscribed views."
  @spec broadcast([%SensorReading{}]) :: :ok
  def broadcast([]), do: :ok

  def broadcast(readings) do
    Phoenix.PubSub.broadcast(LiveMetrics.PubSub, @topic, {:new_readings, readings})
  end

  defp load(%{columns: columns, rows: rows}),
    do: Enum.map(rows, &Repo.load(SensorReading, {columns, &1}))
end
