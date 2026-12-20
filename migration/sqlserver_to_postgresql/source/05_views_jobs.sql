SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
USE ExcoShop;
GO

CREATE OR ALTER VIEW Sales.vCustomerOrders
AS
SELECT c.CustomerId, c.CustomerCode, c.Name,
       CASE c.Segment WHEN 'VIP' THEN N'Önemli' WHEN 'CORP' THEN N'Kurumsal' ELSE N'Bireysel' END AS SegmentTr,
       ISNULL(o.OrderCnt, 0) AS OrderCnt,
       ISNULL(o.Total, 0) AS TotalSpent,
       IIF(c.Email IS NULL OR c.Email = '', N'Yok', N'Var') AS HasEmail,
       dbo.fnCustomerTier(c.Balance) AS Tier
  FROM Sales.Customer c
  LEFT JOIN (SELECT CustomerId, COUNT(*) AS OrderCnt, SUM(TotalAmount) AS Total
               FROM Sales.[Order] WHERE Status <> 'CANCELLED' GROUP BY CustomerId) o
         ON o.CustomerId = c.CustomerId;
GO

CREATE OR ALTER VIEW Sales.vOrderSummary
AS
SELECT OrderId, CustomerId, OrderDate, TotalAmount,
       SUM(TotalAmount) OVER (PARTITION BY CustomerId ORDER BY OrderDate, OrderId ROWS UNBOUNDED PRECEDING) AS RunningTotal,
       ROW_NUMBER() OVER (PARTITION BY CustomerId ORDER BY OrderDate DESC, OrderId DESC) AS RecencyRank,
       LAG(OrderDate) OVER (PARTITION BY CustomerId ORDER BY OrderDate, OrderId) AS PrevOrderDate,
       DATEDIFF(day, LAG(OrderDate) OVER (PARTITION BY CustomerId ORDER BY OrderDate, OrderId), OrderDate) AS DaysSincePrev
  FROM Sales.[Order]
 WHERE Status <> 'CANCELLED';
GO

CREATE OR ALTER VIEW Sales.vRecentOrders
AS
SELECT TOP (100) OrderId, CustomerId, OrderDate, TotalAmount
  FROM Sales.[Order]
 ORDER BY OrderDate DESC, OrderId DESC;
GO

CREATE OR ALTER VIEW Sales.vCustomerContact
AS
SELECT c.CustomerId, c.Name, c.Email, c.Phone, a.AddressId, a.Line1, a.City
  FROM Sales.Customer c
  JOIN Sales.Address a ON a.CustomerId = c.CustomerId AND a.AddressType = 'BILLING';
GO

CREATE OR ALTER VIEW Inventory.vProductDetails
AS
SELECT p.ProductId, p.Sku, p.Name,
       JSON_VALUE(p.Attributes, '$.color') AS Color,
       CAST(JSON_VALUE(p.Attributes, '$.warranty_months') AS int) AS WarrantyMonths,
       CAST(JSON_VALUE(p.Attributes, '$.dims.w') AS int) AS Width,
       p.SpecXml.value('(/spec/material/text())[1]', 'nvarchar(30)') AS Material,
       p.SpecXml.value('(/spec/voltage/text())[1]', 'int') AS Voltage,
       DATALENGTH(p.Image) AS ImageBytes
  FROM Inventory.Product p;
GO

CREATE OR ALTER VIEW Inventory.vCategoryTree
AS
WITH tree AS (
    SELECT CategoryId, ParentId, Name, 1 AS Depth, CAST(N'/' + Name AS nvarchar(4000)) AS Path
      FROM Inventory.Category WHERE ParentId IS NULL
    UNION ALL
    SELECT c.CategoryId, c.ParentId, c.Name, t.Depth + 1, CAST(t.Path + N'/' + c.Name AS nvarchar(4000))
      FROM Inventory.Category c JOIN tree t ON c.ParentId = t.CategoryId
)
SELECT t.CategoryId, t.ParentId, t.Name, t.Depth, t.Path,
       c.Node.ToString() AS NodePath, c.Node.GetLevel() AS NodeLevel,
       CASE WHEN EXISTS (SELECT 1 FROM Inventory.Category ch WHERE ch.ParentId = t.CategoryId) THEN 0 ELSE 1 END AS IsLeaf
  FROM tree t
  JOIN Inventory.Category c ON c.CategoryId = t.CategoryId;
