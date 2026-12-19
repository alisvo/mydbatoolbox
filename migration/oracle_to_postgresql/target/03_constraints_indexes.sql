\set ON_ERROR_STOP on
SET search_path = exco, public;
SET maintenance_work_mem = '512MB';

ALTER TABLE categories    ADD CONSTRAINT categories_pk    PRIMARY KEY (category_id);
ALTER TABLE customers     ADD CONSTRAINT customers_pk     PRIMARY KEY (customer_id);
ALTER TABLE customers     ADD CONSTRAINT customers_code_uk UNIQUE (customer_code);
ALTER TABLE addresses     ADD CONSTRAINT addresses_pk     PRIMARY KEY (address_id);
ALTER TABLE products      ADD CONSTRAINT products_pk      PRIMARY KEY (product_id);
ALTER TABLE products      ADD CONSTRAINT products_sku_uk  UNIQUE (sku);
ALTER TABLE warehouses    ADD CONSTRAINT warehouses_pk    PRIMARY KEY (warehouse_id);
ALTER TABLE warehouses    ADD CONSTRAINT warehouses_code_uk UNIQUE (code);
ALTER TABLE stock         ADD CONSTRAINT stock_pk         PRIMARY KEY (warehouse_id, product_id);
ALTER TABLE orders        ADD CONSTRAINT orders_pk        PRIMARY KEY (order_id);
ALTER TABLE order_items   ADD CONSTRAINT order_items_pk   PRIMARY KEY (order_id, line_no);
ALTER TABLE payments      ADD CONSTRAINT payments_pk      PRIMARY KEY (payment_id, method);
ALTER TABLE invoices      ADD CONSTRAINT invoices_pk      PRIMARY KEY (invoice_id, invoice_date);
ALTER TABLE invoices      ADD CONSTRAINT invoices_no_uk   UNIQUE (invoice_no, invoice_date);
ALTER TABLE subscriptions ADD CONSTRAINT subscriptions_pk PRIMARY KEY (subscription_id);
ALTER TABLE contacts      ADD CONSTRAINT contacts_pk      PRIMARY KEY (contact_id);
ALTER TABLE employees     ADD CONSTRAINT employees_pk     PRIMARY KEY (employee_id);
ALTER TABLE employees     ADD CONSTRAINT employees_email_uk UNIQUE (email);
ALTER TABLE documents     ADD CONSTRAINT documents_pk     PRIMARY KEY (document_id);
ALTER TABLE legacy_notes  ADD CONSTRAINT legacy_notes_pk  PRIMARY KEY (note_id);
ALTER TABLE audit_log     ADD CONSTRAINT audit_log_pk     PRIMARY KEY (audit_id);
ALTER TABLE event_log     ADD CONSTRAINT event_log_pk     PRIMARY KEY (event_id);
ALTER TABLE edge_values   ADD CONSTRAINT edge_values_pk   PRIMARY KEY (id);

ALTER TABLE customers   ADD CONSTRAINT customers_segment_ck CHECK (segment IN ('RETAIL', 'CORP', 'VIP'));
ALTER TABLE customers   ADD CONSTRAINT customers_active_ck  CHECK (is_active IN (0, 1));
ALTER TABLE customers   ADD CONSTRAINT customers_credit_ck  CHECK (credit_limit >= 0 AND (segment <> 'VIP' OR credit_limit >= 10000));
ALTER TABLE addresses   ADD CONSTRAINT addresses_type_ck    CHECK (address_type IN ('BILLING', 'SHIPPING'));
ALTER TABLE addresses   ADD CONSTRAINT addresses_default_ck CHECK (is_default IN ('Y', 'N'));
ALTER TABLE products    ADD CONSTRAINT products_price_ck    CHECK (unit_price >= 0);
ALTER TABLE orders      ADD CONSTRAINT orders_status_ck     CHECK (status IN ('NEW', 'PAID', 'SHIPPED', 'DELIVERED', 'CANCELLED'));
ALTER TABLE order_items ADD CONSTRAINT order_items_qty_ck   CHECK (qty > 0);
ALTER TABLE audit_log   ADD CONSTRAINT audit_log_action_ck  CHECK (action IN ('I', 'U', 'D'));

CREATE INDEX customers_email_fx        ON customers (lower(email));
CREATE INDEX customers_segment_ix      ON customers (segment, country_code);
CREATE INDEX addresses_customer_ix     ON addresses (customer_id);
CREATE INDEX addresses_city_ix         ON addresses (city, district);
CREATE INDEX products_category_ix      ON products (category_id);
CREATE INDEX products_name_fx          ON products (upper(name));
CREATE INDEX orders_customer_ix        ON orders (customer_id, order_date DESC);
CREATE INDEX orders_status_ix          ON orders (status);
CREATE INDEX orders_channel_ix         ON orders (channel);
CREATE INDEX order_items_product_ix    ON order_items (product_id);
CREATE INDEX payments_order_ix         ON payments (order_id);
CREATE INDEX payments_reference_ix     ON payments (reference);
CREATE INDEX invoices_order_ix         ON invoices (order_id);
CREATE INDEX subscriptions_customer_ix ON subscriptions (customer_id);
CREATE INDEX contacts_customer_ix      ON contacts (customer_id);
CREATE INDEX employees_manager_ix      ON employees (manager_id);
CREATE INDEX documents_customer_ix     ON documents (customer_id);
CREATE INDEX audit_log_table_ix        ON audit_log (table_name, changed_at);
CREATE INDEX event_log_time_ix         ON event_log (event_time);

CLUSTER stock USING stock_pk;
