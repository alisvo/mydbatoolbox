SET NOCOUNT ON;

DECLARE @MinAheadDays int = 45;

WITH parts AS (
    SELECT t.object_id,
           OBJECT_SCHEMA_NAME(t.object_id) + N'.' + t.name AS table_name,
           pf.function_id,
           pf.name                                         AS function_name,
           pf.fanout,
           pf.boundary_value_on_right,
           ty.name                                         AS type_name,
           v.value                                         AS last_boundary
    FROM sys.tables t
    JOIN sys.indexes i              ON i.object_id = t.object_id AND i.index_id IN (0, 1)
    JOIN sys.partition_schemes ps   ON ps.data_space_id = i.data_space_id
    JOIN sys.partition_functions pf ON pf.function_id = ps.function_id
    JOIN sys.partition_parameters pp ON pp.function_id = pf.function_id AND pp.parameter_id = 1
    JOIN sys.types ty               ON ty.user_type_id = pp.system_type_id
    LEFT JOIN sys.partition_range_values v ON v.function_id = pf.function_id AND v.boundary_id = pf.fanout - 1
)
SELECT
    'boundaries run out'                                                        AS problem,
    p.table_name,
    CASE WHEN p.last_boundary IS NULL THEN CONCAT(p.function_name, ' has no boundaries')
         ELSE CONCAT('last boundary of ', p.function_name, ' is ', CONVERT(varchar(40), p.last_boundary, 121)) END AS detail,
    CASE WHEN p.last_boundary IS NOT NULL AND p.boundary_value_on_right = 1 AND p.type_name <> N'datetimeoffset'
         THEN 'create_future_partitions.sql'
         ELSE 'add the boundary by hand: ALTER PARTITION SCHEME ... NEXT USED, then ALTER PARTITION FUNCTION ... SPLIT RANGE' END AS fix
FROM parts p
WHERE p.type_name IN (N'date', N'datetime', N'datetime2', N'smalldatetime', N'datetimeoffset')
  AND (p.last_boundary IS NULL
       OR CONVERT(datetime2, p.last_boundary) < DATEADD(day, @MinAheadDays, SYSDATETIME()))
UNION ALL
SELECT
    'last partition holds data',
    p.table_name,
    CONCAT('partition ', p.fanout, ' has ', s.row_count, ' rows; those at or after the next boundary you add will be moved while the table is blocked'),
    'add the next boundary before its date arrives (see the runbook)'
FROM parts p
JOIN sys.dm_db_partition_stats s ON s.object_id = p.object_id AND s.index_id IN (0, 1) AND s.partition_number = p.fanout
WHERE s.row_count > 0
  AND p.type_name IN (N'date', N'datetime', N'datetime2', N'smalldatetime', N'datetimeoffset')
UNION ALL
SELECT
    'index not aligned',
    p.table_name,
    CONCAT('index ', i.name, ' is on ', ds.name, '; SWITCH and TRUNCATE ... WITH (PARTITIONS) fail'),
    CASE WHEN i.is_unique = 1 THEN 'add the partition column to the key and rebuild on the partition scheme, or accept it'
         ELSE 'CREATE INDEX ... WITH (DROP_EXISTING = ON) on the partition scheme' END
FROM parts p
JOIN sys.indexes i      ON i.object_id = p.object_id AND i.index_id > 1 AND i.is_hypothetical = 0 AND i.is_disabled = 0
JOIN sys.data_spaces ds ON ds.data_space_id = i.data_space_id
LEFT JOIN sys.partition_schemes ps ON ps.data_space_id = i.data_space_id
WHERE i.type IN (1, 2, 5, 6)
  AND (ps.function_id IS NULL OR ps.function_id <> p.function_id)
ORDER BY 1, 2;
