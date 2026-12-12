SET NOCOUNT ON;

DECLARE @MinPageCount       int   = 1000;
DECLARE @ReorganizePercent  float = 5;
DECLARE @RebuildPercent     float = 30;
DECLARE @MaxDop             int   = 2;
DECLARE @UpdateStatistics   bit   = 1;

DECLARE @engine     int = CAST(SERVERPROPERTY('EngineEdition') AS int);
DECLARE @major      int = CAST(SERVERPROPERTY('ProductMajorVersion') AS int);
DECLARE @canOnline  bit = CASE WHEN @engine IN (3, 5, 8) THEN 1 ELSE 0 END;
DECLARE @canResume  bit = CASE WHEN @engine IN (5, 8) OR (@engine = 3 AND @major >= 14) THEN 1 ELSE 0 END;
DECLARE @msg        nvarchar(2000);

SET @msg = CONCAT('Database: ', DB_NAME(), ' | ', CAST(SERVERPROPERTY('Edition') AS nvarchar(128)),
                  ' ', CAST(SERVERPROPERTY('ProductVersion') AS nvarchar(128)));
RAISERROR('%s', 0, 1, @msg) WITH NOWAIT;
SET @msg = CASE WHEN @canOnline = 1 THEN 'Mode: ONLINE REBUILD from ' + CAST(@RebuildPercent AS varchar(10)) + '%, REORGANIZE below'
                ELSE 'Mode: REORGANIZE only, this edition has no online index operations' END;
RAISERROR('%s', 0, 1, @msg) WITH NOWAIT;

IF OBJECT_ID('tempdb..#idx') IS NOT NULL DROP TABLE #idx;

SELECT  s.name                                  AS schema_name,
        o.name                                  AS table_name,
        i.name                                  AS index_name,
        MAX(ps.avg_fragmentation_in_percent)    AS frag,
        SUM(ps.page_count)                      AS page_count,
        i.allow_page_locks,
        CASE WHEN EXISTS (SELECT 1
                          FROM sys.index_columns ic
                          JOIN sys.columns c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
                          WHERE ic.object_id = i.object_id
                            AND ic.key_ordinal > 0
                            AND (ic.index_id = i.index_id OR (i.type = 2 AND ic.index_id = 1))
                            AND (c.is_computed = 1 OR c.system_type_id = 189))
             THEN 0 ELSE 1 END                  AS resumable_ok
INTO    #idx
FROM    sys.dm_db_index_physical_stats(DB_ID(), NULL, NULL, NULL, 'LIMITED') ps
JOIN    sys.indexes i ON i.object_id = ps.object_id AND i.index_id = ps.index_id
JOIN    sys.objects o ON o.object_id = i.object_id
JOIN    sys.schemas s ON s.schema_id = o.schema_id
WHERE   ps.index_id > 0
  AND   ps.alloc_unit_type_desc = 'IN_ROW_DATA'
  AND   i.type IN (1, 2)
  AND   i.is_disabled = 0
  AND   i.is_hypothetical = 0
  AND   o.is_ms_shipped = 0
GROUP BY s.name, o.name, i.name, i.allow_page_locks, i.object_id, i.index_id, i.type
HAVING  SUM(ps.page_count) >= @MinPageCount
   AND  MAX(ps.avg_fragmentation_in_percent) >= @ReorganizePercent;

