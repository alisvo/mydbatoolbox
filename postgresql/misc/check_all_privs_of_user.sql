WITH RECURSIVE target AS (
  SELECT 'test_user'::text AS target_role
),
memberships AS (
  SELECT m.member, m.roleid, false AS implicit FROM pg_auth_members m
  UNION
  SELECT d.datdba, r.oid, true
    FROM pg_database d
    JOIN pg_roles r ON r.rolname = 'pg_database_owner'
   WHERE d.datname = current_database()
),
role_tree AS (
  SELECT oid AS roleid, rolname FROM pg_roles WHERE rolname = (SELECT target_role FROM target)
  UNION
  SELECT m.roleid, pr.rolname
    FROM memberships m
    JOIN pg_roles pr ON pr.oid = m.roleid
    JOIN role_tree rt ON rt.roleid = m.member
),
all_target_roles AS (
  SELECT roleid, rolname,
         CASE WHEN rolname = (SELECT target_role FROM target) THEN rolname::text
              WHEN pg_has_role((SELECT target_role FROM target)::name, roleid, 'USAGE') THEN rolname::text
              ELSE rolname || ' (only after SET ROLE)'
         END AS via
    FROM role_tree
  UNION ALL
  SELECT 0::oid, 'PUBLIC'::name, 'PUBLIC'
),
relkind_mapping(relkind, type) AS (
  VALUES ('r', 'table'), ('v', 'view'), ('m', 'materialized view'), ('p', 'partitioned table'),
         ('f', 'foreign table'), ('S', 'sequence')
),
prokind_mapping(prokind, type) AS (
  VALUES ('f', 'function'), ('p', 'procedure')
),
predefined_mapping(rolname, note) AS (
  VALUES ('pg_read_all_data',          'SELECT on all tables, views and sequences, USAGE on all schemas (implicit, not listed per object)'),
         ('pg_write_all_data',         'INSERT, UPDATE, DELETE on all tables, USAGE on all schemas (implicit, not listed per object)'),
         ('pg_read_all_stats',         'Reads all pg_stat_* views, including other sessions'' query text'),
         ('pg_monitor',                'pg_read_all_settings + pg_read_all_stats + pg_stat_scan_tables'),
         ('pg_signal_backend',         'Can cancel and terminate other non-superuser sessions'),
         ('pg_database_owner',         'Every privilege of this role in the current database, e.g. ownership of schema public since PostgreSQL 15'),
         ('pg_read_server_files',      'Reads any file on the database server (COPY FROM file)'),
         ('pg_write_server_files',     'Writes any file on the database server (COPY TO file)'),
         ('pg_execute_server_program', 'Runs programs on the database server as the OS user of PostgreSQL (COPY ... PROGRAM)')
)
SELECT 'Cluster' AS level, 'role_attribute' AS object_type, NULL AS object_name,
       unnest(
            CASE WHEN r.rolcanlogin AND is_target    THEN ARRAY['LOGIN']       ELSE ARRAY[]::text[] END
         || CASE WHEN r.rolsuper                     THEN ARRAY['SUPERUSER']   ELSE ARRAY[]::text[] END
         || CASE WHEN r.rolcreaterole                THEN ARRAY['CREATEROLE']  ELSE ARRAY[]::text[] END
         || CASE WHEN r.rolcreatedb                  THEN ARRAY['CREATEDB']    ELSE ARRAY[]::text[] END
         || CASE WHEN r.rolreplication               THEN ARRAY['REPLICATION'] ELSE ARRAY[]::text[] END
         || CASE WHEN r.rolbypassrls                 THEN ARRAY['BYPASSRLS']   ELSE ARRAY[]::text[] END
         || CASE WHEN NOT r.rolinherit AND is_target THEN ARRAY['NOINHERIT']   ELSE ARRAY[]::text[] END
       ) AS privilege_type,
       CASE WHEN is_target THEN r.rolname::text
            ELSE r.rolname || ' (attributes are never inherited: only after SET ROLE)'
       END AS via_role
  FROM pg_roles r
 CROSS JOIN LATERAL (SELECT r.rolname = (SELECT target_role FROM target) AS is_target) x
 WHERE r.oid IN (SELECT roleid FROM role_tree)

UNION ALL

SELECT DISTINCT 'Cluster', 'role_membership', pr.rolname,
       CASE WHEN m.implicit THEN 'MEMBER (implicit: owner of this database)'
            WHEN pg_has_role((SELECT target_role FROM target)::name, m.roleid, 'USAGE') THEN 'MEMBER'
            ELSE 'MEMBER (privileges not inherited: only after SET ROLE)'
       END,
       t.via
  FROM memberships m
  JOIN pg_roles pr ON pr.oid = m.roleid
  JOIN all_target_roles t ON t.roleid = m.member

