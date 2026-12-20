SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
USE ExcoShop;
GO

CREATE SEQUENCE Sales.OrderSeq AS bigint START WITH 1 INCREMENT BY 1 CACHE 1000;
CREATE SEQUENCE Sales.InvoiceSeq AS int START WITH 1 INCREMENT BY 1 MAXVALUE 999999 CYCLE;
GO

CREATE PARTITION FUNCTION pfOrderMonth (datetime)
AS RANGE RIGHT FOR VALUES ('2024-01-01', '2024-07-01', '2025-01-01', '2025-07-01', '2026-01-01', '2026-07-01', '2027-01-01');
GO
CREATE PARTITION SCHEME psOrderMonth AS PARTITION pfOrderMonth ALL TO ([PRIMARY]);
GO

CREATE TYPE Sales.OrderItemType AS TABLE (
    ProductId int            NOT NULL,
    Qty       decimal(10, 3) NOT NULL,
    PRIMARY KEY (ProductId)
);
GO

CREATE TABLE Inventory.Category (
    CategoryId int           NOT NULL CONSTRAINT PK_Category PRIMARY KEY,
    ParentId   int           NULL CONSTRAINT FK_Category_Parent REFERENCES Inventory.Category (CategoryId),
    Name       nvarchar(100) NOT NULL,
    Node       hierarchyid   NULL,
    SortOrder  smallint      NOT NULL CONSTRAINT DF_Category_SortOrder DEFAULT 0
);

CREATE TABLE Sales.Customer (
    CustomerId   int IDENTITY(1, 1) NOT NULL CONSTRAINT PK_Customer PRIMARY KEY CLUSTERED,
    CustomerCode varchar(20)       NOT NULL CONSTRAINT UQ_Customer_Code UNIQUE,
    Name         nvarchar(200)     NOT NULL,
    TaxNo        char(11)          NULL,
    Email        varchar(320)      NULL,
    Phone        varchar(30)       NULL,
    Segment      varchar(10)       NOT NULL CONSTRAINT DF_Customer_Segment DEFAULT 'RETAIL'
                                   CONSTRAINT CK_Customer_Segment CHECK (Segment IN ('RETAIL', 'CORP', 'VIP')),
    CreditLimit  money             NOT NULL CONSTRAINT DF_Customer_CreditLimit DEFAULT 0,
    Balance      decimal(18, 4)    NULL,
    RiskScore    float             NULL,
    DiscountRate real              NULL,
    CountryCode  char(2)           NOT NULL CONSTRAINT DF_Customer_Country DEFAULT 'TR',
    CityCode     tinyint           NULL,
    BirthDate    date              NULL,
    CreatedAt    datetime          NOT NULL CONSTRAINT DF_Customer_CreatedAt DEFAULT GETDATE(),
    UpdatedAt    datetime2(7)      NULL,
    LastLogin    datetimeoffset(7) NULL,
    IsActive     bit               NOT NULL CONSTRAINT DF_Customer_IsActive DEFAULT 1,
    Notes        nvarchar(max)     NULL,
    NameUpper    AS UPPER(Name),
    RowVer       rowversion        NOT NULL,
    CONSTRAINT CK_Customer_Credit CHECK (CreditLimit >= 0 AND (Segment <> 'VIP' OR CreditLimit >= 10000))
);

CREATE UNIQUE INDEX UX_Customer_Email ON Sales.Customer (Email) WHERE Email IS NOT NULL;
CREATE INDEX IX_Customer_Segment ON Sales.Customer (Segment, CountryCode) INCLUDE (Name);

CREATE TABLE Sales.Address (
    AddressId   int IDENTITY(1, 1) NOT NULL CONSTRAINT PK_Address PRIMARY KEY,
    CustomerId  int           NOT NULL CONSTRAINT FK_Address_Customer REFERENCES Sales.Customer (CustomerId) ON DELETE CASCADE,
    AddressType varchar(10)   NOT NULL CONSTRAINT CK_Address_Type CHECK (AddressType IN ('BILLING', 'SHIPPING')),
    Line1       nvarchar(200) NOT NULL,
    Line2       nvarchar(200) NULL,
    City        nvarchar(80)  NOT NULL,
    District    varchar(80)   NULL,
    PostalCode  varchar(10)   NULL,
    IsDefault   bit           NOT NULL CONSTRAINT DF_Address_IsDefault DEFAULT 0
);
CREATE INDEX IX_Address_Customer ON Sales.Address (CustomerId) INCLUDE (City, District);

