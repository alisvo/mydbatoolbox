SET NOCOUNT ON;

IF OBJECT_ID('tempdb..#p') IS NOT NULL DROP TABLE #p;
CREATE TABLE #p (k varchar(300), metric varchar(300), value varchar(400));

DECLARE @schema sysname, @table sysname, @object_id int, @tbl nvarchar(400), @k varchar(300);
DECLARE @col sysname, @type sysname, @is_json bit, @precision int;
DECLARE @c nvarchar(300), @s nvarchar(max), @u nvarchar(max), @from nvarchar(max), @sql nvarchar(max);
DECLARE @m1 varchar(100), @m2 varchar(100), @m3 varchar(100), @m4 varchar(100);
DECLARE @e1 nvarchar(max), @e2 nvarchar(max), @e3 nvarchar(max), @e4 nvarchar(max);

DECLARE tables_cur CURSOR LOCAL FAST_FORWARD FOR
    SELECT s.name, t.name, t.object_id
      FROM sys.tables t
      JOIN sys.schemas s ON s.schema_id = t.schema_id
     WHERE t.is_ms_shipped = 0
     ORDER BY s.name, t.name;

OPEN tables_cur;
FETCH NEXT FROM tables_cur INTO @schema, @table, @object_id;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @tbl = QUOTENAME(@schema) + N'.' + QUOTENAME(@table);
    SET @k = LOWER((@schema + '.' + @table) COLLATE Latin1_General_100_CI_AS);
    SET @sql = N'INSERT INTO #p SELECT @k, ''rows'', CONVERT(varchar(30), COUNT_BIG(*)) FROM ' + @tbl;
    EXEC sp_executesql @sql, N'@k varchar(300)', @k;

    DECLARE cols_cur CURSOR LOCAL FAST_FORWARD FOR
        SELECT c.name, ty.name, c.precision,
               CASE WHEN EXISTS (SELECT 1 FROM sys.check_constraints cc
                                  WHERE cc.parent_object_id = c.object_id
                                    AND CHARINDEX('isjson([' + c.name + ']', cc.definition) > 0) THEN 1 ELSE 0 END
          FROM sys.columns c
          JOIN sys.types ty ON ty.user_type_id = c.user_type_id
         WHERE c.object_id = @object_id
           AND ty.name NOT IN ('timestamp')
         ORDER BY c.column_id;

    OPEN cols_cur;
    FETCH NEXT FROM cols_cur INTO @col, @type, @precision, @is_json;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @c = QUOTENAME(@col);
        SET @from = @tbl;
        SELECT @m1 = LOWER(@col COLLATE Latin1_General_100_CI_AS) + ':count', @e1 = N'CONVERT(varchar(30), COUNT_BIG(CASE WHEN ' + @c + N' IS NULL THEN NULL ELSE 1 END))',
               @m2 = NULL, @e2 = N'NULL', @m3 = NULL, @e3 = N'NULL', @m4 = NULL, @e4 = N'NULL', @s = NULL;

        IF @is_json = 1
        BEGIN
            SET @from = @tbl + N' x OUTER APPLY (SELECT COUNT_BIG(*) AS n FROM OPENJSON(x.' + @c + N')) j';
            SELECT @m2 = LOWER(@col COLLATE Latin1_General_100_CI_AS) + ':keys', @e2 = N'CONVERT(varchar(30), SUM(j.n))';
        END
        ELSE IF @type IN ('decimal', 'numeric') AND @precision >= 38
            SELECT @m2 = LOWER(@col COLLATE Latin1_General_100_CI_AS) + ':texthash', @e2 = N'CONVERT(varchar(30), SUM(CAST(CAST(SUBSTRING(HASHBYTES(''MD5'', CONVERT(varchar(60), ' + @c + N')), 1, 4) AS binary(4)) AS bigint)))',
                   @m3 = LOWER(@col COLLATE Latin1_General_100_CI_AS) + ':min', @e3 = N'CONVERT(varchar(60), MIN(' + @c + N'))',
                   @m4 = LOWER(@col COLLATE Latin1_General_100_CI_AS) + ':max', @e4 = N'CONVERT(varchar(60), MAX(' + @c + N'))';
        ELSE IF @type IN ('tinyint', 'smallint', 'int', 'bigint', 'decimal', 'numeric', 'money', 'smallmoney')
        BEGIN
            SET @u = CASE WHEN @type IN ('decimal', 'numeric')     THEN @c
                          WHEN @type IN ('money', 'smallmoney')    THEN N'CAST(' + @c + N' AS decimal(38,4))'
                          ELSE                                          N'CAST(' + @c + N' AS decimal(38,0))' END;
            SELECT @m2 = LOWER(@col COLLATE Latin1_General_100_CI_AS) + ':sum', @e2 = N'CONVERT(varchar(60), SUM(' + @u + N'))',
                   @m3 = LOWER(@col COLLATE Latin1_General_100_CI_AS) + ':min', @e3 = N'CONVERT(varchar(60), MIN(' + @u + N'))',
                   @m4 = LOWER(@col COLLATE Latin1_General_100_CI_AS) + ':max', @e4 = N'CONVERT(varchar(60), MAX(' + @u + N'))';
        END
        ELSE IF @type = 'bit'
            SELECT @m2 = LOWER(@col COLLATE Latin1_General_100_CI_AS) + ':true', @e2 = N'CONVERT(varchar(30), SUM(CAST(' + @c + N' AS int)))';
        ELSE IF @type IN ('float', 'real')
            SELECT @m2 = LOWER(@col COLLATE Latin1_General_100_CI_AS) + ':sum', @e2 = N'CONVERT(varchar(40), SUM(CAST(' + @c + N' AS float)), 3)',
                   @m3 = LOWER(@col COLLATE Latin1_General_100_CI_AS) + ':min', @e3 = N'CONVERT(varchar(40), MIN(CAST(' + @c + N' AS float)), 3)',
                   @m4 = LOWER(@col COLLATE Latin1_General_100_CI_AS) + ':max', @e4 = N'CONVERT(varchar(40), MAX(CAST(' + @c + N' AS float)), 3)';
        ELSE IF @type = 'date'
            SELECT @m2 = LOWER(@col COLLATE Latin1_General_100_CI_AS) + ':days', @e2 = N'CONVERT(varchar(40), SUM(CAST(DATEDIFF_BIG(day, ''19700101'', ' + @c + N') AS decimal(38,0))))',
                   @m3 = LOWER(@col COLLATE Latin1_General_100_CI_AS) + ':min', @e3 = N'CONVERT(varchar(40), MIN(DATEDIFF_BIG(day, ''19700101'', ' + @c + N')))',
                   @m4 = LOWER(@col COLLATE Latin1_General_100_CI_AS) + ':max', @e4 = N'CONVERT(varchar(40), MAX(DATEDIFF_BIG(day, ''19700101'', ' + @c + N')))';
        ELSE IF @type IN ('datetime', 'smalldatetime', 'datetime2', 'datetimeoffset', 'time')
        BEGIN
            SET @u = CASE @type
                         WHEN 'datetime'       THEN N'DATEDIFF_BIG(microsecond, CAST(''19700101'' AS datetime2(7)), CAST(' + @c + N' AS datetime2(3)))'
                         WHEN 'smalldatetime'  THEN N'DATEDIFF_BIG(microsecond, CAST(''19700101'' AS datetime2(7)), CAST(' + @c + N' AS datetime2(0)))'
                         WHEN 'datetime2'      THEN N'DATEDIFF_BIG(microsecond, CAST(''19700101'' AS datetime2(7)), ' + @c + N')'
                         WHEN 'datetimeoffset' THEN N'DATEDIFF_BIG(microsecond, CAST(''19700101'' AS datetime2(7)), CAST(SWITCHOFFSET(' + @c + N', ''+00:00'') AS datetime2(7)))'
                         ELSE                       N'DATEDIFF_BIG(microsecond, CAST(''00:00:00'' AS time(7)), ' + @c + N')'
                     END;
            SELECT @m2 = LOWER(@col COLLATE Latin1_General_100_CI_AS) + ':epoch_us', @e2 = N'CONVERT(varchar(40), SUM(CAST(' + @u + N' AS decimal(38,0))))',
                   @m3 = LOWER(@col COLLATE Latin1_General_100_CI_AS) + ':min',      @e3 = N'CONVERT(varchar(40), MIN(' + @u + N'))',
                   @m4 = LOWER(@col COLLATE Latin1_General_100_CI_AS) + ':max',      @e4 = N'CONVERT(varchar(40), MAX(' + @u + N'))';
        END
        ELSE IF @type IN ('binary', 'varbinary', 'image')
            SELECT @m2 = LOWER(@col COLLATE Latin1_General_100_CI_AS) + ':bytes', @e2 = N'CONVERT(varchar(30), SUM(CAST(DATALENGTH(' + @c + N') AS bigint)))',
                   @m3 = LOWER(@col COLLATE Latin1_General_100_CI_AS) + ':hash',  @e3 = N'CONVERT(varchar(30), SUM(CAST(CAST(SUBSTRING(HASHBYTES(''MD5'', CAST(' + @c + N' AS varbinary(max))), 1, 4) AS binary(4)) AS bigint)))';
        ELSE
        BEGIN
            SET @s = CASE
                         WHEN @type IN ('char', 'nchar')   THEN N'RTRIM(CAST(' + @c + N' AS nvarchar(max)))'
                         WHEN @type = 'uniqueidentifier'   THEN N'LOWER(CONVERT(nvarchar(36), ' + @c + N'))'
                         WHEN @type = 'hierarchyid'        THEN @c + N'.ToString()'
                         WHEN @type = 'sql_variant'        THEN N'CASE WHEN SQL_VARIANT_PROPERTY(' + @c + N', ''BaseType'') IN (''datetime'', ''datetime2'', ''smalldatetime'') THEN CONVERT(nvarchar(26), CAST(' + @c + N' AS datetime2(7)), 126) ELSE CAST(' + @c + N' AS nvarchar(4000)) END'
                         ELSE                                   N'CAST(' + @c + N' AS nvarchar(max))'
                     END;
            SET @u = N'CAST(' + @s + N' COLLATE Latin1_General_100_CI_AS_SC_UTF8 AS varchar(max))';
            SELECT @m2 = LOWER(@col COLLATE Latin1_General_100_CI_AS) + ':bytes', @e2 = N'CONVERT(varchar(30), SUM(CAST(DATALENGTH(' + @u + N') AS bigint)))',
                   @m3 = LOWER(@col COLLATE Latin1_General_100_CI_AS) + ':hash',  @e3 = N'CONVERT(varchar(30), SUM(CAST(CAST(SUBSTRING(HASHBYTES(''MD5'', ' + @u + N'), 1, 4) AS binary(4)) AS bigint)))';
        END;

        SET @sql = N'INSERT INTO #p SELECT @k, m.metric, ISNULL(m.value, ''NULL'')
                       FROM (SELECT ' + @e1 + N' AS a1, ' + @e2 + N' AS a2, ' + @e3 + N' AS a3, ' + @e4 + N' AS a4 FROM ' + @from + N') x
                      CROSS APPLY (VALUES (@m1, x.a1), (@m2, x.a2), (@m3, x.a3), (@m4, x.a4)) m(metric, value)
                      WHERE m.metric IS NOT NULL';
        BEGIN TRY
            EXEC sp_executesql @sql, N'@k varchar(300), @m1 varchar(100), @m2 varchar(100), @m3 varchar(100), @m4 varchar(100)',
                               @k, @m1, @m2, @m3, @m4;
        END TRY
        BEGIN CATCH
            INSERT INTO #p VALUES (@k, LOWER(@col COLLATE Latin1_General_100_CI_AS) + ':error', LEFT(ERROR_MESSAGE(), 400));
        END CATCH;

        IF @type = 'sql_variant'
        BEGIN
            SET @u = N'CAST(CAST(SQL_VARIANT_PROPERTY(' + @c + N', ''BaseType'') AS nvarchar(128)) COLLATE Latin1_General_100_CI_AS_SC_UTF8 AS varchar(max))';
            SET @sql = N'INSERT INTO #p SELECT @k, m.metric, ISNULL(m.value, ''NULL'')
                           FROM (SELECT CONVERT(varchar(30), COUNT_BIG(' + @u + N')) AS a1,
                                        CONVERT(varchar(30), SUM(CAST(DATALENGTH(' + @u + N') AS bigint))) AS a2,
                                        CONVERT(varchar(30), SUM(CAST(CAST(SUBSTRING(HASHBYTES(''MD5'', ' + @u + N'), 1, 4) AS binary(4)) AS bigint))) AS a3
                                   FROM ' + @tbl + N') x
                          CROSS APPLY (VALUES (@p + '':count'', x.a1), (@p + '':bytes'', x.a2), (@p + '':hash'', x.a3)) m(metric, value)';
            SET @m1 = LOWER(@col COLLATE Latin1_General_100_CI_AS) + '_basetype';
            EXEC sp_executesql @sql, N'@k varchar(300), @p varchar(200)', @k, @m1;
        END;

        FETCH NEXT FROM cols_cur INTO @col, @type, @precision, @is_json;
    END;
    CLOSE cols_cur;
    DEALLOCATE cols_cur;

    FETCH NEXT FROM tables_cur INTO @schema, @table, @object_id;
END;
CLOSE tables_cur;
DEALLOCATE tables_cur;

SELECT k + '|' + metric + '|' + value FROM #p ORDER BY k, metric;
