SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
GO
USE ExcoShop;
GO

INSERT Inventory.Category (CategoryId, ParentId, Name, Node, SortOrder)
SELECT value, NULL, N'Kategori ' + CAST(value AS nvarchar(10)), hierarchyid::Parse('/' + CAST(value AS varchar(10)) + '/'), value
FROM GENERATE_SERIES(1, 10);

INSERT Inventory.Category (CategoryId, ParentId, Name, Node, SortOrder)
SELECT 10 + value, 1 + (value - 1) % 10, N'Alt kategori ' + CAST(value AS nvarchar(10)),
       hierarchyid::Parse('/' + CAST(1 + (value - 1) % 10 AS varchar(10)) + '/' + CAST(value AS varchar(10)) + '/'), value
FROM GENERATE_SERIES(1, 50);

INSERT Inventory.Category (CategoryId, ParentId, Name, Node, SortOrder)
SELECT 60 + value, 11 + (value - 1) % 50, N'Ürün grubu ' + CAST(value AS nvarchar(10)),
       hierarchyid::Parse('/' + CAST(1 + ((value - 1) % 50) % 10 AS varchar(10)) + '/' + CAST(1 + (value - 1) % 50 AS varchar(10)) + '/' + CAST(value AS varchar(10)) + '/'), value
FROM GENERATE_SERIES(1, 200);
GO

WITH fn AS (
    SELECT * FROM (VALUES (1, N'Ayşe'), (2, N'Çağrı'), (3, N'Gülşen'), (4, N'İsmail'), (5, N'Ömer'),
                          (6, N'Şükrü'), (7, N'Ümit'), (8, N'Ilgın'), (9, N'Doğan'), (10, N'Gökçe'),
                          (11, N'Işıl'), (12, N'Özge'), (13, N'Şebnem'), (14, N'Çiğdem'), (15, N'Ali'),
                          (16, N'Zeynep'), (17, N'Mehmet'), (18, N'Elif'), (19, N'Can'), (20, N'Büşra')) v (rn, fn)
), ln AS (
    SELECT * FROM (VALUES (1, N'Yılmaz'), (2, N'Öztürk'), (3, N'Çelik'), (4, N'Şahin'), (5, N'Kılıç'),
                          (6, N'Aydın'), (7, N'Güneş'), (8, N'Özdemir'), (9, N'Kaya'), (10, N'Demir'),
                          (11, N'Arslan'), (12, N'Koç'), (13, N'Kurt'), (14, N'Özkan'), (15, N'Erdem'),
                          (16, N'Taş'), (17, N'Aksoy'), (18, N'Çetin'), (19, N'Şimşek'), (20, N'Doğru')) v (rn, ln)
)
INSERT Sales.Customer (CustomerCode, Name, TaxNo, Email, Phone, Segment, CreditLimit, Balance, RiskScore,
                       DiscountRate, CountryCode, CityCode, BirthDate, CreatedAt, UpdatedAt, LastLogin, IsActive)
