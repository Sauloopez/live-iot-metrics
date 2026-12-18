defmodule LiveMetrics.Repo.Migrations.CreateInsertReadingInBatch do
  use Ecto.Migration

  # Stores a batch of readings (LiveMetrics.Metrics.Processor is the only caller): registers
  # the node and its sensors when needed, skips the readings of inactive sensors and returns
  # the readings it stored, so the application broadcasts them to the open views.
  def change do
    execute(
      """
      CREATE FUNCTION insert_reading_in_batch(entries JSONB)
      RETURNS TABLE (sensor_id UUID, value DOUBLE PRECISION, reading_time TIMESTAMPTZ)
      LANGUAGE sql
      AS $$
        WITH typed_entries AS (
          SELECT * FROM jsonb_to_recordset(entries) AS x(
            mac TEXT,
            sensor_id INTEGER,
            sensor_type TEXT,
            precision DOUBLE PRECISION,
            value DOUBLE PRECISION,
            reading_time TIMESTAMPTZ
          )
        ), upserted_nodes AS (
          -- DO UPDATE (instead of DO NOTHING) so existing nodes are returned too
          INSERT INTO nodes (id, name, mac)
          SELECT gen_random_uuid(), e.mac, e.mac
          FROM (SELECT DISTINCT mac FROM typed_entries) e
          ON CONFLICT (mac) DO UPDATE SET updated_at = now()
          RETURNING id, mac, active
        ), upserted_sensors AS (
          -- One row per node sensor: a batch may hold several readings of the same sensor
          -- A sensor first reported by a deactivated node starts deactivated: its data is ignored
          INSERT INTO sensors (id, node_id, node_sensor_id, sensor_type, precision, active, inactivated_at)
          SELECT DISTINCT ON (n.id, e.sensor_id)
            gen_random_uuid(), n.id, e.sensor_id, e.sensor_type, e.precision,
            n.active, CASE WHEN n.active THEN NULL ELSE now() END
          FROM typed_entries e
          JOIN upserted_nodes n ON n.mac = e.mac
          ORDER BY n.id, e.sensor_id, e.reading_time DESC
          ON CONFLICT (node_id, node_sensor_id) DO UPDATE SET
            sensor_type = EXCLUDED.sensor_type,
            precision = EXCLUDED.precision,
            updated_at = now()
          RETURNING id, node_id, node_sensor_id, active
        )
        INSERT INTO sensor_readings (sensor_id, value, reading_time)
        SELECT s.id, e.value, e.reading_time
        FROM typed_entries e
        JOIN upserted_nodes n ON n.mac = e.mac
        JOIN upserted_sensors s ON s.node_id = n.id AND s.node_sensor_id = e.sensor_id
        WHERE s.active
        RETURNING sensor_readings.sensor_id, sensor_readings.value, sensor_readings.reading_time;
      $$
      """,
      "DROP FUNCTION IF EXISTS insert_reading_in_batch(JSONB)"
    )
  end
end
