set echo off feedback off heading off pagesize 0 linesize 2000 trimspool on verify off tab off
alter session set nls_date_format = 'YYYY-MM-DD HH24:MI';

prompt
prompt ## Veritabanı
prompt
prompt | Alan | Değer |
prompt |---|---|
select '| ' || k || ' | ' || replace(v, '|', '\|') || ' |'
from (
  select 1 o, 'DB_NAME' k, name v from v$database
  union all select 2, 'DB_UNIQUE_NAME', db_unique_name from v$database
  union all select 3, 'DBID', to_char(dbid) from v$database
  union all select 4, 'Oluşturulma', to_char(created, 'YYYY-MM-DD') from v$database
  union all select 5, 'Rol / açılış', database_role || ' / ' || open_mode from v$database
  union all select 6, 'CDB', cdb from v$database
  union all select 7, 'Sürüm', version_full from v$instance
  union all select 8, 'Edition', edition from v$instance
  union all select 9, 'Son datapatch',
         (select description || ' (' || to_char(action_time, 'YYYY-MM-DD') || ')'
            from (select description, action_time from dba_registry_sqlpatch
                   where status = 'SUCCESS' order by action_time desc)
           where rownum = 1) from dual
  union all select 10, 'Platform', platform_name from v$database
  union all select 11, 'Karakter seti / NCHAR',
         (select value from nls_database_parameters where parameter = 'NLS_CHARACTERSET') || ' / ' ||
         (select value from nls_database_parameters where parameter = 'NLS_NCHAR_CHARACTERSET') from dual
  union all select 12, 'Blok boyutu', value from v$parameter where name = 'db_block_size'
  union all select 13, 'Log mode / force logging / flashback', log_mode || ' / ' || force_logging || ' / ' || flashback_on from v$database
  union all select 14, 'Instance @ host', instance_name || ' @ ' || host_name from v$instance
  union all select 15, 'Instance açılışı', to_char(startup_time, 'YYYY-MM-DD HH24:MI') from v$instance
  union all select 16, 'RAC', case when value = 'TRUE' then 'Evet, ' || (select count(*) from v$active_instances) || ' instance' else 'Hayır' end
         from v$parameter where name = 'cluster_database'
  union all select 17, 'TDE wallet',
         nvl((select listagg(distinct wrl_type || ' ' || status, ', ') within group (order by wrl_type)
                from v$encryption_wallet), '-') from dual
)
order by o;

prompt
prompt ## Container'lar
prompt
prompt | CON_ID | Ad | Açılış | Datafile GB | Tempfile GB |
prompt |---|---|---|---|---|
select '| ' || c.con_id || ' | ' || c.name || ' | ' || c.open_mode || ' | ' ||
       to_char(round(nvl(d.bytes, 0) / power(1024, 3), 1), 'FM999990.0') || ' | ' ||
       to_char(round(nvl(t.bytes, 0) / power(1024, 3), 1), 'FM999990.0') || ' |'
from v$containers c
left join (select con_id, sum(bytes) bytes from v$datafile group by con_id) d on d.con_id = c.con_id
left join (select con_id, sum(bytes) bytes from v$tempfile group by con_id) t on t.con_id = c.con_id
order by c.con_id;

