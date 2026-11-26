# Deletes what board_sync.mjs stored for its test sensor on the real board: the readings and
# the sensor row of `sensor_id` of the node with `mac`. The node's sync state is kept: it must
# match what the board already released.
#
# Run from the project root: mix run --no-start e2e/board_cleanup.exs <mac> <sensor_id>
Logger.configure(level: :warning)
Application.ensure_all_started(:postgrex)
Application.ensure_all_started(:ecto_sql)
{:ok, _} = LiveMetrics.Repo.start_link()

alias LiveMetrics.Repo

[mac, sensor_id] = System.argv()
sensor_id = String.to_integer(sensor_id)

%{rows: ids} =
  Repo.query!(
    "SELECT s.id FROM sensors s JOIN nodes n ON n.id = s.node_id WHERE n.mac = $1 AND s.node_sensor_id = $2",
    [mac, sensor_id]
  )

ids = List.flatten(ids)

%{num_rows: readings} =
  Repo.query!("DELETE FROM sensor_readings WHERE sensor_id = ANY($1)", [ids])

%{num_rows: sensors} = Repo.query!("DELETE FROM sensors WHERE id = ANY($1)", [ids])

IO.puts("board cleanup: #{readings} readings, #{sensors} sensors (#{mac}, sensor #{sensor_id})")
