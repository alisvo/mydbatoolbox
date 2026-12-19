set echo off feedback off heading off pages 0 lines 300 timing on
alter session set nls_date_format = 'YYYY-MM-DD';
prompt q1_top_customers
select count(*) from (select customer_id, sum(total_amount) s, rank() over (order by sum(total_amount) desc) r from orders where status <> 'CANCELLED' group by customer_id) where r <= 100;
select count(*) from (select customer_id, sum(total_amount) s, rank() over (order by sum(total_amount) desc) r from orders where status <> 'CANCELLED' group by customer_id) where r <= 100;
prompt q2_category_revenue
select count(*), sum(rev) from (select p.category_id, sum(i.line_total) rev from order_items i join products p on p.product_id = i.product_id group by p.category_id);
select count(*), sum(rev) from (select p.category_id, sum(i.line_total) rev from order_items i join products p on p.product_id = i.product_id group by p.category_id);
prompt q3_customer_lookup
select count(*), sum(i.line_total) from orders o join order_items i on i.order_id = o.order_id where o.customer_id = 12345;
select count(*), sum(i.line_total) from orders o join order_items i on i.order_id = o.order_id where o.customer_id = 12345;
prompt q4_email_function_index
select count(*) from customers where lower(email) = 'cagri.yilmaz1@example.com';
select count(*) from customers where lower(email) = 'cagri.yilmaz1@example.com';
exit
