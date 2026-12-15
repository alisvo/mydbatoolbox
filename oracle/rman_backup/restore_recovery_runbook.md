# Oracle Restore ve Recovery Runbook

Bir şey kaybolduğunda veya bozulduğunda ne yapılacağı. Backup tarafı için: [readme.md](readme.md).

Bu dokümandaki her adım, aşağıdaki ortamda dosyalar gerçekten silinerek veya bozularak denenmiştir:

- Oracle 19c (19.31 RU), CDB (`ORCL`) + PDB (`PDB1`), tek instance, filesystem (ASM yok), OMF
- FRA açık, `CONTROLFILE AUTOBACKUP ON`, controlfile ve online redo log'lar iki kopyalı (`/u01/oradata` ve FRA)
- `LOCAL_UNDO_ENABLED = TRUE`, flashback açık
- Data Guard: Active Data Guard standby, broker ve Fast-Start Failover (FSFO)

Komutlardaki dosya numaraları, SCN'ler ve isimler lab'dandır; kendi değerlerinizle değiştirin.

---

## Hangi bölüm?

| Belirti | Bölüm |
|---|---|
| Backup'ın gerçekten dönülebilir olduğundan emin olmak | [2](#2-backupı-doğrulama) |
| `ORA-01116` / `ORA-01110` / `ORA-27041`: tek datafile yok | [3](#3-tek-datafile-kaybı), [4](#4-datafileı-standbydan-ağ-üzerinden-almak) |
| Bir PDB'nin bütün dosyaları yok | [5](#5-bütün-bir-pdbnin-kaybı) |
| `ORA-01578`: bozuk blok | [6](#6-bozuk-blok) |
| Yanlış `DELETE` / `UPDATE`, silinen tablo | [7](#7-mantıksal-hatalar-silinen-satır-ve-tablo) |
| PDB'yi geçmiş bir zamana döndürmek | [8](#8-pdbyi-geçmiş-bir-zamana-döndürmek) |
| `ORA-00312` / `ORA-00313`: redo log yok | [9](#9-online-redo-log-kaybı) |
| `ORA-00210` / `ORA-00202`: controlfile yok | [10](#10-controlfile-kaybı) |
| `LRM-00109`: spfile yok | [11](#11-spfile-kaybı) |
| Sunucu gitti, backup'tan başka sunucuya kurulacak | [12](#12-başka-bir-sunucuya-restore) |
| Primary'de `OPEN RESETLOGS` sonrası standby durdu | [13](#13-data-guard-resetlogs-sonrası-standby) |

---

## 1. Olaydan önce hazır olması gerekenler

- **DBID:** `SELECT dbid FROM v$database;`. Normalde gerekmez; spfile ve FRA birlikte kaybolursa autobackup'ı aramak için gerekir.
- **Backup'ların yeri:** `LIST BACKUP SUMMARY;`. Backup'ın nerede durduğunu bilmeden restore başlamaz.
- **Controlfile autobackup açık olmalı:** `CONFIGURE CONTROLFILE AUTOBACKUP ON;`. Bölüm 10 ve 11 buna dayanır.
- **Controlfile ve redo log'lar en az iki kopyalı olmalı**, kopyalar farklı disklerde. Bölüm 9.1 ve 10.1'deki kolay çözümler ancak böyle mümkün.
- **Her `OPEN RESETLOGS`, PDB flashback'i ve PDB PITR'dan sonra hemen yeni bir backup alın.** Bunu atlarsanız, ileride bütün veritabanını backup'tan kurtarmanız gerektiğinde recovery o noktada takılır. Lab'da yaşandı, bkz. [9.3](#93-current-grubun-kaybı).
- **Data Guard + FSFO:** Primary'yi kapatmanız gereken bir kurtarma işine başlamadan önce FSFO'yu kapatın. Aksi halde observer, threshold dolunca (lab'da 30 saniye) standby'a failover yapar.

  ```
  DGMGRL> DISABLE FAST_START FAILOVER;
  ...
  DGMGRL> ENABLE FAST_START FAILOVER;
  ```

- **Data Guard varsa önce failover'ı düşünün.** Primary'nin büyük bir kısmı gittiyse, standby'a failover çoğu zaman restore'dan hızlıdır ve veri kaybı daha azdır: [../dataguard/failover/](../dataguard/failover/). Bu runbook, primary'yi yerinde kurtarmanın mantıklı olduğu durumlar içindir.

---

## 2. Backup'ı doğrulama

Hiçbiri veritabanına bir şey yazmaz. Düzenli olarak (ör. haftada bir) çalıştırın.

```
RMAN> RESTORE DATABASE PREVIEW SUMMARY;
RMAN> RESTORE DATABASE VALIDATE;
RMAN> RESTORE SPFILE VALIDATE;
RMAN> RESTORE CONTROLFILE VALIDATE;
RMAN> RESTORE ARCHIVELOG FROM TIME 'SYSDATE-1' VALIDATE;
RMAN> VALIDATE DATABASE;
```

| Komut | Ne gösterir |
|---|---|
| `RESTORE DATABASE PREVIEW SUMMARY` | Restore için hangi backup'ların kullanılacağı ve recovery'nin hangi SCN'den başlayacağı. Dosya okumaz |
| `RESTORE ... VALIDATE` | Backup parçalarını gerçekten okur ve bozuk olup olmadıklarını kontrol eder; hiçbir şeyi geri yazmaz |
| `VALIDATE DATABASE` | Canlı datafile'larda fiziksel blok bozulması arar. Bulduklarını `v$database_block_corruption`'a yazar |

`VALIDATE DATABASE` çıktısında her dosya için `Status OK` ve `Marked Corrupt 0` görülmelidir.

---

## 3. Tek datafile kaybı

**Belirti:** Linux'ta açık bir dosya silindiğinde Oracle hemen fark etmez; dosyayı açık tuttuğu için çalışmaya devam eder. Hata, dosyanın yeniden açılması gerektiğinde gelir. Lab'da PDB kapatılırken alındı:

```
ORA-01116: error in opening database file 12
ORA-01110: data file 12: '/u01/oradata/.../o1_mf_users_....dbf'
ORA-27041: unable to open file
```

**Kurtarma (veritabanı açık kalır, sadece o dosyadaki veri erişilemez olur):**

PDB'ye ait bir dosyayı offline almak için **PDB'nin içinde** olmak gerekir. Root'tan denenirse `ORA-01516` (`ALTER DATABASE DATAFILE`) veya `ORA-65046` (`ALTER PLUGGABLE DATABASE ... DATAFILE`) alınır.

```sql
ALTER SESSION SET CONTAINER = PDB1;
ALTER DATABASE DATAFILE 12 OFFLINE;
```

Restore ve recover root'tan RMAN ile:

```
RMAN> RESTORE DATAFILE 12;
RMAN> RECOVER DATAFILE 12;
```

Yine PDB içinden:

```sql
ALTER DATABASE DATAFILE 12 ONLINE;
```

Hangi dosyaların recovery beklediği: `SELECT file#, online_status, error FROM v$recover_file;`

---

## 4. Datafile'ı standby'dan ağ üzerinden almak

Data Guard varsa, kaybolan dosya backup yerine standby'dan alınabilir (12c+). Standby'daki dosya backup'tan çok daha yenidir, recovery neredeyse hiç sürmez. Lab'da backup'tan sonra eklenen satırlar da yerindeydi.

Bölüm 3'teki adımların aynısı, sadece `RESTORE` satırı değişir:

```
RMAN> RESTORE DATAFILE 12 FROM SERVICE ORCL_DG2;
RMAN> RECOVER DATAFILE 12;
```

`ORCL_DG2`, primary'deki `tnsnames.ora`'da standby'ı gösteren alias'tır. Dosya OMF ile yeni bir adla yazılır; controlfile kendiliğinden güncellenir.

---

## 5. Bütün bir PDB'nin kaybı

**Lab'da görülen davranış:** PDB'nin SYSTEM datafile'ı yoksa PDB kapatılamıyor; `ALTER PLUGGABLE DATABASE PDB1 CLOSE ABORT` bile `ORA-01116` verdi. PDB açıkken `RESTORE PLUGGABLE DATABASE` de reddediliyor (`ORA-19573`, `ORA-19890: data file already in use`).

Dosyaları tek tek offline almaya çalışmayın: lab'da undo dosyasını offline alırken oturum `ORA-00603` ile düştü, offline kalan dosyalar da sonradan elle online alınmak zorunda kaldı.

**Çalışan sıra:** instance'ı kapatıp açın. CDB, PDB1'in dosyaları olmadan açılır; PDB1 `MOUNTED` kalır (alert log'da `ORA-01157`). Diğer PDB'ler hemen kullanılabilir.

```sql
SHUTDOWN ABORT
STARTUP
SELECT name, open_mode FROM v$pdbs;          -- PDB1: MOUNTED
```

```
RMAN> RESTORE PLUGGABLE DATABASE PDB1;
RMAN> RECOVER PLUGGABLE DATABASE PDB1;
RMAN> ALTER PLUGGABLE DATABASE PDB1 OPEN;
```

**Tempfile'ı kontrol edin.** RMAN tempfile yedeklemez. Lab'da PDB'nin tempfile'ı da silinmişti ve PDB açıldıktan sonra geri gelmedi: `OFFLINE`, 0 MB göründü. Sonraki sıralamalar `ORA-01652: unable to extend temp segment` ile başarısız oldu.

```sql
ALTER SESSION SET CONTAINER = PDB1;
SELECT file#, name, status, bytes/1024/1024 mb FROM v$tempfile;

ALTER TABLESPACE temp ADD TEMPFILE SIZE 100M AUTOEXTEND ON NEXT 50M MAXSIZE 2G;
ALTER TABLESPACE temp DROP TEMPFILE '<eski tempfile yolu>';
```

---

## 6. Bozuk blok

**Bulmak:**

```
RMAN> VALIDATE DATAFILE 12;
```

```sql
SELECT file#, block#, blocks, corruption_type FROM v$database_block_corruption;
```

Veritabanı kapalıyken veya bir kopyası üzerinde: `dbv file=<datafile> blocksize=8192`.

**Onarmak:** sadece bozuk bloklar geri yüklenir, dosyanın geri kalanı ve veritabanı açık kalır.

```
RMAN> RECOVER CORRUPTION LIST;
RMAN> VALIDATE DATAFILE 12;
```

Active Data Guard varsa RMAN bloğu önce standby'da arar; lab'da çıktı `finished standby search, restored 1 blocks` oldu, backup'a hiç gidilmedi.

**Active Data Guard ile otomatik onarım:** Primary bozuk bir bloğu okuduğunda, bloğu standby'dan kendiliğinden alır ve sorgu hata vermeden devam eder. Lab'da `SELECT` normal sonuç döndü; alert log'da şunlar vardı:

```
Automatic block media recovery requested for (file# 12, block# 300)
Automatic block media recovery successful for (file# 12, block# 300)
```

Yine de `VALIDATE` ile başka bozuk blok kalmadığını kontrol edin ve bozulmanın sebebini (disk, storage) araştırın.

---

## 7. Mantıksal hatalar: silinen satır ve tablo

En hızlıdan en ağıra. İlk üçü undo ve recycle bin'e dayanır, saniyeler sürer. Ne kadar geriye gidebileceğinizi `undo_retention` ve undo boyutu belirler.

### 7.1 Eski veriyi okumak ve geri eklemek (flashback query)

```sql
SELECT count(*) FROM app.customers
  AS OF TIMESTAMP TO_TIMESTAMP('2026-12-15 15:19:00','YYYY-MM-DD HH24:MI:SS');

INSERT INTO app.customers
  SELECT * FROM app.customers
    AS OF TIMESTAMP TO_TIMESTAMP('2026-12-15 15:19:00','YYYY-MM-DD HH24:MI:SS')
   WHERE id <= 30;
COMMIT;
```

### 7.2 Tabloyu geçmiş bir zamana döndürmek

```sql
ALTER TABLE app.customers ENABLE ROW MOVEMENT;
FLASHBACK TABLE app.customers TO TIMESTAMP
  TO_TIMESTAMP('2026-12-15 15:19:21','YYYY-MM-DD HH24:MI:SS');
```

Temp kullanır; PDB'nin tempfile'ı yoksa `ORA-01652` verir (bkz. Bölüm 5).

### 7.3 `DROP TABLE` sonrası

```sql
FLASHBACK TABLE app.customers TO BEFORE DROP;
```

`DROP TABLE ... PURGE` ile silindiyse veya recycle bin boşaltıldıysa bu çalışmaz: 7.4.

### 7.4 Tabloyu RMAN backup'ından geri almak (`RECOVER TABLE`)

Undo ve recycle bin yetmediğinde. RMAN arka planda geçici bir yardımcı instance açar, gerekli dosyaları oraya restore eder, tabloyu Data Pump ile alır ve yardımcı instance'ı siler.

Hedef SCN'i zamandan bulmak için:

```sql
SELECT TIMESTAMP_TO_SCN(TO_TIMESTAMP('2026-12-15 16:00:00','YYYY-MM-DD HH24:MI:SS')) FROM dual;
```

**Tablo silindiyse, kendi adıyla geri alın:**

```
RMAN> RECOVER TABLE app.orders OF PLUGGABLE DATABASE pdb1
        UNTIL SCN 3456654
        AUXILIARY DESTINATION '/u01/aux';
```

Lab'da tablo; index'leri, primary key'i ve grant'leriyle birlikte geri geldi.

**Tablo duruyor ama içeriği bozuldu, karşılaştırmak için yan tabloya alın:**

```
RMAN> RECOVER TABLE app.orders OF PLUGGABLE DATABASE pdb1
        UNTIL SCN 3456654
        AUXILIARY DESTINATION '/u01/aux'
        REMAP TABLE app.orders:orders_recovered;
```

`REMAP TABLE` ile alınan tabloda sadece kolonlar ve default değerler vardı: **index, primary key ve grant'ler gelmedi.** Tabloyu asıl tablonun yerine koyacaksanız bunları elle oluşturun.

Notlar:

- **`AUXILIARY DESTINATION` için yer:** CDB root'un ve PDB'nin SYSTEM, SYSAUX ve UNDO dosyalarıyla tablonun tablespace'i kadar boş alan gerekir.
- **Süre:** Lab'da, küçük bir veritabanında 4 dakika sürdü. Süreyi bu dosyaların restore süresi belirler.
- **Temizlik:** İş bitince yardımcı dizinde birkaç dosya (online log, undo, temp) kaldı. Elle silin.

---

## 8. PDB'yi geçmiş bir zamana döndürmek

Hatalı bir deployment veya toplu güncelleme bütün PDB'yi etkilediyse. CDB ve diğer PDB'ler açık kalır.

Hedef SCN'i işlemden önce not edin (`SELECT current_scn FROM v$database;`) veya zamandan bulun (Bölüm 7.4).

### 8.1 Flashback ile (hızlı, flashback log'ları yetiyorsa)

```sql
ALTER PLUGGABLE DATABASE pdb1 CLOSE IMMEDIATE;
FLASHBACK PLUGGABLE DATABASE pdb1 TO SCN 3462968;
ALTER PLUGGABLE DATABASE pdb1 OPEN RESETLOGS;
```

Ne kadar geriye gidilebileceğini `db_flashback_retention_target` ve FRA'daki flashback log'ları belirler.

### 8.2 RMAN ile (flashback log'ları yetmiyorsa)

```
RMAN> RUN {
        SET UNTIL SCN 3466207;
        RESTORE PLUGGABLE DATABASE pdb1;
        RECOVER PLUGGABLE DATABASE pdb1;
      }
RMAN> ALTER PLUGGABLE DATABASE pdb1 OPEN RESETLOGS;
```

`LOCAL_UNDO_ENABLED = TRUE` olduğu için yardımcı instance gerekmedi; PDB yerinde geri sarıldı.

### 8.3 Sonrası

1. **Hemen PDB'nin backup'ını alın:** `BACKUP PLUGGABLE DATABASE pdb1 PLUS ARCHIVELOG;`. Nedeni Bölüm 9.3'te.
2. **Data Guard varsa standby'da apply durur:** standby'ı da aynı noktaya döndürmek gerekir (8.4).

### 8.4 Standby'da PDB'yi takip ettirmek

Primary'de PDB `OPEN RESETLOGS` yapılınca standby alert log'unda şunlar görülür ve broker `ORA-16766: Redo Apply is stopped` gösterir:

```
ORA-39874: Pluggable Database PDB1 recovery halted
ORA-39873: Restore all data files to a checkpoint SCN lower than 3462969.
```

Primary'de PDB'nin yeni incarnation bilgisini alın (`con_id` PDB'nin numarası):

```sql
SELECT incarnation_scn, end_resetlogs_scn
  FROM v$pdb_incarnation
 WHERE con_id = 3 AND status = 'CURRENT';
```

Standby'da (sırası önemli):

```sql
SHUTDOWN IMMEDIATE
STARTUP MOUNT
FLASHBACK PLUGGABLE DATABASE pdb1 TO SCN <incarnation_scn - 2>;
```

Apply'ı **mount modundayken** başlatın; primary'de bir log switch yaptırın:

```
DGMGRL> EDIT DATABASE orcl_dg2 SET STATE='APPLY-ON';
```

```sql
-- primary
ALTER SYSTEM ARCHIVE LOG CURRENT;
```

Standby'da `SELECT current_scn FROM v$database;` değeri `end_resetlogs_scn`'i geçene kadar bekleyin, sonra açın:

```sql
ALTER DATABASE OPEN READ ONLY;
ALTER PLUGGABLE DATABASE pdb1 OPEN READ ONLY;
```

```
DGMGRL> EDIT DATABASE orcl_dg2 SET STATE='APPLY-ON';
DGMGRL> SHOW CONFIGURATION;
```

Yanlış sırada yapılınca görülen hatalar:

| Hata | Sebep |
|---|---|
| `ORA-01126: database must be mounted in this instance and not open` | Standby read only açıkken PDB flashback denendi; önce mount'a alın |
| `ORA-65393: Media recovery to SCN ... must be performed in mount mode` | Standby, `end_resetlogs_scn`'i geçmeden açıldı; tekrar mount'a alıp bekleyin |
| `ORA-16525: The Oracle Data Guard broker is not yet available` | `STARTUP MOUNT`'tan hemen sonra DGMGRL komutu verildi; 15–20 saniye bekleyip tekrarlayın |

Lab'da standby, MRP'nin kendi denediği otomatik flashback'le düzelmedi; elle yapmak gerekti.

---

## 9. Online redo log kaybı

Önce grubun durumuna bakın:

```sql
SELECT group#, sequence#, status, archived FROM v$log ORDER BY 1;
SELECT group#, status, member FROM v$logfile ORDER BY 1;
```

### 9.1 Bir grubun tek üyesi gitti

Veritabanı çalışmaya devam eder, diğer üyeye yazar. Alert log'da her log switch'te şunlar görülür:

```
ORA-00313: open failed for members of log group 1 of thread 1
ORA-00312: online log 1 thread 1: '/u01/oradata/.../o1_mf_1_....log'
```

Grup `INACTIVE` ve `ARCHIVED = YES` olduğunda bütün üyelerini yeniden oluşturun (grup `CURRENT` veya `ACTIVE` ise birkaç log switch ve `ALTER SYSTEM CHECKPOINT` ile `INACTIVE` olmasını bekleyin):

```sql
ALTER DATABASE CLEAR LOGFILE GROUP 1;
```

OMF dosyaları yeni adlarla oluşturulur.

### 9.2 Bir grubun bütün üyeleri gitti

LGWR o gruba geçmeden fark ederseniz, 9.1'deki `CLEAR LOGFILE` aynen çalışır.

Fark etmezseniz: LGWR o gruba geçmeye çalıştığı anda **instance çöker** (lab'da: `Instance is being terminated due to fatal process death (... LG00)`). Grup artık `CURRENT` olur; `STARTUP` `ORA-00313` ile mount'ta kalır ve `CLEAR LOGFILE` reddedilir:

```
ORA-01624: log 1 needed for crash recovery of instance ORCL (thread 1)
```

Bu artık 9.3'tür.

### 9.3 CURRENT grubun kaybı

Bu grupta archive edilmemiş redo vardır; o redo'yu içeren işlemler kaybolur. Data Guard varsa önce standby'a failover'ı değerlendirin.

Yerinde kurtarma: **datafile'ları backup'tan restore edip** son archive edilmiş log'a kadar recover etmek gerekir. Lab'da restore etmeden yalnızca recover denendi; `OPEN RESETLOGS`, `ORA-01194: file 1 needs more recovery to be consistent` ile reddedildi. Instance çöktüğünde dosyalar açıktı (fuzzy) ve tutarlı hale gelmeleri için kayıp log gerekiyordu.

Son archive edilmiş log:

```sql
SELECT max(sequence#) FROM v$archived_log WHERE dest_id = 1;
```

`UNTIL SEQUENCE`'a bunun **bir fazlasını** (kayıp log'un numarasını) yazın:

```
RMAN> RUN {
        SET UNTIL SEQUENCE 42 THREAD 1;
        RESTORE DATABASE;
        RECOVER DATABASE;
      }
RMAN> ALTER DATABASE OPEN RESETLOGS;
```

```sql
ALTER PLUGGABLE DATABASE ALL OPEN;
```

Sonra: hemen tam backup, Data Guard varsa [Bölüm 13](#13-data-guard-resetlogs-sonrası-standby).

**Lab'da yaşanan tuzak:** Restore'dan sonraki recovery, PDB1 için daha önce yapılmış bir PDB PITR'ın resetlogs noktasında durdu ve `OPEN RESETLOGS` `ORA-01196` verdi. CDB dosyalarının header'ları o SCN'de kalmıştı. Sebep: RMAN, PDB1'i o PITR'dan önce alınmış backup'tan restore etmişti ve sonrasına ait backup yoktu. Çözüm, PDB1'i standby'dan almak oldu:

```
RMAN> RESTORE PLUGGABLE DATABASE pdb1 FROM SERVICE ORCL_DG2;
RMAN> RECOVER DATABASE UNTIL SEQUENCE 42 THREAD 1;
RMAN> ALTER DATABASE OPEN RESETLOGS;
```

Standby yoksa bu durumdan çıkış yok. Bölüm 8.3'teki "hemen backup al" kuralı bu yüzden önemli.

---

## 10. Controlfile kaybı

### 10.1 Bir kopya gitti

Hemen çökmez, ama controlfile'a erişen her sorgu hata verir:

```
ORA-00210: cannot open the specified control file
ORA-00202: control file: '/u01/fra/ORCL_DG1/controlfile/o1_mf_....ctl'
```

Sağlam kopyayı kayıp olanın yerine kopyalayın:

```sql
SHUTDOWN ABORT
```

```bash
cp -p /u01/oradata/ORCL_DG1/controlfile/o1_mf_oh1sn9kw_.ctl \
      /u01/fra/ORCL_DG1/controlfile/o1_mf_oh1sn9lw_.ctl
```

```sql
STARTUP
```

Kopyaların yolu: `SHOW PARAMETER control_files`. Hangisinin sağlam olduğunu bilmiyorsanız alert log'daki `ORA-00202` satırı kayıp olanı gösterir.

### 10.2 Bütün kopyalar gitti

```sql
SHUTDOWN ABORT
STARTUP NOMOUNT
```

```
RMAN> RESTORE CONTROLFILE FROM AUTOBACKUP;
RMAN> ALTER DATABASE MOUNT;
RMAN> RECOVER DATABASE;
RMAN> ALTER DATABASE OPEN RESETLOGS;
```

```sql
ALTER PLUGGABLE DATABASE ALL OPEN;
```

- **DBID gerekmedi:** Spfile'daki `db_recovery_file_dest` sayesinde RMAN autobackup'ı FRA'da kendisi buldu ve `control_files`'taki bütün yollara yazdı.
- **Veri kaybı olmadı:** Online redo log'lar sağlam olduğu için `RECOVER DATABASE` archive log'lardan sonra current online log'u da kendiliğinden uyguladı; kayıptan hemen önce commit edilen satır yerindeydi.
- **`OPEN RESETLOGS` yine de zorunlu:** Backup'tan gelen controlfile kullanıldığı için. Sonrasında hemen tam backup alın; Data Guard varsa [Bölüm 13](#13-data-guard-resetlogs-sonrası-standby).
- **Tempfile'lar** bu senaryoda yerindeydi.

---

## 11. Spfile kaybı

### 11.1 Instance çalışırken fark edildi

Bellekteki parametrelerden yeni bir spfile yazın. **Aynı adla yazılamaz** (`ORA-32002: cannot create SPFILE already being used by the instance`); başka bir adla yazıp taşıyın:

```sql
CREATE SPFILE='/u01/app/oracle/product/19.0.0/dbhome_1/dbs/spfileORCL_new.ora' FROM MEMORY;
```

```bash
mv $ORACLE_HOME/dbs/spfileORCL_new.ora $ORACLE_HOME/dbs/spfileORCL.ora
```

`FROM MEMORY`, sadece elle ayarlanmış parametreleri değil, bellekteki her şeyi yazar. Lab'da orijinal spfile'da 35 parametre vardı, yenisinde 112 (gizli `_` parametreler dahil). Çalışır, ama autobackup varsa ondan dönmek (11.2) daha temiz bir sonuç verir.

### 11.2 Restart sonrası fark edildi

Belirti:

```
ORA-01078: failure in processing system parameters
LRM-00109: could not open parameter file '.../dbs/initORCL.ora'
```

RMAN, parametre dosyası olmadan geçici bir instance başlatabilir:

```
RMAN> STARTUP NOMOUNT;
```

Hata verir ama instance'ı başlatır (`startup failed: ORA-01078`, ardından `Oracle instance started`). Son autobackup'ı bulun:

```bash
ls -t /u01/fra/ORCL_DG1/autobackup/*/o1_mf_s_*.bkp | head -1
```

```
RMAN> RESTORE SPFILE FROM '/u01/fra/ORCL_DG1/autobackup/2026_12_15/o1_mf_s_1252079521_ol2fzl4r_.bkp';
RMAN> STARTUP FORCE;
```

**Neden dosya yolu veriliyor:** `SET DBID ...; RESTORE SPFILE FROM AUTOBACKUP DB_RECOVERY_FILE_DEST='/u01/fra' DB_NAME='ORCL';` lab'da bulamadı. RMAN'in geçici instance'ı autobackup'ı FRA'da kendi adıyla oluşan dizinde aradı. Oysa dosyalar `db_unique_name` dizininde (`/u01/fra/ORCL_DG1/autobackup`) duruyordu. Dosyayı doğrudan göstermek en güvenilir yol.

---

## 12. Başka bir sunucuya restore

Sunucu tamamen gittiğinde: aynı sürüm ve patch seviyesinde Oracle home'u olan başka bir sunucuya, backup'tan. Lab'da backup ayrı bir dizine alınıp yeni sunucuya kopyalandı; restore ve recovery 2 dakika sürdü.

**Gerekenler:**
- backup parçaları (datafile, archivelog, controlfile, spfile),
- hedefte yeterli disk,
- aynı `ORACLE_HOME` sürümü.

### 12.1 Parametre dosyası

Spfile'ı backup'tan pfile olarak çıkarın, okuyun:

```
RMAN> STARTUP NOMOUNT;
RMAN> RESTORE SPFILE TO PFILE '/u01/rst/init_from_backup.ora' FROM '/u01/rst/backup/spf_2a5a2etp_74_1_1';
RMAN> SHUTDOWN IMMEDIATE;
```

Primary'nin spfile'ında Data Guard parametreleri vardır (`log_archive_dest_2`, `log_archive_config`, `fal_server`, `dg_broker_start=TRUE`). Bunlar olduğu gibi kullanılırsa yeni kopya standby'a redo göndermeye veya broker'a karışmaya çalışabilir. Yeni bir pfile yazın: sadece gerekenler, yeni yollar ve yeni sunucunun belleğine uygun boyutlar.

```
*.db_name='ORCL'
*.db_unique_name='ORCL_RST'
*.compatible='19.0.0'
*.db_block_size=8192
*.enable_pluggable_database=true
*.control_files='/u01/rst/oradata/control01.ctl'
*.db_create_file_dest='/u01/rst/oradata'
*.db_recovery_file_dest='/u01/rst/fra'
*.db_recovery_file_dest_size=10g
*.sga_target=700m
*.pga_aggregate_target=200m
*.processes=300
*.undo_tablespace='UNDOTBS1'
*.audit_file_dest='/u01/rst/adump'
*.audit_trail='db'
*.diagnostic_dest='/u01/app/oracle'
*.remote_login_passwordfile='EXCLUSIVE'
*.log_archive_dest_1='location=USE_DB_RECOVERY_FILE_DEST'
```

`db_name` ve `compatible`, kaynaktakiyle aynı olmalı. `db_block_size` ve `undo_tablespace` de aynı olmalı. Dizinleri (`/u01/rst/oradata`, `/u01/rst/fra`, `/u01/rst/adump`) önceden oluşturun.

### 12.2 Controlfile, katalog, restore, recover

```
RMAN> STARTUP NOMOUNT PFILE='/u01/rst/initORCL_rst.ora';
RMAN> RESTORE CONTROLFILE FROM '/u01/rst/backup/ctl_285a2etl_72_1_1';
RMAN> ALTER DATABASE MOUNT;
RMAN> CATALOG START WITH '/u01/rst/backup/' NOPROMPT;
RMAN> CROSSCHECK BACKUP;
RMAN> CROSSCHECK ARCHIVELOG ALL;
RMAN> RUN {
        SET NEWNAME FOR DATABASE TO NEW;
        RESTORE DATABASE;
        SWITCH DATAFILE ALL;
        SWITCH TEMPFILE ALL;
        RECOVER DATABASE;
      }
```

- **`CATALOG START WITH`:** Backup parçalarının yeni yerini controlfile'a tanıtır. Çıktıdaki ilk `no files cataloged`, yeni sunucunun boş FRA'sı içindir; asıl liste `List of Cataloged Files` altındadır.
- **`CROSSCHECK`:** Eski sunucudaki yolları `EXPIRED` yapar, böylece RMAN onları aramaz.
- **`SET NEWNAME FOR DATABASE TO NEW`:** Datafile'ları ve tempfile'ları `db_create_file_dest` altına OMF adlarıyla yazar.
- **`RECOVER DATABASE` en sonda hata verir:** `RMAN-06054: media recovery requesting unknown archived log ...` beklenen bir durumdur, backup'taki son archive log'a kadar uygulanmıştır.

### 12.3 Redo log'lar ve açılış

Controlfile hâlâ eski sunucunun redo log yollarını gösterir. Standby redo log'lar bu kopyada gereksizdir; silin. Online redo log'ları yeni yola yönlendirin (dosyaların var olması gerekmez, `OPEN RESETLOGS` oluşturur):

```sql
BEGIN
  FOR g IN (SELECT DISTINCT group# FROM v$standby_log) LOOP
    EXECUTE IMMEDIATE 'ALTER DATABASE DROP STANDBY LOGFILE GROUP ' || g.group#;
  END LOOP;
  FOR m IN (SELECT group#, member,
                   ROW_NUMBER() OVER (PARTITION BY group# ORDER BY member) n
              FROM v$logfile WHERE type = 'ONLINE') LOOP
    EXECUTE IMMEDIATE 'ALTER DATABASE RENAME FILE ''' || m.member || ''' TO ''/u01/rst/oradata/redo'
                      || m.group# || '_' || m.n || '.log''';
  END LOOP;
END;
/

ALTER DATABASE OPEN RESETLOGS;
ALTER PLUGGABLE DATABASE ALL OPEN;
```

Kontrol:

```sql
SELECT name, open_mode FROM v$pdbs;
SELECT con_id, name, status FROM v$tempfile;
```

Tempfile'lar yeni yolda kendiliğinden oluştu. Veri, backup'taki son archive log'un anına kadardır; backup'tan sonraki işlemler yoktur (lab'da backup'tan sonra eklenen satır, beklendiği gibi, yoktu).

Yeni kopya, kaynakla aynı DBID'ye ve `db_name`'e sahiptir. Aynı RMAN catalog'una kaydetmeyin ve kaynağın standby'ına erişebilecek bir ağda Data Guard parametrelerini geri eklemeyin.

---

## 13. Data Guard: resetlogs sonrası standby

Primary'de `OPEN RESETLOGS` (Bölüm 9.3, 10.2) yapılınca primary yeni bir incarnation'a geçer. Lab'da standby bunu kendiliğinden takip edemedi ve broker şunu gösterdi:

```
ORA-16700: The standby database has diverged from the primary database.
```

### 13.1 Flashback ile

Primary'de:

```sql
SELECT resetlogs_change# FROM v$database;
```

Standby'da:

```sql
SHUTDOWN IMMEDIATE
STARTUP MOUNT
FLASHBACK DATABASE TO SCN <resetlogs_change# - 2>;
```

```
DGMGRL> EDIT DATABASE orcl_dg2 SET STATE='APPLY-ON';
```

`ALTER SYSTEM ARCHIVE LOG CURRENT;` (primary). Lag sıfırlanınca standby'da:

```sql
ALTER DATABASE OPEN READ ONLY;
ALTER PLUGGABLE DATABASE pdb1 OPEN READ ONLY;
```

```
DGMGRL> EDIT DATABASE orcl_dg2 SET STATE='APPLY-ON';
DGMGRL> SHOW CONFIGURATION;
```

### 13.2 Flashback yetmezse: standby'ı primary'den yenilemek

Primary'de art arda birkaç resetlogs ve PDB PITR yapıldıktan sonra standby'daki flashback şununla reddedildi:

```
ORA-38770: FLASHBACK DATABASE failed during recovery.
ORA-19909: datafile 9 belongs to an orphan incarnation
```

Bu durumda standby'ı yeniden kurmadan, primary'den ağ üzerinden güncellemek mümkün (18c+). Lab'da 44 saniye sürdü:

```
DGMGRL> EDIT DATABASE orcl_dg2 SET STATE='APPLY-OFF';
```

```sql
-- standby
SHUTDOWN IMMEDIATE
STARTUP MOUNT
```

```
RMAN> RECOVER STANDBY DATABASE FROM SERVICE ORCL_DG1;
```

RMAN; controlfile'ı ve değişen datafile'ları primary'den alır, online redo log yollarını standby'a göre düzeltir. Ardından iki şey elle yapılmalı:

**1. Standby redo log'lar:** Primary'nin yollarını göstermeye devam eder. Broker şunu gösterir: `ORA-16789: standby redo logs configured incorrectly`. Redo gelmez. Silip yeniden oluşturun (boyut online redo log'larla aynı olmalı; lab'da 200 MB):

```sql
SELECT l.group#, f.member FROM v$standby_log l JOIN v$logfile f ON f.group# = l.group#;

ALTER SYSTEM SET standby_file_management = MANUAL;
ALTER DATABASE DROP STANDBY LOGFILE GROUP 11;
-- ... diğer gruplar
ALTER DATABASE ADD STANDBY LOGFILE THREAD 1 GROUP 11 SIZE 200M;
-- ... diğer gruplar
ALTER SYSTEM SET standby_file_management = AUTO;
```

Standby'daki eski SRL dosyaları artık kullanılmaz; OS'ten silin.

**2. Flashback:** RMAN, işlem sırasında standby'da flashback'i kapatır (`flashback needs to be reenabled on standby open`). FSFO, standby'da flashback ister. Önce apply ile standby'ı tutarlı hale getirin; aksi halde `ORA-38788: More standby database recovery is needed`:

```
DGMGRL> EDIT DATABASE orcl_dg2 SET STATE='APPLY-ON';
```

Lag sıfırlanınca:

```
DGMGRL> EDIT DATABASE orcl_dg2 SET STATE='APPLY-OFF';
```

```sql
ALTER DATABASE FLASHBACK ON;
ALTER DATABASE OPEN READ ONLY;
ALTER PLUGGABLE DATABASE pdb1 OPEN READ ONLY;
```

```
DGMGRL> EDIT DATABASE orcl_dg2 SET STATE='APPLY-ON';
DGMGRL> SHOW CONFIGURATION;
```

---

## 14. Kurtarma sonrası kontrol listesi

- [ ] **PDB'ler açık:** `SELECT name, open_mode FROM v$pdbs;`
- [ ] **Recovery bekleyen dosya yok:** `SELECT * FROM v$recover_file;` boş.
- [ ] **Tempfile'lar `ONLINE` ve boyutları 0'dan büyük:** `SELECT con_id, file#, status, bytes FROM v$tempfile;`. Her container için kontrol edin.
- [ ] **Bozuk blok yok:** `VALIDATE DATABASE;`
- [ ] **Yeni backup:** `RESETLOGS`, PDB flashback veya PDB PITR yapıldıysa hemen tam backup veya o PDB'nin backup'ı alındı.
- [ ] **Data Guard:** `SHOW CONFIGURATION` → `SUCCESS`; transport ve apply lag 0; standby `READ ONLY WITH APPLY`; standby'da `flashback_on = YES`.
- [ ] **FSFO:** İşe başlarken kapatıldıysa tekrar açıldı (`ENABLE FAST_START FAILOVER`) ve observer bağlı: `SHOW FAST_START FAILOVER`.
- [ ] **Geçici dosyalar silindi:** `RECOVER TABLE`'ın yardımcı dizini ve geçici kopyalar.
