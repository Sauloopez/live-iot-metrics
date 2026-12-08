defmodule LiveMetrics.QualityCheck do
  @moduledoc """
  Spot quality checks of a stored biopreparation: a short batch (`kind: "spot"`) whose
  quality index comes from one stable window of readings (`LiveMetrics.Quality.Spot`).

  Flow: pick a definition that measures quality and the sensors to insert, `start/5` (drops
  the readings of those sensors that belong to no batch, so leftovers of earlier tests are
  not mixed in), watch the sensors settle, optionally `clear_readings/2` to measure again,
  then `LiveMetrics.Models.RecipeBatch.finish/2`.
  """

  alias LiveMetrics.Models.{AreaBatch, BatchSensor, RecipeBatch, SensorReading}
  alias LiveMetrics.Repo

  @doc """
  Starts a spot check in an area: deletes the readings of `sensors` that belong to no batch,
  then creates the batch tracking each sensor with the range of its type in the recipe.
  Sensors whose type has no range are skipped.

  Returns `{:ok, batch, deleted_readings}` or `{:error, reason}`.
  """
  def start(area_id, recipe, sensors, attrs \\ %{}, now \\ DateTime.utc_now()) do
    ranges = Map.new(recipe.property_ranges || [], &{&1.sensor_type, &1})
    tracked = Enum.filter(sensors, &Map.has_key?(ranges, &1.sensor_type))

    cond do
      not recipe.quality_enabled ->
        {:error, :quality_disabled}

      tracked == [] ->
        {:error, :no_sensors}

      true ->
        Repo.transaction(fn ->
          deleted = tracked |> Enum.map(& &1.id) |> SensorReading.delete_orphans()
          batch = create_batch!(area_id, recipe, attrs, now)
          create_batch_sensors!(batch, tracked, ranges, now)
          {batch, deleted}
        end)
        |> case do
          {:ok, {batch, deleted}} -> {:ok, batch, deleted}
          {:error, reason} -> {:error, reason}
        end
    end
  end

  @doc "Number of readings `start/5` would delete for these sensors."
  def orphan_count(sensors), do: sensors |> Enum.map(& &1.id) |> SensorReading.count_orphans()

  @doc """
  Deletes the readings of an active check (from its start up to `now`) so the probes are
  measured again from scratch. Returns the number of deleted readings.
  """
  def clear_readings(%RecipeBatch{ended_at: nil} = batch, now \\ DateTime.utc_now()) do
    batch.batch_sensors
    |> Enum.filter(&is_nil(&1.ended_at))
    |> Enum.map(& &1.sensor_id)
    |> SensorReading.delete_between(batch.started_at, now)
  end

  @doc "Default name of a check started at `now`."
  def default_name(now \\ DateTime.utc_now()),
    do: "Quality check " <> Calendar.strftime(now, "%Y-%m-%d %H:%M")

  defp create_batch!(area_id, recipe, attrs, now) do
    name =
      case attrs |> Map.get("name", "") |> to_string() |> String.trim() do
        "" -> default_name(now)
        name -> name
      end

    %RecipeBatch{kind: "spot", area_batch: %AreaBatch{area_id: area_id}}
    |> RecipeBatch.changeset(%{name: name, started_at: now, recipe_id: recipe.id})
    |> Repo.insert()
    |> case do
      {:ok, batch} -> batch
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  defp create_batch_sensors!(batch, sensors, ranges, now) do
    started_at = DateTime.truncate(now, :second)

    Enum.each(sensors, fn sensor ->
      range = ranges[sensor.sensor_type]

      case BatchSensor.create(%{
             recipe_batch_id: batch.id,
             sensor_id: sensor.id,
             min_value: range.min_value,
             max_value: range.max_value,
             started_at: started_at
           }) do
        {:ok, _batch_sensor} -> :ok
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
  end
end
