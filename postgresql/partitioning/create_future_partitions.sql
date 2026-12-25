WITH params AS (
    SELECT 'public.orders'::regclass   AS table_name,
           interval '1 month'          AS step,
           interval '6 months'         AS ahead,
           current_setting('TimeZone') AS time_zone
),
parent AS (
    SELECT p.*, c.relname, n.nspname, a.atttypid
    FROM params p
    JOIN pg_partitioned_table pt ON pt.partrelid = p.table_name
    JOIN pg_class c              ON c.oid = pt.partrelid
    JOIN pg_namespace n          ON n.oid = c.relnamespace
    JOIN pg_attribute a          ON a.attrelid = c.oid AND a.attnum = pt.partattrs[0]
    WHERE pt.partstrat = 'r'
      AND pt.partnatts = 1
      AND a.atttypid IN ('date'::regtype, 'timestamp'::regtype, 'timestamptz'::regtype)
),
bounds AS (
    SELECT substring(pg_get_expr(c.relpartbound, c.oid) FROM 'TO \(''([^'']+)''\)') AS upper_bound,
           pg_get_expr(c.relpartbound, c.oid) LIKE '%TO (MAXVALUE)'                 AS open_ended
    FROM parent p
    JOIN pg_inherits i ON i.inhparent = p.table_name
    JOIN pg_class c    ON c.oid = i.inhrelid
),
start_at AS (
    SELECT max(CASE WHEN p.atttypid = 'timestamptz'::regtype
                    THEN b.upper_bound::timestamptz AT TIME ZONE p.time_zone
                    ELSE b.upper_bound::timestamp END) AS first_from
    FROM bounds b
    CROSS JOIN parent p
    HAVING NOT bool_or(b.open_ended)
),
steps AS (
    SELECT p.*,
           s.k,
           a.first_from + s.k * p.step       AS from_ts,
           a.first_from + (s.k + 1) * p.step AS to_ts
    FROM parent p
    CROSS JOIN start_at a
    CROSS JOIN generate_series(0, 5000) AS s(k)
    WHERE a.first_from + s.k * p.step < (now() AT TIME ZONE p.time_zone) + p.ahead
),
named AS (
    SELECT s.*,
           format('%I.%I', s.nspname,
                  s.relname || '_p' || to_char(s.from_ts,
                      CASE WHEN s.step >= interval '1 year'  THEN 'YYYY'
                           WHEN s.step >= interval '1 month' THEN 'YYYYMM'
                           WHEN s.step >= interval '1 day'   THEN 'YYYYMMDD'
                           ELSE 'YYYYMMDD_HH24MI' END)) AS part_name,
           CASE WHEN s.atttypid = 'timestamptz'::regtype
                THEN (s.from_ts AT TIME ZONE s.time_zone)::text ELSE s.from_ts::text END AS from_text,
           CASE WHEN s.atttypid = 'timestamptz'::regtype
                THEN (s.to_ts AT TIME ZONE s.time_zone)::text ELSE s.to_ts::text END     AS to_text
    FROM steps s
)
SELECT ddl
FROM (
    SELECT -1 AS k, 0 AS ord, 'SET lock_timeout = ''2s'';' AS ddl
    WHERE EXISTS (SELECT 1 FROM named)
    UNION ALL
    SELECT k, 1, format('CREATE TABLE %s (LIKE %s INCLUDING ALL EXCLUDING IDENTITY);', part_name, table_name)
    FROM named
    UNION ALL
    SELECT k, 2, format('ALTER TABLE %s ATTACH PARTITION %s FOR VALUES FROM (%L) TO (%L);',
                        table_name, part_name, from_text, to_text)
    FROM named
) d
ORDER BY k, ord;
