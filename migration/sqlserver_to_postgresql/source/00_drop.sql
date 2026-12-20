SET NOCOUNT ON;
GO
IF DB_ID('ExcoShop') IS NOT NULL
BEGIN
    ALTER DATABASE ExcoShop SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
    DROP DATABASE ExcoShop;
END;
IF DB_ID('ExcoShopLatin') IS NOT NULL
BEGIN
    ALTER DATABASE ExcoShopLatin SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
    DROP DATABASE ExcoShopLatin;
END;
IF EXISTS (SELECT 1 FROM sys.server_principals WHERE name = 'exco_app')    DROP LOGIN exco_app;
IF EXISTS (SELECT 1 FROM sys.server_principals WHERE name = 'exco_report') DROP LOGIN exco_report;
GO
USE msdb;
GO
IF EXISTS (SELECT 1 FROM dbo.sysjobs WHERE name = N'ExcoShop - refresh balances') EXEC dbo.sp_delete_job @job_name = N'ExcoShop - refresh balances';
IF EXISTS (SELECT 1 FROM dbo.sysjobs WHERE name = N'ExcoShop - purge events')     EXEC dbo.sp_delete_job @job_name = N'ExcoShop - purge events';
GO
