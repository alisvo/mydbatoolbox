\set ON_ERROR_STOP on
SET search_path = exco, public;

CREATE OR REPLACE VIEW v_customer_orders AS
SELECT c.customer_id,
       c.customer_code,
       c.name,
       CASE c.segment WHEN 'VIP' THEN 'Önemli' WHEN 'CORP' THEN 'Kurumsal' ELSE 'Bireysel' END AS segment_tr,
       coalesce(o.order_cnt, 0) AS order_cnt,
       coalesce(o.total, 0)     AS total_spent,
       CASE WHEN c.email IS NOT NULL THEN 'Var' ELSE 'Yok' END AS has_email,
       f_customer_tier(c.balance) AS tier
  FROM customers c
  LEFT JOIN (SELECT customer_id, count(*) AS order_cnt, sum(total_amount) AS total
               FROM orders
              WHERE status <> 'CANCELLED'
              GROUP BY customer_id) o ON o.customer_id = c.customer_id;

CREATE OR REPLACE VIEW v_order_summary AS
SELECT order_id,
       customer_id,
       order_date,
       total_amount,
       sum(total_amount) OVER (PARTITION BY customer_id ORDER BY order_date, order_id ROWS UNBOUNDED PRECEDING) AS running_total,
       row_number() OVER (PARTITION BY customer_id ORDER BY order_date DESC, order_id DESC) AS recency_rank,
       lag(order_date) OVER (PARTITION BY customer_id ORDER BY order_date, order_id) AS prev_order_date,
       round((extract(epoch FROM order_date - lag(order_date) OVER (PARTITION BY customer_id ORDER BY order_date, order_id)) / 86400)::numeric, 2) AS days_since_prev
  FROM orders
 WHERE status <> 'CANCELLED';

CREATE OR REPLACE VIEW v_recent_orders AS
SELECT order_id, customer_id, order_date, total_amount
  FROM orders
 ORDER BY order_date DESC, order_id DESC
 LIMIT 100;

CREATE OR REPLACE VIEW v_customer_contact AS
SELECT c.customer_id, c.name, c.email, c.phone, a.address_id, a.line1, a.city
  FROM customers c
  JOIN addresses a ON a.customer_id = c.customer_id AND a.address_type = 'BILLING';

CREATE OR REPLACE VIEW v_product_details AS
SELECT p.product_id,
       p.sku,
       p.name,
       p.attributes ->> 'color'                              AS color,
       (p.attributes ->> 'warranty_months')::numeric         AS warranty_months,
       (p.attributes #>> '{dims,w}')::numeric                AS width,
       (xpath('/spec/material/text()', p.spec_xml))[1]::text::varchar(30) AS material,
       ((xpath('/spec/voltage/text()', p.spec_xml))[1]::text)::numeric    AS voltage,
       octet_length(p.image)                                 AS image_bytes
  FROM products p;

CREATE OR REPLACE VIEW v_category_tree AS
WITH RECURSIVE tree AS (
    SELECT category_id, parent_id, name, 1 AS depth, '/' || name AS path
      FROM categories
     WHERE parent_id IS NULL
    UNION ALL
    SELECT c.category_id, c.parent_id, c.name, t.depth + 1, t.path || '/' || c.name
      FROM categories c
      JOIN tree t ON c.parent_id = t.category_id
)
SELECT t.category_id,
       t.parent_id,
       t.name,
       t.depth,
       t.path,
       CASE WHEN EXISTS (SELECT 1 FROM categories ch WHERE ch.parent_id = t.category_id) THEN 0 ELSE 1 END AS is_leaf
  FROM tree t;

CREATE OR REPLACE VIEW v_monthly_sales AS
SELECT sales_month, order_count, revenue
  FROM pkg_report.sales_by_month(timestamp '2024-01-01', timestamp '2027-01-01');

CREATE OR REPLACE VIEW v_contact_phones AS
SELECT c.contact_id, c.full_name, p.phone
  FROM contacts c
 CROSS JOIN LATERAL unnest(c.phones) AS p(phone);

CREATE OR REPLACE FUNCTION trg_v_customer_contact_iou()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = exco, pg_temp
AS $$
BEGIN
    UPDATE customers
       SET email = NEW.email,
           phone = NEW.phone
     WHERE customer_id = OLD.customer_id;
    UPDATE addresses
       SET line1 = NEW.line1,
           city  = NEW.city
     WHERE address_id = OLD.address_id;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_v_customer_contact_iou
INSTEAD OF UPDATE ON v_customer_contact
FOR EACH ROW EXECUTE FUNCTION trg_v_customer_contact_iou();

CREATE MATERIALIZED VIEW mv_daily_sales AS
SELECT date_trunc('day', order_date) AS sales_day,
       channel,
       count(*)          AS order_cnt,
       sum(total_amount) AS revenue
  FROM orders
 WHERE status <> 'CANCELLED'
 GROUP BY date_trunc('day', order_date), channel;

CREATE UNIQUE INDEX mv_daily_sales_uk     ON mv_daily_sales (sales_day, channel);
CREATE INDEX        mv_daily_sales_day_ix ON mv_daily_sales (sales_day);

CREATE MATERIALIZED VIEW mv_product_prices AS
SELECT product_id, sku, unit_price FROM products;

CREATE UNIQUE INDEX mv_product_prices_pk ON mv_product_prices (product_id);

CREATE OR REPLACE VIEW cust AS SELECT * FROM customers;

CREATE OR REPLACE VIEW public.exco_orders AS SELECT * FROM exco.orders;
