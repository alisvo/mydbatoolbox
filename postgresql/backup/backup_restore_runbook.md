# Yedekleme ve geri dönüş: pg_dump, pg_basebackup, PITR

Mantıksal (`pg_dump`) ve fiziksel (`pg_basebackup` + WAL arşivi) yedeğin nasıl alınacağı, nasıl geri döneceği ve nerede insanı yanılttığı. Belli bir ana geri dönüş (PITR), tek tabloyu geri getirmek ve yedeği doğrulamak dahil.

Buradaki her komut ve rakam Docker'da PostgreSQL 17.12 üzerinde denendi; scriptler PostgreSQL 14'te de çalıştırıldı. Test veritabanı 1,17 GB:
- Her biri 236 MB olan 4 tablo: rastgele sayı, metin ve jsonb, toplam 4,8 milyon satır.
- pgbench tabloları (150 MB).
- Başka bir role ait, başka bir role `SELECT` yetkisi verilmiş bir tablo.
- Bir sequence ve bir large object.

Süreler bir dizüstü bilgisayardaki Docker'a ait; kendi sunucunuzda mutlak değerler farklı olur, yöntemler arasındaki oran yol gösterir.

---

## Scriptler

| Script | Ne yapar |
|---|---|
| [pg_dump_backup.sh](pg_dump_backup.sh) | Bütün veritabanlarının ve rollerin `pg_dump` yedeği. Her dump'ı okunabilirlik için kontrol eder, eski yedekleri yalnızca bu çalışma tamamen başarılıysa siler |
| [archive_status.sql](archive_status.sql) | WAL arşivlemesi çalışıyor mu, arşivlenmeyi bekleyen kaç dosya var, `pg_wal` ne kadar büyüdü |
| [recovery_status.sql](recovery_status.sql) | Geri dönüş ya da standby sırasında: replay nerede, hedef ne, pause'da mı, sıradaki adım ne |