prompt
prompt ## Depolama
prompt
prompt | Alan | Değer |
prompt |---|---|
select '| ' || k || ' | ' || v || ' |'
from (
  select 1 o, 'Datafile toplam' k, to_char(round(sum(bytes) / power(1024, 3), 1), 'FM999990.0') || ' GB, ' || count(*) || ' dosya' v from v$datafile
  union all select 2, 'Tempfile toplam', to_char(round(nvl(sum(bytes), 0) / power(1024, 3), 1), 'FM999990.0') || ' GB, ' || count(*) || ' dosya' from v$tempfile
  union all select 3, 'Online redo',
         count(*) || ' grup, ' || to_char(round(max(bytes) / power(1024, 2))) || ' MB, grup başına ' || min(members) ||
         case when min(members) <> max(members) then '-' || max(members) end || ' üye, ' ||
         count(distinct thread#) || ' thread' from v$log
  union all select 4, 'Standby redo', count(*) || ' grup' from v$standby_log
  union all select 5, 'Controlfile', count(*) || ' kopya' from v$controlfile
  union all select 6, 'db_create_file_dest', nvl(value, '-') from v$parameter where name = 'db_create_file_dest'
  union all select 7, 'FRA',
         nvl((select name || ', limit ' || to_char(round(space_limit / power(1024, 3), 1), 'FM999990.0') || ' GB, dolu %' ||
                     to_char(round(100 * space_used / nullif(space_limit, 0)), 'FM990') ||
                     ', geri kazanılabilir %' || to_char(round(100 * space_reclaimable / nullif(space_limit, 0)), 'FM990')
                from v$recovery_file_dest where name is not null), '-') from dual
  union all select 8, 'Block change tracking', status || nvl2(filename, ', ' || filename, '') from v$block_change_tracking
  union all select 9, 'Flashback retention', value || ' dk' from v$parameter where name = 'db_flashback_retention_target'
)
order by o;

prompt
prompt Datafile dizinleri:
prompt
prompt | Dizin | Dosya | GB |
prompt |---|---|---|
select '| ' || dir || ' | ' || cnt || ' | ' || to_char(round(bytes / power(1024, 3), 1), 'FM999990.0') || ' |'
from (select substr(name, 1, instr(name, '/', -1) - 1) dir, count(*) cnt, sum(bytes) bytes
        from v$datafile group by substr(name, 1, instr(name, '/', -1) - 1))
order by bytes desc;

prompt
prompt Controlfile kopyaları:
prompt
select '- `' || name || '`' from v$controlfile;

prompt
prompt ASM disk grupları:
prompt
select line from (
  select 1 o, '| Disk grubu | Redundancy | Toplam GB | Boş GB | Kullanılabilir GB |' line from dual where exists (select 1 from v$asm_diskgroup)
  union all select 2, '|---|---|---|---|---|' from dual where exists (select 1 from v$asm_diskgroup)
  union all select 3, '| ' || name || ' | ' || type || ' | ' ||
         to_char(round(total_mb / 1024, 1), 'FM999990.0') || ' | ' ||
         to_char(round(free_mb / 1024, 1), 'FM999990.0') || ' | ' ||
         to_char(round(usable_file_mb / 1024, 1), 'FM999990.0') || ' |' from v$asm_diskgroup
  union all select 1, '- ASM kullanılmıyor' from dual where not exists (select 1 from v$asm_diskgroup)
)
order by o, line;

prompt
prompt Günlük archivelog hacmi, son 7 gün (yerel hedef):
prompt
prompt | Gün | Log sayısı | GB |
prompt |---|---|---|
select '| ' || to_char(day, 'YYYY-MM-DD') || ' | ' || cnt || ' | ' || to_char(round(bytes / power(1024, 3), 2), 'FM999990.00') || ' |'
from (select trunc(completion_time) day, count(*) cnt, sum(blocks * block_size) bytes
        from v$archived_log
       where dest_id = (select min(dest_id) from v$archive_dest where target in ('PRIMARY', 'LOCAL') and status = 'VALID')
         and completion_time > trunc(sysdate) - 7
       group by trunc(completion_time))
order by day;

prompt
prompt ## Yedekleme
prompt
prompt Bu veritabanında çalışan son başarılı RMAN işleri (controlfile'daki kayıtlar):
prompt
select line from (
  select 1 o, '| Tür | Son başarılı | Süre | Boyut |' line from dual
   where exists (select 1 from v$rman_backup_job_details where status = 'COMPLETED')
  union all select 2, '|---|---|---|---|' from dual
   where exists (select 1 from v$rman_backup_job_details where status = 'COMPLETED')
  union all select 3, '| ' || input_type || ' | ' || to_char(end_time, 'YYYY-MM-DD HH24:MI') || ' | ' || time_taken_display || ' | ' || trim(output_bytes_display) || ' |'
    from (select input_type, end_time, time_taken_display, output_bytes_display,
                 row_number() over (partition by input_type order by end_time desc) rn
            from v$rman_backup_job_details
           where status = 'COMPLETED')
   where rn = 1
  union all select 1, '- Kayıt yok. Backup başka bir veritabanında (ör. standby) alınıyorsa onun kartına bakın.' from dual
   where not exists (select 1 from v$rman_backup_job_details where status = 'COMPLETED')
)
order by o, line;

prompt
prompt Son başarısız RMAN işi:
prompt
select nvl(max('- ' || input_type || ', ' || to_char(start_time, 'YYYY-MM-DD HH24:MI') || ', ' || status), '- Yok')
from (select input_type, start_time, status from v$rman_backup_job_details
       where status like 'FAILED%' or status like '%ERRORS%' order by start_time desc)
where rownum = 1;

prompt
prompt Varsayılandan farklı RMAN ayarları:
prompt
select nvl(max('x'), '- Yok, hepsi varsayılan') from v$rman_configuration having count(*) = 0;
select '- `CONFIGURE ' || name || ' ' || value || '`' from v$rman_configuration order by conf#;

prompt
prompt ## Data Guard
prompt
prompt | Alan | Değer |
prompt |---|---|
select '| ' || k || ' | ' || v || ' |'
from (
  select 1 o, 'Rol' k, database_role v from v$database
  union all select 2, 'Koruma modu / seviyesi', protection_mode || ' / ' || protection_level from v$database
  union all select 3, 'Broker', value from v$parameter where name = 'dg_broker_start'
  union all select 4, 'Yapılandırmadaki DB''ler',
         nvl((select listagg(db_unique_name || ' (' || dest_role || ')', ', ') within group (order by db_unique_name)
                from v$dataguard_config), '-') from dual
  union all select 5, 'Fast-Start Failover',
         fs_failover_mode || ', ' || fs_failover_status ||
         case when fs_failover_status <> 'DISABLED' then
              ', hedef ' || fs_failover_current_target || ', threshold ' || fs_failover_threshold || ' sn, observer ' ||
              case when fs_failover_observer_present = 'YES' then fs_failover_observer_host else 'BAĞLI DEĞİL' end
         end from v$database
)
order by o;

prompt
prompt Redo gönderilen hedefler:
prompt
select line from (
  select 1 o, '| Dest | DB_UNIQUE_NAME | Hedef | Mod | Durum |' line from dual
   where exists (select 1 from v$archive_dest where target = 'STANDBY' and status <> 'INACTIVE')
  union all select 2, '|---|---|---|---|---|' from dual
   where exists (select 1 from v$archive_dest where target = 'STANDBY' and status <> 'INACTIVE')
  union all select 3, '| ' || dest_id || ' | ' || db_unique_name || ' | ' || destination || ' | ' || transmit_mode || ' ' || affirm || ' | ' || status || ' |'
    from v$archive_dest where target = 'STANDBY' and status <> 'INACTIVE'
  union all select 1, '- Yok (standby''de bu rolde redo gönderilmez)' from dual
   where not exists (select 1 from v$archive_dest where target = 'STANDBY' and status <> 'INACTIVE')
)
order by o, line;

prompt
prompt ## Servisler
prompt
prompt | Container | Servis | Network name | Çalışıyor |
prompt |---|---|---|---|
select '| ' || nvl(c.name, '-') || ' | ' || s.name || ' | ' || nvl(s.network_name, '-') || ' | ' ||
       case when exists (select 1 from v$active_services a where a.name = s.name and a.con_id = s.con_id) then 'Evet' else 'Hayır' end || ' |'
from cdb_services s
left join v$containers c on c.con_id = s.con_id
where s.name not like 'SYS$%'
  and s.name not like '%XDB'
order by s.con_id, s.name;

prompt
prompt ## Uygulama şemaları
prompt
prompt Oracle'ın kendi kullanıcıları hariç.
prompt
prompt | Container | Kullanıcı | Durum | Default tablespace | Boyut GB | Oluşturulma |
prompt |---|---|---|---|---|---|
select '| ' || nvl(c.name, '-') || ' | ' || u.username || ' | ' || u.account_status || ' | ' || u.default_tablespace || ' | ' ||
       to_char(round(nvl(g.bytes, 0) / power(1024, 3), 2), 'FM999990.00') || ' | ' || to_char(u.created, 'YYYY-MM-DD') || ' |'
from cdb_users u
left join v$containers c on c.con_id = u.con_id
left join (select con_id, owner, sum(bytes) bytes from cdb_segments group by con_id, owner) g
       on g.con_id = u.con_id and g.owner = u.username
where u.oracle_maintained = 'N'
order by u.con_id, nvl(g.bytes, 0) desc, u.username;

prompt
prompt ## DB link'ler
prompt
select line from (
  select 1 o, '| Container | Sahip | DB link | Kullanıcı | Hedef |' line from dual
   where exists (select 1 from cdb_db_links where db_link not like 'SYS_HUB%')
  union all select 2, '|---|---|---|---|---|' from dual
   where exists (select 1 from cdb_db_links where db_link not like 'SYS_HUB%')
  union all select 3, '| ' || nvl(c.name, '-') || ' | ' || l.owner || ' | ' || l.db_link || ' | ' || nvl(l.username, '-') || ' | ' ||
         replace(replace(nvl(l.host, '-'), chr(10), ' '), '|', '\|') || ' |'
    from cdb_db_links l
    left join v$containers c on c.con_id = l.con_id
   where l.db_link not like 'SYS_HUB%'
  union all select 1, '- Yok' from dual
   where not exists (select 1 from cdb_db_links where db_link not like 'SYS_HUB%')
)
order by o, line;

prompt
prompt ## Varsayılandan farklı parametreler
prompt
prompt Instance düzeyi (CDB root). PDB içinde ayrıca değiştirilmiş parametreler bu listede yoktur.
prompt
prompt | Parametre | Değer |
prompt |---|---|
select '| ' || name || ' | ' || replace(replace(value, chr(10), ' '), '|', '\|') || ' |'
from v$parameter
where isdefault = 'FALSE'
order by name;

exit
