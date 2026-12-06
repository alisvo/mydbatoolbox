# Oracle DB otomatik start/stop servisi (systemd)

`/home/oracle/scripts` altındaki scriptler, sunucu açılırken `/etc/oratab`'da `:Y` olan Oracle instance'larını başlatır, kapanırken de temiz şekilde kapatır. Bu iş için tek bir systemd servisi (`oracle-db.service`) kullanılır.

- **Kapsam:** 19c ve üstü, single instance, non-ASM / non-Grid / non-RAC, Data Guard physical standby olabilir veya olmayabilir.
- **Doğrulandığı ortam:** Oracle 19c physical standby (broker'sız, ADG), Azure üzerinde Linux VM.

---

## 1. Dosyalar

| Dosya | Görevi |
|---|---|
| `/home/oracle/scripts/db_start.sh` | Listener'ları ve DB'leri açar, Data Guard apply/transport'u kontrol eder |
| `/home/oracle/scripts/db_stop.sh` | DB'leri `shutdown immediate` ile kapatır, sonra listener'ları durdurur |
| `/home/oracle/scripts/oracle-db.service` | systemd unit'inin kaynak kopyası. Kurulumda `/etc/systemd/system/` altına kopyalanır |
| `/home/oracle/scripts/README.md` | Bu doküman |

## 2. Ne yapar?

### Açılışta (`db_start.sh`)

1. Her ORACLE_HOME için `listener.ora`'da tanımlı listener'lar çalışmıyorsa başlatılır.
2. Her `:Y` instance için `startup` yapılır:
   - **PRIMARY** → READ WRITE açılır.
   - **PHYSICAL STANDBY** → READ ONLY (ADG) açılır. `MOUNT_SIDS` listesindeki instance'lar MOUNT'ta kalır.
3. Data Guard:
   - **Broker varsa:** intended state `TRANSPORT-ON` (primary) veya `APPLY-ON` (standby) değilse düzeltilir.
   - **Broker yoksa:** primary'de DEFERRED/ERROR durumundaki standby destinasyonları ENABLE edilir; standby'da MRP çalışmıyorsa başlatılır.

### Kapanışta (`db_stop.sh`)

1. Broker'sız standby'da MRP varsa önce `CANCEL` edilir.
2. `shutdown immediate` gönderilir. `SHUTDOWN_TIMEOUT` (varsayılan 600 sn) içinde bitmezse `shutdown abort` yapılır. Abort durumunda bir sonraki açılışta crash recovery olur; commit edilmiş veri kaybolmaz.
3. En sonda listener'lar durdurulur.

### İki scriptin ortak özellikleri

- **Data Guard durumu değiştirilmez.** `TRANSPORT-OFF`, `APPLY-OFF` veya `DEFER` yapılmaz. DB açıldığında transport ve apply kendiliğinden devam eder, aradaki redo boşluğu (gap) otomatik kapanır.
- **Tekrar çalıştırmak güvenlidir.** Zaten açık olanı açmaya, kapalı olanı kapatmaya çalışmaz.
- **Hatalar izoledir.** Bir DB'nin hatası diğerlerini durdurmaz. Hata varsa exit 1 döner ve log'a `HATA` satırı yazılır.
- **Uygulama servislerini yönetmez.** Rol bazlı servisler (ör. `<DB>_RW`, `<DB>_RO`) DB tarafındaki mekanizmayla, role göre açılır.

## 3. Ön koşullar

- [ ] Tüm ORACLE_HOME'lar `oracle` kullanıcısına ait. Scriptler root ile çalıştırılırsa reddeder.
- [ ] Açılacak instance'lar `/etc/oratab`'da `SID:ORACLE_HOME:Y` olarak tanımlı.
- [ ] DB'ler spfile kullanıyor (`scope=both` için gerekli).
- [ ] Physical standby'lar READ ONLY açılacaksa Active Data Guard lisansı var. MOUNT'ta kalması gerekenler `MOUNT_SIDS`'e yazılır.
- [ ] Sunucuda persistent journal açık. Değilse: `mkdir -p /var/log/journal && systemctl restart systemd-journald`
- [ ] Eski başlatma/kapatma mekanizmaları (eski `db_start.sh`/`db_stop.sh`, `dbora`, cron `@reboot`) kaldırılmış. İki mekanizma aynı anda çalışmamalı.

## 4. Ayarlar

Ayarlar unit dosyasında `Environment=` satırlarıyla yapılır.

| Değişken | Varsayılan | Açıklama |
|---|---|---|
| `ORATAB` | `/etc/oratab` | oratab dosyasının yolu |
| `MOUNT_SIDS` | (boş) | Boşlukla ayrılmış SID listesi. Bu instance'lar standby ise MOUNT'ta kalır |
| `BROKER_WAIT` | `120` | Broker'ın hazır olmasını bekleme süresi (sn) |
| `SHUTDOWN_TIMEOUT` | `600` | DB başına `shutdown immediate` süresi (sn). Süre dolarsa `abort` yapılır |

`TimeoutStopSec` değeri, kabaca **DB sayısı × (SHUTDOWN_TIMEOUT + 60)** değerinden büyük olmalı; varsayılan 3600. Daha kısa olursa systemd, kapanış bitmeden süreçleri öldürür.

### Unit dosyasındaki satırlar neden böyle?

Unit dosyası `/home/oracle/scripts/oracle-db.service` olarak tutulur, kurulumda `/etc/systemd/system/oracle-db.service` olarak kopyalanır (bkz. 5.3).

| Satır | Neden |
|---|---|
| `Type=oneshot` + `RemainAfterExit=yes` | `db_start.sh` işini bitirip çıkar; unit yine de `active` kalır. Böylece kapanışta systemd `ExecStop`'u (`db_stop.sh`) çalıştırır. |
| `User=oracle`, `Group=oinstall` | Scriptler root ile çalıştırılırsa kendini reddeder. |
| `LimitNOFILE`, `LimitNPROC`, `LimitSTACK`, `LimitMEMLOCK` | systemd `/etc/security/limits.conf`'u **okumaz**. Oracle'ın ihtiyaç duyduğu limitler burada verilir. Verilmezse servisten açılan instance'lar OS varsayılan limitleriyle çalışır. |
| `KillMode=process` | `ExecStart` hata ile biterse systemd cgroup'taki **tüm** süreçleri öldürür; buna o ana kadar açılmış instance'lar da dahildir. Bu ayarla sadece script süreci sonlandırılır. |
| `ExecStart=-...`, `ExecStop=-...` (baştaki `-`) | Bir DB açılamasa da unit `active` kalır. `-` olmazsa unit `failed` olur; `failed` bir unit için reboot'ta `ExecStop` hiç çalışmaz ve açık DB'ler öldürülür. Hatalar journal'da `HATA` satırlarıyla görünür: `journalctl -u oracle-db`. |
| `TimeoutStartSec=1800` | Birden fazla DB'nin açılması ve broker'ın beklenmesi için süre. |
| `TimeoutStopSec=3600` | Yukarıdaki formüle göre: DB'ler sırayla kapanır. |
| `Environment=...` | Bkz. 4. bölümdeki tablo. `MOUNT_SIDS` gerekiyorsa buraya eklenir (bkz. 5.2). |

## 5. Kurulum

### Hangi adım hangi kullanıcıyla?

`/etc/systemd/system/` altına yazmak ve `systemctl enable/start/stop` çalıştırmak **root** yetkisi ister; `oracle` kullanıcısı bunları yapamaz. Scriptlerin kendisi ise her zaman **oracle** kullanıcısıyla çalışır. Servis üzerinden çalıştırıldığında bunu systemd, unit dosyasındaki `User=oracle` satırıyla kendisi sağlar.

| İşlem | Kullanıcı |
|---|---|
| Scriptleri `/home/oracle/scripts` altına kopyalama, `chown`/`chmod`, SELinux etiketi | root |
| Unit dosyasını `/etc/systemd/system/` altına kopyalama, `daemon-reload` | root |
| `systemctl enable / start / stop / restart oracle-db` | root (veya sudo yetkisi olan kullanıcı) |
| `systemctl status oracle-db`, `systemctl is-active oracle-db` | herhangi bir kullanıcı |
| `journalctl -u oracle-db` | root ya da `systemd-journal` grubundaki kullanıcı |
| `db_start.sh` / `db_stop.sh`'ı elle çalıştırma | oracle (root ile çalıştırılırsa script reddeder) |
| sqlplus ile kontroller (`v$dataguard_stats` vb.) | oracle |

Bu bölümdeki komut blokları **root** ile çalıştırılır. Oracle kullanıcısıyla yapılması gereken adımlar, root oturumundan `su - oracle -c "<komut>"` şeklinde verilmiştir.

> `oracle` kullanıcısına servisi yönetme yetkisi vermek isterseniz sudoers'a örneğin şu satır eklenebilir (`visudo -f /etc/sudoers.d/oracle-db`):
> `oracle ALL=(root) NOPASSWD: /usr/bin/systemctl start oracle-db, /usr/bin/systemctl stop oracle-db, /usr/bin/systemctl restart oracle-db, /usr/bin/systemctl status oracle-db`

### 5.1 Dosyaları yerleştirin

```bash
mkdir -p /home/oracle/scripts
# db_start.sh, db_stop.sh, oracle-db.service, README.md bu dizine kopyalanır
chown oracle:oinstall /home/oracle/scripts/*
chmod 755 /home/oracle/scripts/db_start.sh /home/oracle/scripts/db_stop.sh
chmod 644 /home/oracle/scripts/oracle-db.service /home/oracle/scripts/README.md
```

**SELinux kontrolü:** `getenforce` komutu `Enforcing` dönerse, systemd `/home` altındaki scriptleri çalıştıramayabilir ve "Permission denied" hatası alırsınız. Bu durumda dizini etiketleyin:

```bash
semanage fcontext -a -t bin_t '/home/oracle/scripts(/.*)?'
restorecon -Rv /home/oracle/scripts
```

### 5.2 Gerekirse unit'i düzenleyin

Sunucuya özel ayarları `/home/oracle/scripts/oracle-db.service` içinde yapın. Örneğin MOUNT'ta kalması gereken bir standby varsa:

```ini
Environment="MOUNT_SIDS=STBY2"
```

### 5.3 Unit'i kurun

```bash
cp /home/oracle/scripts/oracle-db.service /etc/systemd/system/oracle-db.service
chmod 644 /etc/systemd/system/oracle-db.service
systemctl daemon-reload
```

### 5.4 DB'leri servisin altına alın

Elle (SSH oturumundan) başlatılmış DB'lerin süreçleri o oturuma aittir. Kapanışta systemd bu süreçleri `db_stop.sh`'tan önce öldürebilir. Bu yüzden DB'ler bir kez kapatılıp servis üzerinden açılmalıdır.

```bash
su - oracle -c /home/oracle/scripts/db_stop.sh     # mevcut DB'leri temiz kapat
systemctl enable --now oracle-db                   # açılışta aktif et + şimdi başlat
```

> Primary'de bu adım kesinti demektir; bakım penceresinde yapın. Standby'da kısa bir apply kesintisi olur, sonrasında aradaki redo kendiliğinden gelir.

## 6. Test

### 6.1 Servis üzerinden açılış

```bash
systemctl status oracle-db --no-pager                 # "active (exited)"
journalctl -u oracle-db -b 0 --no-pager | tail -10    # "BİTTİ — tüm instance'lar ve listener'lar ayakta"
grep -E '^0::|name=systemd' /proc/$(pgrep -f '^ora_pmon_<SID>$')/cgroup   # .../oracle-db.service görünmeli
su - oracle -c "lsnrctl status"
```

Standby'da apply'ı kontrol edin:

```sql
select name, value from v$dataguard_stats where name in ('transport lag','apply lag');
select process, status, sequence# from v$managed_standby where process like 'MRP%';
```

Beklenen: lag değerleri `+00 00:00:00` veya birkaç saniye, MRP0 durumu `APPLYING_LOG`.

### 6.2 Reboot testi (asıl test)

DB'lere dokunmadan **OS içinden** reboot gönderin:

```bash
reboot
```

Sunucu açıldıktan sonra:

```bash
# Kapanış (önceki boot)
journalctl -u oracle-db -b -1 --no-pager | tail -15
#   Stopping Oracle Database instances ...
#   <SID>: shutdown immediate ... <SID>: kapandı
#   BİTTİ — tüm instance'lar ve listener'lar kapalı
#   oracle-db.service: Succeeded.

# Açılış (bu boot)
journalctl -u oracle-db -b 0 --no-pager | tail -8
#   BİTTİ — tüm instance'lar ve listener'lar ayakta

# Alert.log
grep -nE 'Shutting down ORACLE instance|Instance shutdown complete|Crash Recovery|Starting ORACLE instance' \
  /u01/app/oracle/diag/rdbms/<db_unique_name>/<SID>/trace/alert_<SID>.log | tail -5
```

Temiz kapanışta son satırların sırası şöyledir:

```
Shutting down ORACLE instance (immediate)
Instance shutdown complete
Starting ORACLE instance (normal)
```

Açılışta `Beginning crash recovery` (primary) ya da `Beginning Standby Crash Recovery` (standby) satırı görünüyorsa kapanış temiz olmamıştır. Bu durumda 8. bölüme bakın.

> Sunucu saati UTC ise journal ve alert.log da UTC yazar; saatleri yorumlarken yerel saat farkını hesaba katın.

## 7. Operasyon kuralları

| Durum | Yapılacak |
|---|---|
| Planlı reboot / kapatma | OS içinden `reboot` veya `shutdown -h now`. Servis DB'leri kendisi kapatır. |
| **Azure portalından Stop** | **Önce** OS içinden `shutdown -h now` (veya `systemctl stop oracle-db`), **sonra** portaldan Stop/Deallocate. Testte portal Stop'u OS'e kapanma sinyali göndermedi ve DB öldürüldü. |
| DB'yi elle `startup` ile açtıysanız (patch vb.) | Bir sonraki reboot'tan önce `systemctl restart oracle-db` ya da reboot'tan hemen önce `systemctl stop oracle-db` çalıştırın. |
| Tüm DB'leri elle kapatıp açmak | `systemctl stop oracle-db` / `systemctl start oracle-db` |
| Tek bir DB'yi bakım için kapalı tutmak | oratab'da `:N` yapın. Servis o DB'ye dokunmaz. |
| Log'lara bakmak | `journalctl -u oracle-db` (son boot için `-b 0`, önceki boot için `-b -1`) |

`oracle` kullanıcısının journal'ı okuyabilmesi için: `usermod -aG systemd-journal oracle` (yeniden login sonrası geçerli olur).

## 8. Sorun giderme

| Belirti | Olası sebep / çözüm |
|---|---|
| Reboot sonrası `journalctl -u oracle-db -b -1` çıktısında `Stopping ...` satırı yok | OS düzgün kapanmadı (Azure Stop, hard reset, `reboot -f`). `last -x \| head` çıktısında `crash` görünür. 7. bölümdeki Azure kuralını uygulayın. |
| Unit `failed` durumda | `ExecStart`/`ExecStop` satırlarının başındaki `-` silinmiş olabilir. `systemctl cat oracle-db \| grep Exec` ile kontrol edin. `failed` durumdaki bir unit için kapanışta ExecStop çalışmaz. |
| `Permission denied` / `203/EXEC` | Script çalıştırılabilir değil (`chmod 755`) ya da SELinux engelliyor (bkz. 5.1). |
| `Configuration file ... is marked world-inaccessible` | `chmod 644 /etc/systemd/system/oracle-db.service` |
| `HATA: <SID> açılamadı` | Hemen üstündeki ORA- satırına ve alert.log'a bakın. Diğer DB'ler yine de açılmış olur. |
| `UYARI: <SID> 600 sn içinde kapanmadı -> shutdown abort` | Uzun transaction veya asılı oturum. Abort güvenlidir; açılışta crash recovery yapılır. Sık oluyorsa `SHUTDOWN_TIMEOUT` artırılabilir. |
| `-bash: TMOUT: readonly variable` | `su - oracle` sırasında çıkan, profil kaynaklı zararsız bir uyarı. Servisi etkilemez. |
| `systemd-cgls -u` hata veriyor | Eski systemd sürümü bu parametreyi desteklemez. Yerine `/proc/<pid>/cgroup` veya `systemctl status oracle-db` kullanın. |

## 9. Geri alma

```bash
systemctl disable --now oracle-db      # DİKKAT: --now DB'leri kapatır
rm /etc/systemd/system/oracle-db.service
systemctl daemon-reload
```

DB'leri şimdi kapatmadan otomatik başlatmayı iptal etmek için `systemctl disable oracle-db` (`--now` olmadan) yeterlidir. Servis bu boot'ta hâlâ aktif olduğu için bir sonraki kapanışta `db_stop.sh` son bir kez çalışır; sonraki açılışlarda servis hiç devreye girmez.

## 10. Scriptlerin iç işleyişi

Scriptlerde yorum satırı yoktur. Bakım yapacak kişinin bilmesi gerekenler burada.

### Ortak

- **oratab okuma:** `SID:ORACLE_HOME:Y` satırları alınır. Satır sonu yorumları, boşluklar, `*`, `+ASM` ve `-MGMTDB` satırları atlanır. Sıra korunur, aynı SID iki kez yazılmışsa bir kez işlenir.
- **Ortam (`ora_env`):** her DB ve her ORACLE_HOME için `ORACLE_HOME`, `ORACLE_SID`, `PATH`, `LD_LIBRARY_PATH`, `NLS_LANG=AMERICAN_AMERICA.AL32UTF8` ve `ORACLE_BASE` (`orabase` ile) yeniden ayarlanır, `TWO_TASK` temizlenir. `PATH` her seferinde başlangıçtaki değerden kurulur; farklı home'lar birikmez. Scriptler `LC_ALL=C` ile ve `/` dizininde çalışır.
- **SQL çalıştırma (`sql`):** `sqlplus -S -L / as sysdba` ile çalışır, `whenever sqlerror exit failure` kullanır. Başarılıysa sadece dolu satırları döner; hata varsa ilk ORA-/SP2- satırlarını stderr'e (journal'a) yazar ve 1 döner.
- **Listener tespiti:** `listener.ora` `TNS_ADMIN`'den, yoksa `orabasehome`'dan (read-only Oracle home desteği) bulunur. 1. sütundan başlayan, değerinde `ADDRESS` ya da `DESCRIPTION` geçen ve adı `SID_LIST_` ile başlamayan her girdi bir listener sayılır. Hiç bulunamazsa `LISTENER` kullanılır. Bir listener'ın çalışıp çalışmadığına `lsnrctl status` çıktısındaki `Uptime` ile bakılır.
- **Hata izolasyonu:** her DB ve listener ayrı ele alınır; hata alanlar `FAILED` listesinde toplanır, en sonda `BİTTİ — hatalı: ...` yazılır ve exit 1 dönülür.

