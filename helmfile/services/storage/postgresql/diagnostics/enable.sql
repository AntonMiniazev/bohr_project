-- Run after setup.sql, credential provisioning and successful collector rollout.
\set ON_ERROR_STOP on
BEGIN;
DO $$
BEGIN
  IF current_database() <> 'ampere_db' OR current_setting('logging_collector') <> 'on'
     OR current_setting('log_destination') <> 'jsonlog'
     OR current_setting('log_parameter_max_length') <> '0'
     OR current_setting('log_parameter_max_length_on_error') <> '0'
     OR NOT EXISTS (SELECT FROM monitoring.import_health
                    WHERE last_success > now()-interval '1 minute'
                      AND last_cleanup > now()-interval '1 hour')
     OR (SELECT coalesce(sum(size),0) FROM pg_ls_logdir()) >= 3758096384
     OR pg_total_relation_size('monitoring.query_history') >= 10737418240 THEN
    RAISE EXCEPTION 'History readiness or storage check failed';
  END IF;
END $$;
ALTER DATABASE ampere_db SET log_min_duration_statement = 0;
UPDATE monitoring.import_health SET paused_at=NULL;
COMMIT;
