DO $$
DECLARE
    v_database text   := 'app_database';
    v_schema   text   := 'public';
    v_creators text[] := ARRAY['app_admin_user'];
    v_rw_role  text   := 'app_rw_role';
    v_members  text[] := ARRAY['app_user'];
    r          text;
    v_others   text;
    v_skipped  text[] := ARRAY[]::text[];
    obj        record;
    v_pg16     boolean := current_setting('server_version_num')::int >= 160000;
BEGIN
    IF current_database() <> v_database THEN
        RAISE EXCEPTION 'Connected to database %, but v_database is %', current_database(), v_database
            USING HINT = 'Connect to the target database first: schemas, tables and default privileges are per database.';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = v_rw_role) THEN
        EXECUTE format('CREATE ROLE %I NOLOGIN', v_rw_role);
        RAISE NOTICE 'Role % created', v_rw_role;
    END IF;

    EXECUTE format('GRANT CONNECT ON DATABASE %I TO %I', v_database, v_rw_role);
    EXECUTE format('GRANT USAGE ON SCHEMA %I TO %I', v_schema, v_rw_role);
    FOR obj IN
        SELECT c.oid::regclass AS name,
               c.relkind,
               pg_has_role(current_user, c.relowner, 'USAGE') AS can_grant
          FROM pg_class c
          JOIN pg_namespace n ON n.oid = c.relnamespace
         WHERE n.nspname = v_schema
           AND c.relkind IN ('r', 'p', 'v', 'm', 'f', 'S')
         ORDER BY 1
    LOOP
        IF NOT obj.can_grant THEN
            v_skipped := v_skipped || obj.name::text;
        ELSIF obj.relkind = 'S' THEN
            EXECUTE format('GRANT USAGE, SELECT ON SEQUENCE %s TO %I', obj.name, v_rw_role);
        ELSE
            EXECUTE format('GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE %s TO %I', obj.name, v_rw_role);
        END IF;
    END LOOP;

    IF cardinality(v_skipped) > 0 THEN
        RAISE WARNING 'Not granted on % existing object(s) owned by roles that % cannot act as: %',
                      cardinality(v_skipped), current_user, array_to_string(v_skipped, ', ')
            USING HINT = 'Run the script as the owner of these objects, as a member of the owner role, or as a superuser.';
    END IF;

    FOREACH r IN ARRAY v_creators LOOP
        IF NOT pg_has_role(current_user, r, CASE WHEN v_pg16 THEN 'USAGE' ELSE 'MEMBER' END) THEN
            RAISE EXCEPTION 'Current user % must be a member of % to set default privileges for it',
                            current_user, r || CASE WHEN v_pg16 THEN ' and inherit its privileges' ELSE '' END
                USING HINT = format('GRANT %I TO %I%s;', r, current_user, CASE WHEN v_pg16 THEN ' WITH INHERIT TRUE' ELSE '' END);
        END IF;
        EXECUTE format('ALTER DEFAULT PRIVILEGES FOR ROLE %I IN SCHEMA %I GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO %I',
                       r, v_schema, v_rw_role);
        EXECUTE format('ALTER DEFAULT PRIVILEGES FOR ROLE %I IN SCHEMA %I GRANT USAGE, SELECT ON SEQUENCES TO %I',
                       r, v_schema, v_rw_role);
    END LOOP;

    FOREACH r IN ARRAY v_members LOOP
        BEGIN
            EXECUTE format('GRANT %I TO %I', v_rw_role, r);
        EXCEPTION WHEN insufficient_privilege THEN
            RAISE EXCEPTION 'Current user % may not grant role % to %', current_user, v_rw_role, r
                USING HINT = format('Run as the role''s creator or a superuser, or first: GRANT %I TO %I WITH ADMIN OPTION;',
                                    v_rw_role, current_user);
        END;
    END LOOP;

    SELECT string_agg(DISTINCT pg_get_userbyid(c.relowner), ', ')
      INTO v_others
      FROM pg_class c
      JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = v_schema
       AND c.relkind IN ('r', 'p', 'v', 'm', 'f', 'S')
       AND pg_get_userbyid(c.relowner) <> ALL (v_creators);

    IF v_others IS NOT NULL THEN
        RAISE WARNING 'Schema % also has objects owned by: %. Objects these roles create from now on will NOT get the privileges above; add them to v_creators if they create objects.',
                      v_schema, v_others;
    END IF;
END
$$;