CREATE TABLE Inventory.Product (
    ProductId    int IDENTITY(1, 1) NOT NULL CONSTRAINT PK_Product PRIMARY KEY,
    Sku          varchar(30)    NOT NULL CONSTRAINT UQ_Product_Sku UNIQUE,
    CategoryId   int            NOT NULL CONSTRAINT FK_Product_Category REFERENCES Inventory.Category (CategoryId),
    Name         nvarchar(200)  NOT NULL,
    Description  nvarchar(max)  NULL,
    UnitPrice    decimal(12, 4) NOT NULL CONSTRAINT CK_Product_Price CHECK (UnitPrice >= 0),
    ListPrice    money          NULL,
    WeightKg     decimal(8, 3)  NULL,
    Attributes   nvarchar(max)  NULL CONSTRAINT CK_Product_Attributes CHECK (ISJSON(Attributes) = 1),
    SpecXml      xml            NULL,
    Image        varbinary(max) NULL,
    Discontinued bit            NOT NULL CONSTRAINT DF_Product_Discontinued DEFAULT 0,
    CreatedAt    datetime2(0)   NOT NULL CONSTRAINT DF_Product_CreatedAt DEFAULT SYSDATETIME()
);
CREATE INDEX IX_Product_Category ON Inventory.Product (CategoryId);
CREATE INDEX IX_Product_Active ON Inventory.Product (Name) WHERE Discontinued = 0;

CREATE TABLE Inventory.Warehouse (
    WarehouseId smallint     NOT NULL CONSTRAINT PK_Warehouse PRIMARY KEY,
    Code        varchar(10)  NOT NULL CONSTRAINT UQ_Warehouse_Code UNIQUE,
    City        nvarchar(80) NOT NULL
);

CREATE TABLE Inventory.Stock (
    WarehouseId  smallint       NOT NULL CONSTRAINT FK_Stock_Warehouse REFERENCES Inventory.Warehouse (WarehouseId),
    ProductId    int            NOT NULL CONSTRAINT FK_Stock_Product REFERENCES Inventory.Product (ProductId),
    QtyOnHand    decimal(12, 3) NOT NULL CONSTRAINT DF_Stock_Qty DEFAULT 0,
    ReorderLevel decimal(12, 3) NOT NULL CONSTRAINT DF_Stock_Reorder DEFAULT 10,
    LastCounted  smalldatetime  NULL,
    CONSTRAINT PK_Stock PRIMARY KEY CLUSTERED (WarehouseId, ProductId)
);

CREATE TABLE Inventory.ProductPrice (
    ProductId  int            NOT NULL CONSTRAINT PK_ProductPrice PRIMARY KEY,
    Price      decimal(12, 4) NOT NULL,
    ValidFrom  datetime2(3) GENERATED ALWAYS AS ROW START NOT NULL,
    ValidTo    datetime2(3) GENERATED ALWAYS AS ROW END NOT NULL,
    PERIOD FOR SYSTEM_TIME (ValidFrom, ValidTo)
) WITH (SYSTEM_VERSIONING = ON (HISTORY_TABLE = Inventory.ProductPriceHistory));