DECLARE @total int = (SELECT COUNT(*) FROM #idx), @n int = 0;
RAISERROR('Indexes to process: %d', 0, 1, @total) WITH NOWAIT;

DECLARE @reorganized TABLE (schema_name sysname, table_name sysname, index_name sysname);

DECLARE @s sysname, @t sysname, @i sysname, @f float, @p bigint, @apl bit, @rok bit,
        @target nvarchar(600), @sql nvarchar(max), @op nvarchar(40), @resumable bit,
        @start datetime2, @err nvarchar(2000);

DECLARE c CURSOR LOCAL FAST_FORWARD FOR
    SELECT schema_name, table_name, index_name, frag, page_count, allow_page_locks, resumable_ok
    FROM #idx
    ORDER BY page_count DESC;

OPEN c;
FETCH NEXT FROM c INTO @s, @t, @i, @f, @p, @apl, @rok;

WHILE @@FETCH_STATUS = 0
BEGIN
    SET @n += 1;
    SET @sql = NULL;
    SET @op = NULL;
    SET @err = NULL;
    SET @target = QUOTENAME(@i) + N' ON ' + QUOTENAME(@s) + N'.' + QUOTENAME(@t);

    IF @canOnline = 1 AND (@f >= @RebuildPercent OR @apl = 0)
    BEGIN
        SET @resumable = CASE WHEN @canResume = 1 AND @rok = 1 THEN 1 ELSE 0 END;
        SET @op = CASE WHEN @resumable = 1 THEN N'REBUILD' ELSE N'REBUILD (not resumable)' END;
    END
    ELSE IF @apl = 1
        SET @op = N'REORGANIZE';

    IF @op IS NULL
    BEGIN
        SET @msg = CONCAT('(', @n, '/', @total, ') SKIPPED (ALLOW_PAGE_LOCKS = OFF, REORGANIZE impossible): ', @s, '.', @t, '.', @i);
        RAISERROR('%s', 0, 1, @msg) WITH NOWAIT;
    END
    ELSE
    BEGIN
        SET @start = SYSDATETIME();
        BEGIN TRY
            IF @op = N'REORGANIZE'
            BEGIN
                SET @sql = N'ALTER INDEX ' + @target + N' REORGANIZE;';
                EXEC sys.sp_executesql @sql;
                INSERT @reorganized VALUES (@s, @t, @i);
            END
            ELSE
            BEGIN
                SET @sql = N'ALTER INDEX ' + @target
                         + N' REBUILD WITH (ONLINE = ON (WAIT_AT_LOW_PRIORITY (MAX_DURATION = 1 MINUTES, ABORT_AFTER_WAIT = SELF))'
                         + CASE WHEN @resumable = 1 THEN N', RESUMABLE = ON' ELSE N'' END
                         + N', MAXDOP = ' + CAST(@MaxDop AS nvarchar(10)) + N');';
                BEGIN TRY
                    EXEC sys.sp_executesql @sql;
                END TRY
                BEGIN CATCH
                    IF @resumable = 0 OR ERROR_MESSAGE() NOT LIKE N'%esumable%' THROW;
                    SET @op = N'REBUILD (not resumable)';
                    SET @sql = REPLACE(@sql, N', RESUMABLE = ON', N'');
                    EXEC sys.sp_executesql @sql;
                END CATCH
            END
        END TRY
        BEGIN CATCH
            SET @err = ERROR_MESSAGE();
        END CATCH

        SET @msg = CONCAT('(', @n, '/', @total, ') ', @op,
                          CASE WHEN @err IS NULL THEN ' OK  ' ELSE ' ERROR  ' END,
                          @s, '.', @t, '.', @i,
                          '  frag=', CAST(@f AS decimal(5,1)), '%  pages=', @p,
                          '  time=', DATEDIFF(SECOND, @start, SYSDATETIME()), 's',
                          CASE WHEN @err IS NOT NULL THEN '  -> ' + @err ELSE '' END);
        RAISERROR('%s', 0, 1, @msg) WITH NOWAIT;
    END

    FETCH NEXT FROM c INTO @s, @t, @i, @f, @p, @apl, @rok;
END

CLOSE c;
DEALLOCATE c;

IF @UpdateStatistics = 1 AND EXISTS (SELECT 1 FROM @reorganized)
BEGIN
    RAISERROR('Updating statistics of the reorganized indexes...', 0, 1) WITH NOWAIT;

    DECLARE st CURSOR LOCAL FAST_FORWARD FOR
        SELECT schema_name, table_name, index_name FROM @reorganized;
    OPEN st;
    FETCH NEXT FROM st INTO @s, @t, @i;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @sql = N'UPDATE STATISTICS ' + QUOTENAME(@s) + N'.' + QUOTENAME(@t) + N' ' + QUOTENAME(@i) + N';';
        BEGIN TRY
            EXEC sys.sp_executesql @sql;
            SET @msg = CONCAT('  statistics OK  ', @s, '.', @t, '.', @i);
        END TRY
        BEGIN CATCH
            SET @msg = CONCAT('  statistics ERROR  ', @s, '.', @t, '.', @i, '  -> ', ERROR_MESSAGE());
        END CATCH
        RAISERROR('%s', 0, 1, @msg) WITH NOWAIT;
        FETCH NEXT FROM st INTO @s, @t, @i;
    END
    CLOSE st;
    DEALLOCATE st;
END

RAISERROR('Done.', 0, 1) WITH NOWAIT;
