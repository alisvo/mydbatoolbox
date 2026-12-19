\pset tuples_only on
\timing on
SET search_path = exco, public;
\echo q1_top_customers
SELECT count(*) FROM (SELECT customer_id, sum(total_amount) s, rank() OVER (ORDER BY sum(total_amount) DESC) r FROM orders WHERE status <> 'CANCELLED' GROUP BY customer_id) t WHERE r <= 100;
SELECT count(*) FROM (SELECT customer_id, sum(total_amount) s, rank() OVER (ORDER BY sum(total_amount) DESC) r FROM orders WHERE status <> 'CANCELLED' GROUP BY customer_id) t WHERE r <= 100;
\echo q2_category_revenue
SELECT count(*), sum(rev) FROM (SELECT p.category_id, sum(i.line_total) rev FROM order_items i JOIN products p ON p.product_id = i.product_id GROUP BY p.category_id) t;
SELECT count(*), sum(rev) FROM (SELECT p.category_id, sum(i.line_total) rev FROM order_items i JOIN products p ON p.product_id = i.product_id GROUP BY p.category_id) t;
\echo q3_customer_lookup
SELECT count(*), sum(i.line_total) FROM orders o JOIN order_items i ON i.order_id = o.order_id WHERE o.customer_id = 12345;
SELECT count(*), sum(i.line_total) FROM orders o JOIN order_items i ON i.order_id = o.order_id WHERE o.customer_id = 12345;
\echo q4_email_function_index
SELECT count(*) FROM customers WHERE lower(email) = 'cagri.yilmaz1@example.com';
SELECT count(*) FROM customers WHERE lower(email) = 'cagri.yilmaz1@example.com';
\timing off
EXPLAIN (COSTS OFF) SELECT count(*), sum(i.line_total) FROM orders o JOIN order_items i ON i.order_id = o.order_id WHERE o.customer_id = 12345;
EXPLAIN (COSTS OFF) SELECT count(*) FROM customers WHERE lower(email) = 'cagri.yilmaz1@example.com';
