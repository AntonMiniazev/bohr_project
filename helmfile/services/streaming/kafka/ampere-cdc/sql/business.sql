-- Run with psql as the database administrator before enabling capture.
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$
BEGIN
  IF current_database() <> 'ampere_db' OR NOT EXISTS (
    SELECT FROM pg_roles WHERE rolname = 'ampere_cdc' AND rolreplication AND rolcanlogin
  ) THEN
    RAISE EXCEPTION 'Expected ampere_db and the managed replication login';
  END IF;
  IF NOT EXISTS (SELECT FROM pg_publication WHERE pubname = 'ampere_source_cdc') THEN
    CREATE PUBLICATION ampere_source_cdc;
  END IF;
END $$;
GRANT USAGE ON SCHEMA ampere_source TO ampere_cdc;
GRANT SELECT ON ampere_source.orders,
  ampere_source.order_product,
  ampere_source.order_status_history,
  ampere_source.payments,
  ampere_source.delivery_tracking,
  ampere_source.products,
  ampere_source.costing,
  ampere_source.clients,
  ampere_source.delivery_resource TO ampere_cdc;
ALTER TABLE ampere_source.orders REPLICA IDENTITY FULL;
ALTER TABLE ampere_source.order_product REPLICA IDENTITY FULL;
ALTER TABLE ampere_source.order_status_history REPLICA IDENTITY FULL;
ALTER TABLE ampere_source.payments REPLICA IDENTITY FULL;
ALTER TABLE ampere_source.delivery_tracking REPLICA IDENTITY FULL;
ALTER TABLE ampere_source.products REPLICA IDENTITY FULL;
ALTER TABLE ampere_source.costing REPLICA IDENTITY FULL;
ALTER TABLE ampere_source.clients REPLICA IDENTITY FULL;
ALTER TABLE ampere_source.delivery_resource REPLICA IDENTITY FULL;  
ALTER PUBLICATION ampere_source_cdc SET TABLE ampere_source.orders,
  ampere_source.order_product,
  ampere_source.order_status_history,
  ampere_source.payments,
  ampere_source.delivery_tracking,
  ampere_source.products,
  ampere_source.costing,
  ampere_source.clients,
  ampere_source.delivery_resource;
COMMIT;