CREATE TABLE Sales.[Order] (
    OrderId     bigint            NOT NULL CONSTRAINT DF_Order_Id DEFAULT (NEXT VALUE FOR Sales.OrderSeq),
    CustomerId  int               NOT NULL CONSTRAINT FK_Order_Customer REFERENCES Sales.Customer (CustomerId),
    OrderDate   datetime          NOT NULL,
    Status      varchar(12)       NOT NULL CONSTRAINT DF_Order_Status DEFAULT 'NEW'
                                  CONSTRAINT CK_Order_Status CHECK (Status IN ('NEW', 'PAID', 'SHIPPED', 'DELIVERED', 'CANCELLED')),
    Channel     varchar(10)       NOT NULL CONSTRAINT DF_Order_Channel DEFAULT 'WEB',
    Currency    char(3)           NOT NULL CONSTRAINT DF_Order_Currency DEFAULT 'TRY',
    TotalAmount decimal(14, 2)    NOT NULL CONSTRAINT DF_Order_Total DEFAULT 0,
    ShipTs      datetimeoffset(3) NULL,
    Note        nvarchar(4000)    NULL,
    CONSTRAINT PK_Order PRIMARY KEY NONCLUSTERED (OrderId)
);
CREATE CLUSTERED INDEX CX_Order_Date ON Sales.[Order] (OrderDate) ON psOrderMonth (OrderDate);
CREATE INDEX IX_Order_Customer ON Sales.[Order] (CustomerId, OrderDate DESC) INCLUDE (Status, TotalAmount);
CREATE INDEX IX_Order_Status ON Sales.[Order] (Status) WHERE Status IN ('NEW', 'PAID');

CREATE TABLE Sales.OrderLine (
    OrderId     bigint         NOT NULL CONSTRAINT FK_OrderLine_Order REFERENCES Sales.[Order] (OrderId),
    [LineNo]    smallint       NOT NULL,
    ProductId   int            NOT NULL CONSTRAINT FK_OrderLine_Product REFERENCES Inventory.Product (ProductId),
    Qty         decimal(10, 3) NOT NULL CONSTRAINT CK_OrderLine_Qty CHECK (Qty > 0),
    UnitPrice   decimal(12, 4) NOT NULL,
    DiscountPct decimal(5, 2)  NOT NULL CONSTRAINT DF_OrderLine_Discount DEFAULT 0,
    LineTotal   AS ROUND(Qty * UnitPrice * (1 - DiscountPct / 100), 4) PERSISTED,
    CONSTRAINT PK_OrderLine PRIMARY KEY (OrderId, [LineNo])
);
CREATE INDEX IX_OrderLine_Product ON Sales.OrderLine (ProductId);

CREATE TABLE Sales.Payment (
    PaymentId bigint IDENTITY(1, 1) NOT NULL CONSTRAINT PK_Payment PRIMARY KEY,
    OrderId   bigint           NOT NULL CONSTRAINT FK_Payment_Order REFERENCES Sales.[Order] (OrderId),
    Method    varchar(10)      NOT NULL,
    Amount    decimal(14, 2)   NOT NULL,
    PaidAt    datetime2(3)     NOT NULL,
    Reference uniqueidentifier NOT NULL CONSTRAINT DF_Payment_Reference DEFAULT NEWSEQUENTIALID(),
    CardLast4 char(4)          NULL,
    Status    varchar(10)      NOT NULL CONSTRAINT DF_Payment_Status DEFAULT 'OK'
);
CREATE INDEX IX_Payment_Order ON Sales.Payment (OrderId);

CREATE TABLE Sales.Invoice (
    InvoiceId   int            NOT NULL CONSTRAINT PK_Invoice PRIMARY KEY,
    InvoiceNo   varchar(20)    NOT NULL CONSTRAINT UQ_Invoice_No UNIQUE,
    OrderId     bigint         NOT NULL CONSTRAINT FK_Invoice_Order REFERENCES Sales.[Order] (OrderId),
    InvoiceDate date           NOT NULL,
    Amount      money          NOT NULL,
    TaxAmount   smallmoney     NOT NULL,
    PdfDoc      varbinary(max) NULL
);
CREATE INDEX IX_Invoice_Order ON Sales.Invoice (OrderId);

CREATE TABLE HR.Employee (
    EmployeeId int            NOT NULL CONSTRAINT PK_Employee PRIMARY KEY,
    ManagerId  int            NULL CONSTRAINT FK_Employee_Manager REFERENCES HR.Employee (EmployeeId),
    FullName   nvarchar(100)  NOT NULL,
    JobTitle   nvarchar(60)   NULL,
    HireDate   date           NOT NULL,
    Salary     decimal(10, 2) NOT NULL,
    Email      varchar(100)   NULL CONSTRAINT UQ_Employee_Email UNIQUE
);

