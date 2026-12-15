-- Run as the database administrator in ampere_db. Only compare snapshots
-- while all writers are frozen. Output contains metadata and counts only.
\set ON_ERROR_STOP on
\set QUIET 1
\pset format unaligned
\pset tuples_only on
BEGIN TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY;
SELECT format('SELECT %L AS relation,count(*) AS records FROM %I.%I',schemaname||'.'||tablename,schemaname,tablename)
FROM pg_tables WHERE schemaname IN ('source','ampere_source','pipeline') ORDER BY 1 \gexec
SELECT 'publication',pubname,schemaname,tablename FROM pg_publication_tables ORDER BY 1,2,3,4;
SELECT 'grant',grantee,table_schema,table_name,string_agg(privilege_type,',' ORDER BY privilege_type) FROM information_schema.role_table_grants WHERE table_schema IN ('source','ampere_source','pipeline','ampere_cdc') GROUP BY 2,3,4 ORDER BY 2,3,4;
SELECT 'role',rolname,rolcanlogin,rolreplication,rolsuper FROM pg_roles WHERE rolname NOT LIKE 'pg_%' ORDER BY 2;
SELECT 'database',datname,pg_get_userbyid(datdba),datcollate,datctype,coalesce(datacl,acldefault('d',datdba)) FROM pg_database WHERE NOT datistemplate ORDER BY 2;
SELECT 'schema',nspname,pg_get_userbyid(nspowner),nspacl FROM pg_namespace
WHERE nspname !~ '^pg_' AND nspname <> 'information_schema' ORDER BY 2;
SELECT 'objects',n.nspname,c.relname,c.relkind,pg_get_userbyid(c.relowner),c.relacl
FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname !~ '^pg_' AND n.nspname <> 'information_schema'
ORDER BY 2,3,4;
SELECT 'sequence',schemaname,sequencename,last_value FROM pg_sequences ORDER BY 2,3;
SELECT 'invalid',count(*) FROM pg_index WHERE NOT indisvalid;
SELECT 'dataset',dataset_id FROM ampere_source.datasets ORDER BY 2;
COMMIT;
\connect airflow_db
SELECT 'alembic',version_num FROM alembic_version;
SELECT 'airflow',count(*) FROM dag_run;
\connect lakekeeper_db
SELECT 'lakekeeper',count(*) FROM pg_tables WHERE schemaname='public';
SELECT 'extension',extname FROM pg_extension ORDER BY 2;