SELECT 'C' + RIGHT('0000000' + CAST(g.value AS varchar(7)), 7),
       fn.fn + N' ' + ln.ln + CASE WHEN g.value % 9 = 0 THEN N' Ltd. Şti.' ELSE N'' END,
       CASE WHEN g.value % 4 <> 0 THEN CAST(10000000000 + g.value * 7 AS char(11)) END,
       CASE WHEN g.value % 13 = 0 THEN NULL
            ELSE LOWER(TRANSLATE(fn.fn + N'.' + ln.ln, N'çğıİöşüÇĞÖŞÜ', N'cgiIosuCGOSU')) + CAST(g.value AS varchar(10)) + '@example.com' END,
       '+90 5' + CAST(30 + g.value % 70 AS varchar(2)) + ' ' + CAST(1000000 + (g.value * 7919) % 8999999 AS varchar(7)),
       CASE WHEN g.value % 20 = 0 THEN 'VIP' WHEN g.value % 5 = 0 THEN 'CORP' ELSE 'RETAIL' END,
       CASE WHEN g.value % 20 = 0 THEN 50000 + g.value % 100000 + 0.5678 ELSE ((g.value * 7919) % 2000000) / 100.0 + 0.0001 * (g.value % 10) END,
       CASE WHEN g.value % 7 = 0 THEN NULL ELSE ((CAST(g.value AS bigint) * 104729) % 25500000) / 100.0 - 5000 + 0.0001 * (g.value % 97) END,
       ((g.value * 7919) % 1000003) / 1000003.0,
       CAST(((g.value * 31) % 3500) / 10000.0 AS real),
       CASE WHEN g.value % 25 = 0 THEN 'DE' WHEN g.value % 40 = 0 THEN 'NL' ELSE 'TR' END,
       CAST(1 + g.value % 81 AS tinyint),
       CASE WHEN g.value % 6 = 0 THEN NULL ELSE DATEADD(day, (g.value * 37) % 20000, '1950-01-01') END,
       DATEADD(millisecond, g.value % 1000, DATEADD(second, g.value % 86400, DATEADD(day, (g.value * 13) % 2000, CAST('2020-01-01' AS datetime)))),
       CASE WHEN g.value % 3 = 0 THEN DATEADD(nanosecond, (g.value % 9999999) * 100, DATEADD(second, (g.value * 17) % 30000000, CAST('2026-01-01' AS datetime2(7)))) END,
       CASE g.value % 4
            WHEN 0 THEN TODATETIMEOFFSET(DATEADD(second, g.value % 5000000, CAST('2026-06-01 10:00:00' AS datetime2(7))), '+03:00')
            WHEN 1 THEN TODATETIMEOFFSET(DATEADD(second, g.value % 5000000, CAST('2026-06-01 10:00:00' AS datetime2(7))), '-05:00')
            WHEN 2 THEN TODATETIMEOFFSET(DATEADD(second, g.value % 5000000, CAST('2026-06-01 10:00:00' AS datetime2(7))), '+05:30')
       END,
       CASE WHEN g.value % 30 = 0 THEN 0 ELSE 1 END
FROM GENERATE_SERIES(1, 200000) g
JOIN fn ON fn.rn = 1 + g.value % 20
JOIN ln ON ln.rn = 1 + (g.value / 20) % 20
ORDER BY g.value;
GO

UPDATE Sales.Customer
   SET Notes = LEFT(N'Müşteri notu ' + CAST(CustomerId AS nvarchar(10)) + N'. ' + REPLICATE(N'ığüşöç ', 100), 200 + CustomerId % 300)
 WHERE CustomerId % 10 = 0;

UPDATE Sales.Customer
   SET Notes = N'Uzun not ' + CAST(CustomerId AS nvarchar(10)) + N' ' + REPLICATE(CAST(N'x' AS nvarchar(max)), 6000) + N' devamı ' + REPLICATE(CAST(N'y' AS nvarchar(max)), 4000) + N' son.'
 WHERE CustomerId % 1000 = 0;

UPDATE Sales.Customer SET Email = '' WHERE CustomerId = 13;
GO

WITH cities AS (
    SELECT * FROM (VALUES (0, N'İstanbul'), (1, N'İzmir'), (2, N'Ankara'), (3, N'Eskişehir'), (4, N'Muğla'),
                          (5, N'Şanlıurfa'), (6, N'Çanakkale'), (7, N'Diyarbakır'), (8, N'Kırşehir'), (9, N'Iğdır')) v (rn, city)
)
INSERT Sales.Address (CustomerId, AddressType, Line1, Line2, City, District, PostalCode, IsDefault)
SELECT c.CustomerId,
       CASE WHEN k.value = 1 THEN 'BILLING' ELSE 'SHIPPING' END,
       N'Atatürk Cad. No:' + CAST(c.CustomerId % 300 AS nvarchar(5)) + N' D:' + CAST(k.value AS nvarchar(2)),
       CASE WHEN c.CustomerId % 3 = 0 THEN N'Kat ' + CAST(c.CustomerId % 12 AS nvarchar(3)) END,
       ct.city,
       CASE c.CustomerId % 5 WHEN 0 THEN NULL WHEN 1 THEN 'Şişli' WHEN 2 THEN 'Üsküdar' WHEN 3 THEN 'Kadıköy' ELSE 'Çankaya' END,
       CAST(10000 + (c.CustomerId * 31) % 89999 AS varchar(10)),
       CASE WHEN k.value = 1 THEN 1 ELSE 0 END
