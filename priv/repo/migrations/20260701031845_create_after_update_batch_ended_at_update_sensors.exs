defmodule LiveMetrics.Repo.Migrations.CreateAfterUpdateBatchEndedAtUpdateSensors do
  use Ecto.Migration

  # Finishing a batch (setting recipe_batch.ended_at) ends the tracking of its sensors
  def change do
    execute(
      """
      CREATE OR REPLACE FUNCTION after_update_batch_ended_at_update_sensors()
      RETURNS TRIGGER
      LANGUAGE plpgsql
      AS $$
      BEGIN
        IF OLD.ended_at IS DISTINCT FROM NEW.ended_at THEN
          UPDATE batch_sensors
          SET ended_at = NEW.ended_at
          WHERE recipe_batch_id = NEW.id AND ended_at IS NULL;
        END IF;
        RETURN NEW;
      END;
      $$;
      """,
      "DROP FUNCTION IF EXISTS after_update_batch_ended_at_update_sensors CASCADE"
    )

    execute(
      """
      CREATE OR REPLACE TRIGGER trg_after_update_batch_ended_at_update_sensors
      AFTER UPDATE OF ended_at ON recipe_batch
      FOR EACH ROW
      EXECUTE FUNCTION after_update_batch_ended_at_update_sensors();
      """,
      "DROP TRIGGER IF EXISTS trg_after_update_batch_ended_at_update_sensors ON recipe_batch"
    )
  end
end
