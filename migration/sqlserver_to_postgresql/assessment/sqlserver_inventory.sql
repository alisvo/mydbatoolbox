SET NOCOUNT ON;

SELECT 'database' AS section, name AS item, collation_name AS detail, compatibility_level AS n
  FROM sys.databases WHERE database_id = DB_ID();

SELECT 'objects' AS section, o.type_desc AS item, NULL AS detail, COUNT(*) AS n
  FROM sys.objects o
 WHERE o.is_ms_shipped = 0
 GROUP BY o.type_desc
UNION ALL
SELECT 'objects', 'TABLE_TYPE', NULL, COUNT(*) FROM sys.table_types WHERE is_user_defined = 1
UNION ALL
SELECT 'objects', 'SYNONYM_TARGETS', STRING_AGG(base_object_name, ', '), COUNT(*) FROM sys.synonyms
ORDER BY 1, 2;

SELECT 'data types' AS section,
       t.name + CASE WHEN t.name IN ('varchar', 'nvarchar', 'varbinary') AND c.max_length = -1 THEN '(max)' ELSE '' END AS item,
       NULL AS detail,
       COUNT(*) AS n
  FROM sys.columns c
  JOIN sys.types t   ON t.user_type_id = c.user_type_id
  JOIN sys.objects o ON o.object_id = c.object_id
 WHERE o.type = 'U' AND o.is_ms_shipped = 0
 GROUP BY t.name + CASE WHEN t.name IN ('varchar', 'nvarchar', 'varbinary') AND c.max_length = -1 THEN '(max)' ELSE '' END
 ORDER BY n DESC;

