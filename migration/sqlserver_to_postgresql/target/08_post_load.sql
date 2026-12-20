\set ON_ERROR_STOP on

CREATE SCHEMA IF NOT EXISTS src;
DROP FOREIGN TABLE IF EXISTS src.sys_sequences;
CREATE FOREIGN TABLE src.sys_sequences (
    schema_name     varchar(128),
    sequence_name   varchar(128),
    last_used_value bigint
) SERVER mssql_source OPTIONS (query 'SELECT lower(SCHEMA_NAME(schema_id) COLLATE Latin1_General_100_CI_AS) AS [schema_name], lower(name COLLATE Latin1_General_100_CI_AS) AS [sequence_name], CAST(last_used_value AS bigint) AS [last_used_value] FROM sys.sequences');

SELECT s.schema_name, s.sequence_name, s.last_used_value,
       CASE WHEN s.last_used_value IS NULL THEN NULL
            ELSE setval(format('%I.%I', s.schema_name, s.sequence_name), s.last_used_value) END AS set_to
  FROM src.sys_sequences s
  JOIN pg_sequences p ON p.schemaname = s.schema_name AND p.sequencename = s.sequence_name
 ORDER BY 1, 2;

DROP FOREIGN TABLE IF EXISTS src.sys_identity_columns;
CREATE FOREIGN TABLE src.sys_identity_columns (
    schema_name varchar(128),
    table_name  varchar(128),
    column_name varchar(128),
    last_value  bigint
) SERVER mssql_source OPTIONS (query 'SELECT lower(OBJECT_SCHEMA_NAME(object_id) COLLATE Latin1_General_100_CI_AS) AS [schema_name], lower(OBJECT_NAME(object_id) COLLATE Latin1_General_100_CI_AS) AS [table_name], lower(name COLLATE Latin1_General_100_CI_AS) AS [column_name], CAST(last_value AS bigint) AS [last_value] FROM sys.identity_columns WHERE OBJECTPROPERTY(object_id, ''IsUserTable'') = 1');

SELECT n.nspname AS schema_name, c.relname AS table_name, a.attname AS column_name, s.last_value,
       CASE WHEN s.last_value IS NULL THEN NULL
            ELSE setval(pg_get_serial_sequence(format('%I.%I', n.nspname, c.relname), a.attname), s.last_value) END AS set_to
  FROM pg_attribute a
  JOIN pg_class c     ON c.oid = a.attrelid
  JOIN pg_namespace n ON n.oid = c.relnamespace
  LEFT JOIN src.sys_identity_columns s
         ON s.schema_name = n.nspname AND s.table_name = c.relname AND s.column_name = a.attname
 WHERE n.nspname IN ('sales', 'inventory', 'hr', 'dbo')
   AND a.attidentity IN ('a', 'd')
   AND c.relkind = 'r'
 ORDER BY 1, 2;

DO $$
DECLARE
    r record;
BEGIN
    FOR r IN SELECT n.nspname, c.relname FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
              WHERE n.nspname IN ('sales', 'inventory', 'hr', 'dbo') AND c.relkind IN ('r', 'm')
    LOOP
        EXECUTE format('ANALYZE %I.%I', r.nspname, r.relname);
    END LOOP;
END;
$$;
