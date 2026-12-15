set lines 200 pages 100 feedback off verify off
col owner for a20
col name for a40
col network_name for a40
col directory_path for a60
col status for a12

alter session set container = &1;
set serveroutput on

prompt
prompt == DB links (dropped)
declare
  n pls_integer := 0;
begin
  for l in (select owner, db_link from dba_db_links where db_link not like 'SYS_HUB%') loop
    if l.owner = 'PUBLIC' then
      execute immediate 'drop public database link "' || l.db_link || '"';
    elsif l.owner = 'SYS' then
      execute immediate 'drop database link "' || l.db_link || '"';
    else
      execute immediate 'create or replace procedure "' || l.owner || '".tmp_drop_link as begin execute immediate ''drop database link "'
                        || l.db_link || '"''; end;';
      execute immediate 'begin "' || l.owner || '".tmp_drop_link; end;';
      execute immediate 'drop procedure "' || l.owner || '".tmp_drop_link';
    end if;
    dbms_output.put_line('  ' || l.owner || '.' || l.db_link);
    n := n + 1;
  end loop;
  dbms_output.put_line('  ' || n || ' dropped');
end;
/

prompt
prompt == Scheduler jobs and DBMS_JOB jobs (disabled)
declare
  n pls_integer := 0;
begin
  for j in (select j.owner, j.job_name from dba_scheduler_jobs j join dba_users u on u.username = j.owner
             where u.oracle_maintained = 'N' and j.enabled = 'TRUE') loop
    dbms_scheduler.disable('"' || j.owner || '"."' || j.job_name || '"', force => true);
    dbms_output.put_line('  ' || j.owner || '.' || j.job_name);
    n := n + 1;
  end loop;
  for j in (select job, schema_user from dba_jobs where broken = 'N') loop
    dbms_job.broken(j.job, true);
    dbms_output.put_line('  DBMS_JOB ' || j.job || ' (' || j.schema_user || ')');
    n := n + 1;
  end loop;
  commit;
  dbms_output.put_line('  ' || n || ' disabled');
end;
/

prompt
prompt == Database and schema event triggers (disabled)
declare
  n pls_integer := 0;
begin
  for t in (select t.owner, t.trigger_name from dba_triggers t join dba_users u on u.username = t.owner
             where u.oracle_maintained = 'N' and trim(t.base_object_type) in ('DATABASE', 'SCHEMA') and t.status = 'ENABLED') loop
    execute immediate 'alter trigger "' || t.owner || '"."' || t.trigger_name || '" disable';
    dbms_output.put_line('  ' || t.owner || '.' || t.trigger_name);
    n := n + 1;
  end loop;
  dbms_output.put_line('  ' || n || ' disabled');
end;
/

prompt
prompt == Local application users (passwords expired)
declare
  n pls_integer := 0;
begin
  for u in (select username from dba_users where oracle_maintained = 'N' and common = 'NO' and account_status = 'OPEN') loop
    execute immediate 'alter user "' || u.username || '" password expire';
    dbms_output.put_line('  ' || u.username);
    n := n + 1;
  end loop;
  dbms_output.put_line('  ' || n || ' expired');
end;
/

prompt
prompt == Services in this container: delete the ones named like production
select name, network_name from dba_services order by name;

prompt
prompt == Directory objects: check the paths on this host
select directory_name name, directory_path from dba_directories
 where origin_con_id = sys_context('USERENV', 'CON_ID') order by directory_name;

exit
