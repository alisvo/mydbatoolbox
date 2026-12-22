SET NOCOUNT ON;

DECLARE @TableName nvarchar(300) = NULL;

SELECT
    OBJECT_SCHEMA_NAME(t.object_id) + N'.' + t.name                          AS table_name,
    COL_NAME(ic.object_id, ic.column_id)                                     AS partition_column,
    pf.name                                                                  AS partition_function,
    ps.name                                                                  AS partition_scheme,
    CASE pf.boundary_value_on_right WHEN 1 THEN 'RIGHT' ELSE 'LEFT' END      AS range_type,
    pf.fanout                                                                AS partitions,
    z.size_mb,
    z.row_count,
    CONVERT(varchar(40), f.value, 121)                                       AS first_boundary,
    CONVERT(varchar(40), l.value, 121)                                       AS last_boundary,
    t.lock_escalation_desc                                                   AS lock_escalation
FROM sys.tables t
JOIN sys.indexes i              ON i.object_id = t.object_id AND i.index_id IN (0, 1)
JOIN sys.partition_schemes ps   ON ps.data_space_id = i.data_space_id
JOIN sys.partition_functions pf ON pf.function_id = ps.function_id
JOIN sys.index_columns ic       ON ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.partition_ordinal = 1
CROSS APPLY (
    SELECT SUM(st.reserved_page_count) / 128                                 AS size_mb,
           SUM(CASE WHEN st.index_id IN (0, 1) THEN st.row_count ELSE 0 END) AS row_count
    FROM sys.dm_db_partition_stats st
    WHERE st.object_id = t.object_id
) z
LEFT JOIN sys.partition_range_values f ON f.function_id = pf.function_id AND f.boundary_id = 1
LEFT JOIN sys.partition_range_values l ON l.function_id = pf.function_id AND l.boundary_id = pf.fanout - 1
WHERE @TableName IS NULL OR t.object_id = OBJECT_ID(@TableName)
ORDER BY z.size_mb DESC;

SELECT
    OBJECT_SCHEMA_NAME(i.object_id) + N'.' + OBJECT_NAME(i.object_id)        AS table_name,
    p.partition_number,
    CONVERT(varchar(40), lo.value, 121)                                      AS lower_boundary,
    CONVERT(varchar(40), hi.value, 121)                                      AS upper_boundary,
    CASE pf.boundary_value_on_right WHEN 1 THEN 'lower <= x < upper' ELSE 'lower < x <= upper' END AS rule_applied,
    p.rows                                                                   AS row_count,
    z.size_mb,
    p.data_compression_desc                                                  AS compression,
    fg.name                                                                  AS filegroup_name
FROM sys.indexes i
JOIN sys.partition_schemes ps        ON ps.data_space_id = i.data_space_id
JOIN sys.partition_functions pf      ON pf.function_id = ps.function_id
JOIN sys.partitions p                ON p.object_id = i.object_id AND p.index_id = i.index_id
JOIN sys.destination_data_spaces dds ON dds.partition_scheme_id = ps.data_space_id AND dds.destination_id = p.partition_number
JOIN sys.filegroups fg               ON fg.data_space_id = dds.data_space_id
LEFT JOIN sys.partition_range_values lo ON lo.function_id = pf.function_id AND lo.boundary_id = p.partition_number - 1
LEFT JOIN sys.partition_range_values hi ON hi.function_id = pf.function_id AND hi.boundary_id = p.partition_number
CROSS APPLY (
    SELECT SUM(st.reserved_page_count) / 128 AS size_mb
    FROM sys.dm_db_partition_stats st
    WHERE st.object_id = i.object_id AND st.partition_number = p.partition_number
) z
WHERE i.index_id IN (0, 1)
  AND OBJECTPROPERTY(i.object_id, 'IsUserTable') = 1
  AND (@TableName IS NULL OR i.object_id = OBJECT_ID(@TableName))
ORDER BY table_name, p.partition_number;
