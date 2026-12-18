-- Phase 2 only. Run as administrator in ampere_db after version acceptance.
\set ON_ERROR_STOP on
BEGIN;
DO $$
BEGIN
  IF current_database() <> 'ampere_db' OR current_setting('server_version_num')::int / 10000 <> 18 THEN
    RAISE EXCEPTION 'Expected ampere_db on PostgreSQL 18';
  END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname='query_history_owner') THEN
    CREATE ROLE query_history_owner NOLOGIN;
  END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname='query_history_reader') THEN
    CREATE ROLE query_history_reader NOLOGIN;
  END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname='query_history_dbeaver') THEN
    CREATE ROLE query_history_dbeaver LOGIN;
  END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname='query_history_importer') THEN
    CREATE ROLE query_history_importer LOGIN;
  END IF;
END $$;
GRANT query_history_reader TO query_history_dbeaver;
GRANT CONNECT ON DATABASE ampere_db TO query_history_importer, query_history_dbeaver;
ALTER ROLE query_history_importer IN DATABASE ampere_db SET log_min_duration_statement = -1;
CREATE EXTENSION IF NOT EXISTS pg_stat_statements;
GRANT pg_read_all_stats TO query_history_owner;
CREATE SCHEMA IF NOT EXISTS monitoring AUTHORIZATION query_history_owner;
SET LOCAL ROLE query_history_owner;
REVOKE ALL ON SCHEMA monitoring FROM PUBLIC;
GRANT USAGE ON SCHEMA monitoring TO query_history_reader, query_history_importer;
CREATE UNLOGGED TABLE IF NOT EXISTS monitoring.query_history (
    executed_at timestamptz NOT NULL,
    username text NOT NULL,
    database_name text NOT NULL CHECK (database_name = 'ampere_db'),
    application_name text,
    client_address text,
    duration_ms double precision NOT NULL,
    query_text text NOT NULL,
    session_id text NOT NULL,
    line_num bigint NOT NULL,
    PRIMARY KEY (session_id, line_num)
);
CREATE INDEX IF NOT EXISTS query_history_time_idx ON monitoring.query_history (executed_at DESC);
CREATE INDEX IF NOT EXISTS query_history_user_time_idx ON monitoring.query_history (username, executed_at DESC);
CREATE TABLE IF NOT EXISTS monitoring.import_state (
    file_id text PRIMARY KEY, byte_offset bigint NOT NULL, updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS monitoring.import_health (
    singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
    last_success timestamptz, last_cleanup timestamptz, failures bigint NOT NULL DEFAULT 0,
    newest_record timestamptz, gap_detected_at timestamptz, gap_start timestamptz,
    earliest_record timestamptz, gap_end timestamptz, paused_at timestamptz,
    rejected_records bigint NOT NULL DEFAULT 0
);
INSERT INTO monitoring.import_health DEFAULT VALUES ON CONFLICT DO NOTHING;
CREATE OR REPLACE VIEW monitoring.history_status AS
SELECT last_success,last_cleanup,failures,newest_record,gap_detected_at,gap_start,
       (SELECT min(executed_at) FROM monitoring.query_history) AS earliest_available,
       pg_total_relation_size('monitoring.query_history') AS history_bytes,
       gap_end,paused_at,rejected_records
FROM monitoring.import_health;
GRANT SELECT ON monitoring.query_history, monitoring.history_status TO query_history_reader;
GRANT INSERT ON monitoring.query_history TO query_history_importer;
GRANT SELECT (executed_at,session_id,line_num) ON monitoring.query_history TO query_history_importer;
GRANT SELECT, INSERT, UPDATE, DELETE ON monitoring.import_state TO query_history_importer;
GRANT SELECT ON monitoring.import_health TO query_history_importer;
GRANT UPDATE (last_success, failures, newest_record, earliest_record,
              gap_detected_at, gap_start, gap_end, rejected_records)
    ON monitoring.import_health TO query_history_importer;
CREATE OR REPLACE FUNCTION monitoring.expire_history() RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE affected bigint;
BEGIN
  DELETE FROM monitoring.query_history
  WHERE (session_id,line_num) IN (
    SELECT session_id,line_num FROM monitoring.query_history
    WHERE executed_at < now()-interval '30 days' ORDER BY executed_at LIMIT 10000
  );
  GET DIAGNOSTICS affected = ROW_COUNT;
  UPDATE monitoring.import_health SET last_cleanup=clock_timestamp(),
    earliest_record=(SELECT min(executed_at) FROM monitoring.query_history);
  RETURN affected;
END $$;
REVOKE ALL ON FUNCTION monitoring.expire_history() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION monitoring.expire_history() TO query_history_importer;
RESET ROLE;
COMMIT;
-- Execute the statistics read with the NOLOGIN owner's pg_read_all_stats
-- privileges. Return only the current database and suppress utility SQL,
-- quoted material and comments, which can contain secrets even after normalization.
BEGIN;
SET LOCAL ROLE query_history_owner;
CREATE OR REPLACE FUNCTION monitoring.current_query_statistics()
RETURNS TABLE(username name, queryid bigint, normalized_query text, calls bigint,
  total_exec_time double precision, mean_exec_time double precision, rows bigint,
  shared_blks_read bigint, temp_blks_read bigint, temp_blks_written bigint,
  wal_records bigint, wal_fpi bigint, wal_bytes numeric, stats_since timestamptz,
  stats_reset timestamptz, toplevel boolean)
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $body$
  SELECT pg_get_userbyid(s.userid), s.queryid,
    CASE WHEN s.query ~* '^\s*(select|insert|update|delete|with|merge)\M'
              AND s.query !~ $re$['"]|--|/\*|\$[[:alpha:]_]*\$$re$
         THEN s.query ELSE '[redacted]' END,
    s.calls, s.total_exec_time, s.mean_exec_time, s.rows, s.shared_blks_read,
    s.temp_blks_read, s.temp_blks_written, s.wal_records, s.wal_fpi, s.wal_bytes,
    s.stats_since, info.stats_reset, s.toplevel
  FROM public.pg_stat_statements s CROSS JOIN public.pg_stat_statements_info info
  WHERE s.dbid = (SELECT oid FROM pg_database WHERE datname=current_database())
    AND s.userid <> 'query_history_importer'::regrole;
$body$;
REVOKE ALL ON FUNCTION monitoring.current_query_statistics() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION monitoring.current_query_statistics() TO query_history_reader;
CREATE OR REPLACE VIEW monitoring.query_statistics AS SELECT * FROM monitoring.current_query_statistics();
GRANT SELECT ON monitoring.query_statistics TO query_history_reader;
COMMIT;
GRANT EXECUTE ON FUNCTION pg_catalog.pg_current_logfile(text) TO query_history_owner;
BEGIN;
SET LOCAL ROLE query_history_owner;
CREATE OR REPLACE FUNCTION monitoring.active_log() RETURNS text
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog
AS $$ SELECT pg_current_logfile('jsonlog') $$;
REVOKE ALL ON FUNCTION monitoring.active_log() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION monitoring.active_log() TO query_history_importer;
COMMIT;

BEGIN;
-- Only the fixed database and fixed setting can be changed. The importer
-- cannot re-enable full collection or change other database parameters.
CREATE OR REPLACE FUNCTION monitoring.check_log_budget() RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
  IF EXISTS (SELECT FROM monitoring.import_health WHERE paused_at IS NULL
              AND (last_success < now()-interval '5 minutes'
                   OR pg_total_relation_size('monitoring.query_history') >= 10737418240
                   OR CASE WHEN current_setting('logging_collector')='on' THEN
                     (SELECT sum(size) FROM pg_ls_logdir()) >= 4563402752 ELSE false END)) THEN
    ALTER DATABASE ampere_db RESET log_min_duration_statement;
    UPDATE monitoring.import_health SET paused_at=now();
  END IF;
END $$;
REVOKE ALL ON FUNCTION monitoring.check_log_budget() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION monitoring.check_log_budget() TO query_history_importer;
COMMIT;
