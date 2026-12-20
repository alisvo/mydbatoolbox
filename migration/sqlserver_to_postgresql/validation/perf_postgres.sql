\set ON_ERROR_STOP on
\pset tuples_only on
\pset format unaligned

CREATE TEMP TABLE perf (k text, ms numeric, v text);

DO $$
DECLARE
    q record;
    l_t timestamptz;
    l_v text;
BEGIN
    FOR q IN
        SELECT * FROM (VALUES
            ('q1_top_customers',    $q$SELECT count(*)::text FROM (SELECT customerid, rank() OVER (ORDER BY sum(totalamount) DESC) r FROM sales."order" WHERE status <> 'CANCELLED' GROUP BY customerid) t WHERE r <= 100$q$),
            ('q2_category_revenue', $q$SELECT concat(count(*), ',', sum(rev)) FROM (SELECT p.categoryid, sum(l.qty * l.unitprice) rev FROM sales.orderline l JOIN inventory.product p ON p.productid = l.productid GROUP BY p.categoryid) t$q$),
            ('q3_customer_orders',  $q$SELECT concat(count(*), ',', sum(l.linetotal)) FROM sales."order" o JOIN sales.orderline l ON l.orderid = o.orderid WHERE o.customerid = 12345$q$),
            ('q4_email_lookup',     $q$SELECT count(*)::text FROM sales.customer WHERE email = 'AYSE.OZTURK20@EXAMPLE.COM'$q$),
            ('q5_sales_by_month',   $q$SELECT concat(count(*), ',', sum(revenue)) FROM sales.fnsalesbymonth('2026-01-01', '2027-01-01')$q$),
            ('q6_category_tree',    $q$SELECT concat(count(*), ',', max(depth)) FROM inventory.vcategorytree$q$)
        ) t(k, sql)
        ORDER BY k
    LOOP
        FOR i IN 1 .. 2 LOOP
            l_t := clock_timestamp();
            EXECUTE q.sql INTO l_v;
            IF i = 2 THEN
                INSERT INTO perf VALUES (q.k, round(extract(epoch FROM clock_timestamp() - l_t) * 1000, 1), l_v);
            END IF;
        END LOOP;
    END LOOP;
END;
$$;

SELECT k || '|' || ms || ' ms|' || v FROM perf ORDER BY k;

EXPLAIN (COSTS OFF) SELECT count(*) FROM sales.customer WHERE email = 'AYSE.OZTURK20@EXAMPLE.COM';
EXPLAIN (COSTS OFF) SELECT concat(count(*), ',', sum(l.linetotal)) FROM sales."order" o JOIN sales.orderline l ON l.orderid = o.orderid WHERE o.customerid = 12345;
