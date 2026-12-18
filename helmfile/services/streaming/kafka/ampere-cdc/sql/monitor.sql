-- Supply a SCRAM verifier for the Key Vault secret ampere-cdc-monitor-password.
-- Never pass the plaintext password on the psql command line.
\set ON_ERROR_STOP on
\getenv verifier AMPERE_CDC_MONITOR_SCRAM
BEGIN;
DO $$
BEGIN
  IF current_database() <> 'ampere_db' THEN
    RAISE EXCEPTION 'Expected ampere_db';
  END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'ampere_cdc_monitor') THEN
    CREATE ROLE ampere_cdc_monitor LOGIN;
  END IF;
END $$;
ALTER ROLE ampere_cdc_monitor PASSWORD :'verifier';
GRANT CONNECT ON DATABASE ampere_db TO ampere_cdc_monitor;
COMMIT;
