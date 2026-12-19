whenever sqlerror exit failure rollback
set echo off verify off feedback on

define app_password = "&1"

alter session set container = PDB1;

create user exco identified by "&app_password"
  default tablespace users
  temporary tablespace temp
  quota unlimited on users;

create user exco_rpt identified by "&app_password"
  default tablespace users
  temporary tablespace temp;

grant create session, create table, create view, create materialized view,
      create sequence, create procedure, create trigger, create type,
      create synonym, create job
  to exco;

grant execute on sys.dbms_crypto to exco;

grant create session, create synonym to exco_rpt;

create role exco_read;
create role exco_write;

grant exco_read to exco_rpt;

exit
