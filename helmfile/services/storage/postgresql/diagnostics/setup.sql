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
END $$;
GRANT query_history_reader TO query_history_dbeaver;
GRANT CONNECT ON DATABASE ampere_db TO query_history_dbeaver;
CREATE EXTENSION IF NOT EXISTS pg_stat_statements;
GRANT pg_read_all_stats TO query_history_owner;
CREATE SCHEMA IF NOT EXISTS monitoring AUTHORIZATION query_history_owner;
SET LOCAL ROLE query_history_owner;
REVOKE ALL ON SCHEMA monitoring FROM PUBLIC;
GRANT USAGE ON SCHEMA monitoring TO query_history_reader;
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
  WHERE s.dbid = (SELECT oid FROM pg_database WHERE datname=current_database());
$body$;
REVOKE ALL ON FUNCTION monitoring.current_query_statistics() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION monitoring.current_query_statistics() TO query_history_reader;
CREATE OR REPLACE VIEW monitoring.query_statistics AS SELECT * FROM monitoring.current_query_statistics();
GRANT SELECT ON monitoring.query_statistics TO query_history_reader;
COMMIT;