### `db_start.sh`

- Instance çalışmıyorsa (pmon yoksa) `startup` yapılır; `MOUNT_SIDS` içindeyse `startup mount`. `startup` çıktısı doğrudan journal'a gider.
- Açılış sonrası durum `v$instance` ile kontrol edilir; `MOUNTED` ya da `OPEN` değilse DB hatalı sayılır.
- Primary `MOUNT`'ta kaldıysa (örneğin `MOUNT_SIDS` içindeydi ama rolü primary'ye döndü) `alter database open` yapılır.
- Rol `PRIMARY` ya da `PHYSICAL STANDBY` değilse (snapshot standby vb.) Data Guard adımı yapılmaz.
- **Broker varsa (`dg_broker_start=TRUE`):** `dgmgrl -silent / "show database ..."` ORA-16525 (broker henüz hazır değil) döndükçe 5 saniyede bir, en fazla `BROKER_WAIT` saniye beklenir. ORA-16532 (broker açık ama konfigürasyon yok) gelirse broker'sız yönteme geçilir. Intended state zaten `TRANSPORT-ON` (primary) ya da `APPLY-ON` (standby) ise dokunulmaz; değilse `edit database ... set state` ile düzeltilir ve çıktıda `Succeeded` aranır.
- **Broker yoksa:** primary'de `target='STANDBY'` olup durumu `DEFERRED` ya da `ERROR` olan destinasyonlar `log_archive_dest_state_N=ENABLE scope=both` yapılır. Standby'da `v$dataguard_process`'te MRP yoksa `recover managed standby database disconnect from session` çalıştırılır.

