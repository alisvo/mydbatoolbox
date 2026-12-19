\pset tuples_only on
\pset format unaligned
\set ON_ERROR_STOP off
\set VERBOSITY terse
SET search_path = exco, public;

SELECT 'empty_string_is_null|' || CASE WHEN '' IS NULL THEN 'null' ELSE 'not null' END;
SELECT 'concat_with_null|' || coalesce('a' || NULL, '<null>');
SELECT 'length_of_empty|' || coalesce(length('')::text, '<null>');
SELECT 'integer_division|' || (5 / 2)::text;
SELECT 'greatest_with_null|' || coalesce(greatest(1, NULL, 3)::text, '<null>');
SELECT 'decode_null_match|' || CASE WHEN NULL = NULL THEN 'eq' ELSE 'ne' END;
SELECT 'substr_negative|' || substr('abcdef', -3);
SELECT 'round_half_number|' || round(2.5) || ',' || round(-2.5) || ',' || round(2.345, 2);
SELECT 'round_half_double|' || round(2.5::float8) || ',' || round(3.5::float8);
SELECT 'upper_turkish|' || upper('istanbul ılık');
SELECT 'lower_turkish|' || lower('İSTANBUL IŞIK');
SELECT 'sort_turkish|' || string_agg(v, ',' ORDER BY v)
  FROM unnest(ARRAY['Zeynep', 'Çiğdem', 'Can', 'Şebnem', 'Selin', 'İsmail', 'Ilgın', 'Ömer', 'Oya', 'ali']) v;
SELECT 'implicit_number_compare|' || count(*) FROM addresses WHERE postal_code = 34001;
SELECT 'date_plus_one|' || to_char(order_date + 1, 'YYYY-MM-DD HH24:MI:SS') FROM orders WHERE order_id = 1;
SELECT 'date_minus_date|' || (max(order_date) - min(order_date))::text FROM orders WHERE order_id IN (1, 2);
SELECT 'nulls_in_desc_order|' || string_agg(coalesce(n::text, 'N'), ',' ORDER BY n DESC)
  FROM (VALUES (1), (NULL), (2)) t(n);

CREATE TEMP TABLE tx_test (id integer PRIMARY KEY);
BEGIN;
INSERT INTO tx_test VALUES (1);
INSERT INTO tx_test VALUES (1);
INSERT INTO tx_test VALUES (2);
COMMIT;
SELECT 'rows_after_error_in_tx|' || count(*) FROM tx_test;