FROM Sales.Customer c
CROSS JOIN GENERATE_SERIES(1, 2) k
JOIN cities ct ON ct.rn = c.CustomerId % 10
WHERE k.value = 1 OR c.CustomerId % 2 = 0;
GO

INSERT Inventory.Product (Sku, CategoryId, Name, Description, UnitPrice, ListPrice, WeightKg, Attributes, CreatedAt, Discontinued)
SELECT 'SKU-' + RIGHT('000000' + CAST(value AS varchar(6)), 6),
       61 + value % 200,
       N'Ürün ' + CAST(value AS nvarchar(10)) + CASE WHEN value % 7 = 0 THEN N' (çelik gövde)' ELSE N'' END,
       CASE WHEN value % 4 <> 0 THEN N'Açıklama: ' + REPLICATE(N'kaliteli ürün ğüşiöç ', 5 + value % 20) END,
       ((value * 7919) % 500000) / 100.0 + 1 + 0.0001 * (value % 10),
       ((value * 7919) % 500000) / 100.0 + 1.1234,
       CASE WHEN value % 10 <> 0 THEN ((value * 31) % 80000) / 1000.0 END,
       CASE WHEN value % 3 = 0 THEN
            N'{"color":"' + CASE value % 4 WHEN 0 THEN N'kırmızı' WHEN 1 THEN N'mavi' WHEN 2 THEN N'yeşil' ELSE N'siyah' END
            + N'","warranty_months":' + CAST(12 + value % 24 AS nvarchar(3))
            + N',"tags":["' + CASE WHEN value % 2 = 0 THEN N'yeni' ELSE N'indirim' END + N'","stok"],"dims":{"w":'
            + CAST(value % 100 AS nvarchar(3)) + N',"h":' + CAST((value * 3) % 100 AS nvarchar(3)) + N'}}'
       END,
       DATEADD(day, value % 1000, CAST('2023-01-01' AS datetime2(0))),
       CASE WHEN value % 50 = 0 THEN 1 ELSE 0 END
FROM GENERATE_SERIES(1, 20000)
ORDER BY value;

UPDATE Inventory.Product
   SET SpecXml = CAST(N'<spec><sku>' + Sku + N'</sku><material>'
                      + CASE ProductId % 3 WHEN 0 THEN N'çelik' WHEN 1 THEN N'alüminyum' ELSE N'plastik' END
                      + N'</material><voltage unit="V">' + CAST(110 + (ProductId % 2) * 110 AS nvarchar(4)) + N'</voltage></spec>' AS xml)
 WHERE ProductId % 2 = 0;

UPDATE Inventory.Product
   SET Image = 0x89504E470D0A1A0A + CAST(REPLICATE(CAST('img' + CAST(ProductId AS varchar(6)) AS varchar(max)), 200) AS varbinary(max))
 WHERE ProductId % 10 = 0;
GO

INSERT Inventory.ProductPrice (ProductId, Price)
SELECT ProductId, UnitPrice FROM Inventory.Product;

UPDATE Inventory.ProductPrice SET Price = Price * 1.10 WHERE ProductId % 20 = 0;
UPDATE Inventory.ProductPrice SET Price = Price * 1.05 WHERE ProductId % 40 = 0;
GO

