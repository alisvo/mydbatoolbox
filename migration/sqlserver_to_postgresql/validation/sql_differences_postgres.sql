\set ON_ERROR_STOP on
\pset tuples_only on
\pset format unaligned
SET client_min_messages = warning;

CREATE TEMP TABLE d (k text PRIMARY KEY, v text);

CREATE FUNCTION pg_temp.probe(p_k text, p_sql text) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
    l_v text;
BEGIN
    EXECUTE p_sql INTO l_v;
    INSERT INTO d VALUES (p_k, coalesce(l_v, '<null>'));
EXCEPTION WHEN OTHERS THEN
    INSERT INTO d VALUES (p_k, 'ERROR: ' || SQLERRM);
END;
$$;

SELECT pg_temp.probe('len_trailing_spaces',      $q$SELECT concat(length('abc   '), ',', octet_length('abc   '))$q$);
SELECT pg_temp.probe('trailing_space_equal',     $q$SELECT CASE WHEN 'abc'::varchar = 'abc   '::varchar THEN 'eq' ELSE 'ne' END$q$);
SELECT pg_temp.probe('plus_with_null',           $q$SELECT CASE WHEN 'a' || NULL IS NULL THEN '<null>' ELSE 'not null' END$q$);
SELECT pg_temp.probe('concat_with_null',         $q$SELECT concat('a', NULL, 'b')$q$);
SELECT pg_temp.probe('isnull_truncates',         $q$SELECT coalesce(NULL::varchar(2), 'abcdef')$q$);
SELECT pg_temp.probe('varchar_plus_int',         $q$SELECT ('1'::varchar(10) + 1)::text$q$);
SELECT pg_temp.probe('empty_string_to_int',      $q$SELECT ''::int::text$q$);
SELECT pg_temp.probe('empty_string_to_datetime', $q$SELECT ''::timestamp::text$q$);
SELECT pg_temp.probe('implicit_number_compare',  $q$SELECT count(*) FROM sales.address WHERE postalcode = 42861$q$);
SELECT pg_temp.probe('bit_equals_one',           $q$SELECT count(*) FROM sales.customer WHERE isactive = 1$q$);
SELECT pg_temp.probe('ci_equal_on_name',         $q$SELECT count(*) FROM inventory.product WHERE name = 'ürün 1'$q$);
SELECT pg_temp.probe('ci_like_on_name',          $q$SELECT count(*) FROM inventory.product WHERE name LIKE 'ürün 1%'$q$);
SELECT pg_temp.probe('like_on_ci_column',        $q$SELECT count(*) FROM sales.customer WHERE email LIKE 'ayse.ozturk20@%'$q$);
SELECT pg_temp.probe('distinct_case',            $q$SELECT count(DISTINCT x) FROM (VALUES ('Ankara'), ('ANKARA'), ('ankara')) t(x)$q$);
SELECT pg_temp.probe('group_by_case',            $q$SELECT count(*) FROM (SELECT x FROM (VALUES ('İzmir'), ('izmir'), ('IZMIR')) t(x) GROUP BY x) g$q$);
SELECT pg_temp.probe('lower_identifier',         $q$SELECT lower('Inventory')$q$);
SELECT pg_temp.probe('upper_turkish',            $q$SELECT upper('istanbul ılık')$q$);
SELECT pg_temp.probe('nulls_order_asc',          $q$SELECT string_agg(coalesce(n::text, 'N'), ',' ORDER BY n) FROM (VALUES (2), (NULL), (1)) t(n)$q$);
SELECT pg_temp.probe('round_float_half',         $q$SELECT concat(round(2.5::float8), ',', round(3.5::float8), ',', round(-2.5::float8))$q$);
SELECT pg_temp.probe('round_decimal_half',       $q$SELECT concat(round(2.5, 0), ',', round(-2.5, 0), ',', round(2.345, 2))$q$);
SELECT pg_temp.probe('money_to_string',          $q$SELECT 12.3456::numeric(19,4)::varchar(30)$q$);
SELECT pg_temp.probe('float_to_string',          $q$SELECT 1234567.89::float8::varchar(30)$q$);
SELECT pg_temp.probe('datetime_999_rounds',      $q$SELECT '2026-12-20 23:59:59.999'::timestamp(3)::text$q$);
SELECT pg_temp.probe('datetime_plus_int',        $q$SELECT (orderdate + 1)::text FROM sales."order" WHERE orderid = 1$q$);
SELECT pg_temp.probe('datediff_year_boundary',   $q$SELECT extract(year FROM age('2026-01-01'::date, '2025-12-31'::date))::int::text$q$);
SELECT pg_temp.probe('quoted_mixed_case_column', $q$SELECT count("CustomerId") FROM sales.customer$q$);
SELECT pg_temp.probe('bracketed_table_name',     $q$SELECT count(*) FROM sales."Order" WHERE orderid = 1$q$);
SELECT pg_temp.probe('string_to_date_dmy',       $q$SELECT '20/12/2026'::date::text$q$);

CREATE TEMP TABLE tx (id integer PRIMARY KEY);
\set ON_ERROR_STOP off
BEGIN;
INSERT INTO tx VALUES (1);
INSERT INTO tx VALUES (1);
INSERT INTO tx VALUES (2);
COMMIT;
\set ON_ERROR_STOP on
INSERT INTO d SELECT 'rows_after_error_in_tx', count(*)::text FROM tx;

BEGIN;
SELECT now() AS t1 \gset
SELECT pg_sleep(1.1) \gset
SELECT now() AS t2 \gset
COMMIT;
INSERT INTO d VALUES ('clock_inside_tx', CASE WHEN :'t1' = :'t2' THEN 'same' ELSE 'advances' END);

SELECT k || '|' || v FROM d ORDER BY k;
