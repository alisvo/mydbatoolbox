# Oracle 19c Data Guard kurulumu (Broker ile, sıfırdan)

Bu doküman, iki sunucu üzerinde sıfırdan bir Data Guard ortamı kurar. Sonunda elinizde şunlar olur:

- Çalışan bir **ana veritabanı** (primary)
- Başka bir sunucuda, onu sürekli takip eden bir **yedek veritabanı** (standby)
- İkisini tek yerden yönetmenizi sağlayan **Data Guard Broker**

Daha önce hiç Data Guard kurmamış olabilirsiniz. Her adımda önce ne yaptığımızı ve neden yaptığımızı okuyacak, sonra komutu çalıştıracak, en sonda da görmeniz gereken çıktıyla karşılaştıracaksınız.

> Adımların tamamı Oracle Linux 9 ve Oracle Database 19.31 üzerinde çalıştırılarak yazıldı.

---

## Büyük resim

```mermaid
flowchart LR
    U([Uygulama]) --> P
    subgraph O1 [oracle1]
        P[("PRIDB<br/>Primary")]
    end
    subgraph O2 [oracle2]
        S[("PRIDBSTBY<br/>Standby")]
    end
    P == "redo (değişiklik kayıtları)" ==> S
    B{{Broker}} -. yönetir .-> P
    B -. yönetir .-> S
```

Uygulama yalnızca primary'ye bağlanır. Primary'de yapılan her değişiklik **redo** adı verilen kayıtlara yazılır. Bu kayıtlar standby'a gönderilir, standby da aynı değişiklikleri kendi üzerinde tekrarlar. Primary'nin başına bir şey gelirse standby onun yerini alır.

### Bilmeniz gereken kelimeler

| Kelime | Anlamı |
|---|---|
| **Primary** | Uygulamanın kullandığı ana veritabanı |
| **Standby** | Primary'nin sürekli güncellenen kopyası |
| **Redo** | Veritabanındaki her değişikliğin kaydı |
| **Redo apply** | Standby'ın gelen redo'yu kendi üzerinde uygulaması |
| **Broker** | Data Guard'ın yöneticisi. Ayarları iki tarafta da kendisi yapar |
| **DGMGRL** | Broker ile konuştuğunuz komut satırı aracı |
| **Listener** | Veritabanına gelen bağlantıları karşılayan servis. Port 1521'i dinler |
| **TNS alias** | Uzun bir bağlantı adresine verilen kısa isim (`PRIDB` gibi) |
| **Switchover** | İki veritabanının planlı olarak rol değiştirmesi. Veri kaybı olmaz |
| **Failover** | Primary kaybedildiğinde standby'ın onun yerine geçmesi |

### Broker olmadan da kurulabilir, neden Broker?

Broker'sız kurulumda redo gönderim ayarlarını iki sunucuda da elle yazarsınız. Rol değiştirirken de sırayla birçok komut çalıştırmanız gerekir. Broker'da ayarları o yapar, rol değişimi ise **tek komuttur**.

---

## Örnek ortam

Dokümandaki bütün komutlar bu isimleri kullanır. Kendi ortamınızda farklıysa değiştirin.

| | Primary | Standby |
|---|---|---|
| Sunucu | `oracle1.localdomain` | `oracle2.localdomain` |
| IP adresi | `192.168.0.191` | `192.168.0.192` |
| `DB_NAME` | `PRIDB` | `PRIDB` |
| `DB_UNIQUE_NAME` | `PRIDB` | `PRIDBSTBY` |
| `ORACLE_SID` | `PRIDB` | `PRIDBSTBY` |
| Oracle yazılımı | `/u01/app/oracle/product/19.0.0/dbhome_1` | aynı |
| Veri dosyaları | `/u01/app/oracle/oradata` | aynı |
| Fast Recovery Area | `/u01/app/oracle/fast_recovery_area` | aynı |

**`DB_NAME` neden aynı, `DB_UNIQUE_NAME` neden farklı?** İkisi aynı veritabanının kopyası olduğu için `DB_NAME` aynıdır. Ama Data Guard'ın onları ayırt etmesi gerekir; bunu `DB_UNIQUE_NAME` sağlar. Broker komutlarında hep `DB_UNIQUE_NAME` yazılır.