INSERT Inventory.Warehouse (WarehouseId, Code, City)
VALUES (1, 'WH1', N'İstanbul'), (2, 'WH2', N'Ankara'), (3, 'WH3', N'İzmir'), (4, 'WH4', N'Bursa'),
       (5, 'WH5', N'Gaziantep'), (6, 'WH6', N'Trabzon'), (7, 'WH7', N'Konya'), (8, 'WH8', N'Muğla');

INSERT Inventory.Stock (WarehouseId, ProductId, QtyOnHand, ReorderLevel, LastCounted)
SELECT w.WarehouseId, p.ProductId, (p.ProductId * w.WarehouseId) % 500, 10 + p.ProductId % 40,
       CASE WHEN p.ProductId % 5 <> 0 THEN DATEADD(minute, p.ProductId % 15000, CAST('2026-11-01 08:00' AS smalldatetime)) END
FROM Inventory.Warehouse w
CROSS JOIN Inventory.Product p
WHERE (p.ProductId + w.WarehouseId) % 2 = 0;
GO

INSERT HR.Employee (EmployeeId, ManagerId, FullName, JobTitle, HireDate, Salary, Email)
SELECT value,
       CASE WHEN value = 1 THEN NULL WHEN value <= 10 THEN 1 WHEN value <= 60 THEN 2 + value % 9 ELSE 11 + value % 50 END,
       N'Çalışan ' + CAST(value AS nvarchar(5)),
       CASE WHEN value = 1 THEN N'Genel Müdür' WHEN value <= 10 THEN N'Direktör' WHEN value <= 60 THEN N'Müdür' ELSE N'Uzman' END,
       DATEADD(day, (value * 53) % 5000, '2010-01-01'),
       30000 + ((value * 7919) % 12000000) / 100.0,
       'emp' + CAST(value AS varchar(5)) + '@example.com'
FROM GENERATE_SERIES(1, 500)
ORDER BY value;
GO

INSERT Sales.[Order] (OrderId, CustomerId, OrderDate, Status, Channel, Currency, ShipTs, Note)
SELECT NEXT VALUE FOR Sales.OrderSeq,
       1 + (CAST(value AS bigint) * 7919) % 200000,
       DATEADD(millisecond, (value * 7) % 1000, DATEADD(second, (value * 17) % 86400, DATEADD(day, (value * 13) % 1095, CAST('2024-01-01' AS datetime)))),
       CASE WHEN value % 50 = 0 THEN 'CANCELLED' WHEN value % 10 = 0 THEN 'NEW' WHEN value % 5 = 0 THEN 'PAID'
            WHEN value % 3 = 0 THEN 'SHIPPED' ELSE 'DELIVERED' END,
       CASE value % 4 WHEN 0 THEN 'STORE' WHEN 1 THEN 'MOBILE' ELSE 'WEB' END,
       CASE WHEN value % 97 = 0 THEN 'EUR' ELSE 'TRY' END,
       CASE WHEN value % 10 NOT IN (0, 5)
            THEN TODATETIMEOFFSET(DATEADD(second, ((value * 13) % 1095) * 86400 + value % 40000, CAST('2024-01-02 09:00:00.123' AS datetime2(3))), '+03:00') END,
       CASE WHEN value % 25 = 0 THEN N'Kapıya bırakın. Zil çalışmıyor; lütfen arayın.' END
FROM GENERATE_SERIES(1, 2000000);
GO

INSERT Sales.OrderLine (OrderId, [LineNo], ProductId, Qty, UnitPrice, DiscountPct)
SELECT o.OrderId, x.value,
       p.ProductId,
       CASE WHEN (o.OrderId + x.value) % 9 = 0 THEN ROUND(1 + (o.OrderId % 100) / 7.0, 3) ELSE 1 + (o.OrderId + x.value) % 4 END,
       p.UnitPrice,
       CASE WHEN o.OrderId % 6 = 0 THEN 10 WHEN o.OrderId % 11 = 0 THEN 12.5 ELSE 0 END
