set lines 200 pages 100 verify off feedback off
alter session set container=&1;
set serveroutput on size unlimited
declare
  v_owner varchar2(128) := upper('&2');
  v_table varchar2(128) := upper('&3');
  v_bs    number;
  v_mult  number;
  unf_b number; unf_by number; fs1_b number; fs1_by number; fs2_b number; fs2_by number;
  fs3_b number; fs3_by number; fs4_b number; fs4_by number; full_b number; full_by number;
  seg_b number; seg_by number; used_b number; used_by number; exp_b number; exp_by number; unexp_b number; unexp_by number;
  v_size number;
  v_used number;
  v_alloc number;
  procedure line(p_type varchar2, p_name varchar2, p_size number, p_used number, p_note varchar2) is
  begin
    dbms_output.put_line(rpad(p_type, 7) || rpad(p_name, 30) || lpad(to_char(round(p_size/1048576, 1), 'fm999999990.0'), 10) ||
                         lpad(nvl(to_char(round(p_used/1048576, 1), 'fm999999990.0'), '-'), 10) ||
                         lpad(nvl(to_char(round(greatest(p_size - p_used, 0)/1048576, 1), 'fm999999990.0'), '-'), 10) ||
                         lpad(nvl(case when p_size > 0 then to_char(round(100 * greatest(p_size - p_used, 0) / p_size)) end, '-'), 6) || '  ' || p_note);
  end;
begin
  select t.block_size into v_bs from dba_tables d join dba_tablespaces t on t.tablespace_name = d.tablespace_name
  where d.owner = v_owner and d.table_name = v_table;
  select case when lengthb(unistr('\00E7')) > 1 then 2 else 1 end into v_mult from dual;
  dbms_output.put_line(rpad('TYPE', 7) || rpad('SEGMENT', 30) || lpad('SIZE_MB', 10) || lpad('NEED_MB', 10) || lpad('FREE_MB', 10) || lpad('FREE%', 6) || '  METHOD');
  for s in (select 'TABLE' seg_type, v_table seg_name, null col, null dtype, null secure from dual
            union all
            select 'INDEX', index_name, null, null, null from dba_indexes
            where table_owner = v_owner and table_name = v_table and index_type not in ('LOB', 'IOT - TOP')
            union all
            select 'LOB', l.segment_name, l.column_name, c.data_type, l.securefile from dba_lobs l
            join dba_tab_columns c on c.owner = l.owner and c.table_name = l.table_name and c.column_name = l.column_name
            where l.owner = v_owner and l.table_name = v_table) loop
    begin
      select sum(bytes) into v_size from dba_segments where owner = v_owner and segment_name = s.seg_name;
      if s.seg_type = 'TABLE' then
        dbms_space.space_usage(v_owner, s.seg_name, 'TABLE', unf_b, unf_by, fs1_b, fs1_by, fs2_b, fs2_by, fs3_b, fs3_by, fs4_b, fs4_by, full_b, full_by);
        line(s.seg_type, s.seg_name, v_size, full_by + (fs1_b + fs2_b * 0.75 + fs3_b * 0.5 + fs4_b * 0.25) * v_bs,
             'DBMS_SPACE: full ' || full_b || ', fs1-4 ' || fs1_b || '/' || fs2_b || '/' || fs3_b || '/' || fs4_b || ' blocks');
      elsif s.seg_type = 'INDEX' then
        dbms_space.create_index_cost(dbms_metadata.get_ddl('INDEX', s.seg_name, v_owner), v_used, v_alloc);
        line(s.seg_type, s.seg_name, v_size, v_alloc, 'CREATE_INDEX_COST, from table statistics');
      else
        execute immediate 'select sum(dbms_lob.getlength("' || s.col || '")) from "' || v_owner || '"."' || v_table || '"' into v_used;
        v_used := nvl(v_used, 0) * case when s.dtype in ('CLOB', 'NCLOB') then v_mult else 1 end;
        if s.secure = 'YES' then
          dbms_space.space_usage(v_owner, s.seg_name, 'LOB', seg_b, seg_by, used_b, used_by, exp_b, exp_by, unexp_b, unexp_by);
          line(s.seg_type, s.seg_name, v_size, v_used, 'SecureFile ' || s.col || ', uncompressed data; DBMS_SPACE used ' || round(used_by/1048576, 1) || ' MB, expired ' || round(exp_by/1048576, 1) || ' MB');
        else
          line(s.seg_type, s.seg_name, v_size, v_used, 'BasicFile ' || s.col || ', data from DBMS_LOB.GETLENGTH');
        end if;
      end if;
    exception
      when others then line(s.seg_type, s.seg_name, nvl(v_size, 0), null, sqlerrm);
    end;
  end loop;
end;
/
exit
