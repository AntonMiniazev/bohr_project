-- Run in ampere_db after the generation commits. Repeat until the slot
-- confirms the target LSN. Check Connect offsets and Kafka markers separately.
\set ON_ERROR_STOP on
\if :{?target_lsn}
\else
SELECT pg_current_wal_lsn() AS target_lsn \gset
\endif
\echo Target WAL position :target_lsn
SELECT slot_name, active, wal_status, restart_lsn, confirmed_flush_lsn,
       pg_size_pretty(safe_wal_size) AS remaining,
       confirmed_flush_lsn >= :'target_lsn'::pg_lsn AS confirmed
FROM pg_replication_slots
WHERE slot_name = 'ampere_source_cdc' AND database = current_database();
SELECT schemaname, tablename,
       has_table_privilege('ampere_cdc', format('%I.%I', schemaname, tablename), 'SELECT') AS readable
FROM pg_publication_tables WHERE pubname = 'ampere_source_cdc'
ORDER BY tablename;
