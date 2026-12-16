set lines 250 pages 200 feedback off verify off
col container for a10
col username for a14
col sql_id for a13
col event for a40
col wait_class for a14
col program for a28
col machine for a20

prompt
prompt == Active sessions by what they are doing (ON CPU = running, not waiting)
select nvl(c.name, '-') container,
       case when s.state = 'WAITING' then s.wait_class else 'ON CPU' end wait_class,
       case when s.state = 'WAITING' then s.event else 'ON CPU' end event,
       count(*) sessions
from v$session s
left join v$containers c on c.con_id = s.con_id
where s.type = 'USER'
  and s.status = 'ACTIVE'
  and s.sid <> sys_context('USERENV', 'SID')
  and (s.state <> 'WAITING' or s.wait_class <> 'Idle')
group by nvl(c.name, '-'),
         case when s.state = 'WAITING' then s.wait_class else 'ON CPU' end,
         case when s.state = 'WAITING' then s.event else 'ON CPU' end
order by sessions desc;

prompt
prompt == Active sessions, and idle sessions that block others (longest running first)
select nvl(c.name, '-') container,
       s.sid,
       s.serial#,
       s.username,
       s.status,
       nvl(s.sql_id, s.prev_sql_id) sql_id,
       case when s.state = 'WAITING' then s.event else 'ON CPU' end event,
       round(s.wait_time_micro / 1e6) wait_s,
       s.last_call_et call_s,
       s.blocking_session blocker,
       s.final_blocking_session final_blocker,
       substr(s.program, 1, 28) program,
       substr(s.machine, 1, 20) machine
from v$session s
left join v$containers c on c.con_id = s.con_id
where s.type = 'USER'
  and s.sid <> sys_context('USERENV', 'SID')
  and ((s.status = 'ACTIVE' and (s.state <> 'WAITING' or s.wait_class <> 'Idle'))
       or s.sid in (select blocking_session from v$session where blocking_session is not null))
order by s.last_call_et desc;

exit