**Başlamadan önce hazır olması gerekenler:**

- İki sunucuda da aynı sürüm Oracle Database yazılımı kurulu. Veritabanı **henüz yok**.
- İki sunucuda da `oracle` kullanıcısı var ve ortam değişkenleri (`ORACLE_HOME`, `ORACLE_SID`, `PATH`) tanımlı.

---

## Yol haritası

| Adım | Ne yapıyoruz | Nerede |
|---|---|---|
| [1](#adım-1--sunucuları-hazırlayın) | Sunucular birbirini bulsun | İki sunucu |
| [2](#adım-2--veritabanı-bağlantılarını-tanımlayın) | Listener ve TNS ayarları | İki sunucu |
| [3](#adım-3--primary-veritabanını-oluşturun) | Primary veritabanını oluştur | `oracle1` |
| [4](#adım-4--primaryyi-data-guarda-hazırlayın) | Primary'yi Data Guard'a hazırla | `oracle1` |
| [5](#adım-5--standby-sunucusunu-hazırlayın) | Boş bir standby başlat | İki sunucu |
| [6](#adım-6--veritabanını-standbya-kopyalayın) | Veritabanını kopyala | İki sunucu |
| [7](#adım-7--brokerı-kurun) | Broker'ı kur | İki sunucu |
| [8](#adım-8--çalıştığından-emin-olun) | Çalıştığını doğrula | `oracle1` |
| [9](#adım-9--rolleri-değiştirmeyi-deneyin-switchover) | Rolleri değiştirmeyi dene | İki sunucu |

Her komutun üstünde **nerede** çalıştırılacağı yazar. En sık yapılan hata, komutu yanlış sunucuda çalıştırmaktır.

---

## Adım 1 — Sunucuları hazırlayın

### 1.1 Sunucular birbirini ismiyle bulsun

📍 **İki sunucuda da** · `root`

`/etc/hosts` dosyasına şu iki satırı ekleyin:

```text
192.168.0.191 oracle1.localdomain oracle1
192.168.0.192 oracle2.localdomain oracle2
```

Deneyin:

```bash
ping -c 1 oracle1
ping -c 1 oracle2
```

İkisi de `1 received` göstermelidir.

### 1.2 Veritabanı portunu açın

📍 **İki sunucuda da** · `root`

Sunucular birbirine 1521 portundan bağlanacak. Firewall açıksa bu porta izin verin:

```bash
firewall-cmd --permanent --add-port=1521/tcp
firewall-cmd --reload
```

İki komut da `success` yazmalıdır.

### 1.3 Klasörleri oluşturun

📍 **İki sunucuda da** · `oracle`

```bash
mkdir -p /u01/app/oracle/oradata /u01/app/oracle/fast_recovery_area
echo $ORACLE_HOME $ORACLE_SID
```

Son komut `oracle1`'de `PRIDB`, `oracle2`'de `PRIDBSTBY` ile bitmelidir.

---

## Adım 2 — Veritabanı bağlantılarını tanımlayın

Burada iki dosya hazırlıyoruz:

- **`listener.ora`** gelen bağlantıları karşılar. Her sunucuda **farklıdır**.
- **`tnsnames.ora`** adres defteridir. İki sunucuda **aynıdır**.

> Bu dosyalar sizde zaten varsa üzerine yazmayın. Önce yedeğini alın, sonra yalnızca eksik kısımları ekleyin.

### 2.1 Listener

Normalde veritabanı açılınca kendini listener'a tanıtır. Ama veritabanı **kapalıyken** listener onu tanımaz ve kimse uzaktan bağlanıp onu başlatamaz. Broker'ın rol değiştirirken tam da bunu yapması gerekir. Bu yüzden veritabanını listener'a elle, kalıcı olarak yazıyoruz. Buna **statik kayıt** denir.

Broker bu kaydı `<DB_UNIQUE_NAME>_DGMGRL` adıyla arar. İsmi değiştirmeyin.

📍 **oracle1** · `oracle` · dosya: `$ORACLE_HOME/network/admin/listener.ora`

```text
LISTENER =
  (DESCRIPTION =
    (ADDRESS = (PROTOCOL = TCP)(HOST = oracle1.localdomain)(PORT = 1521))
  )

SID_LIST_LISTENER =
  (SID_LIST =
    (SID_DESC =
      (GLOBAL_DBNAME = PRIDB_DGMGRL)
      (ORACLE_HOME = /u01/app/oracle/product/19.0.0/dbhome_1)
      (SID_NAME = PRIDB)
    )
  )
```

📍 **oracle2** · `oracle` · dosya: `$ORACLE_HOME/network/admin/listener.ora`

```text
LISTENER =
  (DESCRIPTION =
    (ADDRESS = (PROTOCOL = TCP)(HOST = oracle2.localdomain)(PORT = 1521))
  )

SID_LIST_LISTENER =
  (SID_LIST =
    (SID_DESC =
      (GLOBAL_DBNAME = PRIDBSTBY_DGMGRL)
      (ORACLE_HOME = /u01/app/oracle/product/19.0.0/dbhome_1)
      (SID_NAME = PRIDBSTBY)
    )
  )
```

### 2.2 TNS adresleri

📍 **İki sunucuda da** · `oracle` · dosya: `$ORACLE_HOME/network/admin/tnsnames.ora`

```text
PRIDB =
  (DESCRIPTION =
    (ADDRESS = (PROTOCOL = TCP)(HOST = oracle1.localdomain)(PORT = 1521))
    (CONNECT_DATA =
      (SERVER = DEDICATED)
      (SERVICE_NAME = PRIDB)
    )
  )

PRIDBSTBY =
  (DESCRIPTION =
    (ADDRESS = (PROTOCOL = TCP)(HOST = oracle2.localdomain)(PORT = 1521))
    (CONNECT_DATA =
      (SERVER = DEDICATED)
      (SERVICE_NAME = PRIDBSTBY)
    )
  )

PRIDBSTBY_COPY =
  (DESCRIPTION =
    (ADDRESS = (PROTOCOL = TCP)(HOST = oracle2.localdomain)(PORT = 1521))
    (CONNECT_DATA =
      (SERVER = DEDICATED)
      (SERVICE_NAME = PRIDBSTBY_DGMGRL)
    )
  )
```

İlk ikisi veritabanlarının günlük adresleridir. Üçüncüsü (`PRIDBSTBY_COPY`) yalnızca 6. adımdaki kopyalamada kullanılır: statik kayda bağlandığı için standby kapalıyken bile çalışır.

### 2.3 Başlatın ve deneyin

📍 **İki sunucuda da** · `oracle`

```bash
lsnrctl start
tnsping PRIDB
tnsping PRIDBSTBY
```

**Görmeniz gereken:**

- `lsnrctl start` çıktısında kendi `_DGMGRL` kaydınız `status UNKNOWN` ile görünür. Hata değildir: statik kayıtların durumu hep böyle yazılır.
- `tnsping` komutlarının ikisi de `OK` ile biter. Listener'lardan biri henüz başlamadıysa diğer sunucuda da 2.3'ü yapıp tekrar deneyin.

---

## Adım 3 — Primary veritabanını oluşturun

📍 **oracle1** · `oracle`

```bash
dbca -silent -createDatabase \
  -templateName General_Purpose.dbc \
  -gdbName PRIDB -sid PRIDB \
  -createAsContainerDatabase true -numberOfPDBs 1 -pdbName PDB1 \
  -datafileDestination /u01/app/oracle/oradata -useOMF true \
  -recoveryAreaDestination /u01/app/oracle/fast_recovery_area -recoveryAreaSize 15000 \
  -enableArchive true -redoLogFileSize 200 \
  -characterSet AL32UTF8 -nationalCharacterSet AL16UTF16 \
  -memoryMgmtType AUTO_SGA -totalMemory 3072 \
  -emConfiguration NONE
```

Komut sırayla `SYS`, `SYSTEM` ve `PDBADMIN` şifrelerini sorar. **`SYS` şifresini not edin**, birkaç adımda kullanacağız. İşlem uzun sürebilir (test ortamında 18 dakika) ve `100% complete` ile biter.

`dbca`, `oracle1`'deki `tnsnames.ora` dosyasına `LISTENER_PRIDB` adlı bir kayıt ekler. Normaldir, silmeyin.

Komuttaki üç seçenek Data Guard için önemlidir:

| Seçenek | Ne sağlar |
|---|---|
| `-enableArchive true` | Dolan redo dosyaları silinmez, arşivlenir. Data Guard bunsuz çalışmaz |
| `-useOMF true` | Dosya adlarını ve klasörlerini Oracle kendisi belirler. Kopyalarken yol ayarı yapmamız gerekmez |
| `-recoveryAreaDestination` | Arşivlerin ve geri dönüş kayıtlarının duracağı alan |

---

## Adım 4 — Primary'yi Data Guard'a hazırlayın

📍 **oracle1** · `oracle` · `sqlplus / as sysdba`

### 4.1 Ayarları açın

```sql
ALTER DATABASE FORCE LOGGING;
ALTER DATABASE FLASHBACK ON;
ALTER SYSTEM SET standby_file_management = AUTO;
```

| Komut | Neden |
|---|---|
| `FORCE LOGGING` | Bazı toplu işlemler hız için redo yazmayabilir. Yazılmayan değişiklik standby'a gidemez; bunu engelliyoruz |
| `FLASHBACK ON` | Veritabanı geçmiş bir ana geri sarılabilir. Failover'dan sonra eski primary'yi yeniden kurmadan geri kazandırır |
| `standby_file_management = AUTO` | Primary'ye eklenen yeni veri dosyası standby'da da kendiliğinden oluşur |

### 4.2 Standby redo log ekleyin

Standby, gelen redo'yu önce **standby redo log** dosyalarına yazar. Kural basittir:

- Boyutu normal redo log ile **aynı** olmalı (bizde 200 MB).
- Sayısı normal redo log'dan **bir fazla** olmalı (bizde 3 tane var, yani 4).

```sql
ALTER DATABASE ADD STANDBY LOGFILE THREAD 1 SIZE 200M;
ALTER DATABASE ADD STANDBY LOGFILE THREAD 1 SIZE 200M;
ALTER DATABASE ADD STANDBY LOGFILE THREAD 1 SIZE 200M;
ALTER DATABASE ADD STANDBY LOGFILE THREAD 1 SIZE 200M;
```

Bunları primary'de oluşturuyoruz, çünkü birazdan kopyalarken standby'a da geçecekler. Roller değiştiğinde primary'nin de bunlara ihtiyacı olacak.

### 4.3 Kontrol edin

```sql
SELECT log_mode, force_logging, flashback_on FROM v$database;
SELECT group#, thread#, bytes/1024/1024 AS mb, status FROM v$standby_log;
```

**Görmeniz gereken:**

```text
LOG_MODE     FORCE_LOGGING   FLASHBACK_ON
------------ --------------- ------------
ARCHIVELOG   YES             YES

GROUP#   THREAD#    MB   STATUS
------- -------- ----- ------------
     4        1    200   UNASSIGNED
     5        1    200   UNASSIGNED
     6        1    200   UNASSIGNED
     7        1    200   UNASSIGNED
```

`UNASSIGNED`, "henüz kullanılmıyor" demektir. Bu aşamada doğrusu budur.

---

## Adım 5 — Standby sunucusunu hazırlayın

Standby'ı elle doldurmayacağız; verileri RMAN kopyalayacak. Ama RMAN'ın bağlanabilmesi için `oracle2`'de çalışan **boş bir instance** gerekir.

### 5.1 Şifre dosyasını kopyalayın

İki veritabanı birbirine `SYS` ile bağlanır, bu yüzden şifre dosyaları aynı olmalıdır.

📍 **oracle1** · `oracle`

```bash
scp $ORACLE_HOME/dbs/orapwPRIDB oracle@oracle2:$ORACLE_HOME/dbs/orapwPRIDBSTBY
```

Hedefteki dosya adına dikkat edin: `orapw` + standby'ın SID'i.

### 5.2 Boş instance'ı başlatın

📍 **oracle2** · `oracle`

```bash
mkdir -p /u01/app/oracle/admin/PRIDBSTBY/adump
mkdir -p /u01/app/oracle/oradata/PRIDBSTBY /u01/app/oracle/fast_recovery_area/PRIDBSTBY
echo "DB_NAME=PRIDB" > $ORACLE_HOME/dbs/initPRIDBSTBY.ora
sqlplus / as sysdba
```

```sql
STARTUP NOMOUNT
EXIT
```

`ORACLE instance started.` yazmalıdır. `NOMOUNT`, "programı başlat ama henüz bir veritabanı açma" demektir. Bu bir satırlık ayar dosyası geçicidir; RMAN birazdan gerçek ayarları getirecek.

---

## Adım 6 — Veritabanını standby'a kopyalayın

### 6.1 Kopyalayın

RMAN'ın `DUPLICATE` komutu, primary açık ve çalışırken bütün veritabanını ağ üzerinden kopyalar.

📍 **oracle1** · `oracle`

```bash
rman target sys@PRIDB auxiliary sys@PRIDBSTBY_COPY
```

`SYS` şifresini iki kez sorar: önce primary (`target`), sonra standby (`auxiliary`) için. Standby için `PRIDBSTBY_COPY` adresini kullanıyoruz, çünkü RMAN bu sırada standby'ı kapatıp yeniden açacak.

Bağlanınca şunu çalıştırın:

```text
DUPLICATE TARGET DATABASE FOR STANDBY FROM ACTIVE DATABASE
  DORECOVER
  SPFILE
    SET DB_UNIQUE_NAME='PRIDBSTBY'
    SET AUDIT_FILE_DEST='/u01/app/oracle/admin/PRIDBSTBY/adump'
    SET CONTROL_FILES='/u01/app/oracle/oradata/PRIDBSTBY/control01.ctl','/u01/app/oracle/fast_recovery_area/PRIDBSTBY/control02.ctl'
    SET LOCAL_LISTENER='(ADDRESS=(PROTOCOL=TCP)(HOST=oracle2.localdomain)(PORT=1521))'
  NOFILENAMECHECK;
```

| Satır | Anlamı |
|---|---|
| `FROM ACTIVE DATABASE` | Yedek dosyasından değil, çalışan primary'den kopyala |
| `DORECOVER` | Kopyalama sırasında oluşan değişiklikleri de uygula |
| `SPFILE SET ...` | Primary'nin ayarlarını al, yalnızca bu dördünü standby'a göre değiştir: isim, denetim (audit) klasörü, control file yolları ve listener adresi |
| `NOFILENAMECHECK` | Dosyalar farklı sunucularda; yol çakışmasını kontrol etme |

**Listener adresini neden değiştiriyoruz?** Primary'nin ayarında yalnızca `oracle1`'de geçerli olan bir listener kaydı vardır. Standby bunu olduğu gibi alırsa kendi listener'ına kaydolamaz ve broker ona ulaşamaz.

En sonda **`Finished Duplicate Db`** satırını görmelisiniz. Süre veritabanının büyüklüğüne ve ağa bağlıdır; yeni oluşturulmuş küçük bir veritabanında yaklaşık bir dakikadır. `EXIT` ile RMAN'dan çıkın.

### 6.2 Standby'da Flashback'i açın

Flashback ayarı kopyalamayla birlikte gelmez. Standby'da ayrıca açıyoruz:

📍 **oracle2** · `oracle` · `sqlplus / as sysdba`

```sql
ALTER DATABASE FLASHBACK ON;
SELECT db_unique_name, database_role, open_mode, flashback_on FROM v$database;
```

**Görmeniz gereken:**

```text
DB_UNIQUE_NAME   DATABASE_ROLE     OPEN_MODE   FLASHBACK_ON
---------------- ----------------- ----------- ------------
PRIDBSTBY        PHYSICAL STANDBY  MOUNTED     YES
```

Standby artık var ama henüz primary'yi takip etmiyor. Onu broker başlatacak.

---

## Adım 7 — Broker'ı kurun

### 7.1 Broker'ı iki tarafta da açın

📍 **İki sunucuda da** · `oracle` · `sqlplus / as sysdba`

```sql
ALTER SYSTEM SET dg_broker_start = TRUE;
```

### 7.2 Veritabanlarını broker'a tanıtın

📍 **oracle1** · `oracle`

```bash
dgmgrl sys@PRIDB
```

> `dgmgrl /` ile değil, her zaman `sys@...` ve şifreyle bağlanın. Broker, diğer sunucuya bağlanırken aynı şifreyi kullanır.

```text
CREATE CONFIGURATION dg_pridb AS PRIMARY DATABASE IS 'PRIDB' CONNECT IDENTIFIER IS PRIDB;
ADD DATABASE 'PRIDBSTBY' AS CONNECT IDENTIFIER IS PRIDBSTBY;
ENABLE CONFIGURATION;
```

Bu üç satır sırasıyla şunu söyler: "Ana veritabanım bu", "Yedeğim de bu", "Şimdi çalıştır". `CONNECT IDENTIFIER`, `tnsnames.ora` içindeki kısa isimdir. Tırnaklar, isimlerin büyük harfle kaydedilmesini sağlar.

`ENABLE` komutundan sonra broker redo gönderimini ve uygulamayı kendisi başlatır. Bizim başka bir ayar yapmamız gerekmez.

### 7.3 Durumu görün

Bir dakika bekleyin, sonra:

```text
SHOW CONFIGURATION;
```

**Görmeniz gereken:**

```text
Configuration - dg_pridb

  Protection Mode: MaxPerformance
  Members:
  PRIDB     - Primary database
    PRIDBSTBY - Physical standby database

Fast-Start Failover:  Disabled

Configuration Status:
SUCCESS   (status updated 56 seconds ago)
```

En önemli satır sondaki **`SUCCESS`**. İlk dakikada `WARNING` ve `ORA-16854: apply lag could not be determined` görürseniz telaşlanmayın: broker gecikmeyi henüz ölçmemiştir. Biraz bekleyip komutu tekrarlayın.

---

## Adım 8 — Çalıştığından emin olun

📍 **oracle1** · `dgmgrl sys@PRIDB`

### 8.1 Standby geride mi?

```text
SHOW DATABASE PRIDBSTBY;
```

**Görmeniz gereken** (kısaltılmış):

```text
Database - PRIDBSTBY

  Role:               PHYSICAL STANDBY
  Intended State:     APPLY-ON
  Transport Lag:      0 seconds (computed 1 second ago)
  Apply Lag:          0 seconds (computed 1 second ago)

Database Status:
SUCCESS
```

| Satır | Ne demek |
|---|---|
| `Intended State: APPLY-ON` | Standby gelen değişiklikleri uyguluyor |
| `Transport Lag` | Redo'nun standby'a **ulaşmasındaki** gecikme |
| `Apply Lag` | Redo'nun standby'da **uygulanmasındaki** gecikme |

İki gecikme de 0 veya birkaç saniye olmalıdır.

### 8.2 Rol değiştirmeye hazır mı?

```text
VALIDATE DATABASE PRIDBSTBY;
```

**Görmeniz gereken** (kısaltılmış):

```text
  Database Role:     Physical standby database
  Primary Database:  PRIDB

  Ready for Switchover:  Yes
  Ready for Failover:    Yes (Primary Running)

    The static connect identifier allows for a connection to database "PRIDB".
```

Son satır, 2.1'de yazdığımız statik kaydın çalıştığını gösterir. `Ready for Switchover: No` görürseniz hemen altında sebebi yazar.

---

## Adım 9 — Rolleri değiştirmeyi deneyin (switchover)

Kurulumun gerçekten çalıştığını anlamanın en iyi yolu, standby'ı primary yapmaktır. Bunun için önce bir iz bırakıyoruz: primary'de bir satır yazıp, onu diğer sunucuda arayacağız.

> Switchover sırasında uygulama bağlantıları kısa süre kesilir. Canlı ortamda planlı bir zamanda yapın.

### 9.1 İz bırakın

📍 **oracle1** · `sqlplus / as sysdba`

```sql
ALTER SESSION SET CONTAINER = PDB1;
CREATE TABLE system.dg_test (mesaj VARCHAR2(50));
INSERT INTO system.dg_test VALUES ('Bu satir oracle1 uzerinde yazildi');
COMMIT;
```

### 9.2 Rolleri değiştirin

📍 **oracle1** · `dgmgrl sys@PRIDB`

```text
SWITCHOVER TO PRIDBSTBY;
```

**Görmeniz gereken** (kısaltılmış):

```text
Performing switchover NOW, please wait...
New primary database "PRIDBSTBY" is opening...
Operation requires start up of instance "PRIDB" on database "PRIDB"
Starting instance "PRIDB"...
ORACLE instance started.
Database mounted.
Switchover succeeded, new primary is "PRIDBSTBY"
```

Broker eski primary'yi kendisi kapatıp standby olarak yeniden açar. Sizin bir şey yapmanız gerekmez.

### 9.3 İzi yeni primary'de arayın

📍 **oracle2** · `sqlplus / as sysdba`

```sql
SELECT db_unique_name, database_role, open_mode FROM v$database;
ALTER SESSION SET CONTAINER = PDB1;
SELECT * FROM system.dg_test;
```

**Görmeniz gereken:**

```text
DB_UNIQUE_NAME   DATABASE_ROLE   OPEN_MODE
---------------- --------------- ----------
PRIDBSTBY        PRIMARY         READ WRITE

MESAJ
---------------------------------
Bu satir oracle1 uzerinde yazildi
```

`oracle1`'de yazdığınız satır `oracle2`'de. Data Guard çalışıyor! 🎉

### 9.4 Eski haline döndürün

📍 **oracle1** · `dgmgrl sys@PRIDBSTBY`

Önce `SHOW CONFIGURATION;` ile durumun yeniden `SUCCESS` olduğunu görün. Sonra:

```text
SWITCHOVER TO PRIDB;
SHOW CONFIGURATION;
```

Test tablosunu silin:

📍 **oracle1** · `sqlplus / as sysdba`

```sql
ALTER SESSION SET CONTAINER = PDB1;
DROP TABLE system.dg_test PURGE;
```

---

## Günlük kullanım

Hepsi `dgmgrl sys@PRIDB` içinde çalışır.

| Ne istiyorum | Komut |
|---|---|
| Her şey yolunda mı? | `SHOW CONFIGURATION;` |
| Standby geride mi? | `SHOW DATABASE PRIDBSTBY;` |
| Rol değiştirmeye hazır mı? | `VALIDATE DATABASE PRIDBSTBY;` |
| Redo uygulamayı durdur | `EDIT DATABASE PRIDBSTBY SET STATE='APPLY-OFF';` |
| Redo uygulamayı başlat | `EDIT DATABASE PRIDBSTBY SET STATE='APPLY-ON';` |
| Rolleri değiştir (planlı) | `SWITCHOVER TO PRIDBSTBY;` |

**Altın kural:** Broker kurulduktan sonra Data Guard ayarlarını SQL ile elle değiştirmeyin (`log_archive_dest_2`, `fal_server`, `RECOVER MANAGED STANDBY DATABASE` gibi). Aksi halde broker'ın bildiği ayar ile gerçek ayar birbirinden ayrılır. Hep DGMGRL kullanın.

### Sunucu yeniden başlarsa

Otomatik başlatma kurmadıysanız listener'ı ve veritabanını siz açarsınız. **Önce standby, sonra primary.**

📍 **oracle2** (standby) · `oracle`

```bash
lsnrctl start
echo "STARTUP MOUNT" | sqlplus -s / as sysdba
```

📍 **oracle1** (primary) · `oracle`

```bash
lsnrctl start
sqlplus -s / as sysdba << 'EOF'
STARTUP
ALTER PLUGGABLE DATABASE ALL OPEN;
EOF
```

- Standby'da `STARTUP` değil **`STARTUP MOUNT`** yazın. Düz `STARTUP`, standby'ı okumaya açar. Bu haliyle redo uygulanırsa ayrı lisans isteyen **Active Data Guard** özelliği kullanılmış olur.
- Redo uygulamasını sizin başlatmanız gerekmez, broker başlatır.
- Açılıştan hemen sonra `SHOW CONFIGURATION` birkaç dakika `WARNING` (`ORA-16857`) gösterebilir. `SHOW DATABASE PRIDBSTBY` gecikmeyi 0 gösteriyorsa sorun yoktur.
- Planlı kapatırken sıra terstir: **önce primary, sonra standby**, ikisinde de `SHUTDOWN IMMEDIATE`.

---

## Takılırsanız

### Kopyalama yarıda kaldıysa

6. adım hata verirse sorunu giderin, sonra `oracle2`'yi temizleyip 5.2'den devam edin. Primary etkilenmez.

📍 **Yalnızca oracle2** · `oracle`

> Aşağıdaki komutlar dosya siler. Çalıştırmadan önce `hostname` ile doğru sunucuda olduğunuzu görün.

```bash
hostname
echo "SHUTDOWN ABORT" | sqlplus -s / as sysdba
rm -f $ORACLE_HOME/dbs/spfilePRIDBSTBY.ora
rm -rf /u01/app/oracle/oradata/PRIDBSTBY /u01/app/oracle/fast_recovery_area/PRIDBSTBY
```

### Hata mesajları

| Ne görüyorum | Sebep | Çözüm |
|---|---|---|
| `TNS-12541: no listener` | Karşı sunucuda listener kapalı | O sunucuda `lsnrctl start` |
| `TNS-12543: destination host unreachable` | Firewall 1521 portunu engelliyor | [1.2](#12-veritabanı-portunu-açın) adımını **iki** sunucuda da yapın |
| `ORA-01017: invalid username/password` | Şifre dosyası kopyalanmamış veya şifre yanlış | [5.1](#51-şifre-dosyasını-kopyalayın) adımını tekrarlayın |
| `ORA-27040: file create error` (RMAN) | `oracle` kullanıcısının klasöre yazma izni yok | `ls -ld /u01/app/oracle/oradata` ile sahibine bakın; `oracle` olmalı |
| `ORA-16698` (`ADD DATABASE`) | Elle yazılmış bir `log_archive_dest_2` var | İki tarafta da `ALTER SYSTEM SET log_archive_dest_2='';` |
| Switchover'dan sonra `ORA-12514` ve `Please complete the following steps...` | Broker eski primary'yi yeniden başlatamadı: statik kayıt eksik veya ismi yanlış | O sunucuda `listener.ora`'yı düzeltin, `lsnrctl reload`, sonra `STARTUP MOUNT`. Gerisini broker tamamlar |

Broker'ın ayrıntılı kayıtları her sunucuda şu dosyadadır:

```bash
tail -50 $ORACLE_BASE/diag/rdbms/*/$ORACLE_SID/trace/drc$ORACLE_SID.log
```

---

## Kontrol listesi

- [ ] `tnsping` iki sunucudan da iki adrese `OK` veriyor
- [ ] `FORCE LOGGING`, `FLASHBACK` ve `ARCHIVELOG` açık
- [ ] 4 standby redo log var, `THREAD#` değerleri 1
- [ ] RMAN `Finished Duplicate Db` ile bitti
- [ ] `SHOW CONFIGURATION` sonucu `SUCCESS`
- [ ] Transport ve apply lag sıfıra yakın
- [ ] Switchover iki yönde de denendi

---

## Sırada ne var?

| Konu | Doküman |
|---|---|
| Primary çökünce **otomatik** geçiş (Fast-Start Failover) | [setup.md](fsfo_on_broker/setup.md), 4. fazdan itibaren |
| Planlı rol değişimi, ayrıntılı | [switchover/with_broker.md](switchover/with_broker.md) |
| Primary kaybedildi, elle geçiş | [failover/with_broker.md](failover/with_broker.md) |
| Uygulama her zaman doğru sunucuya bağlansın | [ro_rw_servicechange.md](ro_rw_servicechange.md) |
| Durum sorguları | [dataguard_queries.md](dataguard_queries.md) |
| Standby'ı kaldırmak | [remove_dg_node.md](remove_dg_node.md) |
| Aynı kurulum, broker olmadan | [create_dataguard_nobroker.md](create_dataguard_nobroker.md) |
