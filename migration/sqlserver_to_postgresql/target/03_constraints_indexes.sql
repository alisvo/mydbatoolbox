\set ON_ERROR_STOP on
SET maintenance_work_mem = '512MB';

ALTER TABLE inventory.category  ADD CONSTRAINT pk_category  PRIMARY KEY (categoryid);
ALTER TABLE sales.customer      ADD CONSTRAINT pk_customer  PRIMARY KEY (customerid);
ALTER TABLE sales.customer      ADD CONSTRAINT uq_customer_code UNIQUE (customercode);
ALTER TABLE sales.address       ADD CONSTRAINT pk_address   PRIMARY KEY (addressid);
ALTER TABLE inventory.product   ADD CONSTRAINT pk_product   PRIMARY KEY (productid);
ALTER TABLE inventory.product   ADD CONSTRAINT uq_product_sku UNIQUE (sku);
ALTER TABLE inventory.warehouse ADD CONSTRAINT pk_warehouse PRIMARY KEY (warehouseid);
ALTER TABLE inventory.warehouse ADD CONSTRAINT uq_warehouse_code UNIQUE (code);
ALTER TABLE inventory.stock     ADD CONSTRAINT pk_stock     PRIMARY KEY (warehouseid, productid);
ALTER TABLE inventory.productprice ADD CONSTRAINT pk_productprice PRIMARY KEY (productid);
ALTER TABLE sales."order"       ADD CONSTRAINT pk_order     PRIMARY KEY (orderid);
ALTER TABLE sales.orderline     ADD CONSTRAINT pk_orderline PRIMARY KEY (orderid, lineno);
ALTER TABLE sales.payment       ADD CONSTRAINT pk_payment   PRIMARY KEY (paymentid);
ALTER TABLE sales.invoice       ADD CONSTRAINT pk_invoice   PRIMARY KEY (invoiceid);
ALTER TABLE sales.invoice       ADD CONSTRAINT uq_invoice_no UNIQUE (invoiceno);
ALTER TABLE hr.employee         ADD CONSTRAINT pk_employee  PRIMARY KEY (employeeid);
ALTER TABLE hr.employee         ADD CONSTRAINT uq_employee_email UNIQUE NULLS NOT DISTINCT (email);
ALTER TABLE dbo.document        ADD CONSTRAINT pk_document  PRIMARY KEY (documentid);
ALTER TABLE dbo.legacynote      ADD CONSTRAINT pk_legacynote PRIMARY KEY (noteid);
ALTER TABLE dbo.auditlog        ADD CONSTRAINT pk_auditlog  PRIMARY KEY (auditid);
ALTER TABLE dbo.eventlog        ADD CONSTRAINT pk_eventlog  PRIMARY KEY (eventid);
ALTER TABLE dbo.edgevalue       ADD CONSTRAINT pk_edgevalue PRIMARY KEY (id);
ALTER TABLE dbo.collationtest   ADD CONSTRAINT pk_collationtest PRIMARY KEY (id);
ALTER TABLE dbo.codetest        ADD CONSTRAINT uq_codetest  UNIQUE (code);
ALTER TABLE dbo.codetestresult  ADD CONSTRAINT pk_codetestresult PRIMARY KEY (seq);

ALTER TABLE sales.customer  ADD CONSTRAINT ck_customer_segment CHECK (segment IN ('RETAIL', 'CORP', 'VIP'));
ALTER TABLE sales.customer  ADD CONSTRAINT ck_customer_credit  CHECK (creditlimit >= 0 AND (segment <> 'VIP' OR creditlimit >= 10000));
ALTER TABLE sales.customer  ADD CONSTRAINT ck_customer_citycode CHECK (citycode BETWEEN 0 AND 255);
ALTER TABLE sales.address   ADD CONSTRAINT ck_address_type     CHECK (addresstype IN ('BILLING', 'SHIPPING'));
ALTER TABLE inventory.product ADD CONSTRAINT ck_product_price  CHECK (unitprice >= 0);
ALTER TABLE sales."order"   ADD CONSTRAINT ck_order_status     CHECK (status IN ('NEW', 'PAID', 'SHIPPED', 'DELIVERED', 'CANCELLED'));
ALTER TABLE sales.orderline ADD CONSTRAINT ck_orderline_qty    CHECK (qty > 0);
ALTER TABLE dbo.auditlog    ADD CONSTRAINT ck_auditlog_action  CHECK (action IN ('I', 'U', 'D'));
ALTER TABLE dbo.legacynote  ADD CONSTRAINT ck_legacynote_flag  CHECK (flag BETWEEN 0 AND 255);
ALTER TABLE dbo.edgevalue   ADD CONSTRAINT ck_edgevalue_ntiny  CHECK (ntiny BETWEEN 0 AND 255);

CREATE UNIQUE INDEX ux_customer_email   ON sales.customer (email) WHERE email IS NOT NULL;
CREATE INDEX ix_customer_segment        ON sales.customer (segment, countrycode) INCLUDE (name);
CREATE INDEX ix_address_customer        ON sales.address (customerid) INCLUDE (city, district);
CREATE INDEX ix_product_category        ON inventory.product (categoryid);
CREATE INDEX ix_product_active          ON inventory.product (name) WHERE NOT discontinued;
CREATE INDEX cx_order_date              ON sales."order" (orderdate);
CREATE INDEX ix_order_customer          ON sales."order" (customerid, orderdate DESC) INCLUDE (status, totalamount);
CREATE INDEX ix_order_status            ON sales."order" (status) WHERE status IN ('NEW', 'PAID');
CREATE INDEX ix_orderline_product       ON sales.orderline (productid);
CREATE INDEX ix_payment_order           ON sales.payment (orderid);
CREATE INDEX ix_invoice_order           ON sales.invoice (orderid);
CREATE INDEX ix_auditlog_table          ON dbo.auditlog (tablename, changedat);
CREATE INDEX ix_category_node           ON inventory.category USING gist (node);
CREATE INDEX ix_productpricehistory     ON inventory.productpricehistory (productid, validto, validfrom);

CLUSTER inventory.stock USING pk_stock;
CLUSTER sales."order" USING cx_order_date;
