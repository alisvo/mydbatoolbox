\set ON_ERROR_STOP on
\pset tuples_only on
\pset format unaligned
SET client_min_messages = warning;

DROP FOREIGN TABLE IF EXISTS src.coll_codes;
CREATE FOREIGN TABLE src.coll_codes (
    seq             integer,
    code            text,
    latin_code      text,
    turkish_outcome text,
    latin_outcome   text
) SERVER mssql_source OPTIONS (query 'SELECT t.Seq AS [seq], t.Code AS [code], CAST(CAST(l.Code AS varchar(20)) AS nvarchar(20)) AS [latin_code], t.Outcome AS [turkish_outcome], l.Outcome AS [latin_outcome] FROM ExcoShop.dbo.CodeTestResult t JOIN ExcoShopLatin.dbo.CodeTestResult l ON l.Seq = t.Seq');

DROP FOREIGN TABLE IF EXISTS src.coll_values;
CREATE FOREIGN TABLE src.coll_values (
    db    text,
    id    integer,
    vname text,
    nname text
) SERVER mssql_source OPTIONS (query 'SELECT ''turkish'' AS [db], Id AS [id], CAST(VName AS nvarchar(100)) AS [vname], NName AS [nname] FROM ExcoShop.dbo.CollationTest UNION ALL SELECT ''latin'', Id, CAST(VName AS nvarchar(100)) COLLATE Turkish_CI_AS, NName COLLATE Turkish_CI_AS FROM ExcoShopLatin.dbo.CollationTest');

DROP FOREIGN TABLE IF EXISTS src.coll_source_stats;
CREATE FOREIGN TABLE src.coll_source_stats (
    db        text,
    nsort     text,
    ndistinct integer,
    vsort     text,
    vdistinct integer
) SERVER mssql_source OPTIONS (query 'SELECT ''turkish'' AS [db], (SELECT STRING_AGG(NName, N'','') WITHIN GROUP (ORDER BY NName, Id) FROM ExcoShop.dbo.CollationTest) AS [nsort], (SELECT COUNT(DISTINCT NName) FROM ExcoShop.dbo.CollationTest) AS [ndistinct], (SELECT STRING_AGG(CAST(VName AS nvarchar(100)), N'','') WITHIN GROUP (ORDER BY VName, Id) FROM ExcoShop.dbo.CollationTest) AS [vsort], (SELECT COUNT(DISTINCT VName) FROM ExcoShop.dbo.CollationTest) AS [vdistinct] UNION ALL SELECT ''latin'', (SELECT STRING_AGG(NName, N'','') WITHIN GROUP (ORDER BY NName, Id) FROM ExcoShopLatin.dbo.CollationTest) COLLATE Turkish_CI_AS, (SELECT COUNT(DISTINCT NName) FROM ExcoShopLatin.dbo.CollationTest), (SELECT STRING_AGG(CAST(VName AS nvarchar(100)), N'','') WITHIN GROUP (ORDER BY VName, Id) FROM ExcoShopLatin.dbo.CollationTest) COLLATE Turkish_CI_AS, (SELECT COUNT(DISTINCT VName) FROM ExcoShopLatin.dbo.CollationTest)');

CREATE TEMP TABLE codes AS SELECT * FROM src.coll_codes;
CREATE TEMP TABLE vals  AS SELECT * FROM src.coll_values;
CREATE TEMP TABLE stats AS SELECT * FROM src.coll_source_stats;
CREATE TEMP TABLE replay (coll text, input text, seq integer, outcome text);

DO $$
DECLARE
    l_coll text;
    l_input text;
    r record;
BEGIN
    FOREACH l_coll IN ARRAY ARRAY['tr_ci', 'und_ci', 'default'] LOOP
        FOREACH l_input IN ARRAY ARRAY['code', 'latin_code'] LOOP
            DROP TABLE IF EXISTS ct;
            EXECUTE format('CREATE TEMP TABLE ct (code varchar(20) COLLATE %s UNIQUE)',
                           CASE l_coll WHEN 'default' THEN '"default"' ELSE 'public.' || l_coll END);
            FOR r IN EXECUTE format('SELECT seq, %I AS code FROM codes ORDER BY seq', l_input) LOOP
                BEGIN
                    INSERT INTO ct VALUES (r.code);
                    INSERT INTO replay VALUES (l_coll, l_input, r.seq, 'inserted');
                EXCEPTION WHEN unique_violation THEN
                    INSERT INTO replay VALUES (l_coll, l_input, r.seq, 'duplicate');
                END;
            END LOOP;
        END LOOP;
    END LOOP;
