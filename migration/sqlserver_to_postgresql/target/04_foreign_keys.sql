\set ON_ERROR_STOP on

ALTER TABLE inventory.category ADD CONSTRAINT fk_category_parent  FOREIGN KEY (parentid)    REFERENCES inventory.category (categoryid);
ALTER TABLE sales.address      ADD CONSTRAINT fk_address_customer FOREIGN KEY (customerid)  REFERENCES sales.customer (customerid) ON DELETE CASCADE;
ALTER TABLE inventory.product  ADD CONSTRAINT fk_product_category FOREIGN KEY (categoryid)  REFERENCES inventory.category (categoryid);
ALTER TABLE inventory.stock    ADD CONSTRAINT fk_stock_warehouse  FOREIGN KEY (warehouseid) REFERENCES inventory.warehouse (warehouseid);
ALTER TABLE inventory.stock    ADD CONSTRAINT fk_stock_product    FOREIGN KEY (productid)   REFERENCES inventory.product (productid);
ALTER TABLE sales."order"      ADD CONSTRAINT fk_order_customer   FOREIGN KEY (customerid)  REFERENCES sales.customer (customerid);
ALTER TABLE sales.orderline    ADD CONSTRAINT fk_orderline_order  FOREIGN KEY (orderid)     REFERENCES sales."order" (orderid);
ALTER TABLE sales.orderline    ADD CONSTRAINT fk_orderline_product FOREIGN KEY (productid)  REFERENCES inventory.product (productid);
ALTER TABLE sales.payment      ADD CONSTRAINT fk_payment_order    FOREIGN KEY (orderid)     REFERENCES sales."order" (orderid);
ALTER TABLE sales.invoice      ADD CONSTRAINT fk_invoice_order    FOREIGN KEY (orderid)     REFERENCES sales."order" (orderid);
ALTER TABLE hr.employee        ADD CONSTRAINT fk_employee_manager FOREIGN KEY (managerid)   REFERENCES hr.employee (employeeid);
ALTER TABLE dbo.document       ADD CONSTRAINT fk_document_customer FOREIGN KEY (customerid) REFERENCES sales.customer (customerid);
