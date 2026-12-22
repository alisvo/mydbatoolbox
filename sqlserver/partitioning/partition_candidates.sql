SET NOCOUNT ON;

DECLARE @MinSizeMB int = 1024;
DECLARE @TopN int = 50;

WITH sizes AS (
    SELECT object_id,
           SUM(reserved_page_count) / 128                                   AS size_mb,
           SUM(CASE WHEN index_id IN (0, 1) THEN row_count ELSE 0 END)      AS row_count
    FROM sys.dm_db_partition_stats
    GROUP BY object_id
)
SELECT TOP (@TopN)
    s.name + N'.' + t.name                                                  AS table_name,
    z.size_mb,
    z.row_count,
    o.inserts,
    o.deletes,
    d.time_columns,
    COALESCE(c.clustered_key, N'(heap)')                                    AS clustered_key,
    p.primary_key,
    u.other_unique_indexes,
    f.referenced_by
FROM sys.tables t
JOIN sys.schemas s ON s.schema_id = t.schema_id
JOIN sizes z       ON z.object_id = t.object_id
OUTER APPLY (
    SELECT SUM(os.leaf_insert_count)                          AS inserts,
           SUM(os.leaf_delete_count + os.leaf_ghost_count)    AS deletes
    FROM sys.dm_db_index_operational_stats(DB_ID(), t.object_id, NULL, NULL) os
    WHERE os.index_id IN (0, 1)
) o
OUTER APPLY (
    SELECT STRING_AGG(CONVERT(nvarchar(max), col.name + N' ' + ty.name), N', ') WITHIN GROUP (ORDER BY col.column_id) AS time_columns
    FROM sys.columns col
    JOIN sys.types ty ON ty.user_type_id = col.system_type_id
    WHERE col.object_id = t.object_id
      AND ty.name IN (N'date', N'datetime', N'datetime2', N'smalldatetime', N'datetimeoffset')
) d
OUTER APPLY (
    SELECT STRING_AGG(CONVERT(nvarchar(max), COL_NAME(ic.object_id, ic.column_id)), N', ') WITHIN GROUP (ORDER BY ic.key_ordinal) AS clustered_key
    FROM sys.index_columns ic
    WHERE ic.object_id = t.object_id AND ic.index_id = 1 AND ic.key_ordinal > 0
) c
OUTER APPLY (
    SELECT STRING_AGG(CONVERT(nvarchar(max), COL_NAME(ic.object_id, ic.column_id)), N', ') WITHIN GROUP (ORDER BY ic.key_ordinal) AS primary_key
    FROM sys.indexes i
    JOIN sys.index_columns ic ON ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.key_ordinal > 0
    WHERE i.object_id = t.object_id AND i.is_primary_key = 1
) p
OUTER APPLY (
    SELECT COUNT(*) AS other_unique_indexes
    FROM sys.indexes i
    WHERE i.object_id = t.object_id AND i.is_unique = 1 AND i.is_primary_key = 0
) u
OUTER APPLY (
    SELECT STRING_AGG(CONVERT(nvarchar(max), x.name), N', ') AS referenced_by
    FROM (SELECT DISTINCT OBJECT_SCHEMA_NAME(fk.parent_object_id) + N'.' + OBJECT_NAME(fk.parent_object_id) AS name
          FROM sys.foreign_keys fk
          WHERE fk.referenced_object_id = t.object_id) x
) f
WHERE t.is_ms_shipped = 0
  AND t.is_memory_optimized = 0
  AND z.size_mb >= @MinSizeMB
  AND NOT EXISTS (SELECT 1
                  FROM sys.indexes i
                  JOIN sys.partition_schemes ps ON ps.data_space_id = i.data_space_id
                  WHERE i.object_id = t.object_id AND i.index_id IN (0, 1))
ORDER BY z.size_mb DESC;
