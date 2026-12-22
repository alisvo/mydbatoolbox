set lines 230 pages 100 verify off feedback off trimspool on
alter session set container=&1;
set serveroutput on size unlimited
declare
  v_days  number := &2;
  v_count number := 0;
  v_date  date;
  v_last  date;
  v_name  varchar2(128);
  v_far   number;
  v_farnm varchar2(128);
  v_max   boolean;
  v_rows  number;
  procedure report(p_problem varchar2, p_object varchar2, p_detail varchar2, p_fix varchar2) is
  begin
    v_count := v_count + 1;
    dbms_output.put_line(p_problem || ' | ' || p_object || ' | ' || p_detail || ' | ' || p_fix);
  end;
begin
  dbms_output.put_line('PROBLEM | OBJECT | DETAIL | FIX');
  for i in (select i.owner, i.index_name, i.table_name, null as part, 'index' as kind
            from dba_indexes i
            join dba_part_tables p on p.owner = i.table_owner and p.table_name = i.table_name
            where i.status = 'UNUSABLE'
              and i.owner not in (select username from dba_users where oracle_maintained = 'Y')
            union all
            select ip.index_owner, ip.index_name, i.table_name, ip.partition_name, 'partition'
            from dba_ind_partitions ip
            join dba_indexes i on i.owner = ip.index_owner and i.index_name = ip.index_name
            where ip.status = 'UNUSABLE'
              and ip.index_owner not in (select username from dba_users where oracle_maintained = 'Y')
            union all
            select sp.index_owner, sp.index_name, i.table_name, sp.subpartition_name, 'subpartition'
            from dba_ind_subpartitions sp
            join dba_indexes i on i.owner = sp.index_owner and i.index_name = sp.index_name
            where sp.status = 'UNUSABLE'
              and sp.index_owner not in (select username from dba_users where oracle_maintained = 'Y')) loop
    report('unusable index', i.owner || '.' || i.index_name, 'table ' || i.table_name || case when i.part is not null then ', ' || i.kind || ' ' || i.part end,
           'ALTER INDEX "' || i.owner || '"."' || i.index_name || '" REBUILD ' ||
           case when i.part is not null then upper(i.kind) || ' "' || i.part || '" ' end || 'ONLINE;');
  end loop;

  for i in (select i.owner, i.index_name, i.table_name
            from dba_indexes i
            where i.orphaned_entries = 'YES'
              and i.owner not in (select username from dba_users where oracle_maintained = 'Y')
            union
            select ip.index_owner, ip.index_name, i.table_name
            from dba_ind_partitions ip
            join dba_indexes i on i.owner = ip.index_owner and i.index_name = ip.index_name
            where ip.orphaned_entries = 'YES'
              and ip.index_owner not in (select username from dba_users where oracle_maintained = 'Y')) loop
    report('orphaned index entries', i.owner || '.' || i.index_name, 'table ' || i.table_name || '; cleaned by the nightly PMO_DEFERRED_GIDX_MAINT_JOB',
           'none needed, or EXEC DBMS_PART.CLEANUP_GIDX(''' || i.owner || ''', ''' || i.table_name || ''')');
  end loop;

  for t in (select p.owner, p.table_name, p.interval
            from dba_part_tables p
            join dba_part_key_columns k on k.owner = p.owner and k.name = p.table_name and trim(k.object_type) = 'TABLE' and k.column_position = 1
            join dba_tab_columns c on c.owner = p.owner and c.table_name = p.table_name and c.column_name = k.column_name
            where p.partitioning_type = 'RANGE' and p.partitioning_key_count = 1
              and (c.data_type = 'DATE' or c.data_type like 'TIMESTAMP%')
              and p.owner not in (select username from dba_users where oracle_maintained = 'Y')) loop
    v_last := null; v_max := false; v_far := 0; v_farnm := null;
    for p in (select partition_name, high_value from dba_tab_partitions
              where table_owner = t.owner and table_name = t.table_name order by partition_position) loop
      if p.high_value = 'MAXVALUE' then
        v_max := true; v_name := p.partition_name;
      else
        v_date := to_date(regexp_substr(p.high_value, '\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}'), 'yyyy-mm-dd hh24:mi:ss');
        v_last := v_date;
        if v_date > add_months(sysdate, 24) then
          v_far := v_far + 1; v_farnm := nvl(v_farnm, p.partition_name);
        end if;
      end if;
    end loop;
    if t.interval is null and (v_last is null or v_last < sysdate + v_days) then
      report('partitions run out', t.owner || '.' || t.table_name,
             'last dated partition ends at ' || nvl(to_char(v_last, 'yyyy-mm-dd'), '-') ||
             case when v_max then '; later rows go to the MAXVALUE partition' else '; later rows fail with ORA-14400' end,
             'create_future_partitions.sql or SET INTERVAL');
    end if;
    if v_max then
      execute immediate 'select count(*) from "' || t.owner || '"."' || t.table_name || '" partition ("' || v_name || '") where rownum = 1' into v_rows;
      if v_rows > 0 then
        report('MAXVALUE partition holds rows', t.owner || '.' || t.table_name, 'partition ' || v_name, 'SPLIT PARTITION ... ONLINE (see the runbook)');
      end if;
    end if;
    if t.interval is not null and v_far > 0 then
      report('partition far in the future', t.owner || '.' || t.table_name, v_far || ' partition(s) more than 24 months ahead, first ' || v_farnm,
             'check the rows for wrong dates');
    end if;
  end loop;
  if v_count = 0 then
    dbms_output.put_line('no problems found');
  end if;
end;
/