UNION ALL

SELECT 'Cluster', 'predefined_role', pm.rolname, pm.note, t.via
  FROM predefined_mapping pm
  JOIN all_target_roles t ON t.rolname = pm.rolname

UNION ALL

SELECT 'Database', 'database', d.datname, 'OWNER', t.via
  FROM pg_database d
  JOIN all_target_roles t ON t.roleid = d.datdba

UNION ALL

SELECT 'Database', 'database', d.datname, acl.privilege_type, t.via
  FROM pg_database d
 CROSS JOIN aclexplode(COALESCE(d.datacl, acldefault('d', d.datdba))) acl
  JOIN all_target_roles t ON t.roleid = acl.grantee

UNION ALL

SELECT 'Schema', 'schema', n.nspname, 'OWNER', t.via
  FROM pg_namespace n
  JOIN all_target_roles t ON t.roleid = n.nspowner
 WHERE n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema'

UNION ALL

SELECT 'Schema', 'schema', n.nspname, acl.privilege_type, t.via
  FROM pg_namespace n
 CROSS JOIN aclexplode(COALESCE(n.nspacl, acldefault('n', n.nspowner))) acl
  JOIN all_target_roles t ON t.roleid = acl.grantee
 WHERE n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema'

UNION ALL

SELECT 'Object', rk.type, n.nspname || '.' || c.relname, 'OWNER', t.via
  FROM pg_class c
  JOIN relkind_mapping rk ON rk.relkind = c.relkind
  JOIN pg_namespace n ON n.oid = c.relnamespace
  JOIN all_target_roles t ON t.roleid = c.relowner
 WHERE n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema'

UNION ALL

SELECT 'Object', rk.type, n.nspname || '.' || c.relname, acl.privilege_type, t.via
  FROM pg_class c
  JOIN relkind_mapping rk ON rk.relkind = c.relkind
  JOIN pg_namespace n ON n.oid = c.relnamespace
 CROSS JOIN aclexplode(COALESCE(c.relacl,
                                acldefault(CASE WHEN c.relkind = 'S' THEN 's' ELSE 'r' END::"char", c.relowner))) acl
  JOIN all_target_roles t ON t.roleid = acl.grantee
 WHERE n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema'

UNION ALL

SELECT 'Column', 'column', n.nspname || '.' || c.relname || '.' || a.attname, acl.privilege_type, t.via
  FROM pg_attribute a
  JOIN pg_class c ON c.oid = a.attrelid
  JOIN pg_namespace n ON n.oid = c.relnamespace
 CROSS JOIN aclexplode(a.attacl) acl
  JOIN all_target_roles t ON t.roleid = acl.grantee
 WHERE a.attacl IS NOT NULL
   AND a.attnum > 0
   AND NOT a.attisdropped
   AND n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema'

UNION ALL

SELECT 'Object', pk.type, n.nspname || '.' || p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')', 'OWNER', t.via
  FROM pg_proc p
  JOIN prokind_mapping pk ON pk.prokind = p.prokind
  JOIN pg_namespace n ON n.oid = p.pronamespace
  JOIN all_target_roles t ON t.roleid = p.proowner
 WHERE n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema'

UNION ALL

SELECT 'Object', pk.type, n.nspname || '.' || p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')', acl.privilege_type, t.via
  FROM pg_proc p
  JOIN prokind_mapping pk ON pk.prokind = p.prokind
  JOIN pg_namespace n ON n.oid = p.pronamespace
 CROSS JOIN aclexplode(COALESCE(p.proacl, acldefault('f', p.proowner))) acl
  JOIN all_target_roles t ON t.roleid = acl.grantee
 WHERE n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema'

UNION ALL

SELECT 'Default_ACL',
       CASE dacl.defaclobjtype WHEN 'r' THEN 'table' WHEN 'S' THEN 'sequence' WHEN 'f' THEN 'function'
                               WHEN 'T' THEN 'type'  WHEN 'n' THEN 'schema'   ELSE dacl.defaclobjtype::text END,
       COALESCE(n.nspname, 'all schemas') || ', objects created by ' || pg_get_userbyid(dacl.defaclrole),
       acl.privilege_type,
       t.via
  FROM pg_default_acl dacl
  LEFT JOIN pg_namespace n ON n.oid = dacl.defaclnamespace
 CROSS JOIN aclexplode(dacl.defaclacl) acl
  JOIN all_target_roles t ON t.roleid = acl.grantee
 WHERE n.nspname IS NULL OR (n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema')
 ORDER BY 1, 2, 3, 4;
