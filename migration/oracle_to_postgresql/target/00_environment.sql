\set ON_ERROR_STOP on

DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'exco')       THEN CREATE ROLE exco LOGIN;     END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'exco_rpt')   THEN CREATE ROLE exco_rpt LOGIN; END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'exco_read')  THEN CREATE ROLE exco_read;      END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'exco_write') THEN CREATE ROLE exco_write;     END IF;
END;
$$;

ALTER ROLE exco PASSWORD :'exco_password';
GRANT exco_read TO exco_rpt;
ALTER ROLE exco_rpt SET search_path = exco, public;

SELECT 'CREATE DATABASE exco OWNER exco'
 WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = 'exco') \gexec

\connect exco

CREATE EXTENSION IF NOT EXISTS dblink SCHEMA public;

CREATE SERVER IF NOT EXISTS exco_loopback
    FOREIGN DATA WRAPPER dblink_fdw
    OPTIONS (host '127.0.0.1', port '5432', dbname 'exco');

CREATE USER MAPPING IF NOT EXISTS FOR exco
    SERVER exco_loopback
    OPTIONS (user 'exco', password :'exco_password');

GRANT USAGE ON FOREIGN SERVER exco_loopback TO exco;

CREATE EXTENSION IF NOT EXISTS pg_cron;
