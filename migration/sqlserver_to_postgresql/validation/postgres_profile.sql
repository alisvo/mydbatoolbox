\set ON_ERROR_STOP on
\pset tuples_only on
\pset format unaligned

CREATE TEMP TABLE profile_result (k text, metric text, value text);

DO $$
DECLARE
    t record;
    c record;
    l_k text;
    l_tbl text;
    l_col text;
    l_s text;
    l_u text;
    l_from text;
    m text[];
    e text[];
    v text[];
BEGIN
    FOR t IN
        SELECT n.nspname, cl.relname, cl.oid
          FROM pg_class cl
          JOIN pg_namespace n ON n.oid = cl.relnamespace
         WHERE n.nspname IN ('sales', 'inventory', 'hr', 'dbo')
           AND cl.relkind IN ('r', 'p')
           AND NOT cl.relispartition
         ORDER BY 1, 2
    LOOP
        l_k := t.nspname || '.' || t.relname;
        l_tbl := format('%I.%I', t.nspname, t.relname);
        EXECUTE format('SELECT count(*)::text FROM %s', l_tbl) INTO l_s;
        INSERT INTO profile_result VALUES (l_k, 'rows', l_s);

        FOR c IN
            SELECT a.attname, ty.typname, information_schema._pg_numeric_precision(a.atttypid, a.atttypmod) AS prec
              FROM pg_attribute a
              JOIN pg_type ty ON ty.oid = a.atttypid
             WHERE a.attrelid = t.oid AND a.attnum > 0 AND NOT a.attisdropped
             ORDER BY a.attnum
        LOOP
            l_col := quote_ident(c.attname);
            l_from := l_tbl;
            m := ARRAY[c.attname || ':count'];
            e := ARRAY[format('count(%s)::text', l_col)];

            IF c.typname = 'jsonb' THEN
                m := m || (c.attname || ':keys');
                e := e || format('sum(CASE jsonb_typeof(%1$s) WHEN ''object'' THEN (SELECT count(*) FROM jsonb_object_keys(%1$s))
                                                                WHEN ''array''  THEN jsonb_array_length(%1$s) END)::text', l_col);
            ELSIF c.typname = 'numeric' AND c.prec >= 38 THEN
                m := m || ARRAY[c.attname || ':texthash', c.attname || ':min', c.attname || ':max'];
                e := e || ARRAY[format('sum((''x'' || substr(md5(%s::text), 1, 8))::bit(32)::bigint)::text', l_col),
                                format('min(%s)::text', l_col), format('max(%s)::text', l_col)];
            ELSIF c.typname IN ('int2', 'int4', 'int8', 'numeric') THEN
                m := m || ARRAY[c.attname || ':sum', c.attname || ':min', c.attname || ':max'];
                e := e || ARRAY[format('sum(%s)::text', l_col), format('min(%s)::text', l_col), format('max(%s)::text', l_col)];
            ELSIF c.typname = 'bool' THEN
                m := m || (c.attname || ':true');
                e := e || format('count(*) FILTER (WHERE %s)::text', l_col);
            ELSIF c.typname IN ('float4', 'float8') THEN
                m := m || ARRAY[c.attname || ':sum', c.attname || ':min', c.attname || ':max'];
                e := e || ARRAY[format('sum(%s::float8)::text', l_col), format('min(%s::float8)::text', l_col), format('max(%s::float8)::text', l_col)];
            ELSIF c.typname = 'date' THEN
                m := m || ARRAY[c.attname || ':days', c.attname || ':min', c.attname || ':max'];
                e := e || ARRAY[format('sum(%s - date ''1970-01-01'')::text', l_col),
                                format('min(%s - date ''1970-01-01'')::text', l_col),
                                format('max(%s - date ''1970-01-01'')::text', l_col)];
            ELSIF c.typname IN ('timestamp', 'timestamptz', 'time') THEN
                l_u := format('(extract(epoch FROM %s) * 1000000)', l_col);
                m := m || ARRAY[c.attname || ':epoch_us', c.attname || ':min', c.attname || ':max'];
                e := e || ARRAY[format('sum(%s)::text', l_u), format('min(%s)::bigint::text', l_u), format('max(%s)::bigint::text', l_u)];
            ELSIF c.typname = 'bytea' THEN
                m := m || ARRAY[c.attname || ':bytes', c.attname || ':hash'];
                e := e || ARRAY[format('sum(octet_length(%s))::text', l_col),
                                format('sum((''x'' || substr(md5(%s), 1, 8))::bit(32)::bigint)::text', l_col)];
            ELSE
                l_s := CASE
                           WHEN c.typname = 'bpchar' THEN format('rtrim(%s::text)', l_col)
                           WHEN c.typname = 'ltree'  THEN format('CASE WHEN public.nlevel(%1$s) = 0 THEN ''/'' ELSE ''/'' || replace(%1$s::text, ''.'', ''/'') || ''/'' END', l_col)
                           ELSE format('%s::text', l_col)
                       END;
                m := m || ARRAY[c.attname || ':bytes', c.attname || ':hash'];
                e := e || ARRAY[format('sum(octet_length(%s))::text', l_s),
                                format('sum((''x'' || substr(md5(%s), 1, 8))::bit(32)::bigint)::text', l_s)];
            END IF;

            EXECUTE format('SELECT ARRAY[%s] FROM %s', array_to_string(e, ', '), l_from) INTO v;
            FOR i IN 1 .. array_length(m, 1) LOOP
                INSERT INTO profile_result VALUES (l_k, m[i], coalesce(v[i], 'NULL'));
            END LOOP;
        END LOOP;
    END LOOP;
END;
$$;

SELECT k || '|' || metric || '|' || value FROM profile_result ORDER BY k, metric;
