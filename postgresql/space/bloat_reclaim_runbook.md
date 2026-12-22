# Bloat ve yer geri kazanma: VACUUM, VACUUM FULL, pg_repack, REINDEX

Silinen ve güncellenen satırların bıraktığı boşluğu (bloat) bulmak, ölçmek ve geri almak için yöntemler. Hangisinin ne kazandırdığı, ne kadar sürdüğü, ne kadar WAL ürettiği, ne kadar ek disk istediği ve neyi beklettiği.

Buradaki her rakam Docker'da PostgreSQL 17.12 üzerinde ölçüldü. pg_repack sürümü 1.5.3, blok boyutu 8 KB. Scriptler PostgreSQL 14'te de çalıştırıldı. Test verisi:
- **Sipariş tablosu:** 2 milyon satır (312 MB heap) ve 3 B-tree index (100 MB). Kilit testleri için 6 milyon satırlık kopyası kullanıldı: 937 MB heap, 300 MB index, satırların yarısı silinmiş.
- **Doküman tablosu:** 40.000 satır, her birinde ortalama 5,5 KB JSON benzeri metin. TOAST'ta pglz ile sıkıştırılmış 119 MB.

Her yöntem aynı verinin ayrı bir kopyası üzerinde denendi. Süreler bir dizüstü bilgisayardaki Docker'a ait; kendi sunucunuzda mutlak değerler farklı olur, yöntemler arasındaki oran yol gösterir.

---

## Scriptler

| Script | Ne gösterir |
|---|---|
| [table_bloat_estimate.sql](table_bloat_estimate.sql) | Tabloların istatistiklerden tahmin edilen bloat'ı. Extension gerekmez, veriyi okumaz |
| [index_bloat_estimate.sql](index_bloat_estimate.sql) | B-tree index'lerin istatistiklerden tahmin edilen bloat'ı |
| [bloat_measure.sql](bloat_measure.sql) | Tek bir tablonun heap, TOAST ve index'lerindeki boş alanın `pgstattuple` ile ölçümü |
| [vacuum_horizon_blockers.sql](vacuum_horizon_blockers.sql) | VACUUM'un ölü satırları silmesini engelleyen oturumlar, prepared transaction'lar, replication slot'lar ve standby'lar |
| [reclaim_leftovers.sql](reclaim_leftovers.sql) | Yarıda kalmış `REINDEX CONCURRENTLY`, `CREATE INDEX CONCURRENTLY` ve pg_repack'in bıraktıkları, düzeltme komutlarıyla |

