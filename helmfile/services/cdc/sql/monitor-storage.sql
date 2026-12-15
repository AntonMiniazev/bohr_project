-- Run in ampere_db after monitor.sql and before updating the exporter.
\set ON_ERROR_STOP on
BEGIN;
DO $$
BEGIN
  IF current_database() <> 'ampere_db' THEN
    RAISE EXCEPTION 'Expected ampere_db';
  END IF;
END $$;
ALTER ROLE ampere_cdc_monitor IN DATABASE ampere_db SET log_min_duration_statement = -1;
-- Expose only an aggregate. The exporter cannot list WAL files.
CREATE SCHEMA IF NOT EXISTS cdc_metrics AUTHORIZATION CURRENT_USER;
REVOKE ALL ON SCHEMA cdc_metrics FROM PUBLIC;
CREATE OR REPLACE FUNCTION cdc_metrics.wal_bytes() RETURNS bigint
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog
AS $$ SELECT coalesce(sum(size),0)::bigint FROM pg_catalog.pg_ls_waldir() $$;
REVOKE ALL ON FUNCTION cdc_metrics.wal_bytes() FROM PUBLIC;
GRANT USAGE ON SCHEMA cdc_metrics TO ampere_cdc_monitor;
GRANT EXECUTE ON FUNCTION cdc_metrics.wal_bytes() TO ampere_cdc_monitor;
COMMIT;
