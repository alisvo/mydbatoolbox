DO $$
DECLARE
    v_role     text    := 'newuser23';
    v_skip_dbs text[]  := ARRAY['azure_maintenance', 'azure_sys'];
    v_created  boolean := false;
    db         record;
BEGIN
    IF current_setting('server_version_num')::int < 140000 THEN
        RAISE EXCEPTION 'pg_read_all_data needs PostgreSQL 14 or later; this server is %', current_setting('server_version');
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = v_role) THEN
        EXECUTE format('CREATE ROLE %I LOGIN', v_role);
        v_created := true;
        RAISE NOTICE 'Role % created without a password', v_role;
    END IF;

    BEGIN
        EXECUTE format('GRANT pg_read_all_data TO %I', v_role);
    EXCEPTION WHEN insufficient_privilege THEN
        RAISE EXCEPTION 'Current user % may not grant pg_read_all_data', current_user
            USING HINT = 'Run as a superuser or as a role that holds pg_read_all_data WITH ADMIN OPTION.';
    END;

    FOR db IN
        SELECT datname
          FROM pg_database
         WHERE datallowconn
           AND NOT datistemplate
           AND datname <> ALL (v_skip_dbs)
         ORDER BY datname
    LOOP
        EXECUTE format('GRANT CONNECT ON DATABASE %I TO %I', db.datname, v_role);
    END LOOP;

    BEGIN
        EXECUTE format('ALTER ROLE %I SET default_transaction_read_only = on', v_role);
    EXCEPTION WHEN insufficient_privilege THEN
        RAISE WARNING 'Could not set default_transaction_read_only for % (current user % may not alter it)', v_role, current_user;
    END;

    IF current_setting('server_version_num')::int < 150000 THEN
        RAISE WARNING 'PostgreSQL 14: PUBLIC can still create objects in schema public. If % must not create tables, run REVOKE CREATE ON SCHEMA public FROM PUBLIC; in every database.', v_role;
    END IF;

    IF v_created THEN
        RAISE NOTICE 'Next step: set the password in pgAdmin > Tools > PSQL Tool with:  \password %', v_role;
    ELSE
        RAISE NOTICE 'Role % already existed; to change its password use PSQL Tool:  \password %', v_role, v_role;
    END IF;
END
$$;
