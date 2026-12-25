SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;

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
        CASE WHEN pc.partitions > 1 THEN ps.partition_number END AS partition_number,
        ps.avg_fragmentation_in_percent         AS frag,
        ps.page_count,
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
CROSS APPLY (SELECT COUNT(*) AS partitions
             FROM sys.partitions p
             WHERE p.object_id = i.object_id AND p.index_id = i.index_id) pc
WHERE   ps.index_id > 0
  AND   ps.alloc_unit_type_desc = 'IN_ROW_DATA'
  AND   i.type IN (1, 2)
  AND   i.is_disabled = 0
  AND   i.is_hypothetical = 0
  AND   o.is_ms_shipped = 0
  AND   ps.page_count >= @MinPageCount
  AND   ps.avg_fragmentation_in_percent >= @ReorganizePercent;

DECLARE @total int = (SELECT COUNT(*) FROM #idx), @n int = 0;
RAISERROR('Indexes or partitions to process: %d', 0, 1, @total) WITH NOWAIT;

DECLARE @stats TABLE (schema_name sysname, table_name sysname, index_name sysname);

DECLARE @s sysname, @t sysname, @i sysname, @f float, @p bigint, @apl bit, @rok bit, @pn int,
        @target nvarchar(600), @part nvarchar(40), @name nvarchar(450),
        @sql nvarchar(max), @op nvarchar(60), @resumable bit,
        @start datetime2, @err nvarchar(2000);

DECLARE c CURSOR LOCAL FAST_FORWARD FOR
    SELECT schema_name, table_name, index_name, frag, page_count, allow_page_locks, resumable_ok, partition_number
    FROM #idx
    ORDER BY page_count DESC;

OPEN c;
FETCH NEXT FROM c INTO @s, @t, @i, @f, @p, @apl, @rok, @pn;

WHILE @@FETCH_STATUS = 0
BEGIN
    SET @n += 1;
    SET @sql = NULL;
    SET @op = NULL;
    SET @err = NULL;
    SET @target = QUOTENAME(@i) + N' ON ' + QUOTENAME(@s) + N'.' + QUOTENAME(@t);
    SET @part = CASE WHEN @pn IS NULL THEN N'' ELSE N' PARTITION = ' + CAST(@pn AS nvarchar(10)) END;
    SET @name = CONCAT(@s, '.', @t, '.', @i, CASE WHEN @pn IS NOT NULL THEN CONCAT(' partition ', @pn) END);

    IF @canOnline = 1 AND (@f >= @RebuildPercent OR @apl = 0)
    BEGIN
        SET @resumable = CASE WHEN @canResume = 1 AND @rok = 1 THEN 1 ELSE 0 END;
        SET @op = CASE WHEN @resumable = 1 THEN N'REBUILD' ELSE N'REBUILD (not resumable)' END;
    END
    ELSE IF @apl = 1
        SET @op = N'REORGANIZE';

    IF @op IS NULL
    BEGIN
        SET @msg = CONCAT('(', @n, '/', @total, ') SKIPPED (ALLOW_PAGE_LOCKS = OFF, REORGANIZE impossible): ', @name);
        RAISERROR('%s', 0, 1, @msg) WITH NOWAIT;
    END
    ELSE
    BEGIN
        SET @start = SYSDATETIME();
        BEGIN TRY
            IF @op = N'REORGANIZE'
            BEGIN
                SET @sql = N'ALTER INDEX ' + @target + N' REORGANIZE' + @part + N';';
                EXEC sys.sp_executesql @sql;
                INSERT @stats VALUES (@s, @t, @i);
            END
            ELSE
            BEGIN
                SET @sql = N'ALTER INDEX ' + @target
                         + N' REBUILD' + @part + N' WITH (ONLINE = ON (WAIT_AT_LOW_PRIORITY (MAX_DURATION = 1 MINUTES, ABORT_AFTER_WAIT = SELF))'
                         + CASE WHEN @resumable = 1 THEN N', RESUMABLE = ON' ELSE N'' END
                         + N', MAXDOP = ' + CAST(CASE WHEN @apl = 0 THEN 1 ELSE @MaxDop END AS nvarchar(10)) + N');';
                BEGIN TRY
                    EXEC sys.sp_executesql @sql;
                    IF @pn IS NOT NULL INSERT @stats VALUES (@s, @t, @i);
                END TRY
                BEGIN CATCH
                    IF ERROR_NUMBER() = 2725 AND @apl = 1
                    BEGIN
                        SET @op = N'REORGANIZE (online rebuild not possible)';
                        SET @sql = N'ALTER INDEX ' + @target + N' REORGANIZE' + @part + N';';
                        EXEC sys.sp_executesql @sql;
                        INSERT @stats VALUES (@s, @t, @i);
                    END
                    ELSE IF @resumable = 1 AND ERROR_MESSAGE() LIKE N'%esumable%'
                    BEGIN
                        SET @op = N'REBUILD (not resumable)';
                        SET @sql = REPLACE(@sql, N', RESUMABLE = ON', N'');
                        EXEC sys.sp_executesql @sql;
                        IF @pn IS NOT NULL INSERT @stats VALUES (@s, @t, @i);
                    END
                    ELSE
                        THROW;
                END CATCH
            END
        END TRY
        BEGIN CATCH
            SET @err = ERROR_MESSAGE();
        END CATCH

        SET @msg = CONCAT('(', @n, '/', @total, ') ', @op,
                          CASE WHEN @err IS NULL THEN ' OK  ' ELSE ' ERROR  ' END,
                          @name,
                          '  frag=', CAST(@f AS decimal(5,1)), '%  pages=', @p,
                          '  time=', DATEDIFF(SECOND, @start, SYSDATETIME()), 's',
                          CASE WHEN @err IS NOT NULL THEN '  -> ' + @err ELSE '' END);
        RAISERROR('%s', 0, 1, @msg) WITH NOWAIT;
    END

    FETCH NEXT FROM c INTO @s, @t, @i, @f, @p, @apl, @rok, @pn;
END

CLOSE c;
DEALLOCATE c;

IF @UpdateStatistics = 1 AND EXISTS (SELECT 1 FROM @stats)
BEGIN
    RAISERROR('Updating statistics of the reorganized indexes and rebuilt partitions...', 0, 1) WITH NOWAIT;

    DECLARE st CURSOR LOCAL FAST_FORWARD FOR
        SELECT DISTINCT schema_name, table_name, index_name FROM @stats;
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