WITH f AS (
    SELECT 'Identity column' AS feature, SCHEMA_NAME(o.schema_id) + '.' + o.name + '.' + c.name AS name
      FROM sys.identity_columns c JOIN sys.objects o ON o.object_id = c.object_id WHERE o.type = 'U'
    UNION ALL
    SELECT 'Sequence', SCHEMA_NAME(schema_id) + '.' + name FROM sys.sequences
    UNION ALL
    SELECT 'Default from sequence', OBJECT_SCHEMA_NAME(parent_object_id) + '.' + OBJECT_NAME(parent_object_id)
      FROM sys.default_constraints WHERE definition LIKE '%NEXT VALUE FOR%'
    UNION ALL
    SELECT 'Default with T-SQL function', OBJECT_SCHEMA_NAME(parent_object_id) + '.' + OBJECT_NAME(parent_object_id) + ': ' + definition
      FROM sys.default_constraints
     WHERE definition LIKE '%getdate%' OR definition LIKE '%sysdatetime%' OR definition LIKE '%sysutcdatetime%'
        OR definition LIKE '%newid%' OR definition LIKE '%newsequentialid%' OR definition LIKE '%suser_%'
    UNION ALL
    SELECT 'Computed column' + CASE WHEN is_persisted = 1 THEN ' (persisted)' ELSE '' END,
           OBJECT_SCHEMA_NAME(object_id) + '.' + OBJECT_NAME(object_id) + '.' + name
      FROM sys.computed_columns
    UNION ALL
    SELECT 'Column collation differs from database', OBJECT_SCHEMA_NAME(c.object_id) + '.' + OBJECT_NAME(c.object_id) + '.' + c.name + ' ' + c.collation_name
      FROM sys.columns c JOIN sys.objects o ON o.object_id = c.object_id
     WHERE o.type = 'U' AND o.is_ms_shipped = 0 AND c.collation_name <> CAST(DATABASEPROPERTYEX(DB_NAME(), 'Collation') AS sysname)
    UNION ALL
    SELECT 'Filtered index', OBJECT_SCHEMA_NAME(object_id) + '.' + OBJECT_NAME(object_id) + '.' + name
      FROM sys.indexes WHERE has_filter = 1
    UNION ALL
    SELECT 'Index with INCLUDE columns', OBJECT_SCHEMA_NAME(i.object_id) + '.' + OBJECT_NAME(i.object_id) + '.' + i.name
      FROM sys.indexes i
      JOIN sys.objects o ON o.object_id = i.object_id AND o.is_ms_shipped = 0
     WHERE i.type NOT IN (5, 6)
       AND EXISTS (SELECT 1 FROM sys.index_columns ic WHERE ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.is_included_column = 1)
    UNION ALL
    SELECT 'Columnstore index', OBJECT_SCHEMA_NAME(object_id) + '.' + OBJECT_NAME(object_id) + '.' + name
      FROM sys.indexes WHERE type IN (5, 6)
    UNION ALL
    SELECT 'Clustered index not on the primary key', OBJECT_SCHEMA_NAME(object_id) + '.' + OBJECT_NAME(object_id) + '.' + name
      FROM sys.indexes WHERE type = 1 AND is_primary_key = 0 AND OBJECTPROPERTY(object_id, 'IsUserTable') = 1
    UNION ALL
    SELECT 'Partitioned table', OBJECT_SCHEMA_NAME(p.object_id) + '.' + OBJECT_NAME(p.object_id)
      FROM sys.partitions p WHERE p.index_id IN (0, 1) AND p.partition_number > 1
     GROUP BY p.object_id
    UNION ALL
    SELECT 'System-versioned (temporal) table', SCHEMA_NAME(schema_id) + '.' + name FROM sys.tables WHERE temporal_type = 2
    UNION ALL
    SELECT 'Indexed view', SCHEMA_NAME(v.schema_id) + '.' + v.name
      FROM sys.views v WHERE EXISTS (SELECT 1 FROM sys.indexes i WHERE i.object_id = v.object_id)
    UNION ALL
    SELECT 'ISJSON check', OBJECT_SCHEMA_NAME(parent_object_id) + '.' + OBJECT_NAME(parent_object_id) + '.' + name
      FROM sys.check_constraints WHERE definition LIKE '%isjson%'
    UNION ALL
    SELECT 'Trigger: ' + CASE WHEN t.is_instead_of_trigger = 1 THEN 'INSTEAD OF' ELSE 'AFTER' END + ' on ' + o.type_desc,
           SCHEMA_NAME(o.schema_id) + '.' + t.name
      FROM sys.triggers t JOIN sys.objects o ON o.object_id = t.parent_id
    UNION ALL
    SELECT 'Uses ' + k.kw, OBJECT_SCHEMA_NAME(m.object_id) + '.' + OBJECT_NAME(m.object_id)
      FROM sys.sql_modules m
     CROSS APPLY (VALUES ('TRY/CATCH', '%BEGIN TRY%'), ('THROW / RAISERROR', '%THROW%'), ('RAISERROR', '%RAISERROR%'),
                         ('transaction control', '%BEGIN TRAN%'), ('@@TRANCOUNT', '%@@TRANCOUNT%'),
                         ('cursor', '%CURSOR%'), ('sp_executesql / EXEC()', '%sp_executesql%'),
                         ('MERGE', '%MERGE %'), ('OUTPUT clause', '%OUTPUT inserted%'), ('table variable', '%DECLARE @% TABLE%'),
                         ('#temp table', '%#%'), ('FOR JSON', '%FOR JSON%'), ('FOR XML', '%FOR XML%'), ('OPENJSON', '%OPENJSON%'),
                         ('FORMAT()', '%FORMAT(%'), ('DATEDIFF', '%DATEDIFF(%'), ('DATEPART', '%DATEPART(%'),
                         ('TOP', '%TOP (%'), ('CROSS/OUTER APPLY', '%APPLY%'), ('PRINT', '%PRINT %'),
                         ('@@ROWCOUNT', '%@@ROWCOUNT%'), ('SCOPE_IDENTITY', '%SCOPE_IDENTITY%'), ('XACT_ABORT', '%XACT_ABORT%')) k (kw, pattern)
     WHERE m.definition LIKE k.pattern
    UNION ALL
    SELECT 'Procedure with OUTPUT parameter', OBJECT_SCHEMA_NAME(p.object_id) + '.' + OBJECT_NAME(p.object_id)
      FROM sys.parameters p JOIN sys.procedures pr ON pr.object_id = p.object_id WHERE p.is_output = 1
     GROUP BY p.object_id
    UNION ALL
    SELECT 'Table-valued parameter', OBJECT_SCHEMA_NAME(p.object_id) + '.' + OBJECT_NAME(p.object_id) + ' ' + p.name
      FROM sys.parameters p JOIN sys.types t ON t.user_type_id = p.user_type_id WHERE t.is_table_type = 1
    UNION ALL
    SELECT 'SQL Agent job', j.name
      FROM msdb.dbo.sysjobs j
     WHERE EXISTS (SELECT 1 FROM msdb.dbo.sysjobsteps s WHERE s.job_id = j.job_id AND s.database_name = DB_NAME())
    UNION ALL
    SELECT 'Linked server', name FROM sys.servers WHERE is_linked = 1
    UNION ALL
    SELECT 'CLR assembly', name FROM sys.assemblies WHERE is_user_defined = 1
)
SELECT 'features' AS section, feature AS item, STRING_AGG(CAST(name AS nvarchar(max)), ', ') AS detail, COUNT(*) AS n
  FROM f
 GROUP BY feature
 ORDER BY feature;

SELECT 'code size' AS section, o.type_desc AS item, NULL AS detail,
       SUM(LEN(m.definition) - LEN(REPLACE(m.definition, CHAR(10), '')) + 1) AS n
  FROM sys.sql_modules m JOIN sys.objects o ON o.object_id = m.object_id
 GROUP BY o.type_desc
 ORDER BY n DESC;

SELECT 'tables' AS section, SCHEMA_NAME(t.schema_id) + '.' + t.name AS item,
       CAST(CAST(SUM(a.total_pages) * 8 / 1024.0 AS decimal(12, 1)) AS varchar(20)) + ' MB' AS detail,
       (SELECT SUM(p2.rows) FROM sys.partitions p2 WHERE p2.object_id = t.object_id AND p2.index_id IN (0, 1)) AS n
  FROM sys.tables t
  JOIN sys.partitions p ON p.object_id = t.object_id
  JOIN sys.allocation_units a ON a.container_id = p.partition_id
 GROUP BY t.schema_id, t.name, t.object_id
 ORDER BY SUM(a.total_pages) DESC;
