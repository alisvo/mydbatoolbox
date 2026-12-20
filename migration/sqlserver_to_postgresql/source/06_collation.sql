SET NOCOUNT ON;
GO

USE ExcoShop;
GO
CREATE TABLE dbo.CollationTest (
    Id    int IDENTITY(1, 1) NOT NULL CONSTRAINT PK_CollationTest PRIMARY KEY,
    VName varchar(100)  NOT NULL,
    NName nvarchar(100) NOT NULL
);
CREATE TABLE dbo.CodeTest (
    Code varchar(20) NOT NULL CONSTRAINT UQ_CodeTest UNIQUE
);
CREATE TABLE dbo.CodeTestResult (
    Seq     int          NOT NULL PRIMARY KEY,
    Code    nvarchar(20) NOT NULL,
    Outcome varchar(20)  NOT NULL
);
GO

USE ExcoShopLatin;
GO
CREATE TABLE dbo.CollationTest (
    Id    int IDENTITY(1, 1) NOT NULL CONSTRAINT PK_CollationTest PRIMARY KEY,
    VName varchar(100)  NOT NULL,
    NName nvarchar(100) NOT NULL
);
CREATE TABLE dbo.CodeTest (
    Code varchar(20) NOT NULL CONSTRAINT UQ_CodeTest UNIQUE
);
CREATE TABLE dbo.CodeTestResult (
    Seq     int          NOT NULL PRIMARY KEY,
    Code    nvarchar(20) NOT NULL,
    Outcome varchar(20)  NOT NULL
);
GO

DECLARE @db sysname;
DECLARE dbs CURSOR LOCAL FAST_FORWARD FOR SELECT name FROM sys.databases WHERE name IN ('ExcoShop', 'ExcoShopLatin');
OPEN dbs;
FETCH NEXT FROM dbs INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    DECLARE @sql nvarchar(max) = N'
USE ' + QUOTENAME(@db) + N';
INSERT dbo.CollationTest (VName, NName)
SELECT v, v FROM (VALUES
    (N''İstanbul''), (N''istanbul''), (N''ISTANBUL''), (N''Istanbul''), (N''ılık''), (N''ILIK''), (N''Ilık''),
    (N''Iğdır''), (N''iğdir''), (N''Şişli''), (N''şişli''), (N''SISLI''), (N''Sisli''), (N''Çanakkale''), (N''canakkale''),
    (N''Ağrı''), (N''agri''), (N''Öztürk''), (N''ozturk''), (N''Ümit''), (N''umit''), (N''ACTIVE''), (N''active''),
    (N''Active''), (N''Zeynep''), (N''Can''), (N''Selin''), (N''Oya''), (N''ali''), (N''Ali  '')) t (v);

DECLARE @codes TABLE (Seq int, Code nvarchar(20));
INSERT @codes VALUES (1, N''active''), (2, N''ACTIVE''), (3, N''Active''), (4, N''istanbul''), (5, N''İSTANBUL''),
                     (6, N''ISTANBUL''), (7, N''ılık''), (8, N''ILIK''), (9, N''iğdir''), (10, N''IĞDIR''), (11, N''İĞDİR''),
                     (12, N''şişli''), (13, N''ŞİŞLİ''), (14, N''sisli''), (15, N''code''), (16, N''code  '');
DECLARE @seq int, @code nvarchar(20);
DECLARE cc CURSOR LOCAL FAST_FORWARD FOR SELECT Seq, Code FROM @codes ORDER BY Seq;
OPEN cc;
FETCH NEXT FROM cc INTO @seq, @code;
WHILE @@FETCH_STATUS = 0
BEGIN
    BEGIN TRY
        INSERT dbo.CodeTest (Code) VALUES (@code);
        INSERT dbo.CodeTestResult VALUES (@seq, @code, ''inserted'');
    END TRY
    BEGIN CATCH
        INSERT dbo.CodeTestResult VALUES (@seq, @code, ''duplicate'');
    END CATCH;
    FETCH NEXT FROM cc INTO @seq, @code;
END;
CLOSE cc;
DEALLOCATE cc;';
    EXEC sys.sp_executesql @sql;
    FETCH NEXT FROM dbs INTO @db;
END;
CLOSE dbs;
DEALLOCATE dbs;
GO
