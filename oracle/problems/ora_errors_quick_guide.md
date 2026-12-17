# Sık görülen ORA- hataları: hızlı müdahale

Gece gelen bir hata mesajıyla ilk dakikalarda ne yapılacağı: hata ne demek, nereye bakılır, hemen ne yapılır, kalıcı çözüm ne.

Buradaki her hata Oracle 19c (19.31 RU) CDB + PDB, Data Guard primary üzerinde gerçekten oluşturuldu ve müdahale adımları orada çalıştırıldı. Çıktılar lab'dan alındı. Sorgular aksi yazmadıkça `sqlplus / as sysdba` ile çalıştırılır. PDB'ye ait nesneler için önce `ALTER SESSION SET CONTAINER = <PDB>;` gerekir.

Disk, datafile, redo log ve controlfile hataları [restore ve recovery runbook](../rman_backup/restore_recovery_runbook.md)'unda, kilit zinciri ve yavaşlık [performans runbook](../performance/slow_or_hung_db_runbook.md)'unda anlatılıyor.

---

## Hangi bölüm?

| Hata | Bölüm |
|---|---|
| `ORA-01653` / `ORA-01654` / `ORA-01658`: tablespace dolu | [2](#2-tablespace-dolu-ora-01653--ora-01654--ora-01658) |
| `ORA-01536` / `ORA-01950`: kota | [3](#3-kota-ora-01536--ora-01950) |
| `ORA-01652`: temp dolu | [4](#4-temp-dolu-ora-01652) |
| `ORA-30036`: undo dolu | [5](#5-undo-dolu-ora-30036) |
| `ORA-01555`: snapshot too old | [6](#6-snapshot-too-old-ora-01555) |
| `ORA-00257` / `ORA-19809` / `ORA-16038`: arşivleme durdu, FRA dolu | [7](#7-fra-dolu-arşivleme-durdu-ora-00257--ora-19809--ora-16038) |
| `ORA-00020` / `ORA-12537`: process limiti | [8](#8-process-limiti-ora-00020--ora-12537) |
| `ORA-04036`: PGA limiti | [9](#9-pga-limiti-ora-04036) |
| `ORA-01000`: açık cursor limiti | [10](#10-açık-cursor-limiti-ora-01000) |
| `ORA-00060`: deadlock | [11](#11-deadlock-ora-00060) |
| `ORA-00054`: resource busy | [12](#12-resource-busy-ora-00054) |
| `ORA-01017` / `ORA-28000` / `ORA-28001`: giriş | [13](#13-giriş-hataları-ora-01017--ora-28000--ora-28001) |
| `ORA-12154` / `ORA-12514` / `ORA-12541` / `ORA-12505` / `ORA-01034`: bağlantı | [14](#14-bağlantı-hataları-tns) |
| `ORA-03113` / `ORA-03114`: bağlantı koptu | [15](#15-bağlantı-koptu-ora-03113) |
| `ORA-00600` / `ORA-07445` / `ORA-00700`: iç hata | [16](#16-oracle-iç-hataları-ora-00600--ora-07445--ora-00700) |
| `ORA-01578`: bozuk blok | [Restore runbook §6](../rman_backup/restore_recovery_runbook.md#6-bozuk-blok) |
| `ORA-01110` / `ORA-01116` / `ORA-01157`: datafile yok | [Restore runbook §3](../rman_backup/restore_recovery_runbook.md#3-tek-datafile-kaybı) |
| `ORA-00312` / `ORA-00313`: redo log yok | [Restore runbook §9](../rman_backup/restore_recovery_runbook.md#9-online-redo-log-kaybı) |
| `ORA-00202` / `ORA-00210`: controlfile yok | [Restore runbook §10](../rman_backup/restore_recovery_runbook.md#10-controlfile-kaybı) |

---

## 1. Hata nerede görünür?

Her hata alert log'a yazılmaz. Lab'da hangilerinin yazıldığı:

| Alert log'a yazıldı | Yalnızca istemci gördü |
|---|---|
| `ORA-1653`, `ORA-1654`, `ORA-1652` (tablespace adıyla) | `ORA-01536`, `ORA-01950`, `ORA-01658` |
| `ORA-01555` (SQL ID ve sorgu süresiyle) | `ORA-30036` |
| `ORA-00060` (trace dosyasının yoluyla) | `ORA-04036` |
| `ORA-01000` (19.31'de `Maximum Open Cursors Exceeded in Process ...` satırı ve trace yolu) | `ORA-01017`, `ORA-28000` (bunlar audit kaydına düşer, bkz. [13](#13-giriş-hataları-ora-01017--ora-28000--ora-28001)) |
| `ORA-19809`, `ORA-19804`, `ORA-16038` (arşivleme) | TNS hataları (`ORA-12514` ve `ORA-12505` sunucunun `listener.log`'una yazıldı, bkz. [14](#14-bağlantı-hataları-tns)) |
| `ORA-00020` | `ORA-03113` (sunucu süreci dışarıdan öldürüldüğünde alert log boş kaldı) |
| `ORA-00700` (incident numarasıyla) | |

Alert log ve trace dizinleri:

```sql
SELECT name, value FROM v$diag_info WHERE name IN ('Diag Trace', 'Diag Alert', 'Diag Incident');
```

```text
Diag Trace   /u01/app/oracle/diag/rdbms/orcl_dg1/ORCL/trace
```

Alert log metin hali `Diag Trace` altındaki `alert_<SID>.log` dosyasıdır. PDB'den gelen satırların başında `PDB1(3):` gibi bir önek olur.

Yalnızca istemcide görünen hatalar için uygulama ekibinden tam hata metnini, saati ve kullanıcıyı isteyin.

---

## 2. Tablespace dolu: ORA-01653 / ORA-01654 / ORA-01658

```text
ORA-01653: unable to extend table ERRT.T1 by 128 in tablespace ERRT_DATA
ORA-01654: unable to extend index ERRT.T2_I by 8 in tablespace ERRT_IDX
ORA-01658: unable to create INITIAL extent for segment in tablespace ERRT_DATA
```

`ORA-01653` tablo, `ORA-01654` index içindir. `ORA-01658`, dolu tablespace'te yeni bir segment (örneğin ilk satırı eklenen boş bir tablo) oluşturulamadığında gelir. Alert log'a yalnızca ilk ikisi yazıldı.

**Teşhis.** Doluluk, autoextend'in büyüyebileceği üst sınıra göre (PDB içinde):

```sql
SELECT m.tablespace_name,
       ROUND(m.used_space * t.block_size / 1048576)      used_mb,
       ROUND(m.tablespace_size * t.block_size / 1048576) max_mb,
       ROUND(m.used_percent, 1)                          used_pct
FROM dba_tablespace_usage_metrics m
JOIN dba_tablespaces t ON t.tablespace_name = m.tablespace_name
ORDER BY m.used_percent DESC;
```

```text
TABLESPACE_N    USED_MB     MAX_MB   USED_PCT
------------ ---------- ---------- ----------
ERRT_DATA            10         10        100
```

`MAX_MB` autoextend'li dosyalarda dosyanın büyüyebileceği boyuttur. `USED_PCT` 100'e yakın ve `MAX_MB` küçükse dosyalar autoextend değildir ya da `MAXSIZE`'a gelmiştir. Diskte yer olup olmadığına da bakın (`df -h`).

**Müdahale.** Yeni datafile ekleyin (OMF kullanıldığı için yol yazılmadı; OMF yoksa `ADD DATAFILE '/yol/dosya.dbf' SIZE ...`):

```sql
ALTER TABLESPACE errt_data ADD DATAFILE SIZE 100M AUTOEXTEND ON NEXT 100M MAXSIZE 2G;
```

Ya da mevcut dosyayı büyütün: `ALTER DATABASE DATAFILE '<dosya>' RESIZE <boyut>;` veya `... AUTOEXTEND ON MAXSIZE <boyut>;`.

**Uzun işlemleri hata yerine bekletmek (resumable).** Oturum resumable modda çalışıyorsa yer bitince işlem hata vermez, askıya alınır. Yer açıldığında kaldığı yerden devam eder:

```sql
GRANT RESUMABLE TO errt;
```

Uygulama oturumunda:

```sql
ALTER SESSION ENABLE RESUMABLE TIMEOUT 600 NAME 'gece yuklemesi';
```

Askıdaki işlemler:

```sql
SELECT name, status, suspend_time, error_msg FROM dba_resumable;
```

```text
NAME                   STATUS    SUSPEND_TIME         ERROR_MSG
---------------------- --------- -------------------- ----------------------------------------------------------------------
errt resumable test    SUSPENDED 12/17/26 08:42:25    ORA-01653: unable to extend table ERRT.T1 by 128 in tablespace ERRT_DATA
```

Lab'da 20.000 satırlık insert askıya alındı, alert log'a `statement in resumable session 'errt resumable test' was suspended due to ORA-01653` yazıldı. Datafile eklenince `was resumed` satırı geldi ve insert hatasız bitti. `TIMEOUT` süresi dolana kadar yer açılmazsa işlem asıl hatayı alır.

---

## 3. Kota: ORA-01536 / ORA-01950

```text
ORA-01536: space quota exceeded for tablespace 'USERS'
ORA-01950: no privileges on tablespace 'ERRT_DATA'
```

Tablespace'te yer vardır; kullanıcının o tablespace'teki kotası dolmuştur (`ORA-01536`) ya da hiç kotası yoktur (`ORA-01950`). Lab'da ikisi de alert log'a yazılmadı.

```sql
SELECT username, tablespace_name, ROUND(bytes/1048576,1) used_mb,
       DECODE(max_bytes, -1, 'UNLIMITED', ROUND(max_bytes/1048576,1)) quota_mb
FROM dba_ts_quotas WHERE username = 'ERRQ';

ALTER USER errq QUOTA 500M ON users;
```

---

## 4. Temp dolu: ORA-01652

```text
ORA-01652: unable to extend temp segment by 128 in tablespace ERRT_TEMP
```

Alert log'da: `PDB1(3):ORA-1652: unable to extend temp segment by 128 in tablespace ERRT_TEMP [PDB1]`. Hata çoğunlukla büyük bir sıralama, hash join veya index oluşturma sırasında gelir. Mesajdaki tablespace hangi temp'in dolduğunu söyler; kullanıcıların temp tablespace'i farklı olabilir (`dba_users.temporary_tablespace`).

**Teşhis.** Temp'te ne kadar yer var, şu an kim kullanıyor (PDB içinde):

```sql
SELECT tablespace_name, ROUND(tablespace_size/1048576) size_mb,
       ROUND(allocated_space/1048576) alloc_mb, ROUND(free_space/1048576) free_mb
FROM dba_temp_free_space;

SELECT s.sid, s.username, u.tablespace, u.segtype, u.sql_id, ROUND(u.blocks*8/1024) mb
FROM v$tempseg_usage u JOIN v$session s ON s.saddr = u.session_addr
ORDER BY u.blocks DESC;
```

Lab'da bir sıralama çalışırken saniyede bir alınan örnekler:

```text
SID USERNAME   TABLESPACE SEGTYPE   SQL_ID           MB
--- ---------- ---------- --------- ------------- -----
 40 ERRT       TEMP       SORT      g4y6nw3tts7cc    39
 40 ERRT       TEMP       SORT      g4y6nw3tts7cc    98
 40 ERRT       TEMP       SORT      g4y6nw3tts7cc   158
 40 ERRT       TEMP       SORT      g4y6nw3tts7cc   218
 40 ERRT       TEMP       SORT      g4y6nw3tts7cc   251
```

`8/1024`, 8 KB blok boyutu içindir.

**Müdahale.** Tempfile ekleyin ya da sorguyu düzeltin:

```sql
ALTER TABLESPACE temp ADD TEMPFILE SIZE 100M AUTOEXTEND ON NEXT 100M MAXSIZE 4G;
```

**Sonrası.** Autoextend'li temp, tek bir büyük sorguyla sessizce büyür ve küçülmez. Lab'da tek bir büyük sıralamadan sonra PDB'nin temp'i 1,7 GB'a çıkmıştı (başlangıçta 241 MB'tı). Temp kullanılmıyorken geri küçültülebilir:

```sql
ALTER TABLESPACE temp SHRINK SPACE KEEP 250M;
```

Lab'da bu komuttan sonra tempfile 250 MB'a indi (`dba_temp_files`).

---

## 5. Undo dolu: ORA-30036

```text
ORA-30036: unable to extend segment by 8 in undo tablespace 'UNDO_SMALL'
```

Büyük bir transaction'ın undo'su undo tablespace'e sığmadı. İşlem hata alır ve geri alınır. **Alert log'a yazılmadı**; `v$undostat.nospaceerrcnt` bir arttı.

**Teşhis.** Undo'yu en çok tutan transaction'lar:

```sql
SELECT s.con_id, s.sid, s.serial#, s.username, s.sql_id, s.prev_sql_id, t.start_time,
       t.used_ublk, ROUND(t.used_ublk*8/1024) undo_mb, t.used_urec
FROM v$transaction t JOIN v$session s ON s.taddr = t.addr
ORDER BY t.used_ublk DESC;
```

```text
CON_ID SID SERIAL# USERNAME SQL_ID        PREV_SQL_ID   START_TIME         USED_UBLK UNDO_MB USED_UREC
------ --- ------- -------- ------------- ------------- ------------------ --------- ------- ---------
     3  34    2831 ERRT     b7w8t8k7du17k 5dv3jdjd1fugx 12/17/26 08:46:30       8572      67     60000
```

Undo'nun durumu (PDB içinde; 19c'de PDB'lerin kendi undo'su vardır):

```sql
SELECT tablespace_name, status, ROUND(SUM(bytes)/1048576,1) mb, COUNT(*) extents
FROM dba_undo_extents GROUP BY tablespace_name, status ORDER BY 1, 2;
```

`ACTIVE` henüz commit edilmemiş transaction'ların undo'sudur ve yeniden kullanılamaz. `UNEXPIRED` commit edilmiş ama `undo_retention` süresi dolmamış undo'dur; yer gerekirse yeniden kullanılabilir (retention guarantee yoksa). `EXPIRED` serbesttir.

**Müdahale.** Undo'ya dosya ekleyin, ya da işlemi küçük parçalara bölün:

```sql
ALTER TABLESPACE undotbs1 ADD DATAFILE SIZE 50M AUTOEXTEND ON NEXT 50M MAXSIZE 4G;
```

Undo'yu dolduran transaction'ı öldürmek yer açmaz, hemen de açmaz: önce o transaction'ın geri alınması gerekir ve bu, işlemin kendisi kadar sürebilir.

**Sonrası.** Undo autoextend ise tek bir büyük transaction onu kalıcı olarak büyütür. Lab'da testlerden sonra PDB'nin undo dosyası 295 MB'dan 3,6 GB'a çıktı ve hemen küçültülemedi: `RESIZE` denemesi `ORA-03297: file contains used data beyond requested RESIZE value` verdi, çünkü extent'ler `UNEXPIRED` durumdaydı.

---

## 6. Snapshot too old: ORA-01555

```text
ORA-01555: snapshot too old: rollback segment number 13 with name "_SYSSMU13_499140143$" too small
```

Uzun süren bir sorgu, başladığı andaki veriyi görmek için gerekli undo'yu bulamadı; o undo başka transaction'lar tarafından üzerine yazılmıştı. Alert log hangi SQL'in ve ne kadar süredir çalıştığını yazar:

```text
PDB1(3):ORA-01555 caused by SQL statement below (SQL ID: c1qkyhjrp06q8, Query Duration=29 sec, SCN: 0x0000000000341af7):
PDB1(3):SELECT ID, PAD FROM T3
```

**Teşhis.** Undo'nun ne kadar geriye yettiği ve en uzun sorgu:

```sql
SELECT TO_CHAR(begin_time,'hh24:mi') begin_time, TO_CHAR(end_time,'hh24:mi') end_time,
       undoblks, maxquerylen, tuned_undoretention, nospaceerrcnt, ssolderrcnt
FROM v$undostat WHERE ROWNUM <= 3;
```

```text
BEGIN END_T   UNDOBLKS MAXQUERYLEN TUNED_UNDORETENTION NOSPACEERRCNT SSOLDERRCNT
----- ----- ---------- ----------- ------------------- ------------- -----------
08:40 08:46      30485           0                   5             1           1
```

`TUNED_UNDORETENTION`, Oracle'ın o an undo'yu kaç saniye tutabildiğidir. Lab'da undo küçük ve autoextend'siz olduğu için `undo_retention` 900 olduğu halde bu değer **5 saniyeye** düştü. Undo dolunca Oracle süresi dolmamış undo'yu da yeniden kullanır. `SSOLDERRCNT` o aralıktaki `ORA-01555` sayısıdır.

**Müdahale.** Hatayı alan sorguyu yeniden çalıştırmak çoğu zaman yeter; yoğun DML olmayan bir saatte çalıştırmak daha güvenlidir. Kalıcı çözüm:
- Undo'yu büyütün ya da autoextend yapın, böylece `TUNED_UNDORETENTION` en uzun sorgudan uzun olur.
- `undo_retention`'ı en uzun sorgu süresinden büyük yapın.
- Bir cursor'dan okurken aynı tabloyu güncelleyip döngü içinde commit eden kod (fetch across commit) bu hatanın klasik sebebidir. Lab'da hata tam olarak bu kalıpla üretildi.

Lab'da aynı kod, sorgu `ORDER BY` içerdiğinde hata vermedi: sonuç cursor açılırken sıralanıp temp'e yazıldığından sonraki okumalar undo'ya ihtiyaç duymadı.

---

## 7. FRA dolu, arşivleme durdu: ORA-00257 / ORA-19809 / ORA-16038

**Belirti.** SYSDBA dışında **kimse bağlanamaz**, SYSTEM kullanıcısı dahil:

```text
ORA-00257: Archiver error. Connect AS SYSDBA only until resolved.
```

Açık oturumlar redo üreten ilk işlemde takılır ve `log file switch (archiving needed)` bekler. Alert log:

```text
ORA-19815: WARNING: db_recovery_file_dest_size of 4823449600 bytes is 97.62% used, and has 114720768 remaining bytes available.
ORA-19809: limit exceeded for recovery files
ORA-19804: cannot reclaim 199343104 bytes disk space from 4823449600 bytes limit
ARC1 (PID:1859): Error 19809 Creating archive log file to '/u01/fra/ORCL_DG1/archivelog/2026_12_17/o1_mf_1_24_%u_.arc'
ORA-16038: log 2 sequence# 24 cannot be archived
```

**Teşhis.**

```sql
SELECT name, ROUND(space_limit/1048576) limit_mb, ROUND(space_used/1048576) used_mb,
       ROUND(space_reclaimable/1048576) reclaimable_mb, number_of_files
FROM v$recovery_file_dest;

SELECT file_type, percent_space_used, percent_space_reclaimable, number_of_files
FROM v$recovery_area_usage WHERE number_of_files > 0;

SELECT dest_id, status, error FROM v$archive_dest WHERE status <> 'INACTIVE';

SELECT sid, username, event, seconds_in_wait FROM v$session
WHERE event LIKE 'log file switch%' OR event LIKE '%archiv%';
```

Lab'da arşivleme durduğunda:

```text
NAME         LIMIT_MB    USED_MB RECLAIMABLE_MB NUMBER_OF_FILES
---------- ---------- ---------- -------------- ---------------
/u01/fra         4600       4592            109              99

   DEST_ID STATUS    ERROR
---------- --------- -----------------------------------------------------------------
         1 ERROR     ORA-19809: limit exceeded for recovery files
```

Aynı FRA ikinci kez dolduğunda dosya türlerine göre dağılım:

```text
FILE_TYPE               PERCENT_SPACE_USED PERCENT_SPACE_RECLAIMABLE NUMBER_OF_FILES
----------------------- ------------------ ------------------------- ---------------
REDO LOG                             30.43                         0               7
ARCHIVED LOG                         49.65                         0              12
FLASHBACK LOG                        17.39                         0               4
```

FRA'da yalnızca arşivler yoktur: online redo log'lar (FRA'daysa), flashback log'ları ve backup'lar da yer kaplar. `RECLAIMABLE` olan yeri Oracle gerektiğinde kendisi siler; doluluk sorunu, geri kazanılabilir yer bittiğinde çıkar.

**Müdahale.** Yer açılınca arşivleme kendiliğinden devam eder; elle başlatmak gerekmez. Lab'da 1. ve 3. yol arşivleme dururken denendi, 2. yol ise ayrıca, yer açtığı görülerek denendi. Hangisi uygunsa:

1. **Limiti büyütmek.** Önce diskte gerçekten yer olduğuna bakın (`df -h`); limit diskteki boş yerden büyük olursa sorun yalnızca ertelenir. Restart gerekmez; lab'da 20 saniye içinde `dest 1` yeniden `VALID` oldu ve bekleyen oturumlar devam etti.

   ```sql
   ALTER SYSTEM SET db_recovery_file_dest_size = 20G;
   ```

2. **Gereksiz arşivleri RMAN ile silmek.** Arşivlerin backup'ının alındığından ve standby varsa standby'a uygulandığından emin olun:

   ```text
   RMAN> DELETE NOPROMPT ARCHIVELOG UNTIL TIME 'SYSDATE-10/1440';
   ```

   Lab'da 24 arşiv silindi, kullanılan alan 7085 MB'dan 2659 MB'a indi.

3. **Data Guard primary'sinde silme politikası.** Lab'da politika `NONE` iken arşivlerin hiçbiri geri kazanılabilir değildi. Politika değişince standby'a uygulanmış arşivler hemen geri kazanılabilir oldu, Oracle onları kendisi sildi (99 dosyadan 25'e) ve arşivleme devam etti:

   ```text
   RMAN> CONFIGURE ARCHIVELOG DELETION POLICY TO APPLIED ON ALL STANDBY;
   ```

   Lab'da backup'lar standby'da alınıyor. Primary'de backup alıyorsanız politikayı buna göre seçin.

**Arşivi işletim sisteminden silmek yer açmaz.** `rm` ile silinen arşivler `v$recovery_file_dest`'te dolu görünmeye devam eder, Oracle'ın muhasebesi düzelmez. Lab'da üç arşiv `rm` ile silindi ve kullanılan alan değişmedi (7655 MB). Düzeltmek için:

```text
RMAN> CROSSCHECK ARCHIVELOG ALL;
RMAN> DELETE NOPROMPT EXPIRED ARCHIVELOG ALL;
```

Bundan sonra kullanılan alan 7085 MB'a indi.

`v$recovery_file_dest.space_reclaimable` hemen güncellenmeyebilir. Lab'da standby arşivleri uygulamış olduğu halde 0 görünen değer birkaç dakika sonra 4949 MB oldu.

---

## 8. Process limiti: ORA-00020 / ORA-12537

`processes` parametresi dolunca lab'da (110 limit, 108 kullanımda) görülen:

| Bağlantı | Sonuç |
|---|---|
| Listener üzerinden herhangi bir kullanıcı, **SYSDBA dahil** | `ORA-12537: TNS:connection closed` |
| Yerel (listener'sız) normal kullanıcı | `ORA-00020: maximum number of processes () exceeded` |
| Yerel `sqlplus / as sysdba` | **Bağlandı** |

Alert log'a `ORA-00020: maximum number of processes (110) exceeded` yazıldı. İstemciler `ORA-00020` yerine `ORA-12537` gördüğü için ilk bakışta bir ağ sorunu gibi görünebilir.

**Teşhis.** Sunucuya SSH ile bağlanıp yerel SYSDBA ile:

```sql
SELECT resource_name, current_utilization, max_utilization, limit_value
FROM v$resource_limit WHERE resource_name IN ('processes', 'sessions');

SELECT s.con_id, s.username, s.status, s.machine, s.program, COUNT(*) cnt, MAX(s.last_call_et) max_idle_s
FROM v$session s WHERE s.type = 'USER'
GROUP BY s.con_id, s.username, s.status, s.machine, s.program
ORDER BY cnt DESC;
```

```text
RESOURCE_NAME   CURRENT_UTILIZATION MAX_UTILIZATION LIMIT_VALUE
--------------- ------------------- --------------- -----------
processes                       108             109         110

CON_ID USERNAME STATUS   MACHINE            PROGRAM                          CNT MAX_IDLE_S
------ -------- -------- ------------------ ------------------------------ ----- ----------
     3 ERRQ     INACTIVE ol9dg1.lab.local   sqlplus@ol9dg1.lab.local         38         46
```

Aynı makineden, aynı programdan gelen çok sayıda `INACTIVE` oturum genellikle bağlantı havuzu sızıntısı ya da yanlış havuz ayarıdır.

**Müdahale.** Boştaki oturumların bir kısmını öldürün. Lab'da CDB root'tan PDB oturumları öldürülebildi ve hemen ardından normal kullanıcı bağlanabildi:

```sql
BEGIN
  FOR r IN (SELECT sid, serial# FROM v$session
            WHERE username = 'ERRQ' AND status = 'INACTIVE' AND last_call_et > 30 AND ROWNUM <= 10) LOOP
    EXECUTE IMMEDIATE 'ALTER SYSTEM KILL SESSION ''' || r.sid || ',' || r.serial# || ''' IMMEDIATE';
  END LOOP;
END;
/
```

Kullanıcı adı ve süre filtresini duruma göre değiştirin; uygulama sahibine haber vermeden öldürmeyin.

**Kalıcı çözüm.** Uygulamanın havuz ayarını düzeltmek. `processes`'ı büyütmek restart ister (`ALTER SYSTEM SET processes = 300 SCOPE = SPFILE;` ve restart). `sessions` `processes`'tan türetilir; ayrıca ayarlanmadıysa onunla birlikte büyür.

---

## 9. PGA limiti: ORA-04036

```text
ORA-04036: PGA memory used by the instance exceeds PGA_AGGREGATE_LIMIT
```

Toplam PGA kullanımı `pga_aggregate_limit`'i geçince en çok PGA kullanan oturumların çağrısı kesilir. 19c'de bu limit PDB düzeyinde de konabilir. Lab'da limit yalnızca PDB'de 300 MB'a çekildi; hata metni yine de "used by the instance" dedi. Alert log'a yazılmadı.

**Teşhis.** En çok PGA kullanan süreçler ve toplam:

```sql
SELECT s.con_id, s.sid, s.username, s.program,
       ROUND(p.pga_used_mem/1048576) used_mb, ROUND(p.pga_alloc_mem/1048576) alloc_mb,
       ROUND(p.pga_max_mem/1048576) max_mb
FROM v$session s JOIN v$process p ON p.addr = s.paddr
ORDER BY p.pga_alloc_mem DESC FETCH FIRST 5 ROWS ONLY;

SELECT name, ROUND(value/1048576) mb FROM v$pgastat
WHERE name IN ('total PGA allocated', 'maximum PGA allocated', 'aggregate PGA target parameter');
```

```text
CON_ID  SID USERNAME PROGRAM                         USED_MB ALLOC_MB MAX_MB
------ ---- -------- ------------------------------ -------- -------- ------
     3   44 ERRT     sqlplus@ol9dg1.lab.local (TNS       233      236    236
```

Lab'da PGA'yı büyüten, bellekte 200.000 elemanlık bir PL/SQL koleksiyonu dolduran koddu.

**Müdahale.** Kodu düzeltmek (koleksiyonları `LIMIT` ile parça parça doldurmak). Limit gerçekten küçükse büyütün: `ALTER SYSTEM SET pga_aggregate_limit = <boyut>;` (PDB'deyse PDB içinde).

PDB'de konmuş bir limiti `ALTER SYSTEM RESET pga_aggregate_limit` ile kaldırmak, lab'da çalışan değeri değiştirmedi; PDB kapatılıp açılana kadar 300 MB kaldı. Açılınca CDB'nin değerine (2 GB) döndü.

---

## 10. Açık cursor limiti: ORA-01000

```text
ORA-01000: maximum open cursors exceeded
```

Bir oturum aynı anda `open_cursors` (lab'da 300) kadar cursor açtı. Neredeyse her zaman uygulamanın kapatmadığı cursor'lardır (cursor sızıntısı). 19.31'de alert log'a da yazıldı:

```text
PDB1(3):ORA-01000: Maximum Open Cursors Exceeded in Process 6106.
PDB1(3):More details are in /u01/app/oracle/diag/rdbms/orcl_dg1/ORCL/trace/ORCL_ora_6106.trc.
```

**Teşhis.** Hangi oturum, hangi SQL:

```sql
SELECT s.con_id, s.sid, s.username, st.value open_cursors
FROM v$sesstat st
JOIN v$statname n ON n.statistic# = st.statistic#
JOIN v$session s ON s.sid = st.sid
WHERE n.name = 'opened cursors current' AND s.type = 'USER'
ORDER BY st.value DESC FETCH FIRST 3 ROWS ONLY;

SELECT o.sid, SUBSTR(o.sql_text, 1, 25) sql_text, COUNT(*) cnt
FROM v$open_cursor o WHERE o.user_name = 'ERRT'
GROUP BY o.sid, SUBSTR(o.sql_text, 1, 25)
ORDER BY cnt DESC FETCH FIRST 3 ROWS ONLY;
```

```text
SID SQL_TEXT                         CNT
--- ------------------------- ----------
275 select * from t3 where id        250
```

Aynı SQL'in yüzlerce kez açık görünmesi sızıntının yerini gösterir. Bunu uygulama ekibine iletin.

**Müdahale.** Limiti geçici olarak yükseltmek restart istemez: `ALTER SYSTEM SET open_cursors = 500 SCOPE = MEMORY;`. Sızıntı varsa bu yalnızca hatayı erteler.

---

## 11. Deadlock: ORA-00060

```text
ORA-00060: deadlock detected while waiting for resource
```

İki oturum birbirinin kilitlediği satırı bekliyor. Oracle birkaç saniye içinde birinin **son komutunu** geri alır. Alert log'a trace yolu yazılır:

```text
PDB1(3):ORA-00060: Deadlock detected. See Note 60.1 at My Oracle Support for Troubleshooting ORA-60 Errors. More info in file /u01/app/oracle/diag/rdbms/orcl_dg1/ORCL/trace/ORCL_ora_6199.trc.
```

**Önemli.** Hatayı alan oturumun yalnızca o komutu geri alınır; transaction'ı ve önceden aldığı kilitler durur. Lab'da diğer oturum, hatayı alan oturum `ROLLBACK` yapana kadar beklemeye devam etti. Uygulama `ORA-00060` aldığında rollback yapmalıdır.

**Teşhis.** Trace dosyasında `Deadlock graph` ve `Rows waited on` bölümleri:

```bash
sed -n '/Deadlock graph/,/^$/p' ORCL_ora_6199.trc
grep -A6 'Rows waited on' ORCL_ora_6199.trc
```

```text
Deadlock graph:
                                          ------------Blocker(s)-----------  ------------Waiter(s)------------
Resource Name                             process session holds waits serial  process session holds waits serial
TX-0006000B-000004B9-56AD7E3B-00000000         59     275     X        48564      70      46           X  52847
TX-0004001D-000005A2-56AD7E3B-00000000         70      46     X        52847      59     275           X  48564

Rows waited on:
  Session 275: obj - rowid = 000128E3 - AAASjjAAPAAABzLAAB
  Session 46: obj - rowid = 000128E3 - AAASjjAAPAAABzLAAA
```

`TX` ve iki oturumun `X` tutup `X` beklemesi, uygulamanın aynı satırları farklı sırayla güncellediğini gösterir. Trace'te her iki oturumun o anki SQL'i `current SQL:` satırının altında yazar. Bu bir uygulama hatasıdır; DBA'nın işi trace'i uygulama ekibine vermektir.

---

## 12. Resource busy: ORA-00054

```text
ORA-00054: resource busy and acquire with NOWAIT specified or timeout expired
```

Commit edilmemiş DML olan bir tabloda DDL çalıştırıldı. Lab'da başka bir oturumun tek bir satırı kilitliyken:

| DDL | Sonuç |
|---|---|
| `TRUNCATE TABLE` | Hemen `ORA-00054` |
| `ALTER TABLE ... DROP COLUMN` | Hemen `ORA-00054` |
| `CREATE INDEX` (online değil) | Hemen `ORA-00054` |
| `ALTER TABLE ... ADD` (boş geçilebilen kolon) | Hata vermedi, kilit kalkana kadar bekledi |

**Teşhis.** Tabloyu kim kilitliyor:

```sql
SELECT lo.session_id sid, s.serial#, s.status, s.last_call_et, o.owner, o.object_name,
       DECODE(lo.locked_mode, 2, 'ROW SHARE', 3, 'ROW EXCL', 4, 'SHARE', 6, 'EXCLUSIVE', lo.locked_mode) locked_mode
FROM v$locked_object lo
JOIN cdb_objects o ON o.object_id = lo.object_id AND o.con_id = lo.con_id
JOIN v$session s ON s.sid = lo.session_id
WHERE o.object_name = 'T3';
```

```text
SID SERIAL# STATUS   LAST_CALL_ET OWNER    OBJECT_NAM LOCKED_MODE
--- ------- -------- ------------ -------- ---------- ------------
275   11460 ACTIVE              1 ERRT     T3         ROW EXCL
```

**Müdahale.** DDL'i bekleyecek şekilde çalıştırın:

```sql
ALTER SESSION SET ddl_lock_timeout = 30;
TRUNCATE TABLE t3;
```

Lab'da `TRUNCATE` 11 saniye bekledi ve diğer oturum commit edince çalıştı. Kilit uzun sürecekse sahibiyle konuşun ya da [performans runbook'undaki](../performance/slow_or_hung_db_runbook.md#2-kilit-zinciri) gibi oturumu öldürün.

---

## 13. Giriş hataları: ORA-01017 / ORA-28000 / ORA-28001

```text
ORA-01017: invalid username/password; logon denied
ORA-28000: The account is locked.
ORA-28001: the password has expired
```

Lab'da profili `FAILED_LOGIN_ATTEMPTS 3` olan bir kullanıcıyla: üç yanlış parola `ORA-01017` verdi, **dördüncü yanlış deneme** `ORA-28000` döndü, ardından doğru parola da `ORA-28000` aldı. Hesap kilitlenince parola yanlış da olsa doğru da olsa aynı hata görülür.

**Teşhis.** Hesabın durumu ve başarısız girişlerin kaynağı (PDB içinde). Lab'da açık olan (19c'de varsayılan) `ORA_LOGON_FAILURES` unified audit politikası bu girişleri kaydetti:

```sql
SELECT username, account_status, lock_date, expiry_date, profile FROM dba_users WHERE username = 'ERRQ';

SELECT event_timestamp, dbusername, os_username, userhost, client_program_name, return_code
FROM unified_audit_trail
WHERE action_name = 'LOGON' AND return_code <> 0
  AND event_timestamp > SYSTIMESTAMP - INTERVAL '10' MINUTE
ORDER BY event_timestamp;
```

```text
USERNAME ACCOUNT_STATUS       LOCK_DATE EXPIRY_DA PROFILE
-------- -------------------- --------- --------- ----------
ERRQ     LOCKED(TIMED)        17-DEC-26 15-JUN-27 ERRT_PROF

EVENT_TIMESTAMP              DBUSERNA OS_USERN USERHOST           CLIENT_PROGRAM_NAME            RETURN_CODE
---------------------------- -------- -------- ------------------ ------------------------------ -----------
17-DEC-26 08.57.45.645178 AM ERRQ     oracle   ol9dg1.lab.local   sqlplus@ol9dg1.lab.local              1017
17-DEC-26 08.57.46.686635 AM ERRQ     oracle   ol9dg1.lab.local   sqlplus@ol9dg1.lab.local              1017
17-DEC-26 08.57.47.724734 AM ERRQ     oracle   ol9dg1.lab.local   sqlplus@ol9dg1.lab.local              1017
17-DEC-26 08.57.47.764407 AM ERRQ     oracle   ol9dg1.lab.local   sqlplus@ol9dg1.lab.local             28000
```

`USERHOST` ve `CLIENT_PROGRAM_NAME` yanlış parolayı hangi makinenin, hangi uygulamanın denediğini gösterir. Parolası değiştirilmiş ama eski parolayla bağlanmaya devam eden bir uygulama sunucusu, hesap kilitlenmesinin sık rastlanan bir sebebidir. Kilidi açmadan önce o kaynağı durdurun; yoksa hesap hemen tekrar kilitlenir.

`LOCKED(TIMED)`, profildeki `PASSWORD_LOCK_TIME` dolunca kilidin kendiliğinden açılacağı anlamına gelir.

**Müdahale.**

```sql
ALTER USER errq ACCOUNT UNLOCK;
```

Parolası süresi dolmuş hesap (`ORA-28001`, durum `EXPIRED`): SQL*Plus kullanıcıdan yeni parola ister, uygulamalar ise bağlanamaz. Parolayı DBA yeniler:

```sql
ALTER USER errq IDENTIFIED BY "<yeni_parola>";
```

Lab'da bu komuttan sonra durum `OPEN` oldu ve `EXPIRY_DATE` profildeki `PASSWORD_LIFE_TIME` kadar ileri gitti.

---

## 14. Bağlantı hataları (TNS)

Lab'da üretilen hatalar:

| Hata | Lab'da sebebi | Bakılacak yer |
|---|---|---|
| `ORA-12154: TNS:could not resolve the connect identifier specified` | `tnsnames.ora`'da olmayan alias. Easy Connect'te çözülemeyen host adı da aynı hatayı verdi | İstemcinin `tnsnames.ora`'sı, `TNS_ADMIN`, DNS. `tnsping <alias>` |
| `ORA-12541: TNS:no listener` | O host:port'ta dinleyen listener yok (yanlış port) | `lsnrctl status`, port, firewall |
| `ORA-12514: TNS:listener does not currently know of service requested in connect descriptor` | Servis o veritabanında çalışmıyor. Lab'da yalnızca primary'de açılan `pdb1_rw` servisine standby'ın listener'ı üzerinden bağlanıldı | `lsnrctl services`, `v$active_services`, PDB açık mı |
| `ORA-12505: TNS:listener does not currently know of SID given in connect descriptor` | Bağlantı tanımında `SERVICE_NAME` yerine yanlış bir `SID` | Bağlantı tanımı |
| `ORA-01034: ORACLE not available` + `ORA-27101: shared memory realm does not exist` | Yerel bağlantıda `ORACLE_SID` yanlış (ya da instance kapalı) | `echo $ORACLE_SID`, `ps -ef \| grep pmon` |

```bash
lsnrctl status
lsnrctl services
tnsping PDB1_RW
```

```sql
SELECT name FROM v$active_services;
```

`ORA-12514` ve `ORA-12505` sunucuya ulaşır ve sunucunun `listener.log`'una (`$ORACLE_BASE/diag/tnslsnr/<host>/listener/trace/listener.log`) istemcinin adresiyle yazılır. Uygulama ekibi hatayı iletmese de kimin hangi servisi istediği buradan görülür:

```text
17-DEC-2026 08:58:04 * (CONNECT_DATA=(SERVICE_NAME=pdb1_rw)(CID=(PROGRAM=sqlplus)(HOST=ol9dg1.lab.local)(USER=oracle))) * (ADDRESS=(PROTOCOL=tcp)(HOST=192.168.177.101)(PORT=59378)) * establish * pdb1_rw * 12514
TNS-12514: TNS:listener does not currently know of service requested in connect descriptor
```

`ORA-12154` istemcide oluşur, `ORA-12541`'de ise karşıda listener yoktur; bu ikisi sunucuda iz bırakmaz.

`ORA-12514`'te servisin listener'a kayıtlı olup olmadığına bakın. PDB kapalıysa ya da servis başlatılmadıysa listener servisi tanımaz. Lab'daki gibi role göre açılan servislerde (Data Guard) uygulamanın bağlantı tanımında her iki host'un da olması gerekir.

---

## 15. Bağlantı koptu: ORA-03113

```text
ORA-03113: end-of-file on communication channel
Process ID: 6653
Session ID: 275 Serial number: 60622

ORA-03114: not connected to ORACLE
```

İstemci ile sunucu süreci arasındaki bağlantı koptu. Lab'da, bir oturum çalışırken sunucu süreci işletim sisteminden `kill -9` ile öldürüldü. İstemci `ORA-03113`, ardından sonraki komutta `ORA-03114` aldı. **Alert log'a hiçbir şey yazılmadı.**

Neye bakılır:
- Alert log'da aynı saatte bir hata ya da incident varsa (`ORA-00600`, `ORA-07445`), süreç hata sonucu düşmüştür; bkz. [16](#16-oracle-iç-hataları-ora-00600--ora-07445--ora-00700).
- Alert log temizse süreci dışarıdan bir şey sonlandırmıştır (bir kişi, bir script, işletim sistemi) ya da ağ kopmuştur.
- Mesajdaki `Process ID` sunucu tarafındaki OS süreç numarasıdır; varsa o sürecin trace dosyası `<SID>_ora_<pid>.trc` adını taşır.
- Tüm oturumlar aynı anda `ORA-03113` aldıysa instance düşmüş olabilir: `ps -ef | grep pmon` ve alert log.

---

## 16. Oracle iç hataları: ORA-00600 / ORA-07445 / ORA-00700

`ORA-00600` (iç hata) ve `ORA-07445` (süreç çöktü) Oracle'ın kendi kodundaki hatalardır. Kalıcı çözümü Oracle Support verir. DBA'nın işi etkiyi anlamak ve Support için paketi hazırlamaktır. Her biri ADR'de bir **incident** olarak kaydedilir.

Lab'da gerçek bir iç hata üretilemeyeceği için incident bir event ile oluşturuldu:

```sql
ALTER SESSION SET EVENTS '942 incident(ERRT_SIMULATED)';
SELECT * FROM no_such_table_errt;
```

Alert log'a şunlar yazıldı:

```text
ORA-00700: soft internal error, arguments: [EVENT_CREATED_INCIDENT], [942], [ERRT_SIMULATED], [], [], [], [], [], [], [], [], []
ORA-00942: table or view does not exist
PDB1(3):Incident details in: /u01/app/oracle/diag/rdbms/orcl_dg1/ORCL/incident/incdir_54243/ORCL_ora_6747_i54243.trc
```

**Teşhis.** `adrci` ile:

```bash
adrci exec="show homes"
adrci exec="set home diag/rdbms/orcl_dg1/ORCL; show problem"
adrci exec="set home diag/rdbms/orcl_dg1/ORCL; show incident -mode basic -last 3"
adrci exec="set home diag/rdbms/orcl_dg1/ORCL; show incident -mode detail -p \"incident_id=54243\""
```

```text
PROBLEM_ID   PROBLEM_KEY                                               LAST_INCIDENT  LASTINC_TIME
------------ --------------------------------------------------------- -------------- ---------------------------------
1            ORA 603                                                   53665          2026-12-17 08:52:59.992000 +03:00
2            ORA 700 [EVENT_CREATED_INCIDENT] [942] [ERRT_SIMULATED]   54243          2026-12-17 08:58:49.645000 +03:00
```

`PROBLEM_KEY` hatanın ilk argümanlarını taşır. `ORA-00600`'de ilk argüman (köşeli parantez içindeki ilk değer) My Oracle Support'ta aranacak anahtardır. Aynı problem anahtarıyla tekrarlayan incident'lar bir kere oluşmuş bir hata değil, kalıcı bir sorundur.

Lab'daki `ORA 603` problemi, [8. bölümdeki](#8-process-limiti-ora-00020--ora-12537) process limiti testinde reddedilen yerel bir bağlantıdan oluştu. Yani her incident bir iç hata değildir.

**Support paketi.** Incident'ın trace'leri ve ilgili dosyalar tek bir zip'e toplanır:

```bash
adrci exec="set home diag/rdbms/orcl_dg1/ORCL; ips pack incident 54243 in /tmp"
```

```text
Generated package 1 in file /tmp/ORA700EVE_20261217085858_COM_1.zip, mode complete
```

Lab'da paket 5,6 MB'tı (83 dosya). SR açarken bu zip'i yükleyin.

Incident'lar ADR'de yer kaplar. Support'a gönderildikten sonra temizlenebilir: `adrci exec="set home ...; purge -i 54242 54243"`.
