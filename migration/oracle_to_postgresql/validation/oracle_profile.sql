set echo off verify off feedback off heading off pages 0 lines 4000 trimspool on serveroutput on size unlimited

define schema = "&1"

declare
  l_schema varchar2(128) := upper('&schema');
  l_tab    varchar2(128);
  l_cnt    number;
  v1 varchar2(4000);
  v2 varchar2(4000);
  v3 varchar2(4000);
  v4 varchar2(4000);
  v5 varchar2(4000);

  function hsum(p_hex_expr varchar2) return varchar2 is
  begin
    return 'to_char(sum(to_number(substr(' || p_hex_expr || ', 1, 8), ''XXXXXXXX'')))';
  end;

  function epoch_ts(p_expr varchar2) return varchar2 is
  begin
    return '(extract(day from (' || p_expr || ' - timestamp ''1970-01-01 00:00:00'')) * 86400'
        || ' + extract(hour from (' || p_expr || ' - timestamp ''1970-01-01 00:00:00'')) * 3600'
        || ' + extract(minute from (' || p_expr || ' - timestamp ''1970-01-01 00:00:00'')) * 60'
        || ' + extract(second from (' || p_expr || ' - timestamp ''1970-01-01 00:00:00'')))';
  end;

  procedure emit(p_key varchar2, p_metric varchar2, p_value varchar2) is
  begin
    dbms_output.put_line(lower(p_key) || '|' || p_metric || '|' || p_value);
  end;
begin
  for t in (select table_name from all_tables
             where owner = l_schema and nested = 'NO' and temporary = 'N'
               and table_name not like 'MLOG$%' and table_name not like 'RUPD$%'
               and table_name not in (select mview_name from all_mviews where owner = l_schema)
             order by table_name) loop
    l_tab := '"' || l_schema || '"."' || t.table_name || '"';
    execute immediate 'select count(*) from ' || l_tab into l_cnt;
    emit(t.table_name, 'rows', to_char(l_cnt));

    for c in (select column_name, data_type, data_type_owner
                from all_tab_cols
               where owner = l_schema and table_name = t.table_name
                 and user_generated = 'YES' and data_type not in ('LONG', 'UROWID', 'ROWID')
               order by column_id) loop
      declare
        q   varchar2(32767);
        col varchar2(200) := '"' || c.column_name || '"';
        key varchar2(300) := t.table_name || '.' || c.column_name;
      begin
        v1 := null; v2 := null; v3 := null; v4 := null; v5 := null;
        if c.data_type = 'NUMBER' then
          q := 'select to_char(count(' || col || ')), to_char(sum(' || col || '), ''TM9''), to_char(min(' || col || '), ''TM9''), to_char(max(' || col || '), ''TM9''), null from ' || l_tab;
        elsif c.data_type in ('BINARY_DOUBLE', 'BINARY_FLOAT') then
          q := 'select to_char(count(' || col || ')), to_char(sum(case when ' || col || ' is nan or ' || col || ' is infinite then null else to_binary_double(' || col || ') end), ''TM9''),'
            || ' to_char(count(case when ' || col || ' is nan then 1 end)), to_char(count(case when ' || col || ' is infinite then 1 end)), null from ' || l_tab;
        elsif c.data_type in ('VARCHAR2', 'NVARCHAR2') then
          q := 'select to_char(count(' || col || ')), to_char(sum(length(' || col || '))), ' || hsum('case when ' || col || ' is not null then rawtohex(standard_hash(to_char(' || col || '), ''MD5'')) end') || ', null, null from ' || l_tab;
        elsif c.data_type in ('CHAR', 'NCHAR') then
          q := 'select to_char(count(' || col || ')), to_char(sum(length(rtrim(' || col || ')))), ' || hsum('rawtohex(standard_hash(nvl(rtrim(to_char(' || col || ')), ''<empty>''), ''MD5''))') || ', null, null from ' || l_tab;
        elsif c.data_type in ('CLOB', 'NCLOB') and not (t.table_name = 'PRODUCTS' and c.column_name = 'ATTRIBUTES') then
          q := 'select to_char(count(case when ' || col || ' is not null then 1 end)), to_char(sum(dbms_lob.getlength(' || col || '))), ' || hsum('case when ' || col || ' is not null then rawtohex(dbms_crypto.hash(to_clob(' || col || '), 2)) end') || ', null, null from ' || l_tab;
        elsif c.data_type in ('RAW', 'BLOB') then
          q := 'select to_char(count(case when ' || col || ' is not null then 1 end)), to_char(sum(' || case when c.data_type = 'RAW' then 'utl_raw.length(' else 'dbms_lob.getlength(' end || col || '))), '
            || hsum('case when ' || col || ' is not null then ' || case when c.data_type = 'RAW' then 'rawtohex(standard_hash(' || col || ', ''MD5''))' else 'rawtohex(dbms_crypto.hash(' || col || ', 2))' end || ' end') || ', null, null from ' || l_tab;
        elsif c.data_type = 'DATE' then
          q := 'select to_char(count(' || col || ')), to_char(sum((' || col || ' - date ''1970-01-01'') * 86400), ''TM9''), to_char(min(' || col || '), ''YYYY-MM-DD HH24:MI:SS''), to_char(max(' || col || '), ''YYYY-MM-DD HH24:MI:SS''), null from ' || l_tab;
        elsif c.data_type like 'TIMESTAMP%WITH%TIME ZONE' then
          q := 'select to_char(count(' || col || ')), to_char(round(sum(' || epoch_ts('cast(sys_extract_utc(' || col || ') as timestamp)') || '), 6), ''TM9''),'
            || ' to_char(min(sys_extract_utc(' || col || ')), ''YYYY-MM-DD HH24:MI:SS.FF6''), to_char(max(sys_extract_utc(' || col || ')), ''YYYY-MM-DD HH24:MI:SS.FF6''), null from ' || l_tab;
        elsif c.data_type like 'TIMESTAMP%' then
          q := 'select to_char(count(' || col || ')), to_char(round(sum(' || epoch_ts(col) || '), 6), ''TM9''), to_char(min(' || col || '), ''YYYY-MM-DD HH24:MI:SS.FF6''), to_char(max(' || col || '), ''YYYY-MM-DD HH24:MI:SS.FF6''), null from ' || l_tab;
        elsif c.data_type like 'INTERVAL DAY%' then
          q := 'select to_char(count(' || col || ')), to_char(round(sum(extract(day from ' || col || ') * 86400 + extract(hour from ' || col || ') * 3600 + extract(minute from ' || col || ') * 60 + extract(second from ' || col || ')), 6), ''TM9''), null, null, null from ' || l_tab;
        elsif c.data_type like 'INTERVAL YEAR%' then
          q := 'select to_char(count(' || col || ')), to_char(sum(extract(year from ' || col || ') * 12 + extract(month from ' || col || ')), ''TM9''), null, null, null from ' || l_tab;
        else
          q := 'select to_char(count(case when ' || col || ' is not null then 1 end)), null, null, null, null from ' || l_tab;
        end if;
        execute immediate q into v1, v2, v3, v4, v5;
        emit(key, 'count', v1);
        if v2 is not null then emit(key, 'm2', v2); end if;
        if v3 is not null then emit(key, 'm3', v3); end if;
        if v4 is not null then emit(key, 'm4', v4); end if;
      exception
        when others then
          emit(key, 'error', sqlerrm);
      end;
    end loop;
  end loop;
end;
/

exit
