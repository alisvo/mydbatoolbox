whenever sqlerror continue
set echo off feedback on

alter session set container = PDB1;

begin
  for j in (select owner, job_name from dba_scheduler_jobs where owner in ('EXCO','EXCO_RPT')) loop
    dbms_scheduler.drop_job(j.owner || '.' || j.job_name, force => true);
  end loop;
end;
/

drop public synonym exco_orders;
drop user exco_rpt cascade;
drop user exco cascade;
drop role exco_read;
drop role exco_write;

exit