END;
$$;

SELECT 'source_turkish_outcomes|' || string_agg(seq || ':' || code || '=' || turkish_outcome, ', ' ORDER BY seq) FROM codes;
SELECT 'source_latin_outcomes|'   || string_agg(seq || ':' || latin_code || '=' || latin_outcome, ', ' ORDER BY seq) FROM codes;

SELECT 'unique_' || rp.coll || '_' || rp.input || '_vs_' || s.src || '|'
       || count(*) FILTER (WHERE rp.outcome = CASE s.src WHEN 'turkish' THEN c.turkish_outcome ELSE c.latin_outcome END) || '/' || count(*)
       || coalesce(' differ: ' || string_agg(CASE WHEN rp.outcome <> CASE s.src WHEN 'turkish' THEN c.turkish_outcome ELSE c.latin_outcome END
                                                  THEN CASE rp.input WHEN 'code' THEN c.code ELSE c.latin_code END || '=' || rp.outcome END, ', ' ORDER BY rp.seq), '')
  FROM replay rp
  JOIN codes c ON c.seq = rp.seq
 CROSS JOIN (VALUES ('turkish', 'code'), ('latin', 'latin_code')) s(src, input)
 WHERE rp.input = s.input
 GROUP BY rp.coll, rp.input, s.src
 ORDER BY 1;

SELECT 'latin_varchar_changed|' || count(*) || ' ' || string_agg(nname || '->' || vname, ', ' ORDER BY id)
  FROM vals WHERE db = 'latin' AND vname <> nname;

SELECT 'sort_' || c.coll || '_vs_' || s.db || '|'
       || CASE WHEN x.sorted = s.nsort THEN 'same' ELSE 'differs: ' || x.sorted END
  FROM stats s
 CROSS JOIN (VALUES ('default'), ('tr_ci'), ('und_ci')) c(coll)
 CROSS JOIN LATERAL (
        SELECT CASE c.coll
                 WHEN 'default' THEN (SELECT string_agg(v.nname, ',' ORDER BY v.nname COLLATE "default", v.id) FROM vals v WHERE v.db = s.db)
                 WHEN 'tr_ci'   THEN (SELECT string_agg(v.nname, ',' ORDER BY v.nname COLLATE public.tr_ci, v.id) FROM vals v WHERE v.db = s.db)
                 ELSE                (SELECT string_agg(v.nname, ',' ORDER BY v.nname COLLATE public.und_ci, v.id) FROM vals v WHERE v.db = s.db)
               END AS sorted
        ) x
 ORDER BY 1;

SELECT 'source_sort_' || db || '|' || nsort FROM stats ORDER BY db;

SELECT 'distinct_' || s.db || '|source=' || s.ndistinct
       || ' default=' || (SELECT count(DISTINCT v.nname COLLATE "default") FROM vals v WHERE v.db = s.db)
       || ' tr_ci='   || (SELECT count(DISTINCT v.nname COLLATE public.tr_ci) FROM vals v WHERE v.db = s.db)
       || ' und_ci='  || (SELECT count(DISTINCT v.nname COLLATE public.und_ci) FROM vals v WHERE v.db = s.db)
  FROM stats s ORDER BY s.db;

SELECT 'migrated_collationtest_equals_source|' || CASE WHEN
       (SELECT string_agg(id || ':' || vname || ':' || nname, ',' ORDER BY id) FROM dbo.collationtest)
     = (SELECT string_agg(id || ':' || vname || ':' || nname, ',' ORDER BY id) FROM vals WHERE db = 'turkish') THEN 'yes' ELSE 'no' END;

DROP FOREIGN TABLE src.coll_codes, src.coll_values, src.coll_source_stats;