FROM Sales.[Order] o
CROSS JOIN GENERATE_SERIES(1, 5) x
JOIN Inventory.Product p ON p.ProductId = 1 + (o.OrderId * 31 + x.value * 7) % 20000
WHERE x.value <= 1 + o.OrderId % 5;
GO

UPDATE o
   SET TotalAmount = ROUND(s.Total, 2)
  FROM Sales.[Order] o
  JOIN (SELECT OrderId, SUM(LineTotal) Total FROM Sales.OrderLine GROUP BY OrderId) s ON s.OrderId = o.OrderId;
GO

INSERT Sales.Payment (OrderId, Method, Amount, PaidAt, CardLast4, Status)
SELECT o.OrderId,
       CASE o.OrderId % 10 WHEN 0 THEN 'TRANSFER' WHEN 1 THEN 'EFT' WHEN 2 THEN 'WALLET' ELSE 'CARD' END,
       o.TotalAmount,
       DATEADD(millisecond, o.OrderId % 1000, DATEADD(second, o.OrderId % 7200, CAST(o.OrderDate AS datetime2(3)))),
       CASE WHEN o.OrderId % 10 NOT IN (0, 1, 2) THEN RIGHT('0000' + CAST((o.OrderId * 7) % 10000 AS varchar(4)), 4) END,
       CASE WHEN o.OrderId % 400 = 0 THEN 'REFUNDED' ELSE 'OK' END
FROM Sales.[Order] o
WHERE o.Status IN ('PAID', 'SHIPPED', 'DELIVERED')
ORDER BY o.OrderId;
GO

INSERT Sales.Invoice (InvoiceId, InvoiceNo, OrderId, InvoiceDate, Amount, TaxAmount)
SELECT ROW_NUMBER() OVER (ORDER BY o.OrderId),
       'INV' + CONVERT(char(8), o.OrderDate, 112) + '-' + RIGHT('00000000' + CAST(o.OrderId AS varchar(8)), 8),
       o.OrderId,
       DATEADD(day, 1, CAST(o.OrderDate AS date)),
       o.TotalAmount + 0.0049,
       CASE WHEN o.TotalAmount * 0.20 < 214748 THEN o.TotalAmount * 0.20 + 0.0001 ELSE 214748 END
FROM Sales.[Order] o
WHERE o.Status = 'DELIVERED' AND o.OrderId % 2 = 0;

UPDATE Sales.Invoice
   SET PdfDoc = CAST('%PDF-1.4 ' AS varbinary(max)) + CAST(REPLICATE(CAST('fatura ' + InvoiceNo AS varchar(max)), 70) AS varbinary(max))
 WHERE InvoiceId % 500 = 0;
GO

DECLARE @i int = 1;
WHILE @i <= 1500
BEGIN
    INSERT dbo.Document (DocumentId, CustomerId, Title, Body, Content, MimeType)
    VALUES (@i, 1 + (@i * 13) % 200000, N'Sözleşme ' + CAST(@i AS nvarchar(5)) + N' – Şartlar',
            REPLICATE(N'Madde: ığüşöçİ. ', 1 + @i % 4),
            CAST(REPLICATE(CAST('doc' + CAST(@i AS varchar(5)) AS varchar(max)),
                           CASE WHEN @i <= 10 THEN 2 * 1024 * 1024 ELSE 10240 + (@i * 7919) % 190000 END / (3 + LEN(CAST(@i AS varchar(5))))) AS varbinary(max)),
            CASE WHEN @i % 3 = 0 THEN 'application/pdf' ELSE 'image/png' END);
    SET @i += 1;
END;
UPDATE dbo.Document SET Checksum = HASHBYTES('SHA1', Content);
GO

