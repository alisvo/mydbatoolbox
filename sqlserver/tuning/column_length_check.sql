SET NOCOUNT ON;

DECLARE @SchemaName SYSNAME = N'dbo';
DECLARE @TableName  SYSNAME = N'YourTable';
DECLARE @ColumnName SYSNAME = N'YourColumn';

DECLARE @FullName NVARCHAR(517) = QUOTENAME(@SchemaName) + N'.' + QUOTENAME(@TableName);

IF COL_LENGTH(@FullName, @ColumnName) IS NULL
BEGIN
    DECLARE @Err NVARCHAR(2048) = N'Column not found: ' + @FullName + N'.' + COALESCE(QUOTENAME(@ColumnName), N'<NULL>');
    THROW 51000, @Err, 1;
END;

DECLARE @Declared NVARCHAR(128) =
(
    SELECT ty.name + CASE
               WHEN ty.name IN (N'nvarchar', N'nchar') THEN N'(' + CASE WHEN c.max_length = -1 THEN N'max' ELSE CONVERT(NVARCHAR(10), c.max_length / 2) END + N')'
               WHEN ty.name IN (N'varchar', N'char', N'varbinary', N'binary') THEN N'(' + CASE WHEN c.max_length = -1 THEN N'max' ELSE CONVERT(NVARCHAR(10), c.max_length) END + N')'
               ELSE N''
           END
    FROM sys.columns AS c
    JOIN sys.types AS ty ON ty.user_type_id = c.user_type_id
    WHERE c.object_id = OBJECT_ID(@FullName)
      AND c.name = @ColumnName
);

DECLARE @Col NVARCHAR(258) = QUOTENAME(@ColumnName);
DECLARE @LenCol NVARCHAR(300) =
(
    SELECT CASE TYPE_NAME(c.system_type_id)
               WHEN N'text'  THEN N'CAST(' + @Col + N' AS varchar(max))'
               WHEN N'ntext' THEN N'CAST(' + @Col + N' AS nvarchar(max))'
               WHEN N'xml'   THEN N'CAST(' + @Col + N' AS nvarchar(max))'
               WHEN N'image' THEN N'CAST(' + @Col + N' AS varbinary(max))'
               ELSE @Col
           END
    FROM sys.columns AS c
    WHERE c.object_id = OBJECT_ID(@FullName)
      AND c.name = @ColumnName
);

DECLARE @Sql NVARCHAR(MAX) = N'
SELECT
    @pDeclared                                             AS declared_type,
    COUNT_BIG(*)                                           AS total_rows,
    COUNT_BIG(CASE WHEN ' + @Col + N' IS NOT NULL THEN 1 END) AS non_null_rows,
    MAX(LEN(' + @LenCol + N'))                             AS max_len_chars,
    CAST(AVG(CAST(LEN(' + @LenCol + N') AS decimal(18,2))) AS decimal(18,2)) AS avg_len_chars,
    MAX(DATALENGTH(' + @Col + N'))                         AS max_bytes,
    CAST(AVG(CAST(DATALENGTH(' + @Col + N') AS decimal(18,2))) AS decimal(18,2)) AS avg_bytes
FROM ' + @FullName + N';';

EXEC sys.sp_executesql @Sql, N'@pDeclared NVARCHAR(128)', @pDeclared = @Declared;
