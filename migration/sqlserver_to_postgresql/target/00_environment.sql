\set ON_ERROR_STOP on

DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'shop_owner')  THEN CREATE ROLE shop_owner LOGIN;  END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'shop_app')    THEN CREATE ROLE shop_app LOGIN;    END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'shop_report') THEN CREATE ROLE shop_report LOGIN; END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'shop_read')   THEN CREATE ROLE shop_read;         END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'shop_write')  THEN CREATE ROLE shop_write;        END IF;
END;
$$;

ALTER ROLE shop_owner PASSWORD :'owner_password';
GRANT shop_read TO shop_report, shop_app;
GRANT shop_write TO shop_app;

SELECT 'CREATE DATABASE excoshop OWNER shop_owner TEMPLATE template0 LOCALE_PROVIDER icu ICU_LOCALE ''tr-TR'' LOCALE ''C.UTF-8'''
 WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = 'excoshop') \gexec

\connect excoshop

CREATE EXTENSION IF NOT EXISTS ltree SCHEMA public;
CREATE EXTENSION IF NOT EXISTS tds_fdw SCHEMA public;

CREATE COLLATION IF NOT EXISTS public.tr_ci (provider = icu, locale = 'tr-TR-u-ks-level2', deterministic = false);
CREATE COLLATION IF NOT EXISTS public.und_ci (provider = icu, locale = 'und-u-ks-level2', deterministic = false);

CREATE SERVER IF NOT EXISTS mssql_source
    FOREIGN DATA WRAPPER tds_fdw
    OPTIONS (servername :'mssql_host', port '1433', database 'ExcoShop', tds_version '7.4');

CREATE USER MAPPING IF NOT EXISTS FOR shop_owner
    SERVER mssql_source
    OPTIONS (username :'mssql_user', password :'mssql_password');

GRANT USAGE ON FOREIGN SERVER mssql_source TO shop_owner;