INSERT dbo.LegacyNote (NoteId, CustomerId, NoteText, NoteNText, Picture, Extra, Flag, NotedAt)
SELECT c.rn,
       c.CustomerId,
       CAST('Eski sistem notu: ' + c.CustomerCode + ' - çağrı merkezi ığüşöç' AS varchar(200)),
       CAST(N'Unicode not: ' + c.Name AS nvarchar(300)),
       CASE WHEN c.rn % 10 = 0 THEN CAST(REPLICATE(CAST('pic' AS varchar(max)), 300) AS varbinary(max)) END,
       CASE c.rn % 5
            WHEN 0 THEN CAST(c.CustomerId AS sql_variant)
            WHEN 1 THEN CAST(c.Name AS sql_variant)
            WHEN 2 THEN CAST(c.CreatedAt AS sql_variant)
            WHEN 3 THEN CAST(CAST(c.CustomerId / 7.0 AS decimal(12, 4)) AS sql_variant)
       END,
       CAST(c.rn % 256 AS tinyint),
       DATEADD(minute, c.CustomerId % 500000, CAST('2020-01-01' AS smalldatetime))
FROM (SELECT ROW_NUMBER() OVER (ORDER BY CustomerId) AS rn, CustomerId, CustomerCode, Name, CreatedAt
        FROM Sales.Customer WHERE CustomerId % 40 = 0) c;
GO

INSERT dbo.EdgeValue (Id, Label, NDecimal, NFloat, NReal, NMoney, NSmallMoney, NTiny, NBit, DDate, DDatetime, DSmall,
                      DDatetime2, DOffset, TTime, SVarchar, SNVarchar, SChar, BVarbinary, GGuid)
VALUES
 (1, 'typical', 123.456, 3.14159265358979, 2.5, 1234.5678, 12.3456, 42, 1, '2026-12-20', '2026-12-20 13:45:10.123',
  '2026-12-20 13:45', '2026-12-20 13:45:10.1234567', '2026-12-20 13:45:10.1234567 +03:00', '13:45:10.1234567',
  'normal', N'ğüşıöç', 'abc', 0xDEADBEEF, 'F3C1A3B0-1C2D-4E5F-8A9B-0C1D2E3F4A5B'),
 (2, 'limits', 9999999999999999999999999999.9999999999, 1.79E+308, 3.4E+38, 922337203685477.5807, 214748.3647, 255, 0,
  '0001-01-01', '1753-01-01 00:00:00.000', '1900-01-01 00:00', '0001-01-01 00:00:00.0000000', '0001-01-01 00:00:00 -12:00',
  '00:00:00', REPLICATE('x', 100), N'İIıi', 'Z', 0x00, '00000000-0000-0000-0000-000000000000'),
 (3, 'upper limits', -9999999999999999999999999999.9999999999, -2.23E-308, -1.18E-38, -922337203685477.5808, -214748.3648, 0, NULL,
  '9999-12-31', '9999-12-31 23:59:59.997', '2079-06-06 23:59', '9999-12-31 23:59:59.9999999', '9999-12-31 23:59:59.9999999 +14:00',
  '23:59:59.9999999', '', N'', '', 0x, 'FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF'),
 (4, 'datetime rounding', 0.0000000001, 4.9E-324, 1.4E-45, 0.0001, 0.0001, 1, 1, NULL, '2026-12-20 10:00:00.001',
  '2026-12-20 10:00:29', '2026-12-20 10:00:00.0000001', '2026-12-20 10:00:00.0000001 +00:00', '00:00:00.0000001',
  'trailing   ', N'Ⅻ € ✓ 😀', 'pad', NULL, NULL),
 (5, 'nulls', NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, '2026-12-20 10:00:00.005', '2026-12-20 10:00:30', NULL, NULL, NULL,
  NULL, NULL, NULL, NULL, NULL);
GO

UPDATE STATISTICS Sales.Customer;
UPDATE STATISTICS Sales.[Order];
UPDATE STATISTICS Sales.OrderLine;
GO
