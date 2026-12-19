\set ON_ERROR_STOP on
\pset tuples_only on
\pset format unaligned

CREATE TEMP TABLE profile_result (k text, metric text, value text);

DO $$
DECLARE
    l_schema text := current_setting('profile.schema');
    t record;
    c record;
    q text;
    v1 text; v2 text; v3 text; v4 text;
    col text;
    hsum text;
BEGIN
    FOR t IN
        SELECT cl.relname
          FROM pg_class cl
         WHERE cl.relnamespace = l_schema::regnamespace
           AND cl.relkind IN ('r', 'p')
           AND NOT cl.relispartition
         ORDER BY cl.relname
    LOOP
        EXECUTE format('SELECT count(*)::text FROM %I.%I', l_schema, t.relname) INTO v1;
        INSERT INTO profile_result VALUES (t.relname, 'rows', v1);

        FOR c IN
            SELECT a.attname,
                   format_type(a.atttypid, a.atttypmod) AS full_type,
                   ty.typname,
                   ty.typcategory,
                   col.interval_type
              FROM pg_attribute a
              JOIN pg_type ty ON ty.oid = a.atttypid
              LEFT JOIN information_schema.columns col
                     ON col.table_schema = l_schema AND col.table_name = t.relname AND col.column_name = a.attname
             WHERE a.attrelid = format('%I.%I', l_schema, t.relname)::regclass
               AND a.attnum > 0 AND NOT a.attisdropped
             ORDER BY a.attnum
        LOOP
            col := quote_ident(c.attname);
            v1 := NULL; v2 := NULL; v3 := NULL; v4 := NULL;
            IF c.typname IN ('numeric', 'int2', 'int4', 'int8') THEN
                q := format('SELECT count(%1$s)::text, sum(%1$s)::text, min(%1$s)::text, max(%1$s)::text FROM %2$I.%3$I', col, l_schema, t.relname);
            ELSIF c.typname IN ('float4', 'float8') THEN
                q := format('SELECT count(%1$s)::text,
                                    sum(CASE WHEN %1$s IN (''NaN'', ''Infinity'', ''-Infinity'') THEN NULL ELSE %1$s::float8 END)::text,
                                    count(CASE WHEN %1$s = ''NaN'' THEN 1 END)::text,
                                    count(CASE WHEN %1$s IN (''Infinity'', ''-Infinity'') THEN 1 END)::text
                               FROM %2$I.%3$I', col, l_schema, t.relname);
            ELSIF c.typname IN ('varchar', 'text') AND NOT (t.relname = 'products' AND c.attname = 'attributes') THEN
                q := format('SELECT count(%1$s)::text, sum(length(%1$s))::text,
                                    sum((''x'' || substr(md5(%1$s), 1, 8))::bit(32)::bigint)::text, NULL
                               FROM %2$I.%3$I', col, l_schema, t.relname);
            ELSIF c.typname = 'bpchar' THEN
                q := format('SELECT count(%1$s)::text, sum(length(rtrim(%1$s::text)))::text,
                                    sum((''x'' || substr(md5(coalesce(nullif(rtrim(%1$s::text), ''''), ''<empty>'')), 1, 8))::bit(32)::bigint)::text, NULL
                               FROM %2$I.%3$I', col, l_schema, t.relname);
            ELSIF c.typname = 'bytea' THEN
                q := format('SELECT count(%1$s)::text, sum(octet_length(%1$s))::text,
                                    sum((''x'' || substr(md5(%1$s), 1, 8))::bit(32)::bigint)::text, NULL
                               FROM %2$I.%3$I', col, l_schema, t.relname);
            ELSIF c.typname = 'uuid' THEN
                q := format('SELECT count(%1$s)::text, (count(%1$s) * 16)::text,
                                    sum((''x'' || substr(md5(uuid_send(%1$s)), 1, 8))::bit(32)::bigint)::text, NULL
                               FROM %2$I.%3$I', col, l_schema, t.relname);
            ELSIF c.full_type = 'timestamp(0) without time zone' THEN
                q := format('SELECT count(%1$s)::text, sum(extract(epoch FROM %1$s))::text,
                                    to_char(min(%1$s), ''YYYY-MM-DD HH24:MI:SS''), to_char(max(%1$s), ''YYYY-MM-DD HH24:MI:SS'')
                               FROM %2$I.%3$I', col, l_schema, t.relname);
            ELSIF c.typname = 'timestamp' THEN
                q := format('SELECT count(%1$s)::text, round(sum(extract(epoch FROM %1$s)), 6)::text,
                                    to_char(min(%1$s), ''YYYY-MM-DD HH24:MI:SS.US''), to_char(max(%1$s), ''YYYY-MM-DD HH24:MI:SS.US'')
                               FROM %2$I.%3$I', col, l_schema, t.relname);
            ELSIF c.typname = 'timestamptz' THEN
                q := format('SELECT count(%1$s)::text, round(sum(extract(epoch FROM %1$s)), 6)::text,
                                    to_char(min(%1$s) AT TIME ZONE ''UTC'', ''YYYY-MM-DD HH24:MI:SS.US''), to_char(max(%1$s) AT TIME ZONE ''UTC'', ''YYYY-MM-DD HH24:MI:SS.US'')
                               FROM %2$I.%3$I', col, l_schema, t.relname);
            ELSIF c.typname = 'interval' AND c.interval_type LIKE 'YEAR%' THEN
                q := format('SELECT count(%1$s)::text, sum(extract(year FROM %1$s) * 12 + extract(month FROM %1$s))::text, NULL, NULL
                               FROM %2$I.%3$I', col, l_schema, t.relname);
            ELSIF c.typname = 'interval' THEN
                q := format('SELECT count(%1$s)::text, round(sum(extract(epoch FROM %1$s)), 6)::text, NULL, NULL
                               FROM %2$I.%3$I', col, l_schema, t.relname);
            ELSE
                q := format('SELECT count(%1$s)::text, NULL, NULL, NULL FROM %2$I.%3$I', col, l_schema, t.relname);
            END IF;

            EXECUTE q INTO v1, v2, v3, v4;
            INSERT INTO profile_result VALUES (t.relname || '.' || c.attname, 'count', v1);
            IF v2 IS NOT NULL THEN INSERT INTO profile_result VALUES (t.relname || '.' || c.attname, 'm2', v2); END IF;
            IF v3 IS NOT NULL THEN INSERT INTO profile_result VALUES (t.relname || '.' || c.attname, 'm3', v3); END IF;
            IF v4 IS NOT NULL THEN INSERT INTO profile_result VALUES (t.relname || '.' || c.attname, 'm4', v4); END IF;
        END LOOP;
    END LOOP;
END;
$$;

SELECT k || '|' || metric || '|' || coalesce(value, '') FROM profile_result ORDER BY k, metric;
