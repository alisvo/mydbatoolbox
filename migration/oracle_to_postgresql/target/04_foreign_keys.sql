\set ON_ERROR_STOP on
SET search_path = exco, public;

ALTER TABLE categories    ADD CONSTRAINT categories_parent_fk     FOREIGN KEY (parent_id)    REFERENCES categories (category_id);
ALTER TABLE addresses     ADD CONSTRAINT addresses_customer_fk    FOREIGN KEY (customer_id)  REFERENCES customers (customer_id) ON DELETE CASCADE;
ALTER TABLE products      ADD CONSTRAINT products_category_fk     FOREIGN KEY (category_id)  REFERENCES categories (category_id);
ALTER TABLE stock         ADD CONSTRAINT stock_warehouse_fk       FOREIGN KEY (warehouse_id) REFERENCES warehouses (warehouse_id);
ALTER TABLE stock         ADD CONSTRAINT stock_product_fk         FOREIGN KEY (product_id)   REFERENCES products (product_id);
ALTER TABLE orders        ADD CONSTRAINT orders_customer_fk       FOREIGN KEY (customer_id)  REFERENCES customers (customer_id);
ALTER TABLE order_items   ADD CONSTRAINT order_items_order_fk     FOREIGN KEY (order_id)     REFERENCES orders (order_id);
ALTER TABLE order_items   ADD CONSTRAINT order_items_product_fk   FOREIGN KEY (product_id)   REFERENCES products (product_id);
ALTER TABLE payments      ADD CONSTRAINT payments_order_fk        FOREIGN KEY (order_id)     REFERENCES orders (order_id)
                                                                  DEFERRABLE INITIALLY IMMEDIATE;
ALTER TABLE invoices      ADD CONSTRAINT invoices_order_fk        FOREIGN KEY (order_id)     REFERENCES orders (order_id);
ALTER TABLE subscriptions ADD CONSTRAINT subscriptions_customer_fk FOREIGN KEY (customer_id) REFERENCES customers (customer_id);
ALTER TABLE contacts      ADD CONSTRAINT contacts_customer_fk     FOREIGN KEY (customer_id)  REFERENCES customers (customer_id);
ALTER TABLE employees     ADD CONSTRAINT employees_manager_fk     FOREIGN KEY (manager_id)   REFERENCES employees (employee_id);
ALTER TABLE documents     ADD CONSTRAINT documents_customer_fk    FOREIGN KEY (customer_id)  REFERENCES customers (customer_id);
