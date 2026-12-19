\set ON_ERROR_STOP on
SET search_path = exco, public;

SELECT setval('product_seq', (SELECT max(product_id) FROM products));
SELECT setval('orders_seq',  (SELECT max(order_id)   FROM orders));

DO $$
DECLARE
    r record;
    l_max bigint;
BEGIN
    FOR r IN
        SELECT c.relname AS table_name, a.attname AS column_name,
               pg_get_serial_sequence(format('%I.%I', n.nspname, c.relname), a.attname) AS seq
          FROM pg_attribute a
          JOIN pg_class c     ON c.oid = a.attrelid
          JOIN pg_namespace n ON n.oid = c.relnamespace
         WHERE n.nspname = 'exco'
           AND a.attidentity IN ('a', 'd')
           AND c.relkind IN ('r', 'p')
           AND NOT c.relispartition
    LOOP
        EXECUTE format('SELECT max(%I) FROM exco.%I', r.column_name, r.table_name) INTO l_max;
        IF l_max IS NOT NULL THEN
            PERFORM setval(r.seq, l_max);
            RAISE NOTICE '%.%: identity set to %', r.table_name, r.column_name, l_max;
        END IF;
    END LOOP;
END;
$$;

DO $$
DECLARE
    r record;
BEGIN
    FOR r IN SELECT relname FROM pg_class
              WHERE relnamespace = 'exco'::regnamespace AND relkind IN ('r', 'p', 'm')
    LOOP
        EXECUTE format('ANALYZE exco.%I', r.relname);
    END LOOP;
END;
$$;
