# Test ortamını prod'dan yenileme (RMAN DUPLICATE)

Prod veritabanının bir kopyasını test veya geliştirme sunucusunda açmak ve bunu belirli aralıklarla tekrarlamak. Backup tarafı için [readme.md](readme.md), restore için [restore_recovery_runbook.md](restore_recovery_runbook.md).

Bu dokümandaki adımlar şu ortamda çalıştırılarak test edildi:

- **Kaynak:** Oracle 19c (19.31 RU) CDB `ORCL` + `PDB1`, Data Guard primary (`ORCL_DG1`) ve Active Data Guard standby (`ORCL_DG2`).
- **Hedef:** Aynı Oracle home sürümünün kurulu olduğu ayrı bir sunucu. Listener yok, 1,5 GB RAM.
- **Klonun adı:** `TESTDB`.

Kendi adlarınızı, yollarınızı ve boyutlarınızı kullanın.

---

## Hangi yöntem?

| Yöntem | Kaynağa bağlantı | Lab'daki süre (5,8 GB) | Ne zaman |
|---|---|---|---|
| [Aktif DB'den (primary)](#3-aktif-dbden-duplicate) | Hedef, kaynaktan ağ üzerinden çeker | 3 dk 21 sn | Backup'a erişim yoksa veya en güncel veri isteniyorsa |
| [Aktif DB'den (standby)](#4-standbydan-duplicate) | Aynısı, kaynak standby | 11 dk 26 sn | Prod primary'ye yük bindirmemek için |
| [Backup'tan](#5-backuptan-duplicate) | Yok, sadece backup dosyaları | 2 dk 43 sn | Kaynağa ağ erişimi yoksa veya prod'a hiç dokunulmaması gerekiyorsa |

Üç yöntemde de RMAN klona **yeni bir DBID** verir; `nid` gerekmez. Data Guard'a ait parametreler aşağıdaki `SET`'lerle temizlenir.

---

## 1. Hedef sunucuyu hazırlamak

- **Oracle home:** Kaynakla aynı sürüm ve RU. `opatch lspatches` iki tarafta aynı olmalı.
- **Disk:** Kaynağın datafile toplamı + FRA payı. Backup'tan yöntemde backup dosyaları için ek yer.
- **Dizinler:** OMF için `db_create_file_dest` ve FRA dizinleri; controlfile yolunu açıkça verdiğiniz için onun dizini de önceden oluşturulmalı.

```bash
mkdir -p /u01/clone/oradata/TESTDB /u01/clone/fra /u01/clone/adump
```

- **Geçici parametre dosyası:** Yardımcı (auxiliary) instance'ı başlatmak için. Asıl parametreler duplicate sırasında kaynağın spfile'ından gelir.

```bash
export ORACLE_SID=TESTDB
printf "db_name=TESTDB\nremote_login_passwordfile=EXCLUSIVE\n" > $ORACLE_HOME/dbs/initTESTDB.ora
sqlplus / as sysdba
SQL> STARTUP NOMOUNT PFILE='/u01/app/oracle/product/19.0.0/dbhome_1/dbs/initTESTDB.ora'
```

- **Aktif yöntemler için ek:**
  - Kaynağın password file'ını hedefe `orapw<SID>` adıyla kopyalayın (ör. `orapwORCL` → `orapwTESTDB`).
  - Hedefin `tnsnames.ora`'sında kaynağa giden bir alias olsun.
  - Hedefte listener gerekmez, çünkü duplicate hedef sunucuda çalıştırılır ve veriyi kaynaktan çeker.

---

## 2. Ortak `DUPLICATE` gövdesi

Klonun parametreleri kaynağın spfile'ından gelir; `SET` satırları farklı olması gerekenleri değiştirir. Data Guard parametreleri mutlaka temizlenmelidir. Aksi halde klon, prod'un standby'ına redo göndermeye çalışabilir veya broker'a karışabilir.

```
  SPFILE
    SET db_unique_name 'TESTDB'
    SET control_files '/u01/clone/oradata/TESTDB/control01.ctl'
    SET db_create_file_dest '/u01/clone/oradata'
    SET db_recovery_file_dest '/u01/clone/fra'
    SET db_recovery_file_dest_size '8G'
    SET audit_file_dest '/u01/clone/adump'
    SET sga_target '700M'
    SET pga_aggregate_target '150M'
    SET log_archive_dest_1 'location=USE_DB_RECOVERY_FILE_DEST'
    SET log_archive_dest_2 ''
    SET log_archive_config ''
    SET fal_server ''
    SET dg_broker_start 'FALSE'
    SET local_listener ''
    SET job_queue_processes '0'
  NOFILENAMECHECK;
```

- **`job_queue_processes 0`:** Klon açılır açılmaz prod'un job'ları çalışmasın diye. Lab'da dakikada bir çalışan bir job klonda hiç çalışmadı. Job'lar kapatılmadan bu değeri geri açmayın (Bölüm 6).
- **`NOFILENAMECHECK`:** Hedefteki yollar kaynaktakilerle aynıysa gerekir; farklı yollarda zararsızdır.
- **Kaynakta `log_archive_dest_3` ve üstü varsa** onları da `''` yapın.

Lab'da bu `SET`'lerle klonda `log_archive_dest_2`, `log_archive_config`, `fal_server` ve `local_listener` boş, `dg_broker_start` `FALSE` geldi.

---

## 3. Aktif DB'den duplicate

Hedef sunucuda, yardımcı instance `NOMOUNT` iken:

```bash
rman target sys/<şifre>@ORCL_DG1 auxiliary sys/<şifre> cmdfile=dup_active.rman log=dup_active.log
```

`dup_active.rman`:

```
DUPLICATE TARGET DATABASE TO TESTDB
  FROM ACTIVE DATABASE
  USING COMPRESSED BACKUPSET
  SPFILE
    ... (Bölüm 2'deki SET satırları)
  NOFILENAMECHECK;
```

- **`USING COMPRESSED BACKUPSET`:** Veriyi hedefin kaynaktan **çekmesini** sağlar (12c+). Bu sayede hedefte listener ve statik servis kaydı gerekmez, ağdan sıkıştırılmış veri geçer.
- **Yardımcı instance'a kullanıcı ve şifreyle bağlanın (`auxiliary sys/<şifre>`):** Lab'da `auxiliary /` ile bağlanınca duplicate, kaynaktan spfile çekilirken her seferinde şu hatayla durdu:

  ```
  RMAN-06136: Oracle error from auxiliary database: ORA-17640: SQL statement execution failed
  ORA-17627: ORA-00942: table or view does not exist
  ```

  Password file kopyalanıp `remote_login_passwordfile=EXCLUSIVE` eklendikten sonra da hata sürdü. Yardımcı instance'a şifreyle bağlanınca düzeldi.

- **Kaynağa etkisi:** RMAN kaynakta bir log switch yapar ve datafile'ları okur. Prod'da yoğun saatlerde çalıştırmayın veya standby'ı kaynak olarak kullanın (Bölüm 4).

Bittiğinde klon `READ WRITE` açıktır, PDB'ler de açık gelir. Hemen Bölüm 6'ya geçin.

---

## 4. Standby'dan duplicate

Bölüm 3'ün aynısı; sadece `target` bağlantısı standby'ı gösterir:

```bash
rman target sys/<şifre>@ORCL_DG2 auxiliary sys/<şifre> cmdfile=dup_active.rman log=dup_stby.log
```

- **Kaynak:** Lab'da Active Data Guard standby (`READ ONLY WITH APPLY`) kullanıldı; klon yeni DBID ile açıldı. Data Guard'da password file primary ve standby'da aynıdır; hedefe hangisi kopyalanırsa olur.
- **Yük:** Datafile'lar standby'dan okunur, prod primary'nin diskine yük binmez.
- **Log switch'ler primary'de yapılır:** RMAN, tutarlı bir nokta için **primary'de** iki kez log switch yaptırır. Log'da `current log archived at primary database` satırları görünür.
- **Süre:** 11 dk 26 sn; aynı veritabanı primary'den 3 dk 21 sn sürdü. Restore'ların kendisi kısa sürdü. Her iki log switch'ten sonra bir sonraki adıma yaklaşık 4,5 dakika sonra geçildi; muhtemelen o log'un standby'a ulaşıp arşivlenmesi bekleniyor. Lab MaxPerformance (ASYNC) modundaydı.

Süre önemli değilse ve prod primary'ye hiç dokunulmaması isteniyorsa bu yöntem uygundur.

---

## 5. Backup'tan duplicate

Kaynağa hiç bağlanılmaz; backup dosyalarının hedeften okunabilmesi yeter (kopyalanmış, NFS'ten bağlanmış vb.).

Backup kendi içinde tamamlanmış olmalı: datafile'lar, onları tutarlı hale getirecek archivelog'lar ve controlfile.

```
RMAN> BACKUP AS COMPRESSED BACKUPSET DATABASE FORMAT '/u01/xfer/db_%U' TAG 'CLONE_SRC'
        PLUS ARCHIVELOG FORMAT '/u01/xfer/arc_%U' TAG 'CLONE_SRC';
RMAN> BACKUP CURRENT CONTROLFILE FORMAT '/u01/xfer/ctl_%U' TAG 'CLONE_SRC';
RMAN> BACKUP SPFILE FORMAT '/u01/xfer/spf_%U' TAG 'CLONE_SRC';
```

Dosyaları hedefe kopyalayın (lab'da `/u01/clone/backup`). Sonra hedefte, yardımcı instance `NOMOUNT` iken:

```bash
rman auxiliary / cmdfile=dup_backup.rman log=dup_backup.log
```

```
DUPLICATE DATABASE TO TESTDB
  BACKUP LOCATION '/u01/clone/backup'
  SPFILE
    ... (Bölüm 2'deki SET satırları)
  NOFILENAMECHECK;
```

- **Target bağlantısı yok:** `TARGET DATABASE` değil `DATABASE` yazılır. Burada `auxiliary /` yeterli oldu.
- **Kaynağın kendi FRA'sındaki backup'lar da kullanılabilir.** Bu durumda `BACKUP LOCATION` o dizini göstermeli ve dizinde yalnızca bir veritabanının backup'ı olmalı.
- **Ayrı bir dizine aldığınız backup'ı iş bitince kaynakta silin:** `DELETE NOPROMPT BACKUP TAG 'CLONE_SRC';`.

Klon, backup'taki son archivelog'un anına kadardır.

---

## 6. Klon açıldıktan hemen sonra (her yenilemede)

Klon, prod'un **her şeyini** taşır:
- verisi,
- job'ları,
- prod'a giden DB link'leri,
- trigger'ları,
- servis adları,
- uygulama şifreleri,
- SYS şifresi (password file kopyası).

Lab'da klon açıldığında job hâlâ `ENABLED`, trigger `ENABLED`, prod'a giden DB link ve prod'un servis adı (`pdb1_rw`) yerindeydi. Bunlar her yenilemede yeniden gelir; adımları her seferinde uygulayın.

### 6.1 Script

[post_clone_cleanup.sql](post_clone_cleanup.sql) her PDB için çalıştırılır:

```bash
sqlplus / as sysdba @post_clone_cleanup.sql PDB1
```

| Adım | Ne yapar |
|---|---|
| DB link'ler | Hepsini siler (`SYS_HUB` hariç). Başka bir kullanıcıya ait özel link SYS tarafından doğrudan silinemez; script o kullanıcıda geçici bir procedure oluşturup silme işini ona yaptırır |
| Job'lar | Oracle'a ait olmayan kullanıcıların `DBMS_SCHEDULER` job'larını kapatır, `DBMS_JOB` job'larını `broken` yapar |
| Trigger'lar | Oracle'a ait olmayan kullanıcıların veritabanı ve şema olay trigger'larını (`AFTER LOGON` vb.) kapatır |
| Kullanıcılar | Oracle'a ait olmayan, açık durumdaki yerel kullanıcıların şifrelerini expire eder. Common (`C##`) kullanıcılar root'tan yönetilir |
| Servisler, directory'ler | Sadece listeler; hangilerinin silineceğine veya yolunun değişeceğine siz karar verin |

Trigger'lar `trim(base_object_type)` ile seçilir: `dba_triggers.base_object_type` sağdan boşlukla doldurulmuş gelir (`'DATABASE        '`). Lab'da `= 'DATABASE'` karşılaştırması hiçbir trigger'ı yakalamadı.

### 6.2 Elle yapılacaklar

Prod servis adlarını silin; uygulamalar test ortamına başka bir servis adıyla bağlansın:

```sql
ALTER SESSION SET CONTAINER = PDB1;
EXEC DBMS_SERVICE.STOP_SERVICE('pdb1_rw')
EXEC DBMS_SERVICE.DELETE_SERVICE('pdb1_rw')
```

Hassas veriyi maskeleyin. Neyin maskeleneceği uygulamaya özeldir. Örnek:

```sql
UPDATE app.customers SET email = 'user' || id || '@test.invalid', phone = NULL;
COMMIT;
```

SYS şifresini değiştirin; password file prod'un kopyasıdır. Root'tan çalıştırılınca password file güncellenir:

```sql
ALTER USER sys IDENTIFIED BY "<yeni şifre>";
```

Test ortamında archivelog ve flashback gerekmiyorsa kapatın:

```sql
SHUTDOWN IMMEDIATE
STARTUP MOUNT
ALTER DATABASE FLASHBACK OFF;
ALTER DATABASE NOARCHIVELOG;
ALTER DATABASE OPEN;
```

PDB'lerin restart sonrası açık gelmesi için:

```sql
ALTER PLUGGABLE DATABASE ALL SAVE STATE;
```

Job'lar kapatıldıktan sonra job kuyruğunu açın (lab'da kapatılan job, açıldıktan sonraki 75 saniyede çalışmadı):

```sql
ALTER SYSTEM SET job_queue_processes = 40;
```

Hedef sunucuda `/etc/oratab`'a `TESTDB` satırını ekleyin.

---

## 7. Yenilemeden önce eski klonu silmek

```sql
SHUTDOWN IMMEDIATE
STARTUP MOUNT EXCLUSIVE RESTRICT
DROP DATABASE;
```

- **Silinenler:** Datafile'lar, controlfile, online redo log'lar ve spfile. Lab'da 6,4 GB'lık dizin boşaldı.
- **Kalanlar:** FRA'da duplicate sırasında alınmış bir controlfile autobackup'ı ve `$ORACLE_HOME/dbs` altında `init`, `orapw`, `hc_`, `lk` dosyaları. FRA dizinini elle temizleyin:

  ```bash
  rm -rf /u01/clone/fra/TESTDB
  ```

Sonra Bölüm 1'deki geçici parametre dosyasıyla `STARTUP NOMOUNT` ve seçtiğiniz duplicate yöntemi.

---

## 8. Kontrol listesi

- [ ] **Klon açık:** `SELECT dbid, name, db_unique_name, open_mode FROM v$database;` → DBID kaynaktan farklı.
- [ ] **Data Guard parametreleri boş:** `log_archive_dest_2`, `log_archive_config`, `fal_server`; `dg_broker_start = FALSE`.
- [ ] **Her PDB için `post_clone_cleanup.sql` çalıştı:** DB link yok, job'lar ve trigger'lar kapalı, şifreler expire.
- [ ] **Hijyen:** Prod servis adları silindi, maskeleme yapıldı, SYS şifresi değişti.
- [ ] **`job_queue_processes`:** Son adımda geri açıldı.
- [ ] **Kayıtlar:** `oratab`'a eklendi; uygulama ekibine yeni bağlantı bilgisi ve verinin hangi tarihe ait olduğu iletildi.
