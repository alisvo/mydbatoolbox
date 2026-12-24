# Sessiz Oracle 19c kurulumu (`oracle_install.sh`)

Bu script, boş bir Linux sunucuya Oracle 19c yazılımını kurar ve veritabanını oluşturur. Ekranda sihirbaz açılmaz, ileri düğmesine basılmaz. Ne istediğinizi bir ayar dosyasına yazarsınız, gerisini script yapar:

1. Sunucunun hazır olup olmadığına bakar
2. Yazılımı **baştan yamalı** kurar (RU ve OJVM)
3. Listener'ı başlatır
4. Veritabanını oluşturur
5. Redo, arşiv, bellek gibi ayarları tamamlar, sunucu açılınca veritabanının da açılmasını sağlar
6. İsterseniz ilk yedeği alır ve düzenli yedeği kurar
7. İstediğiniz değerlerle gerçekleşenleri yan yana gösterir

```bash
./oracle_install.sh --config proddb.conf --analyze   # sadece bak, hiçbir şeyi değiştirme
./oracle_install.sh --config proddb.conf             # kur
```

**Kapsam:** tek sunucu, dosya sistemi, 19c. RAC, ASM ve Data Guard kurmaz.

> Oracle Linux 8 ve 9 üzerinde, 19.33 (Ekim 2026) RU + OJVM ile denendi. OL8'de alınan ilk yedekten geri dönüş de denendi.

---

## Bilmeniz gereken kelimeler

| Kelime | Anlamı |
|---|---|
| **ORACLE_HOME** (home) | Oracle yazılımının kurulu olduğu klasör |
| **SID** | Sunucuda çalışan veritabanının kısa adı |
| **CDB / PDB** | Ana kapsayıcı veritabanı ve içindeki veritabanları. Uygulamalar PDB'ye bağlanır |
| **non-CDB** | PDB'siz, eski tip veritabanı. Oracle 21c'den itibaren yoktur |
| **Redo log** | Her değişikliğin önce yazıldığı dosyalar. Dolunca sıradakine geçilir |
| **Archive log** | Dolan redo dosyasının saklanan kopyası. Belli bir ana geri dönmek bununla mümkündür |
| **FRA** | Arşivlerin ve yedeklerin durduğu klasör (Fast Recovery Area) |
| **OMF** | Dosya isimlerini Oracle'ın vermesi (Oracle Managed Files) |
| **SGA / PGA** | Veritabanının ortak belleği / oturumların kendi belleği |
| **HugePages** | Büyük SGA'yı daha verimli yöneten bellek ayarı |
| **RU / OJVM** | Oracle'ın üç ayda bir çıkardığı ana yama ve veritabanı içindeki Java'nın yaması |

---

## Adım 1 — Sunucuyu hazırlayın

Bu bölümdeki her şey `root` ile yapılır.

### 1.1 İşletim sistemi paketi

`oracle-database-preinstall-19c` paketi `oracle` kullanıcısını, grupları, kernel ayarlarını ve gereken paketleri hazırlar.

**Oracle Linux:**

```bash
dnf -y install oracle-database-preinstall-19c
```

**9 sürümünde** iki paket daha gerekir. Preinstall bunları getirmez:

```bash
dnf -y install libnsl2 compat-openssl11
```