CREATE TABLE dbo.Document (
    DocumentId int            NOT NULL CONSTRAINT PK_Document PRIMARY KEY,
    CustomerId int            NULL CONSTRAINT FK_Document_Customer REFERENCES Sales.Customer (CustomerId),
    Title      nvarchar(200)  NOT NULL,
    Body       nvarchar(max)  NULL,
    Content    varbinary(max) NULL,
    Checksum   binary(20)     NULL,
    MimeType   varchar(100)   NULL,
    CreatedAt  datetimeoffset(7) NOT NULL CONSTRAINT DF_Document_CreatedAt DEFAULT SYSDATETIMEOFFSET()
);

CREATE TABLE dbo.LegacyNote (
    NoteId     int           NOT NULL CONSTRAINT PK_LegacyNote PRIMARY KEY,
    CustomerId int           NULL,
    NoteText   text          NULL,
    NoteNText  ntext         NULL,
    Picture    image         NULL,
    Extra      sql_variant   NULL,
    Flag       tinyint       NULL,
    NotedAt    smalldatetime NULL
);

CREATE TABLE dbo.AuditLog (
    AuditId   bigint IDENTITY(1, 1) NOT NULL CONSTRAINT PK_AuditLog PRIMARY KEY,
    TableName sysname       NOT NULL,
    Action    char(1)       NOT NULL CONSTRAINT CK_AuditLog_Action CHECK (Action IN ('I', 'U', 'D')),
    RowKey    nvarchar(100) NULL,
    ChangedBy sysname       NOT NULL CONSTRAINT DF_AuditLog_ChangedBy DEFAULT SUSER_SNAME(),
    ChangedAt datetime2(7)  NOT NULL CONSTRAINT DF_AuditLog_ChangedAt DEFAULT SYSDATETIME(),
    OldValues nvarchar(max) NULL,
    NewValues nvarchar(max) NULL
);
CREATE INDEX IX_AuditLog_Table ON dbo.AuditLog (TableName, ChangedAt);

CREATE TABLE dbo.EventLog (
    EventId   bigint IDENTITY(1, 1) NOT NULL CONSTRAINT PK_EventLog PRIMARY KEY,
    EventTime datetime2(7)   NOT NULL CONSTRAINT DF_EventLog_Time DEFAULT SYSUTCDATETIME(),
    Severity  varchar(5)     NOT NULL,
    Source    nvarchar(60)   NOT NULL,
    Message   nvarchar(4000) NULL
);

CREATE TABLE dbo.EdgeValue (
    Id          smallint          NOT NULL CONSTRAINT PK_EdgeValue PRIMARY KEY,
    Label       varchar(60)       NOT NULL,
    NDecimal    decimal(38, 10)   NULL,
    NFloat      float             NULL,
    NReal       real              NULL,
    NMoney      money             NULL,
    NSmallMoney smallmoney        NULL,
    NTiny       tinyint           NULL,
    NBit        bit               NULL,
    DDate       date              NULL,
    DDatetime   datetime          NULL,
    DSmall      smalldatetime     NULL,
    DDatetime2  datetime2(7)      NULL,
    DOffset     datetimeoffset(7) NULL,
    TTime       time(7)           NULL,
    SVarchar    varchar(100)      NULL,
    SNVarchar   nvarchar(100)     NULL,
    SChar       char(10)          NULL,
    BVarbinary  varbinary(32)     NULL,
    GGuid       uniqueidentifier  NULL
);

CREATE NONCLUSTERED COLUMNSTORE INDEX NCCI_OrderLine ON Sales.OrderLine (ProductId, Qty, UnitPrice, DiscountPct);
GO

CREATE SYNONYM dbo.Cust FOR Sales.Customer;
GO

EXEC sys.sp_addextendedproperty @name = N'MS_Description', @value = N'Müşteri ana kaydı',
     @level0type = N'SCHEMA', @level0name = 'Sales', @level1type = N'TABLE', @level1name = 'Customer';
EXEC sys.sp_addextendedproperty @name = N'MS_Description', @value = N'Ay bazında partition''lı sipariş başlığı',
     @level0type = N'SCHEMA', @level0name = 'Sales', @level1type = N'TABLE', @level1name = 'Order';
GO