GO

CREATE OR ALTER VIEW Sales.vDailySales
WITH SCHEMABINDING
AS
SELECT CAST(OrderDate AS date) AS SalesDay, Channel, COUNT_BIG(*) AS OrderCnt, SUM(TotalAmount) AS Revenue
  FROM Sales.[Order]
 WHERE Status <> 'CANCELLED'
 GROUP BY CAST(OrderDate AS date), Channel;
GO
CREATE UNIQUE CLUSTERED INDEX CX_vDailySales ON Sales.vDailySales (SalesDay, Channel);
GO

CREATE OR ALTER TRIGGER Sales.trgCustomerContactUpdate
ON Sales.vCustomerContact
INSTEAD OF UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE c SET Email = i.Email, Phone = i.Phone
      FROM Sales.Customer c JOIN inserted i ON i.CustomerId = c.CustomerId;
    UPDATE a SET Line1 = i.Line1, City = i.City
      FROM Sales.Address a JOIN inserted i ON i.AddressId = a.AddressId;
END;
GO

GRANT SELECT ON SCHEMA::Sales TO ExcoRead;
GRANT SELECT ON SCHEMA::Inventory TO ExcoRead;
GRANT EXECUTE ON Sales.usp_GetTopCustomers TO ExcoRead;
GRANT EXECUTE ON Sales.usp_CustomerSummary TO ExcoRead;
GRANT SELECT ON Sales.fnCustomerOrders TO ExcoRead;
GRANT SELECT ON Sales.fnSalesByMonth TO ExcoRead;
GRANT SELECT, INSERT, UPDATE, DELETE ON Sales.[Order] TO ExcoWrite;
GRANT SELECT, INSERT, UPDATE, DELETE ON Sales.OrderLine TO ExcoWrite;
GRANT SELECT, INSERT, UPDATE ON Sales.Payment TO ExcoWrite;
GRANT EXECUTE ON Sales.usp_CreateOrder TO ExcoWrite;
GRANT EXECUTE ON Sales.usp_PayOrder TO ExcoWrite;
GRANT EXECUTE ON Sales.usp_ShipOrder TO ExcoWrite;
GRANT EXECUTE ON Sales.usp_CancelOrder TO ExcoWrite;
GRANT EXECUTE ON TYPE::Sales.OrderItemType TO ExcoWrite;
GO

USE msdb;
GO
EXEC dbo.sp_add_job @job_name = N'ExcoShop - refresh balances', @description = N'VIP müşteri bakiyelerini yeniden hesaplar';
EXEC dbo.sp_add_jobstep @job_name = N'ExcoShop - refresh balances', @step_name = N'recalc', @subsystem = N'TSQL',
     @database_name = N'ExcoShop', @command = N'EXEC dbo.usp_RecalcBalances @Segment = ''VIP'';';
EXEC dbo.sp_add_schedule @schedule_name = N'ExcoShop daily 02:00', @freq_type = 4, @freq_interval = 1, @active_start_time = 20000;
EXEC dbo.sp_attach_schedule @job_name = N'ExcoShop - refresh balances', @schedule_name = N'ExcoShop daily 02:00';
EXEC dbo.sp_add_jobserver @job_name = N'ExcoShop - refresh balances';

EXEC dbo.sp_add_job @job_name = N'ExcoShop - purge events';
EXEC dbo.sp_add_jobstep @job_name = N'ExcoShop - purge events', @step_name = N'purge', @subsystem = N'TSQL',
     @database_name = N'ExcoShop', @command = N'EXEC dbo.usp_PurgeEvents @Days = 90;';
EXEC dbo.sp_add_schedule @schedule_name = N'ExcoShop weekly sunday 03:00', @freq_type = 8, @freq_interval = 1,
     @freq_recurrence_factor = 1, @active_start_time = 30000;
EXEC dbo.sp_attach_schedule @job_name = N'ExcoShop - purge events', @schedule_name = N'ExcoShop weekly sunday 03:00';
EXEC dbo.sp_add_jobserver @job_name = N'ExcoShop - purge events';
GO
