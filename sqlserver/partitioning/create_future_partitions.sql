SET NOCOUNT ON;

DECLARE @TableName nvarchar(300) = N'dbo.orders';
DECLARE @Step varchar(10) = 'MONTH';
DECLARE @Ahead int = 6;

DECLARE @FunctionId int, @FunctionName sysname, @Type sysname, @Scale int, @Right bit, @Fanout int;
DECLARE @Last datetime2(7), @LastRows bigint, @Until datetime2(7), @Next datetime2(7);
DECLARE @SchemeSql nvarchar(max), @TypeText nvarchar(60);
DECLARE @out TABLE (id int IDENTITY(1, 1), command nvarchar(max));

SELECT @FunctionId = pf.function_id, @FunctionName = pf.name, @Right = pf.boundary_value_on_right,
       @Fanout = pf.fanout, @Type = ty.name, @Scale = pp.scale
FROM sys.indexes i
JOIN sys.partition_schemes ps    ON ps.data_space_id = i.data_space_id
JOIN sys.partition_functions pf  ON pf.function_id = ps.function_id
JOIN sys.partition_parameters pp ON pp.function_id = pf.function_id AND pp.parameter_id = 1
JOIN sys.types ty                ON ty.user_type_id = pp.system_type_id
WHERE i.object_id = OBJECT_ID(@TableName) AND i.index_id IN (0, 1);

IF @FunctionId IS NULL
    THROW 50000, 'The table does not exist or is not partitioned.', 1;
IF @Right = 0
    THROW 50000, 'Only RANGE RIGHT functions are supported.', 1;
IF @Type NOT IN (N'date', N'datetime', N'datetime2', N'smalldatetime')
    THROW 50000, 'Only date, datetime, datetime2 and smalldatetime are supported.', 1;
IF @Step NOT IN ('DAY', 'MONTH', 'YEAR')
    THROW 50000, '@Step must be DAY, MONTH or YEAR.', 1;

SELECT @Last = CONVERT(datetime2(7), value)
FROM sys.partition_range_values
WHERE function_id = @FunctionId AND boundary_id = @Fanout - 1;

IF @Last IS NULL
    THROW 50000, 'The partition function has no boundary to continue from. Add the first one by hand.', 1;

SELECT @LastRows = SUM(s.row_count)
FROM sys.dm_db_partition_stats s
JOIN sys.indexes i            ON i.object_id = s.object_id AND i.index_id = s.index_id AND i.index_id IN (0, 1)
JOIN sys.partition_schemes ps ON ps.data_space_id = i.data_space_id
WHERE ps.function_id = @FunctionId AND s.partition_number = @Fanout;

SELECT @SchemeSql = STRING_AGG(CONVERT(nvarchar(max),
           N'ALTER PARTITION SCHEME ' + QUOTENAME(ps.name) + N' NEXT USED ' + QUOTENAME(fg.name) + N';'), N' ')
FROM sys.partition_schemes ps
JOIN sys.destination_data_spaces dds ON dds.partition_scheme_id = ps.data_space_id AND dds.destination_id = @Fanout
JOIN sys.filegroups fg               ON fg.data_space_id = dds.data_space_id
WHERE ps.function_id = @FunctionId;

SET @TypeText = @Type + CASE WHEN @Type = N'datetime2' THEN N'(' + CONVERT(nvarchar(2), @Scale) + N')' ELSE N'' END;
SET @Until = CASE @Step WHEN 'DAY' THEN DATEADD(day, @Ahead, SYSDATETIME())
                        WHEN 'MONTH' THEN DATEADD(month, @Ahead, SYSDATETIME())
                        ELSE DATEADD(year, @Ahead, SYSDATETIME()) END;

IF @LastRows > 0
    INSERT INTO @out (command)
    VALUES (CONCAT(N'PRINT ''WARNING: the last partition holds ', @LastRows, N' rows. Rows at or after the first new boundary are moved while the table is blocked.'';'));

INSERT INTO @out (command) VALUES (N'SET LOCK_TIMEOUT 2000;');

DECLARE @n int = 1;
WHILE @n <= 15000
BEGIN
    SET @Next = CASE @Step WHEN 'DAY' THEN DATEADD(day, @n, @Last)
                           WHEN 'MONTH' THEN DATEADD(month, @n, @Last)
                           ELSE DATEADD(year, @n, @Last) END;
    IF @Next > @Until BREAK;
    INSERT INTO @out (command)
    VALUES (@SchemeSql),
           (N'ALTER PARTITION FUNCTION ' + QUOTENAME(@FunctionName) + N'() SPLIT RANGE (CONVERT(' + @TypeText + N', '''
            + CONVERT(nvarchar(19), @Next, 126) + N''', 126));');
    SET @n += 1;
END;

SELECT command FROM @out WHERE @n > 1 ORDER BY id;