Ayrıntılar ve kolonların anlamı [README](../README.md#backup-and-restore)'de.

---

## 1. Hangi yedek neyi kurtarır?

| | `pg_dump` | `pg_basebackup` + WAL arşivi |
|---|---|---|
| Kapsam | Tek veritabanı. Roller ve tablespace'ler ayrıca `pg_dumpall --globals-only` ile alınır | Bütün cluster: bütün veritabanları, roller, ayarlar |
| Hangi ana dönülür | Yalnızca dump'ın başladığı an | Base backup'tan sonraki herhangi bir an |
| Tek tablo geri getirmek | Doğrudan (`pg_restore -t` / `-L`) | Önce ayrı bir instance'a geri dönüş, sonra `pg_dump` ([5.4](#54-tek-tabloyu-geri-getirmek)) |
| Başka major sürüme taşımak | Evet | Hayır, aynı major sürüm gerekir |
| Boyut (bu test) | 251 MB (zstd) | 353 MB (zstd) + arşivlenen WAL |

Production için ikisi birlikte: günlük PITR imkanı için base backup + WAL arşivi; tek tablo ve sürüm geçişi kolaylığı için `pg_dump`.

---

## 2. pg_dump

### 2.1 Format ve sıkıştırma

| Komut | Süre | Boyut |
|---|---|---|
| `pg_dump -f shop.sql` (plain) | 4,1 sn | 824 MB |
| `pg_dump \| gzip` | 24,8 sn | 264 MB |
| `-Fc` (varsayılan sıkıştırma: gzip) | 19,0 sn | 263 MB |
| `-Fc --compress=zstd` | 9,8 sn | 251 MB |
| `-Fc --compress=lz4` | 5,6 sn | 428 MB |
| `-Fc --compress=0` | 5,6 sn | 854 MB |
| `-Fd -j 1` | 21,3 sn | 263 MB |
| `-Fd -j 4` | 8,2 sn | 263 MB |
| `-Fd -j 4 --compress=zstd` | **4,5 sn** | **251 MB** |
| `-Fd -j 4 --compress=lz4` | 2,3 sn | 428 MB |

- **zstd varsayılandan hem hızlı hem küçük.** `--compress=zstd` ve `lz4`, `pg_dump` 16'dan itibaren var.
- **PG14'ün `pg_dump`'ı `--compress=zstd`'yi hata vermeden yok saydı** ve sıkıştırmasız dump aldı (`--compress=0` ile aynı boyut). Eski sürümde `--compress=0..9` (gzip seviyesi) kullanın.
- **`-j` (paralel) yalnızca directory formatında (`-Fd`) çalışır ve tablo başınadır.** Tek bir büyük tablonun ağırlıkta olduğu 1,5 GB'lık bir veritabanında `-j 4` süreyi yalnızca 3,5 sn'den 3,1 sn'ye indirdi.

```bash
pg_dump -d veritabanı -Fd -j 4 --compress=zstd -f /backup/veritabanı_$(date +%Y%m%d)
```

### 2.2 Dump sürerken production'da ne olur?

`pg_dump` dump ettiği her tabloda dump bitene kadar `ACCESS SHARE` kilit tutar ve tek bir snapshot kullanır. Testte 19 saniyelik bir dump sırasında:

| Dump başladıktan sonra | Sonuç |
|---|---|
| 3. saniyede `ALTER TABLE events4 ADD COLUMN` | Dump bitene kadar **19,7 sn** bekledi |
| 5. saniyede `events4`'ten PK ile tek satır `SELECT` | ALTER'ın arkasında kuyruğa girdi, **17,7 sn** bekledi |
| 5. saniyede başka tablodan aynı `SELECT` | 37 ms, etkilenmedi |
| Dump sırasında silinen 5.000 satır | `VACUUM` silemedi: `5000 are dead but not yet removable`. Dump bitince silindi |
| `SET lock_timeout = '2s'` ile aynı ALTER | 2 sn sonra `canceling statement due to lock timeout`; arkadaki SELECT 28 ms |

Dump saatinde DDL çalıştırmayın; deploy script'leri DDL'den önce `lock_timeout` ayarlasın. Uzun dump'lar VACUUM'u da bekletir (bkz. [space/bloat_reclaim_runbook.md](../space/bloat_reclaim_runbook.md#2-vacuum-ölü-satırları-neden-silemiyor)).

### 2.3 Roller ve veritabanı ayarları dump'ta yok

`pg_dump` yalnızca veritabanının içini alır. Rollerin hiç olmadığı boş bir sunucuya restore:

| Nasıl | Sonuç |
|---|---|
| Yalnızca dump'tan | 5 hata (`role "app_owner" does not exist`), exit code 1. Veri yüklendi ama tablonun sahibi `postgres` oldu, `GRANT`'lar kayboldu |
| `--no-owner --no-privileges` ile | Hatasız. Sahip ve yetkiler bilerek atlandı |
| Önce `pg_dumpall --globals-only` çıktısı, sonra dump | Sahip ve yetkiler doğru. Tek hata zararsız: `role "postgres" already exists` |

```bash
pg_dumpall --globals-only -f /backup/globals.sql
psql -d postgres -f /backup/globals.sql
```

- **`globals.sql` rollerin parola hash'lerini içerir** (`PASSWORD 'SCRAM-SHA-256$...'`). Dosyayı veri kadar koruyun.
- **`ALTER ROLE ... SET`** ayarları (örneğin `statement_timeout`) `globals.sql`'e girdi.
- **`ALTER DATABASE ... SET`** ayarları (örneğin `work_mem`) normal dump'tan gelmedi. Yalnızca `pg_dump -C` ile alınan dump `pg_restore -C -d postgres` ile açılınca geldi; bu yol veritabanını dump'taki adla oluşturur.

### 2.4 Superuser olmayan yedek kullanıcısı

`pg_read_all_data` rolü verilmiş bir kullanıcıyla:
- **Large object'li veritabanının dump'ı başarısız oldu:** `could not open large object 16469: ERROR: permission denied for large object 16469`. `pg_read_all_data` large object'leri kapsamıyor. Her large object için `GRANT SELECT ON LARGE OBJECT <oid> TO yedek_kullanıcısı;` verildikten sonra dump başarılı oldu.
- **`pg_dumpall --globals-only` parola hash'leriyle birlikte çalıştı.** `pg_read_all_data` `pg_authid` tablosunu da okuyabiliyor: bu rolü verdiğiniz kullanıcı bütün rollerin parola hash'lerini görür.

---

## 3. pg_restore

### 3.1 Paralel restore

Rollerin var olduğu sunucuda boş bir veritabanına:

| Komut | Süre |
|---|---|
| `psql -f shop.sql` (plain) | 15,9 sn |
| `pg_restore shop.dump` (`-Fc`) | 15,9 sn |
| `pg_restore -j 4 shop.dump` (`-Fc`) | 6,8 sn |
| `pg_restore dizin` (`-Fd`, zstd) | 19,7 sn |
| `pg_restore -j 4 dizin` (`-Fd`, zstd) | 6,5 sn |

- `-j` custom (`-Fc`) ve directory (`-Fd`) formatında çalışır; plain SQL dosyasında yoktur.
- `-j` ile `--single-transaction` birlikte kullanılamaz: `cannot specify both --single-transaction and multiple jobs`.
- Her restore'dan sonra satır sayıları, sequence'in son değeri, large object ve tablo sahibi kontrol edildi; hepsi doğruydu.

### 3.2 Tek tablo

| Komut | Sonuç |
|---|---|
| `pg_restore -t events1` | Tablo ve veri geldi; **primary key ve index'ler gelmedi** |
| `pg_restore -t orders` (tablo `sales` şemasında) | `schema "sales" does not exist`; `-n sales` eklemek de şemayı oluşturmadı. Önce `CREATE SCHEMA sales;` |
| `pg_restore -L liste.txt` | Tablo, veri, primary key ve index birlikte geldi |
| `pg_restore --data-only -t events1` (tabloda satır varken) | İlk duplicate'te `COPY` tamamen geri alındı; hiçbir satır eklenmedi |

Tablo, verisi ve index'leri için liste dosyası:

```bash
pg_restore -l shop.dump | grep -E " events1( |$)| events1_" > liste.txt
pg_restore -d hedef_db -L liste.txt shop.dump
```

**Silinen satırları production'daki tabloya geri eklemek.** Dump'ı doğrudan production tablosuna yüklemek yerine geçici bir veritabanına açın, sonra yalnızca eksik satırları ekleyin:

```bash
createdb scratch
pg_restore -d scratch -L liste.txt shop.dump
psql -d prod_db -c "CREATE TABLE events1_restored (LIKE events1)"
psql -d scratch -Xqc "\copy events1 to stdout" | psql -d prod_db -Xqc "\copy events1_restored from stdin"
psql -d prod_db -c "INSERT INTO events1 SELECT r.* FROM events1_restored r WHERE NOT EXISTS (SELECT 1 FROM events1 e WHERE e.id = r.id)"
psql -d prod_db -c "DROP TABLE events1_restored"
dropdb scratch
```

Testte 1.000 satırı kalmış tabloya 1.199.000 eksik satır bu yolla eklendi. Tabloyu `pg_dump -t` ile yeniden adlandırıp taşımak da çalıştı ama index adları production'dakilerle çakıştığı için hata verdi; `LIKE` + `\copy` temiz.

---

## 4. Fiziksel yedek: pg_basebackup ve WAL arşivi

### 4.1 Arşivleme

`postgresql.conf`:

```
archive_mode = on
archive_command = 'test ! -f /archive/%f && cp %p /archive/%f'
```

`archive_mode` değişikliği restart ister. `test ! -f` aynı adlı dosyanın üzerine yazılmasını engeller. `/archive` gerçek ortamda başka bir disk ya da sunucu olmalı.

### 4.2 Base backup

1,19 GB'lık cluster:

| Komut | Süre | Boyut |
|---|---|---|
| `pg_basebackup -D dizin -Fp -X stream -c fast` | 3,4 sn | 1.211 MB |
| `-Ft -z` (gzip, istemcide) | 37,5 sn | 357 MB |
| `-Ft --compress=server-zstd` | 10,9 sn | 353 MB |
| `-Ft --compress=server-lz4` | 2,2 sn | 534 MB |

`-X stream` yedek sürerken oluşan WAL'ı da yanına alır; yedek arşiv olmadan da kendi başına açılabilir. `-c fast` yedeği başlatmak için checkpoint'i hemen yaptırır.

**Doğrulama:** `pg_verifybackup` yedeği `backup_manifest` dosyasına göre kontrol eder.
- Plain yedek 0,4 sn'de doğrulandı. Bir dosyanın sonuna 8 bayt eklenince hatayı yakaladı: `"base/5/1259" has size 114696 on disk but size 114688 in the manifest`.
- **PG17'de tar formatındaki yedek doğrudan doğrulanamadı:** dosyaları "manifest'te yok" diye raporladı. Önce açıp sonra doğrulamak çalıştı:

```bash
mkdir /tmp/verify && cd /tmp/verify
tar --zstd -xf /backup/base/base.tar.zst
mkdir pg_wal && tar -xf /backup/base/pg_wal.tar -C pg_wal
cp /backup/base/backup_manifest .
pg_verifybackup /tmp/verify
```

### 4.3 Arşivleme bozulursa

Arşiv dizini yazılamaz yapıldı (`chmod 500`), ardından 2 milyon satır eklendi:
- Sunucu logu: `archive command failed with exit code 1`, birkaç denemeden sonra `archiving write-ahead log file "..." failed too many times, will try again later`.
- [archive_status.sql](archive_status.sql): `status = FAILING`, 26 dosya arşivlenmeyi bekliyor.
- Uygulama hiçbir hata görmedi. Arşivlenemeyen WAL dosyaları silinmeden `pg_wal`'da bekledi.
- Dizin düzeltildikten sonra arşivleyici hemen denemedi; yaklaşık **55 saniye** sonra 26 dosyayı arşivleyip `OK`'ye döndü.

`pg_stat_archiver.failed_count` birikimli bir sayaçtır: lab'da sunucu açılırken arşiv dizini henüz yokken bir kez başarısız olmuştu, sonra hep başarılıydı ama sayaç 1'de kaldı. Durumu son başarılı ve son başarısız arşivlemenin zamanı belirler; script öyle bakar.

### 4.4 Incremental backup (PostgreSQL 17)

`summarize_wal = on` olan sunucuda tam yedeğin manifest'ine göre yalnızca değişen blokları alır:

```bash
pg_basebackup -D /backup/full -c fast
pg_basebackup -D /backup/inc1 -c fast --incremental=/backup/full/backup_manifest
pg_combinebackup /backup/full /backup/inc1 -o /backup/combined
pg_verifybackup /backup/combined
```

| | Süre | Boyut |
|---|---|---|
| Tam yedek | 2,7 sn | 1.241 MB |
| Bir tablonun (236 MB) satırlarının %10'u güncellendikten sonra incremental | 2,2 sn | 279 MB |
| Hiçbir şey değişmeden ikinci incremental | 1,9 sn | 25 MB |
| `pg_combinebackup` | 2,4 sn | 1.260 MB |

Birleştirilen yedek `pg_verifybackup`'tan geçti, açıldı ve tam yedekten sonraki değişiklikler içindeydi.

- Incremental yedeği tek başına açmak: `FATAL: this is an incremental backup, not a data directory`.
- Zincirden birini atlamak (`full` + `inc2`, `inc1` olmadan): `pg_combinebackup: error: backup at "/backup/full1" starts at LSN 2/20000028, but expected 2/33000028`.
- Tam yedek + `inc1` + `inc2` birlikte birleşti ve doğrulandı. Geri dönerken tam yedek ve aradaki **bütün** incremental'ler gerekir; birini silmek zinciri koparır.

---

## 5. Belli bir ana geri dönüş (PITR)

Senaryo: base backup alındı, sonra:
1. `audit_log`'a 100 satır eklendi.
2. `SELECT pg_create_restore_point('before_cleanup');`
3. Saat not edildi (`T`).
4. **Kaza:** `DROP TABLE events2;`
5. `audit_log`'a 100 satır daha eklendi.

### 5.1 Adımlar

Geri dönüşü production'ın üstüne değil, **ayrı bir dizinde ve ayrı portta** yapın; doğru ana dönüldüğü görülmeden production'a dokunmayın.

```bash
cp -a /backup/base_plain /restore
chmod 700 /restore
cat >> /restore/postgresql.auto.conf <<'EOF'
restore_command = 'cp /archive/%f %p'
recovery_target_time = '2026-12-17 14:26:04.266678+00'
EOF
touch /restore/recovery.signal
pg_ctl -D /restore -o "-p 5433 -c archive_mode=off" -l /tmp/restore.log start
```

- `chmod 700`: aksi halde `data directory "/restore" has invalid permissions` ile açılmadı.
- `archive_mode=off`: geri dönülen kopya production'ın arşivine WAL yazmasın.
- Saati saat dilimiyle (`+00`) yazın.

Log:

```
starting point-in-time recovery to 2026-12-17 14:26:04.266678+00
consistent recovery state reached at 1/FB000120
recovery stopping before commit of transaction 1243, time 2026-12-17 14:26:05.301198+00
pausing at the end of recovery
```

`events2` yerindeydi, `audit_log`'da yalnızca ilk 100 satır vardı. [recovery_status.sql](recovery_status.sql) bu anda `replay = paused` ve sıradaki adımı gösterir.

### 5.2 Hedefi seçmek

| Hedef | Sonuç |
|---|---|
| `recovery_target_time` (kazadan önce) | Kazayı yapan transaction'ın commit'inden hemen önce durdu |
| `recovery_target_name = 'before_cleanup'` | Restore point'te durdu: `recovery stopping at restore point "before_cleanup"` |
| Arşivdeki son commit'ten **sonraki** bir zaman | **Açılmadı:** `FATAL: recovery ended before configured recovery target was reached` |
| Base backup'tan **önceki** bir zaman | **Hata vermedi.** Yedeğin tutarlı olduğu andan sonraki ilk commit'te durdu; yani yedeğin zamanına döndü, istenen zamana değil |

- **Riskli işten önce restore point oluşturun** (`SELECT pg_create_restore_point('ad');`); dakikası tahmin etmekten daha kesin.
- **"En son ana" dönmek için hedef vermeyin.** `recovery_target_time = now()` gibi bir değer, sonrasında commit olmadığı için `FATAL` ile bitti. Hedef verilmezse arşivdeki bütün WAL uygulanır.
- **Zaman base backup'tan önceyse daha eski bir base backup kullanın**; PostgreSQL bunu söylemez.
- `FATAL` ile kapanan bir geri dönüşü tekrar başlatırken log `database system was interrupted while in recovery` yazdı. Dizini silip base backup'tan baştan kopyalamak en temizi.

### 5.3 Geri dönüşü bitirmek

Varsayılan `recovery_target_action = 'pause'`: instance hedefte durur, salt okunur açılır. Veriyi kontrol edin, sonra:

```sql
SELECT pg_wal_replay_resume();
```

- Instance yazılabilir oldu, log `selected new timeline ID: 2` ve `archive recovery complete` yazdı, `00000002.history` dosyası oluştu, `recovery.signal` kendiliğinden silindi.
- `recovery_target_action = 'promote'` ile hedefe varınca beklemeden yazılabilir oldu.
- `postgresql.auto.conf`'taki `recovery_target_*` ayarları kaldı; `recovery.signal` olmadan yeniden başlatmada yok sayıldılar. Karışıklık olmasın diye silin.

### 5.4 Tek tabloyu geri getirmek

Fiziksel yedek tek tabloyu doğrudan geri vermez. Testte izlenen yol:
1. Yedeği ayrı bir instance'a kazadan önceki ana geri döndürmek (`recovery_target_name = 'before_cleanup'`, `recovery_target_action = 'promote'`).
2. Tabloyu oradan dump edip production'a yüklemek:

```bash
pg_dump -p 5433 -d shop -t events2 -Fc -f /tmp/events2.dump
pg_restore -p 5432 -d shop -j 2 /tmp/events2.dump
```

1,2 milyon satır, primary key ve index'iyle 6 saniyede geri geldi. Tablo production'da hâlâ duruyor ama satırları eksikse [3.2](#32-tek-tablo)'deki "eksik satırları ekleme" yolunu izleyin.

---

## 6. pg_dump_backup.sh

```bash
BACKUP_ROOT=/backup/pg_dump RETENTION_DAYS=7 JOBS=4 ./pg_dump_backup.sh
```

Her çalışma `BACKUP_ROOT/YYYYMMDD_HHMMSS/` altına şunları yazar:
- `globals.sql`.
- Her veritabanı için bir directory dump.
- `backup.log`.
- Hepsi başarılıysa boş bir `BACKUP_OK` dosyası.

| Denenen | Sonuç |
|---|---|
| Normal çalışma (adında boşluk olan veritabanı dahil) | Exit 0, `BACKUP_OK` |
| 10 günlük iki eski yedek, `RETENTION_DAYS=7` | İkisi de silindi |
| Sunucu kapalı / yanlış port | Exit 2, `ERROR cannot connect or list databases` |
| Large object okuma yetkisi olmayan kullanıcı | O veritabanı `ERROR`, exit 1, **eski yedekler silinmedi** |
| PG14 `pg_dump` ile `COMPRESS=zstd` | Exit 2: `pg_dump 14 accepts only COMPRESS=0..9` (yoksa sessizce sıkıştırmasız dump alınırdı) |
| Aynı saniyede ikinci çalışma | Exit 2, var olan dizine yazmadı |
| Yedek dizininde başka klasörler de var | Yalnızca adı `YYYYMMDD_HHMMSS` olan ve içinde `backup.log` bulunan eski dizinler silindi |
| Başka bir işletim sistemi kullanıcısı yedeği okumak istedi | İzin verilmedi |

Yedekleri yalnızca script'i çalıştıran kullanıcı okuyabilir (dizinler `700`, dosyalar `600`). Yedekleri başka bir kullanıcı taşıyorsa, örneğin bir yedekleme ajanı, ona okuma iznini ayrıca verin. Script'in eski sürümüyle alınmış yedeklerin izinleri değişmez.

Parolayı script'e yazmayın: yedek kullanıcısının ev dizinindeki `~/.pgpass` dosyasını (`chmod 600`) kullanın. Exit code'u izleyen bir zamanlayıcıdan (cron, systemd timer) çalıştırın; 0 dışındaki her değer kontrol gerektirir.

---

## 7. Geri dönüş tatbikatı

Hiç geri dönülmemiş yedek, yedek değildir. Düzenli olarak:

- [ ] Son base backup'ı `pg_verifybackup` ile doğrulayın (tar ise önce açın).
- [ ] [archive_status.sql](archive_status.sql) `OK` mi, `waiting_to_archive` küçük mü?
- [ ] Base backup + arşivden ayrı bir sunucuda dünkü bir saate geri dönün; log'da `recovery stopping` satırını ve verinin o saate uyduğunu görün.
- [ ] En son `pg_dump`'ı boş bir sunucuya önce `globals.sql`, sonra `pg_restore -j` ile açın; hata sayısı 0 mı, satır sayıları ve tablo sahipleri doğru mu?
- [ ] Bir tabloyu tek başına geri getirin ([3.2](#32-tek-tablo)).
- [ ] Ne kadar sürdüğünü not edin: gerçek bir kayıpta bu süre kesinti süresidir.
