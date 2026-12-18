-- Run as a PostgreSQL administrator in ampere_db before the CDC reset.
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$
BEGIN
  IF current_database() <> 'ampere_db'
    OR NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'ampere_user' AND rolcanlogin)
    OR NOT EXISTS (
      SELECT FROM pg_publication WHERE pubname = 'ampere_source_cdc' AND NOT puballtables
    )
  THEN
    RAISE EXCEPTION 'Expected the Ampere database, bootstrap login and scoped publication';
  END IF;
END $$;
ALTER PUBLICATION ampere_source_cdc OWNER TO ampere_user;
ALTER ROLE ampere_user REPLICATION;
COMMIT;
