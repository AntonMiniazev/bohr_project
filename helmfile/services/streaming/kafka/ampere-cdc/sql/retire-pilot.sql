-- One-time migration after verifying Connect, subscriptions and downstream consumers.
\set ON_ERROR_STOP on
DO $$
BEGIN
  IF current_database() <> 'ampere_db' OR EXISTS (
    SELECT FROM pg_subscription WHERE 'ampere_cdc' = ANY(subpublications)
  ) OR EXISTS (
    SELECT FROM pg_publication_tables WHERE pubname = 'ampere_cdc'
    AND (schemaname <> 'ampere_cdc' OR tablename NOT IN ('heartbeat', 'validation_events'))
  ) THEN
    RAISE EXCEPTION 'Unexpected database or pilot dependencies';
  END IF;
  IF EXISTS (SELECT FROM pg_replication_slots WHERE slot_name = 'ampere_cdc') THEN
    IF NOT EXISTS (SELECT FROM pg_replication_slots WHERE slot_name = 'ampere_cdc'
        AND database = current_database() AND plugin = 'pgoutput'
        AND NOT active AND wal_status = 'lost') THEN
      RAISE EXCEPTION 'Refusing to drop a usable, active or unrelated slot';
    END IF;
    PERFORM pg_drop_replication_slot('ampere_cdc');
  END IF;
END $$;
DROP PUBLICATION IF EXISTS ampere_cdc RESTRICT;
REVOKE SELECT ON ampere_cdc.validation_events FROM ampere_cdc;
REVOKE SELECT (id), UPDATE (refreshed_at) ON ampere_cdc.heartbeat FROM ampere_cdc;
