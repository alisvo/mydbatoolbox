SET NOCOUNT ON;

DECLARE @FileName        sysname = N'<DATA_FILE>';
DECLARE @FinalMB         int     = 8192;
DECLARE @StepMB          int     = 4096;
DECLARE @UseLowPriority  bit     = 1;

DECLARE @engine   int = CAST(SERVERPROPERTY('EngineEdition') AS int);
DECLARE @major    int = CAST(SERVERPROPERTY('ProductMajorVersion') AS int);
DECLARE @lowPrio  bit = CASE WHEN @UseLowPriority = 1 AND (@major >= 16 OR @engine IN (5, 8)) THEN 1 ELSE 0 END;
DECLARE @current  int, @used int, @before int, @target int, @step int = 0;
DECLARE @sql      nvarchar(400), @msg nvarchar(1000), @start datetime2;

SELECT @current = size / 128,
       @used    = CAST(FILEPROPERTY(name, 'SpaceUsed') AS int) / 128
FROM   sys.database_files
WHERE  name = @FileName;

IF @current IS NULL
BEGIN
    SET @msg = CONCAT('File ', @FileName, ' not found in database ', DB_NAME(), '. Logical names: ',
                      (SELECT STRING_AGG(name, ', ') FROM sys.database_files));
    RAISERROR('%s', 16, 1, @msg);
    RETURN;
END

SET @msg = CONCAT('Database ', DB_NAME(), ', file ', @FileName, ': ', @current, ' MB, used ', @used,
                  ' MB, final target ', @FinalMB, ' MB, step ', @StepMB, ' MB, ',
                  CASE WHEN @lowPrio = 1 THEN 'WAIT_AT_LOW_PRIORITY' ELSE 'normal priority' END);
RAISERROR('%s', 0, 1, @msg) WITH NOWAIT;

IF @FinalMB < @used
BEGIN
    SET @msg = CONCAT('Note: the final target is below the used space; the file cannot get smaller than about ', @used, ' MB.');
    RAISERROR('%s', 0, 1, @msg) WITH NOWAIT;
END

WHILE @current > @FinalMB
BEGIN
    SET @step  += 1;
    SET @before = @current;
    SET @target = CASE WHEN @current - @StepMB < @FinalMB THEN @FinalMB ELSE @current - @StepMB END;
    SET @sql    = N'DBCC SHRINKFILE (N' + QUOTENAME(@FileName, '''') + N', ' + CAST(@target AS nvarchar(20)) + N')'
                + CASE WHEN @lowPrio = 1 THEN N' WITH WAIT_AT_LOW_PRIORITY (ABORT_AFTER_WAIT = SELF), NO_INFOMSGS'
                       ELSE N' WITH NO_INFOMSGS' END + N';';
    SET @start  = SYSDATETIME();

    BEGIN TRY
        EXEC sys.sp_executesql @sql;
    END TRY
    BEGIN CATCH
        SET @msg = CONCAT('Step ', @step, ' failed: ', ERROR_MESSAGE());
        RAISERROR('%s', 0, 1, @msg) WITH NOWAIT;
        BREAK;
    END CATCH

    SELECT @current = size / 128 FROM sys.database_files WHERE name = @FileName;

    SET @msg = CONCAT('Step ', @step, ': ', @before, ' MB -> ', @current, ' MB (target ', @target, ' MB, ',
                      DATEDIFF(SECOND, @start, SYSDATETIME()), ' s)');
    RAISERROR('%s', 0, 1, @msg) WITH NOWAIT;

    IF @current >= @before
    BEGIN
        RAISERROR('No progress in this step: the file cannot shrink further, or the shrink gave up waiting for a lock. Stopping.', 0, 1) WITH NOWAIT;
        BREAK;
    END
END

SELECT @current = size / 128,
       @used    = CAST(FILEPROPERTY(name, 'SpaceUsed') AS int) / 128
FROM   sys.database_files
WHERE  name = @FileName;

SET @msg = CONCAT('Finished: ', @FileName, ' is ', @current, ' MB, used ', @used, ' MB.');
RAISERROR('%s', 0, 1, @msg) WITH NOWAIT;