Hepsi bağlı olunan veritabanında çalışır; psql'den ya da pgAdmin'den açıp çalıştırın. Ayarlar en üstteki `params` bölümündedir. Ayrıntılar ve kolonların anlamı [README](../README.md#bloat-and-space-reclaim)'de.

Repodaki ilgili diğer scriptler:
- [tuning/table_sizes.sql](../tuning/table_sizes.sql): en büyük tablolar.
- [tuning/vacuum_needed_tables.sql](../tuning/vacuum_needed_tables.sql): VACUUM / ANALYZE bekleyen tablolar.
- [tuning/index_building_process_query.sql](../tuning/index_building_process_query.sql): çalışan `REINDEX` / `CREATE INDEX`'in ilerlemesi.

---

## 1. Silmek yer açmaz

`DELETE` ve `UPDATE` eski satırı hemen silmez, "ölü" olarak bırakır. VACUUM ölü satırların yerini dosyanın **içinde** yeniden kullanılabilir yapar, dosyayı küçültmez. Tek istisna, dosyanın **sonundaki** tamamen boş sayfalardır.

2 milyon satırlık tabloda satırların %75'i, tabloya dağılmış şekilde silindi (`id % 4 <> 0`):

| Adım | Heap | Index'ler |
|---|---|---|
| Başlangıç | 312,5 MB | 99,8 MB |
| `DELETE` sonrası | 312,5 MB | 99,8 MB |
| `VACUUM` sonrası | 312,5 MB | 99,8 MB |
| 1 milyon yeni satır eklendikten sonra | 312,5 MB | 127,3 MB |

- VACUUM sonrası `pgstattuple` tablonun %22'sinin canlı veri, %74'ünün boş alan olduğunu gösterdi.
- Yeni satırlar bu boş alana yerleşti; heap bir bayt büyümedi.
- Index'ler ise büyüdü. Artan değerli kolonlardaki (`id`, `created`) yeni anahtarlar index'in sonuna eklenir; ortadaki yarı boş sayfalara giremez.

**Dosyanın sonu boşalırsa VACUUM keser.** Aynı tablonun ilk hali üzerinde bu kez **son** %25 silindi (`id > 1.500.000`; bu satırlar dosyanın sonundaydı). VACUUM şunu yazdı:

```
table "t2": truncated 40000 to 30000 pages
```

Heap 312,5 MB'tan 234,4 MB'a indi. Index dosyaları yine 99,8 MB kaldı: VACUUM boşalan 1.367 index sayfasını silinmiş olarak işaretledi, bu sayfalar ileride yeniden kullanılır ama dosya küçülmez.

| Ne yapılırsa | Disk geri gelir mi? |
|---|---|
| `VACUUM` | Yalnızca tablonun sonundaki boş sayfalar |
| `VACUUM FULL`, `CLUSTER`, pg_repack | Evet: tablo ve index'leri yeniden yazılır |
| `REINDEX` | Yalnızca index'ler |
| Partition'ı `DETACH` + `DROP` etmek | Evet, anında ([6.2](#62-silmek-yerine-partition-düşürmek)) |

---

## 2. VACUUM ölü satırları neden silemiyor?

Bir ölü satır, ona bakabilecek en eski transaction bitene kadar silinemez. Bu sınır **bütün veritabanı için tektir**: bir oturumun başka bir tabloyu okuyan açık transaction'ı da sizin tablonuzun temizlenmesini durdurur.

Testte bir oturum `REPEATABLE READ` transaction'ı içinde **t1**'i okurken **t2**'den 500.000 satır silindi. `VACUUM (VERBOSE) t2` hiçbir şey silemedi:

```
tuples: 0 removed, 2000000 remain, 500000 are dead but not yet removable
```

Transaction bitince bir sonraki VACUUM 500.000 satırı sildi ve tablonun sonunu kesti.

`are dead but not yet removable` sıfırdan büyükse bir şey temizliği tutuyordur. [vacuum_horizon_blockers.sql](vacuum_horizon_blockers.sql) neyin tuttuğunu gösterir. Her durum ayrı ayrı denendi:

| Açık olan | Ölü satırlar silindi mi? |
|---|---|
| Hiçbir şey | Evet |
| `READ COMMITTED`, sadece okumuş, `idle in transaction` | Evet |
| `READ COMMITTED`, bir satır güncellemiş, `idle in transaction` | **Hayır** |
| `REPEATABLE READ`, sadece okumuş, `idle in transaction` | **Hayır** |
| Prepared transaction (`PREPARE TRANSACTION`) | **Hayır** |
| `hot_standby_feedback = on` olan standby'da çalışan bir sorgu, tek bir `SELECT` bile | **Hayır** |
| `hot_standby_feedback = on` olan, boşta duran standby | Silmeden 1 saniye sonraki VACUUM'da hayır, 12 saniye sonrakinde evet |
| Standby kapalı ama fiziksel replication slot'u duruyor | **Hayır**: slot standby'ın son bildirdiği xmin'i saklıyor |
| Logical replication slot | Kullanıcı tablolarında evet; sistem kataloglarında (`pg_class` vb.) **hayır** |

- Sadece okuma yapmış `READ COMMITTED` oturum temizliği tutmadığı için script onu listelemez. Ama okuduğu tablolardaki kilitleri transaction bitene kadar tutar; testte pg_repack böyle bir oturumu sonlandırdı ([4.2](#42-pg_repack)). Uzun `idle in transaction` oturumları [misc/general_dbcheck.sql](../misc/general_dbcheck.sql) gösterir.
- Boşta duran standby'ın bildirdiği xmin birkaç saniye geride kalır. Hemen ardından çalışan VACUUM'da birkaç bin satırın "not yet removable" görünmesi bu yüzden normal olabilir.
- Logical slot oluşturmak (`pg_create_logical_replication_slot`) açık transaction'ların bitmesini bekler. Testte açık bir prepared transaction varken slot oluşturma, prepared transaction commit edilene kadar takıldı.

**Ne yapılır:**

| Kaynak | Çözüm |
|---|---|
| Oturum | Sahibine sorun; gerekirse `SELECT pg_terminate_backend(pid);` |
| Prepared transaction | `COMMIT PREPARED 'gid';` ya da `ROLLBACK PREPARED 'gid';`. Önce uygulamanın sahibine sorun |
| Kullanılmayan slot | `SELECT pg_drop_replication_slot('slot_adı');`. Önce o slot'u kullanan standby ya da aboneliğin gerçekten gerekmediğinden emin olun |
| Standby'daki uzun sorgu | Standby'da iptal edin ya da sorguyu primary'ye taşıyın |

**Önlemek için:** `idle_in_transaction_session_timeout`. Testte `3s` ile bir satır güncelleyip boşta bekleyen oturum 3 saniye sonra kapatıldı; sunucu logunda şu satır göründü:

```
FATAL:  terminating connection due to idle-in-transaction timeout
```

---

## 3. Ne kadar bloat var?

### 3.1 İstatistikten tahmin

[table_bloat_estimate.sql](table_bloat_estimate.sql) ve [index_bloat_estimate.sql](index_bloat_estimate.sql) yalnızca katalogları okur, tablo verisine dokunmaz. Satır sayısını (`reltuples`) ve kolon istatistiklerini (`pg_stats`) kullanarak "bu veri sıfırdan yazılsa kaç sayfa tutardı" hesaplar ve dosyanın gerçek boyutuyla karşılaştırır.

Tahmini doğrulamak için tablolar önce ölçüldü, sonra `VACUUM FULL` ile yeniden yazılıp gerçek "gereken" boyut alındı:

| Tablo | Boyut | Tahmini gereken | `VACUUM FULL` sonrası |
|---|---|---|---|
| %75'i silinmiş 2M satır | 312,5 MB | 75,1 MB | 75,1 MB |
| Sabit genişlikli kolonlar, %50'si rastgele silinmiş | 149,3 MB | 74,6 MB | 74,6 MB |
| fillfactor 80; NULL, numeric, jsonb kolonlar; güncellenmiş | 220,3 MB | 211,2 MB | 202,2 MB |
| Hiç silinmemiş 2M satır | 312,5 MB | 318,9 MB | 312,5 MB |

| Index | Boyut | Tahmini gereken | Yeniden yazılınca |
|---|---|---|---|
| Primary key, satırların %75'i silinmiş | 42,9 MB | 10,7 MB | 10,7 MB |
| Tarih kolonu, 3.000 farklı değer (deduplication) | 21,0 MB | 9,9 MB | 10,5 MB |
| İki kolon + `INCLUDE` | 71,3 MB | 38,6 MB | 38,7 MB |
| İfade index'i (`lower(g)`) | 10,8 MB | 8,2 MB | 7,9 MB |
| İki kolonlu, tekrar eden değerler (deduplication) | 14,0 MB | 19,7 MB | 14,0 MB |

Son satır tahminin zayıf yeri. PostgreSQL 13'ten beri B-tree tekrar eden değerleri tek seferde saklar (deduplication). Script farklı değer sayısını kolon istatistiklerinden hesaplar; çok kolonlu index'te kolonların birbirinden bağımsız olduğunu varsayar. Bu testte iki kolon birbirine bağlıydı, gerçek farklı değer sayısı tahminin dörtte biriydi ve tahmin fazla çıktı. Script bu index'leri `note` kolonunda işaretler; emin olmak için [3.2](#32-kesin-ölçüm-pgstattuple)'ye geçin.

Sınırlar:
- Tahmin ancak istatistikler tazeyse doğrudur. Testte 1 milyon satırlık tablonun %75'i silindi; `ANALYZE`'dan önce script **0 MB** bloat gösterdi, `ANALYZE`'dan sonra 118,7 MB. Toplu silmeden sonra, autovacuum da gelmediyse, önce `ANALYZE tablo_adı;` çalıştırın.
- Hiç analiz edilmemiş tabloda tahmin boş gelir, `note` kolonu sebebini yazar.
- TOAST tablosunun bloat'ı tahmin edilmez, yalnızca boyutu gösterilir.
- Index tahmini yalnızca B-tree içindir; GIN, GiST, BRIN listelenmez.

### 3.2 Kesin ölçüm: pgstattuple

[bloat_measure.sql](bloat_measure.sql) tek bir tabloyu, TOAST tablosunu ve B-tree index'lerini `pgstattuple` extension'ı ile sayfa sayfa ölçer:
- `exact = false` (varsayılan) heap için `pgstattuple_approx` kullanır. Visibility map'te "hepsi görünür" işaretli sayfaları okumaz, boş alanı free space map'ten alır. Toplu `DELETE`'ten sonra sayfaların işaretleri kalktığı için hepsini okur.
- `exact = true` heap'in tamamını okur.
- Index'ler her iki modda da tamamen okunur (`pgstatindex`).

`est_reclaim_mb` yeniden yazmanın ne kadar yer açacağının tahminidir:

| Ölçülen | `est_reclaim_mb` | Yeniden yazınca açılan |
|---|---|---|
| %75'i silinmiş ve VACUUM'lanmış tablo | 231,3 MB (approx) / 231,5 MB (exact) | 237,4 MB |
| Aynı tablo, kalan satırların yarısı daha silinmiş, VACUUM'lanmamış | 266,0 MB | 274,9 MB |
| İlk satırdaki tablonun primary key'i | 32,0 MB | 32,2 MB |

İlk ve son satırın gerçek değeri, aynı şekilde üretilip aynı satırları silinmiş bir kopyada `VACUUM FULL` ile ölçüldü.

Yetki:
- Extension'ı kurmak için superuser gerekir (`CREATE EXTENSION pgstattuple;`). Veritabanı sahibi olan normal kullanıcı "Must be superuser" hatası aldı.
- Fonksiyonları çalıştırmak için superuser ya da `pg_stat_scan_tables` rolü yeter; bu rolün tabloda `SELECT` yetkisi olmasına gerek yok. Rolü olmayan kullanıcı `permission denied for function pgstattuple_approx` aldı.

`exact = true` ve `pgstatindex` bütün dosyayı okur: büyük tablolarda yoğun I/O demektir, yoğun saatlerde çalıştırmayın.

---

## 4. Yöntemler

6 milyon satırlık, yarısı silinip VACUUM'lanmış tablo (937,5 MB heap, 300,7 MB index), her yöntem için ayrı kopya. İşlem başladıktan 1 saniye sonra üç ayrı oturumda primary key ile bir `SELECT`, bir `UPDATE` ve bir `INSERT` başlatıldı:

| Yöntem | Süre | SELECT / UPDATE / INSERT | Sonuç | Ek disk (tepe) | WAL |
|---|---|---|---|---|---|
| `VACUUM FULL` | 3,9 sn | Üçü de işlem bitene kadar bekledi (2,9 sn) | 478 + 150 MB | +628 MB | 607 MB |
| `CLUSTER ... USING pkey` | 4,1 sn | Üçü de bekledi (3,0 sn) | 478 + 150 MB | +629 MB | 607 MB |
| pg_repack | 4,6 sn | Beklemedi (26–35 ms) | 478 + 150 MB | +611 MB | 663 MB |
| `REINDEX TABLE` | 2,3 sn | Üçü de bekledi (1,3 sn) | Yalnızca index: 150 MB | +134 MB | 134 MB |
| `REINDEX TABLE CONCURRENTLY` | 4,2 sn | Beklemedi (29–30 ms) | Yalnızca index: 150 MB | +151 MB | 135 MB |

- **Ek disk:** veritabanı dizini 0,1 saniyede bir `du` ile ölçüldü. Yeni kopya yazılırken eskisi yerinde durur; tepe ihtiyaç yaklaşık **yeni kopyanın boyutu** kadardır. Başlamadan önce o kadar boş disk olduğundan emin olun.
- **WAL:** yeniden yazılan her bayt WAL'a da yazılır. Standby'lar bu WAL'ı almak zorundadır; WAL arşivi ve yedekler de büyür.
- **İstatistikler:** `VACUUM FULL` kolon istatistiklerini yenilemedi; pg_repack sonunda `ANALYZE` çalıştırdı.

### 4.1 `VACUUM FULL` ve `CLUSTER`

Tabloyu ve bütün index'lerini sıfırdan yazar, işlem boyunca `ACCESS EXCLUSIVE` kilit tutar: okuma dahil hiçbir şey çalışmaz. `CLUSTER` aynı işi yapar, ek olarak satırları verilen index'in sırasına dizer.

**Asıl tehlike kilit kuyruğu.** Testte bir oturum tabloyu okuyan transaction'ı 10 saniye açık tuttu. `VACUUM FULL` kilidi alamayıp beklemeye başladı. Ardından gelen, primary key ile tek satır okuyan basit bir `SELECT` **11,7 saniye** bekledi: sırada `VACUUM FULL`'un arkasına girdi. Production'da bu, uygulamanın tamamen durması demektir.

Çözüm `lock_timeout`:

```sql
SET lock_timeout = '2s';
VACUUM FULL tablo_adı;
```

Aynı senaryoda `VACUUM FULL` 2 saniye sonra `canceling statement due to lock timeout` hatasıyla vazgeçti; sıradaki `SELECT` yalnızca 1 saniye bekledi. Kilidi alamazsa sakin bir anda tekrar deneyin. `lock_timeout` her komutta çalışır; `CLUSTER`, `REINDEX` ve `ALTER TABLE` öncesinde de ayarlayın.

Dikkat:
- `VACUUM FULL` silinmiş veri yoksa yer kazandırmaz. Testte hiç silme yapılmamış doküman tablosunda TOAST 117,2 MB'tan 125,0 MB'a **büyüdü**.
- İşlem bitince `ANALYZE tablo_adı;` çalıştırın.

### 4.2 pg_repack

Tabloya bir trigger ve log tablosu ekler, veriyi yeni bir kopyaya aktarır, bu sırada gelen değişiklikleri log'dan uygular ve sonunda kopyalarla yer değiştirir. `ACCESS EXCLUSIVE` kilidi yalnızca başta ve sonda kısa süre tutar. pg_repack PostgreSQL'le gelmez: veritabanında extension'ı (`CREATE EXTENSION pg_repack;`, superuser) ve `pg_repack` istemci programı gerekir.

```bash
pg_repack -d veritabanı -t şema.tablo --no-kill-backend
pg_repack -d veritabanı -t şema.tablo --only-indexes
pg_repack -d veritabanı -t şema.tablo --order-by kolon
```

- `--only-indexes` yalnızca index'leri yeniden yazdı (50,6 → 25,4 MB), heap'e dokunmadı.
- `--order-by cust_id` sonrasında kolonun `pg_stats.correlation` değeri 1 oldu: satırlar diskte o sıraya dizildi.

**Bir şey yapmadan "başarılı" bitebilir.** İki durumda pg_repack yalnızca bir uyarı yazdı, tabloya dokunmadı ve **exit code 0** döndü:

| Durum | Çıktı |
|---|---|
| Tabloda primary key ya da NOT NULL unique index yok | `WARNING: relation "public.evn" must have a primary key or not-null unique keys` |
| Tabloda geçersiz (invalid) bir index var | `WARNING: Invalid index: CREATE UNIQUE INDEX ...` |

Script içinde çalıştırıyorsanız exit code'a değil çıktıya bakın; ikinci durumda önce [reclaim_leftovers.sql](reclaim_leftovers.sql) ile geçersiz index'i bulun.

**Kilidi alamayınca oturumları öldürür.** Tabloda başka bir oturumun kilidi varken pg_repack `--wait-timeout` kadar (varsayılan 60 sn, testte 5 sn) bekler; sonra:

| Engelleyen oturum | Ne oldu |
|---|---|
| Sorgusu çalışan oturum | 5 sn sonra sorgusu iptal edildi (`canceling conflicted backends`) |
| `idle in transaction` oturum | İptal işe yaramadı; yaklaşık 2 × `--wait-timeout` sonunda bağlantısı kapatıldı (`FATAL: terminating connection due to administrator command`) |
| `--no-kill-backend` ile | Kimseye dokunmadı, tabloyu atladı: `Skipping repack public.b3 due to timeout` |

Bekleme süresince tabloya gelen diğer `SELECT` 125 ms, `UPDATE` 700 ms bekledi; pg_repack kuyruğu uzun süre tıkamadı. Production'da uygulama oturumlarının sessizce öldürülmesini istemiyorsanız `--no-kill-backend` kullanın.

**Yarıda kesilirse.** pg_repack istemcisi işin ortasında öldürüldüğünde (`kill -9`) geride şunlar kaldı:
- Tabloda `repack_trigger` adlı trigger. Tabloya gelen her `INSERT` / `UPDATE` / `DELETE` `repack.log_<oid>` tablosuna da yazılmaya devam etti (testte 50 satır).
- Tabloyu yeniden repack etmek reddedildi: `the table "public.b1" already has a trigger called "repack_trigger"`.

Temizlik:

```sql
DROP EXTENSION pg_repack CASCADE;
CREATE EXTENSION pg_repack;
```

Bu komut trigger'ı ve log tablosunu sildi, sonraki pg_repack sorunsuz çalıştı. Veritabanındaki **bütün** pg_repack nesnelerini siler; o sırada başka bir pg_repack çalışmadığından emin olun.

### 4.3 `REINDEX` ve `REINDEX CONCURRENTLY`

Yalnızca index'leri yeniden yazar; heap'e dokunmaz.
- Düz `REINDEX` testte o tablodaki `SELECT`, `UPDATE` ve `INSERT`'i işlem süresince bekletti.
- `REINDEX ... CONCURRENTLY` hiçbirini bekletmedi.

```sql
SET lock_timeout = '2s';
REINDEX INDEX CONCURRENTLY şema.index_adı;
REINDEX TABLE CONCURRENTLY şema.tablo_adı;
```

**Başka tablodaki transaction'ları da bekler.** Bir oturum `REPEATABLE READ` ile **başka bir tabloyu** okurken `REINDEX TABLE CONCURRENTLY` 15 saniye, o transaction bitene kadar bekledi (`pg_stat_activity`'de `wait_event = virtualxid`). Uzun açık transaction'lar varken işlem beklenenden çok daha uzun sürebilir.

**Yarıda kesilirse.** 3 milyon satırlık tabloda işlem 1,5 saniye sonra iptal edildi; her index'in `_ccnew` adlı geçersiz kopyası kaldı:

| Kalan | Boyut | 300.000 insert'ten sonra |
|---|---|---|
| `<tablo>_pkey_ccnew` | 64 MB | 71 MB: `indisready = true`, her yazmada güncelleniyor |
| `<tablo>_cust_ix_ccnew` | 11 MB | 11 MB: güncellenmiyor |
| `<tablo>_created_ix_ccnew` | 0 | Boş kopya |
| `pg_toast.pg_toast_<oid>_index_ccnew` | 0 | TOAST tablosunun index kopyası |

Geçersiz index'ler hiçbir sorguda kullanılmaz ama yer kaplar, bazıları yazmaları da yavaşlatır. Hepsi `DROP INDEX CONCURRENTLY` ile silindi, TOAST'takiler dahil. [reclaim_leftovers.sql](reclaim_leftovers.sql) bunları ve hazır komutları listeler.

Başarısız bir `CREATE UNIQUE INDEX CONCURRENTLY` de (tekrar eden değer yüzünden) geride geçersiz bir index bıraktı.

`REINDEX TABLE CONCURRENTLY` geçersiz index'leri atlar: `WARNING: skipping reindex of invalid index`.

### 4.4 Hangisi?

| Durum | Yöntem |
|---|---|
| Yalnızca index'ler şişmiş | `REINDEX INDEX CONCURRENTLY` |
| Tablo şişmiş, bakım penceresi var, tablo küçük | `VACUUM FULL`, `lock_timeout` ile |
| Tablo şişmiş, kesinti yok | pg_repack (primary key şart), `--no-kill-backend` ile |
| Satırların fiziksel sırası da önemli | `CLUSTER` (kesintili) ya da `pg_repack --order-by` |
| Silinen veri hep belli bir tarih aralığı | Partition ([6.2](#62-silmek-yerine-partition-düşürmek)) |

---

## 5. TOAST: büyük text, jsonb, bytea değerler

Satır yaklaşık 2 KB'ı aşınca büyük değerler sıkıştırılır, gerekirse tablonun TOAST tablosunda parça parça saklanır. Bloat orada da birikir.

**Silmek ve VACUUM:** doküman tablosundaki satırların yarısı silindi:

| Adım | TOAST |
|---|---|
| Başlangıç | 119,0 MB |
| `DELETE` + `VACUUM` | 119,0 MB |
| `VACUUM FULL` | 63,4 MB |

### 5.1 pglz ve lz4

PostgreSQL 14'ten beri TOAST değerleri pglz (varsayılan) ya da lz4 ile sıkıştırılabilir. Aynı veri iki şekilde yüklendi:

| | pglz | lz4 |
|---|---|---|
| TOAST boyutu | 119 MB | 158 MB (+%33) |
| Veriyi üretip yazma | 6,0 sn | 3,6 sn |
| Tüm değerleri okuma (`sum(length(body))`) | 0,56 sn | 0,44–0,49 sn |

Bu veride **lz4 yer kazandırmadı, harcadı**; karşılığında yazma ve okuma hızlandı. Yer kazanmak için lz4'e geçmeyin. Hız için geçecekseniz kendi verinizin bir örneğiyle ölçün.

### 5.2 Sıkıştırma yöntemini değiştirmek

`ALTER TABLE ... ALTER COLUMN ... SET COMPRESSION lz4` yalnızca **yeni** yazılan değerleri etkiler. Mevcut değerler şunlardan sonra **pglz kaldı**:
- `VACUUM FULL`.
- pg_repack.
- `UPDATE tablo SET body = body`: değer değişmediği için yeniden yazılmadı.

Yalnızca değeri gerçekten değiştiren bir güncelleme (`SET body = body || ''`) lz4'e çevirdi. Bu her satırın yeni bir kopyasını oluşturur, ardından `VACUUM FULL` ya da pg_repack gerekir.

Hangi değer hangi yöntemle sıkıştırılmış:

```sql
SELECT pg_column_compression(body) AS method, count(*)
FROM tablo_adı
GROUP BY 1;
```

---

## 6. Önlemek

### 6.1 fillfactor ve HOT update

Bir `UPDATE` index'li hiçbir kolonu değiştirmiyorsa ve aynı sayfada yer varsa, PostgreSQL yeni satırı aynı sayfaya yazar ve index'lere dokunmaz (HOT update). `fillfactor` sayfaların insert'te ne kadar doldurulacağını belirler; kalan yer update'lere kalır.

1 milyon satırlık üç kopya; 10 turda her turda satırların %10'u güncellendi (index'siz kolonlar), autovacuum kapalı:

| fillfactor | Başlangıç | Sonra | HOT oranı |
|---|---|---|---|
| 100 (varsayılan) | 120,2 MB | 135,0 MB | %87,7 |
| 90 | 132,4 MB | 134,7 MB | %98,3 |
| 80 | 150,2 MB | 150,2 MB | %100 |

- fillfactor 90 daha büyük başladı ama 100'den daha küçük bitirdi.
- Index'li bir kolonu (`cust_id`) güncelleyen 100.000 update'in hiçbiri HOT olmadı.
- `ALTER TABLE ... SET (fillfactor = 80)` mevcut sayfalara dokunmadı (120,2 MB kaldı). Ayar ancak tablo yeniden yazılınca uygulandı: `VACUUM FULL` sonrası 150,2 MB.

HOT oranı [tuning/table_statistics_query.sql](../tuning/table_statistics_query.sql)'de görünür.

### 6.2 Silmek yerine partition düşürmek

3 milyon satır, aylık 3 partition. Bir ayın verisi iki yolla kaldırıldı:

| | Süre | WAL | Disk |
|---|---|---|---|
| Partition'sız tabloda `DELETE` (1 milyon satır) + `VACUUM` | 0,45 sn + 0,35 sn | 162,5 MB | Önce de sonra da 331,7 MB |
| `ALTER TABLE ... DETACH PARTITION` + `DROP TABLE` | 15 ms | 0,06 MB | 114,3 MB anında boşaldı |

Belli bir yaştan eski veriyi düzenli silen tablolar (log, olay, hareket) partition'a en uygun adaylardır. Mevcut bir tabloyu dönüştürmek için: [partitioning/partitioning_runbook.md](../partitioning/partitioning_runbook.md).

---

## 7. Sonrası

- [ ] `ANALYZE tablo_adı;` (`VACUUM FULL` sonrasında şart; pg_repack kendisi çalıştırır).
- [ ] [reclaim_leftovers.sql](reclaim_leftovers.sql) boş dönüyor mu? Yarıda kalan bir işlem geçersiz index ya da pg_repack trigger'ı bırakmış olabilir.
- [ ] Standby'lar yetişti mi? Yeniden yazma yaklaşık tablo boyutu kadar WAL üretir; [streaming_replication/replica_check.sql](../streaming_replication/replica_check.sql) ile gecikmeye bakın.
- [ ] Diskte beklenen yer açıldı mı (`df -h`)?
- [ ] Bloat geri gelecek mi? Aynı tablo hızla yeniden şişiyorsa sebebi [2](#2-vacuum-ölü-satırları-neden-silemiyor)'deki engelleyiciler, autovacuum ayarları ([tuning/vacuum_needed_tables.sql](../tuning/vacuum_needed_tables.sql)) ya da fillfactor'ın düşürülmesi gerekiyordur ([6.1](#61-fillfactor-ve-hot-update)).
