set serveroutput on size unlimited feedback off verify off lines 250 termout off
col p1 new_value 1
select null p1 from dual where 1 = 2;
set termout on

declare
  c_seconds constant pls_integer := nvl(to_number('&1'), 30);
  type t_count is table of pls_integer index by varchar2(300);
  type t_key   is table of varchar2(300) index by pls_integer;
  counts  t_count;
  keys    t_key;
  k       varchar2(300);
  tmp     varchar2(300);
  n       pls_integer := 0;
  total   pls_integer := 0;
  v_sql   varchar2(70);
  v_sqlid varchar2(13);
  v_cpus  varchar2(20);
begin
  select value into v_cpus from v$parameter where name = 'cpu_count';
  for i in 1 .. c_seconds loop
    for s in (select nvl(c.name, '-') container,
                     nvl(s.sql_id, '-') sql_id,
                     case when s.state = 'WAITING' then s.event else 'ON CPU' end ev
                from v$session s
                left join v$containers c on c.con_id = s.con_id
               where s.type = 'USER'
                 and s.status = 'ACTIVE'
                 and s.sid <> sys_context('USERENV', 'SID')
                 and (s.state <> 'WAITING' or s.wait_class <> 'Idle')) loop
      k := rpad(s.container, 10) || ' ' || rpad(s.sql_id, 13) || ' ' || s.ev;
      if counts.exists(k) then
        counts(k) := counts(k) + 1;
      else
        counts(k) := 1;
      end if;
      total := total + 1;
    end loop;
    dbms_session.sleep(1);
  end loop;

  k := counts.first;
  while k is not null loop
    n := n + 1;
    keys(n) := k;
    k := counts.next(k);
  end loop;
  for i in 2 .. n loop
    for j in reverse 2 .. i loop
      exit when counts(keys(j)) <= counts(keys(j - 1));
      tmp := keys(j); keys(j) := keys(j - 1); keys(j - 1) := tmp;
    end loop;
  end loop;

  dbms_output.put_line(c_seconds || ' seconds sampled, once per second, ' || total || ' samples. Average active sessions: '
                       || to_char(total / c_seconds, 'FM9990.0') || '. CPUs: '
                       || v_cpus || '.');
  dbms_output.put_line(null);
  dbms_output.put_line('Samples   %    Container  SQL_ID        Event / ON CPU                            SQL text');
  dbms_output.put_line('------- -----  ---------- ------------- ----------------------------------------- ----------------------------------------');
  for i in 1 .. least(n, 20) loop
    v_sqlid := trim(substr(keys(i), 12, 13));
    begin
      select substr(regexp_replace(sql_text, '\s+', ' '), 1, 60) into v_sql
        from v$sqlstats where sql_id = v_sqlid and rownum = 1;
    exception when no_data_found then
      v_sql := null;
    end;
    dbms_output.put_line(lpad(counts(keys(i)), 7) || ' ' || lpad(to_char(100 * counts(keys(i)) / total, 'FM990'), 4) || '%  '
                         || rpad(substr(keys(i), 1, 51), 66) || ' ' || v_sql);
  end loop;
  if total = 0 then
    dbms_output.put_line('No active session was seen.');
  end if;
end;
/

exit