RHEL ve CentOS'un kendi deposunda preinstall paketi yoktur. Oracle'ın deposundan ([yum.oracle.com](https://yum.oracle.com)) sürümünüze uygun RPM'i indirip kurabilirsiniz.

Script paket kurmaz, yalnızca bakar:

- Preinstall paketi yoksa **uyarır** ve kurma komutunu yazar.
- Kullanıcı, grup, kernel ayarı, limit ya da gerekli bir paket eksikse **listeler ve durur**.
- Paket yok ama bunların hepsini elle hazırladıysanız uyarıp devam eder.

### 1.2 Zip dosyaları

Bir klasör açın ve indirdiklerinizi **açmadan** içine koyun:

```bash
mkdir -p /u01/setup
chown oracle:oinstall /u01/setup /u01/setup/*.zip
```

| Dosya | Nedir |
|---|---|
| `LINUX.X64_193000_db_home.zip` | Oracle 19c yazılımı |
| `p<numara>_190000_Linux-x86-64.zip` | RU + OJVM combo paketi (ya da ikisi ayrı ayrı) |
| `p6880880_190000_Linux-x86-64.zip` | OPatch: yamaları kuran aracın güncel sürümü |

Script zip'lerin içine bakar ve hangisinin ne olduğunu kendisi anlar. Birden çok RU varsa en yenisini seçer.

### 1.3 Sunucunun adı

Sunucunun kendi adı `/etc/hosts` dosyasında, gerçek IP adresiyle yazılı olmalıdır:

```text
192.168.0.10  dbserver1.example.com  dbserver1
```

**Neden önemli?** Oracle her bağlantıda sunucunun adını sorar. Ad dosyada yoksa soru DNS'e gider. DNS yavaş cevap verirse kurulum da veritabanı da belirgin şekilde yavaşlar. Script bunu ölçer; yavaşsa durur ve eklemeniz gereken satırı yazar.

---

## Oracle Linux 9 / RHEL 9 için şart: RU

Oracle 19c'nin kurulum dosyası 2019'dan kalmadır (19.3) ve 9 sürümünü tanımaz. Bu yüzden orada **RU olmadan kurulamaz**. Script, RU'yu kurulumun içinde uygular: önce yazılımı yamalar, sonra kurar.

| Klasördeki RU | 9 sürümünde ne olur? |
|---|---|
| Yok ya da 19.19'dan eski | Script **durur** |
| 19.19 – 19.21 | Uyarır, kurar. Oracle 19.22 ve üstünü önerir |
| 19.22 ve üstü | Kurar |

One-off ve MRP yamalarını bu script kurmaz. Onlar ve sonraki bütün RU'lar için [oracle_patch.sh](../opatch/README.md) kullanın.

---

## Adım 2 — Ayar dosyasını doldurun

[oracle_install.conf](oracle_install.conf) dosyasını kopyalayın, adını veritabanınıza göre verin ve düzenleyin. Yazmadığınız ayar için varsayılan değer kullanılır. Bir ayarın adını yanlış yazarsanız script başlamaz ve satırı gösterir.

**En az bunları doldurun:** `DB_NAME`, `DATA_DIR`, `FRA_DIR`, `FRA_SIZE_GB`.

### Yazılım

| Ayar | Varsayılan | Açıklama |
|---|---|---|
| `ORACLE_BASE` | `/u01/app/oracle` | Oracle'ın ana klasörü |
| `ORACLE_HOME` | `/u01/app/oracle/product/19.0.0/dbhome_1` | Yazılımın kurulacağı klasör |
| `SETUP_DIR` | `/u01/setup` | Zip dosyalarının klasörü |
| `EDITION` | `EE` | Lisansınıza göre `EE` (Enterprise) ya da `SE2` (Standard) |
| `INVENTORY_DIR` | `/u01/app/oraInventory` | Oracle'ın kurulum kayıtları. Sunucuda zaten varsa o kullanılır |
| `TMP_DIR` | `/tmp` | `/tmp` `noexec` ile bağlıysa başka bir klasör yazın |

### Veritabanı

| Ayar | Varsayılan | Açıklama |
|---|---|---|
| `DB_NAME` | — | Veritabanının adı, en fazla 8 karakter |
| `DB_UNIQUE_NAME` | `DB_NAME` ile aynı | Dosyaların durduğu alt klasörün adı da budur |
| `DB_SID` | `DB_NAME` ile aynı | |
| `DB_DOMAIN` | boş | Örnek: `example.com` |
| `CDB` | `yes` | `no` yazarsanız non-CDB kurulur |
| `PDB_NAMES` | `PDB1` | Virgülle birden fazla yazılabilir: `PDB1,PDB2`. 3'ten fazlası ek lisans ister |
| `DB_TEMPLATE` | `general` | `general` ya da `dwh`. Aşağıya bakın |
| `CHARACTERSET` | `AL32UTF8` | **Sonradan değiştirmek zordur.** Özel bir nedeniniz yoksa dokunmayın |
| `NCHARACTERSET` | `AL16UTF16` | `NCHAR` sütunlarının karakter seti |

**`general` mi `dwh` mi?** `general` çoğu uygulama içindir. `dwh`, az sayıda ama büyük raporlama sorgusu çalıştıran veri ambarları içindir. İki farkı vardır:

| | `general` | `dwh` |
|---|---|---|
| `star_transformation_enabled` | `FALSE` | `TRUE` |
| Otomatik hesapta SGA / PGA payı | %75 / %25 | %60 / %40 |

### Dosyalar, arşiv ve redo

| Ayar | Varsayılan | Açıklama |
|---|---|---|
| `DATA_DIR` | — | Veri dosyalarının klasörü. İşletim sisteminden ayrı bir disk olsun |
| `OMF` | `yes` | `no` yazarsanız `system01.dbf` gibi sabit isimler kullanılır |
| `ARCHIVELOG` | `yes` | `no` yazarsanız `FRA_DIR` gerekmez. O zaman açıkken yedek alınamaz ve belli bir ana dönülemez |
| `FRA_DIR` | — | Arşivlerin klasörü. `DATA_DIR`'den ayrı bir disk olsun |
| `FRA_SIZE_GB` | — | FRA en fazla ne kadar büyüsün. Dolarsa veritabanı durur |
| `REDO_SIZE_MB` | `1024` | Bir redo dosyasının büyüklüğü |
| `REDO_GROUPS` | `4` | Redo grubu sayısı, en az 3 |
| `REDO_DIR_2` | `auto` | Redo'nun ikinci kopyası. `auto` = `FRA_DIR`, `none` = kopya yok, ya da bir klasör |
| `FORCE_LOGGING` | `yes` | Her değişiklik redo'ya yazılsın. Data Guard düşünüyorsanız `yes` kalsın |

### Bellek ve diğerleri

| Ayar | Varsayılan | Açıklama |
|---|---|---|
| `MEMORY_PERCENT` | `60` | Sunucu belleğinin yüzde kaçı Oracle'a verilsin. SGA ve PGA buradan hesaplanır |
| `SGA_MB`, `PGA_MB` | boş | Kendiniz belirlemek isterseniz ikisini de yazın. Sunucuda başka veritabanı varsa böyle yapın |
| `HUGEPAGES` | `auto` | `auto`: SGA 8 GB ve üstüyse açar. `yes` / `no` ile siz seçersiniz |
| `PROCESSES` | `500` | En fazla bağlantı ve arka plan süreci sayısı |
| `INIT_PARAMS` | boş | Diğer parametreler, noktalı virgülle: `open_cursors=500;undo_retention=3600` |
| `LISTENER_PORT` | `1521` | |
| `AUTOSTART` | `yes` | Sunucu açılınca veritabanı da açılsın |

`AUTOSTART=yes` için [start_with_service_nonrac](../stop_start_scripts/start_with_service_nonrac/) klasöründeki `db_start.sh`, `db_stop.sh` ve `oracle-db.service` dosyalarını scriptin yanına koyun.

### Yedek

Arşiv açıkken dolan her redo dosyası FRA'da birikir. Onları silen bir şey yoksa FRA bir gün dolar ve **veritabanı durur**. Bu yüzden yedeği baştan kurun.

| Ayar | Varsayılan | Açıklama |
|---|---|---|
| `BACKUP` | `no` | `yes` yazarsanız düzenli yedek kurulur ve ilk tam yedek hemen alınır |
| `BACKUP_DIR` | — | Yedeklerin klasörü. **Önceden var olmalıdır.** Başka bir disk ya da NFS olsun |
| `BACKUP_KEEP_DAYS` | `14` | Son kaç gün içindeki herhangi bir ana dönülebilsin |
| `BACKUP_KEEP_WEEKLY_DAYS` | `91` | Haftalık tam yedek kaç gün saklansın |
| `BACKUP_DAILY_TIME` | `19:30` | Günlük yedeğin saati |
| `BACKUP_WEEKLY_TIME` | `23:00` | Çarşamba günü alınan haftalık yedeğin saati |

Script bunun için [rman_backup](../rman_backup/readme.md) klasöründeki `rman_backup.sh` dosyasını kullanır. O dosyayı da scriptin yanına koyun. Yapılanlar:

- `rman_backup.sh`, `oracle` kullanıcısının `~/scripts` klasörüne kopyalanır, ayarları `~/scripts/config/<SID>.cfg` dosyasına yazılır
- `oracle` kullanıcısının crontab'ına üç satır eklenir: günlük, haftalık ve saatlik arşiv yedeği. Oradaki diğer satırlar korunur
- Yedekler `BACKUP_DIR` içinde, veritabanının adını taşıyan klasöre gider

### İlk gün ayarları

Boş bırakırsanız Oracle'ın kendi değerleri kalır.

| Ayar | Oracle'ın değeri | Açıklama |
|---|---|---|
| `PASSWORD_LIFE_DAYS` | `180` | Veritabanı şifrelerinin ömrü, gün olarak ya da `unlimited`. Süre dolunca uygulama kullanıcısı bağlanamaz. Karar vermeden önce şirketinizin güvenlik kuralına bakın |
| `AWR_KEEP_DAYS` | `8` | Performans geçmişi kaç gün saklansın. AWR raporlarını kullanmak Diagnostics Pack lisansı ister |
| `CONTROL_FILE_KEEP_DAYS` | `7` | Yedek kayıtları kaç gün hatırlansın. `BACKUP=yes` ise script bunu haftalık yedeğin süresinden uzun olacak şekilde kendisi ayarlar |

---

## Adım 3 — Önce analiz edin

```bash
./oracle_install.sh --config proddb.conf --analyze
```

Hiçbir şey kurulmaz. Script sunucuyu, zip'leri, ayarları ve disk yerini kontrol eder. Sonunda ya planı ya da çözmeniz gerekenleri yazar:

- **ERROR**: çözülmeden kurulum başlamaz.
- **WARNING**: kurulum yapılır, ama okuyup bilerek karar verin.

---

## Adım 4 — Kurun

SSH bağlantınız koparsa kurulum yarıda kalmasın diye `tmux` ya da `screen` içinde çalıştırmanız iyi olur.

```bash
./oracle_install.sh --config proddb.conf
```

Script başta `SYS`, `SYSTEM` ve `PDBADMIN` şifrelerini sorar. Şifreler ekranda görünmez ve hiçbir yere yazılmaz. En az 8 karakter olmalı; küçük harf, büyük harf ve rakam içermelidir. Bundan sonra soru sormaz.

**Ne kadar sürer?** Test ortamında yazılım 6–12, iki PDB'li veritabanı 19–31 dakika sürdü. Veritabanı adımında yüzde uzun süre aynı yerde kalabilir. Takılmamıştır: Oracle, yeni veritabanını o sırada yamalıyordur. Script her dakika hâlâ çalıştığını yazar.

**Hiç soru sormasın isterseniz** şifreleri bir dosyadan verin: 1. satır `SYS`, 2. satır `SYSTEM`, 3. satır `PDBADMIN`. Tek satır yazarsanız üçü de aynı olur. İşiniz bitince dosyayı silin.

```bash
touch /root/pw && chmod 600 /root/pw
vi /root/pw
./oracle_install.sh --config proddb.conf --password-file /root/pw
```

Sonunda bir tablo göreceksiniz. Her satırda `OK` yazmalıdır:

```text
SETTING                WANTED                             ACTUAL
Edition                EE                                 EE                                 OK
DB name                PRODDB                             PRODDB                             OK
CDB                    yes                                YES                                OK
PDB PDB1               READ WRITE, USERS                  READ WRITE, USERS                  OK
Character set          AL32UTF8                           AL32UTF8                           OK
Archive log            ARCHIVELOG                         ARCHIVELOG                         OK
FRA                    /u03/fra                           /u03/fra                           OK
Redo                   4 x 256 MB x 2                     4 x 256 MB x 2                     OK
SGA (MB)               3328                               3328                               OK
SGA in HugePages       yes                                yes                                OK
Files without backup   0                                  0                                  OK
Backup jobs in cron    3                                  3                                  OK
Listener service       PRODDB READY                       PRODDB READY                       OK
RU 39915792 in SQL     SUCCESS                            SUCCESS                            OK
Invalid objects        0                                  0                                  OK
```

(Tablo kısaltıldı.) `DIFFERENT` yazan bir satır varsa o ayar istediğiniz gibi olmamıştır; script hatayla biter. PDB satırı "okuma yazmaya açık, varsayılan tablespace `USERS`" demektir. Redo satırı "4 grup, her biri 256 MB, 2 kopya" demektir.

---

## Adım 5 — Bağlanın

Script, `oracle` kullanıcısının ev klasörüne `<SID>.env` adında bir dosya bırakır. Ortam değişkenlerini bununla yüklersiniz:

```bash
su - oracle
. ~/PRODDB.env
sqlplus / as sysdba
```

Başka bir sunucudan bağlanacaksanız ve script "firewall blocks port" uyarısı verdiyse portu açın:

```bash
firewall-cmd --permanent --add-port=1521/tcp
firewall-cmd --reload
```

**`BACKUP=no` ile kurduysanız** canlıya almadan önce [RMAN yedeğini](../rman_backup/readme.md) ayarlayın.

---

## Yalnızca bir parçasını yapmak

```bash
./oracle_install.sh --config proddb.conf --only software   # yalnızca yazılım
./oracle_install.sh --config testdb.conf --only database   # hazır home'da yeni veritabanı
```

Aynı sunucuya ikinci bir veritabanı kurmak için yeni bir ayar dosyası hazırlayın: `DB_NAME` farklı olsun, `SGA_MB` ile `PGA_MB`'yi kendiniz yazın.

---

## Klasörlerin sahibi

Oracle, dosyalarını `oracle` kullanıcısıyla yazar. Bu yüzden veri, FRA, yedek ve home klasörlerine `oracle` yazabilmelidir. Script bunu en başta, `--analyze` sırasında da kontrol eder:

| Klasör ne durumda? | Script ne yapar? |
|---|---|
| Yok | Oluşturur, sahibini `oracle:oinstall` yapar. `BACKUP_DIR` hariç: onu siz oluşturursunuz |
| Var, `oracle` yazabiliyor | Olduğu gibi kullanır |
| Var, boş ve sahibi `root` (yeni bağlanan bir disk genelde böyledir) | Kurulum sırasında sahibini `oracle:oinstall` yapar |
| Var, `oracle` yazamıyor; dolu ya da sahibi başka bir kullanıcı | Dokunmaz, durur ve çalıştırmanız gereken `chown` komutunu yazar |

`chown` komutunu çalıştırmadan önce klasörü başka bir programın kullanmadığından emin olun.

---

## Script neye dokunmaz?

- **Var olan veritabanlarına dokunmaz.** SID kayıtlıysa ya da veritabanının klasörü doluysa başlamaz.
- **Dolu bir home'un üstüne kurmaz.** Home düzgün kuruluysa onu kullanır, yarım kalmışsa durur.
- **Dolu bir klasörün sahibini değiştirmez.** Yalnızca boş ve `root`'a ait bir klasörün sahibini değiştirir.
- **Hiçbir şey silmez.** Yarım kalan bir kurulumdan ne kaldığını ve nasıl temizleneceğini yazar, silmek size kalır.
- **Biten kurulumu değiştirmez.** Yeniden çalıştırırsanız yalnızca kontrol eder. Ayar dosyasını sonradan değiştirirseniz farkı gösterir, ama uygulamaz.

---

## Yarıda kalırsa

Script hangi adımda durduğunu yazar. Sorunu çözün, sonra aynı komutu yeniden çalıştırın.

| Nerede durdu | Ne yapmalı |
|---|---|
| Yazılım kurulurken | Home klasörü yarım kalır. İçinde sizin bir dosyanız olmadığından emin olup klasörü silin, yeniden çalıştırın |
| Veritabanı oluşturulurken | Yeniden çalıştırdığınızda script neyi temizlemeniz gerektiğini yazar: önce `dbca -deleteDatabase` komutu, sonra dosya kalan klasörler. Temizleyip bir daha çalıştırın |
| Son ayarlarda ya da ilk yedekte | Yeniden çalıştırın. Son ayarları baştan yapar, veritabanını bir kez kapatıp açar |

---

## Dosyalar

| Dosya | Görevi |
|---|---|
| `/var/log/oracle_install/` | Her çalıştırmanın kaydı |
| `/var/lib/oracle_install/<SID>.state` | Scriptin hangi veritabanını oluşturduğu ve nerede kaldığı |
| `<SETUP_DIR>/.oracle_install_stage/` | Açılmış yamalar. Kurulum bitince silebilirsiniz |
| `$ORACLE_BASE/cfgtoollogs/dbca/` | Veritabanı oluşturma kayıtları |
| `~oracle/scripts/log/` | Yedeklerin kayıtları |
| `/etc/sysctl.d/98-oracle-hugepages.conf` | HugePages açıldıysa ayarı |

Çıkış kodları: `0` hatasız, `1` hatayla bitti, `2` başlayamadı ve hiçbir şey değişmedi.