### `db_stop.sh`

- pmon yoksa DB "zaten kapalı" sayılır.
- Rol ve broker bilgisi okunur. Instance `NOMOUNT`'taysa bu sorgu boş döner; sorun değildir, kapanışa devam edilir.
- Broker'sız standby'da MRP çalışıyorsa önce `cancel` edilir. Cancel başarısız olursa uyarı yazılır ve kapanışa devam edilir.
- `shutdown immediate`, `timeout -k 10 SHUTDOWN_TIMEOUT` ile çalışır. Ardından pmon'un kaybolması en fazla 15 saniye beklenir. Kaybolmazsa `shutdown abort` yapılır ve tekrar 15 saniye beklenir.
- Listener'lar, bütün DB'ler kapandıktan sonra durdurulur; tespit `db_start.sh` ile aynıdır.

## 11. Örnek test kaydı — physical standby, broker yok

| Adım | Test | Sonuç |
|---|---|---|
| 1 | `db_stop.sh` elle çalıştırıldı | MRP cancel, `shutdown immediate` ~50 sn, listener durdu ✔ |
| 2 | `systemctl enable --now oracle-db` | Listener açıldı, DB READ ONLY açıldı, MRP başladı ✔ |
| 3 | Bulut portalından VM Stop / Start | ✘ OS'e kapanma sinyali gelmedi, DB öldürüldü (`Standby Crash Recovery`). Veri kaybı yok. → 7. bölümdeki Azure kuralı buradan çıktı |
| 4 | OS içinden `reboot` | Kapanış ~25 sn (`shutdown immediate` + listener stop), açılış otomatik, MRP çalışıyor ✔ |
