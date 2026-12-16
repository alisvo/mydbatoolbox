set lines 250 pages 200 feedback off verify off
col tree for a24
col container for a10
col username for a14
col event for a34
col locked_object for a36
col sql_id for a13
col kill_cmd for a60
col cancel_cmd for a60
col program for a30
col machine for a25
col osuser for a12

prompt
prompt == Blocking tree (root blockers at the left, waiters indented below)
select lpad(' ', 2 * (level - 1)) || s.sid tree,
       nvl(c.name, '-') container,
       s.serial#,
       s.username,
       s.status,
       case when s.state = 'WAITING' then s.event else 'ON CPU' end event,
       round(s.wait_time_micro / 1e6) wait_s,
       nvl(s.sql_id, s.prev_sql_id) sql_id,
       (select o.owner || '.' || o.object_name from cdb_objects o
         where o.object_id = s.row_wait_obj# and o.con_id = s.con_id) locked_object
from v$session s
left join v$containers c on c.con_id = s.con_id
start with s.blocking_session is null
       and s.sid in (select blocking_session from v$session where blocking_session is not null)
connect by prior s.sid = s.blocking_session
order siblings by s.sid;

prompt
prompt == Root blockers: what they are doing, and commands to stop them
select s.sid,
       s.serial#,
       nvl(c.name, '-') container,
       s.username,
       s.status,
       s.last_call_et idle_or_call_s,
       (select count(*) from v$session w where w.final_blocking_session = s.sid) waiters,
       substr(s.program, 1, 30) program,
       substr(s.machine, 1, 25) machine,
       s.osuser
from v$session s
left join v$containers c on c.con_id = s.con_id
where s.sid in (select final_blocking_session from v$session where final_blocking_session is not null)
order by waiters desc;

select 'alter system cancel sql ''' || s.sid || ',' || s.serial# || ''';' cancel_cmd,
       'alter system kill session ''' || s.sid || ',' || s.serial# || ''' immediate;' kill_cmd
from v$session s
where s.sid in (select final_blocking_session from v$session where final_blocking_session is not null);

exit
