# SQL Server: Online Shrink ve Index Bakımı Runbook

Kesintisiz (online) şekilde bir veritabanını küçültmek ve ardından shrink'in yarattığı fragmentasyonu temizlemek için adım adım rehber.

Hedef sürüm: **SQL Server 2022**. Önceki sürümler için farklar ilgili bölümlerde not edilmiştir.

> Placeholder'lar: `<DB_NAME>`, `<DATA_FILE>` (mantıksal data dosyası adı), `<LOG_FILE>` (mantıksal log dosyası adı). Mantıksal adları Adım 1'deki sorgudan alın.

---

## Özet Kontrol Listesi

1. Full backup al.
2. Boş alanın hangi dosyada olduğunu tespit et (data mı, log mu?).
3. Log ise: doğrudan `SHRINKFILE`.
4. Data ise: önce `TRUNCATEONLY`, yetmezse kademeli shrink (mesai dışı).
5. Backup job'ı ile çakışmadığından emin ol.
6. Shrink sonrası index bakımı (edition'a göre REORGANIZE / ONLINE REBUILD).
7. Fragmentasyon kontrolü.
8. Şişen log dosyasını küçült.
9. Düzenli index bakım job'ının açık olduğunu doğrula.

---

## 1. Ön Kontroller

### Dosya bazında boş alan

Database Properties'teki "Space Available" data + log toplamıdır; yöntem hangi dosyada boşluk olduğuna göre değişir.

```sql
USE <DB_NAME>;
SELECT name, type_desc,
       size/128.0                                   AS SizeMB,
       FILEPROPERTY(name,'SpaceUsed')/128.0         AS UsedMB,
       (size - FILEPROPERTY(name,'SpaceUsed'))/128.0 AS FreeMB
FROM sys.database_files;

SELECT recovery_model_desc, log_reuse_wait_desc
FROM sys.databases WHERE name = '<DB_NAME>';
```

- Recovery model **FULL** ve log backup alınmıyorsa log sürekli şişer; asıl çözüm log backup planıdır.
- `log_reuse_wait_desc` = `ACTIVE_TRANSACTION` yoğun yazan uygulamalarda (ör. SCCM) geçici olarak normaldir.

### Edition

```sql
SELECT SERVERPROPERTY('Edition') AS Edition,
       SERVERPROPERTY('ProductVersion') AS Version;
```

- `ONLINE = ON` index rebuild ve `RESUMABLE` yalnızca **Enterprise / Developer**'da (ve Azure SQL Database / Managed Instance'ta) vardır.
- Standard'da online seçenek: **REORGANIZE**.

### Sürüm notu

SQL Server **16.x = 2022**, 15.x = 2019, 14.x = 2017, 13.x = 2016. Compatibility level 160 = 2022.

---

## 2. Log Dosyasında Boşluk Varsa

Hızlıdır, saniyeler sürer:

```sql
USE <DB_NAME>;
CHECKPOINT;
DBCC SHRINKFILE (N'<LOG_FILE>', 1024);  -- hedef MB
```

Recovery model **FULL** ise önce log yedeği alın; `CHECKPOINT` tek başına log'u boşaltmaz. Belirli bir boyutun altına inmiyorsa → bkz. [Bölüm 7](#7-log-dosyası-küçülmüyorsa-vlf-sorunu).

---

## 3. Data Dosyasında Boşluk Varsa

### 3.1 Önce TRUNCATEONLY

Sayfa taşımaz, sadece dosya sonundaki boşluğu bırakır. Anlıktır, yük oluşturmaz.

```sql
DBCC SHRINKFILE (N'<DATA_FILE>', TRUNCATEONLY);
```

Dosyanın sonunda kullanılan sayfa varsa **hiç küçülmeyebilir**. Sonuç satırındaki `CurrentSize` değişmediyse normal shrink gerekir.

### 3.2 Hedef boyutu belirle

```
Hedef = UsedMB + %30–40 pay
```

Pay şu nedenlerle gerekli:

- Index bakımı sırasında ek alan ihtiyacı
- Uygulamanın doğal büyümesi (aksi halde dosya hemen tekrar büyür)

**Rebuild için yeterli mi?** Rebuild, index'in yeni kopyasını eskisini silmeden yazar. Yani dosyada en büyük index kadar boş yer olmalıdır. Yoksa az önce küçülttüğünüz dosya yeniden büyür. Testte veritabanının neredeyse tamamı tek bir tabloydu; %30 pay yetmedi ve 893 MB'a küçültülen dosya rebuild sırasında 957 MB'a çıktı.

En büyük index'leri şöyle bulun:

```sql
USE <DB_NAME>;
SELECT TOP (5) OBJECT_NAME(ps.object_id) AS TableName, i.name AS IndexName, ps.partition_number,
       ps.used_page_count / 128 AS UsedMB
FROM sys.dm_db_partition_stats ps
JOIN sys.indexes i ON i.object_id = ps.object_id AND i.index_id = ps.index_id
ORDER BY ps.used_page_count DESC;
```

En büyüğü `UsedMB`'nin %30'undan fazlaysa hedefi şöyle hesaplayın: `UsedMB + en büyük index + %10`. Standard edition'da script yalnızca REORGANIZE yapar; bu ek yere gerek yoktur.

### 3.3 Kademeli shrink (mesai dışı)

[shrink_file_in_steps.sql](shrink_file_in_steps.sql) dosyayı adım adım küçültür. Hedef veritabanına bağlanıp (`USE <DB_NAME>`) en üstteki ayarları doldurun:

| Ayar | Anlamı |
|---|---|
| `@FileName` | Mantıksal dosya adı (Adım 1'deki sorgudan) |
| `@FinalMB` | Nihai hedef (MB), bkz. 3.2 |
| `@StepMB` | Her `SHRINKFILE` çağrısında küçültülecek miktar (MB) |
| `@UseLowPriority` | `1`: SQL Server 2022+ ve Azure'da `WAIT_AT_LOW_PRIORITY (ABORT_AFTER_WAIT = SELF)` eklenir; eski sürümlerde kendiliğinden kapalıdır |

Script her adımdan sonra dosyanın **gerçek** boyutunu yazar (`Step 3: 224 MB -> 215 MB`). Bir adımda dosya küçülmezse durur: ya kullanılan alanın altına inilemiyordur ya da shrink kilit beklerken vazgeçmiştir. Hedef kullanılan alanın altındaysa en başta uyarır. Dosya adı yanlışsa veritabanındaki mantıksal adları listeler.

**`WAIT_AT_LOW_PRIORITY` neyi kapsar, neyi kapsamaz:**

- Kapsadığı: shrink'in başlarken istediği şema kilidi (Sch-M). Uzun süren bir sorgu yüzünden bu kilidi 1 dakika içinde alamazsa shrink **hata vermeden** vazgeçer ve beklerken diğer sorguları bloklamaz. Script bunu "No progress" olarak görür ve durur.
- Kapsamadığı: sayfa taşırken alınan kilitler. Taşınacak sayfada başka bir transaction kilit tutuyorsa shrink normal şekilde bekler; 1 dakikada iptal **olmaz**. Testte açık bir `UPDATE` transaction'ı yüzünden 75 saniye `LCK_M_BU` beklemesinde kaldı ve transaction bitene kadar bekledi. Bu sırada shrink'in elindeki kilitler de başka sorguları bekletebilir.
- Bu yüzden shrink'i yine mesai dışında çalıştırın ve 3.4'teki sorguyla `blocking_session_id`'yi izleyin. Uzun bekleme olursa shrink'i durdurmak güvenlidir (bkz. 3.6).

İlk adım beklenenden uzun sürebilir (dosya sonunda yoğun veri varsa). Sonraki adımlar genelde hızlanır.

### 3.4 İzleme

Ayrı bir pencereden, birkaç dakika arayla:

```sql
SELECT session_id, command, start_time,
       DATEDIFF(MINUTE, start_time, GETDATE()) AS elapsed_min,
       percent_complete, reads, writes,
       wait_type, blocking_session_id
FROM sys.dm_exec_requests
WHERE command LIKE 'Dbcc%';
```

| Alan | Anlamı |
|---|---|
| `DbccFilesCompact` | Sayfa taşıma aşaması (asıl iş) |
| `percent_complete` | **O anki tek SHRINKFILE çağrısının** yüzdesi, döngünün tamamı değil |
| `PAGEIOLATCH_SH` | Diskten sayfa okuma beklemesi; shrink için normal |
| `LCK_M_BU`, `LCK_M_X`, `LCK_M_S` … | Shrink başka bir oturumun kilidini bekliyor; `blocking_session_id` kim olduğunu gösterir. `WAIT_AT_LOW_PRIORITY` bu beklemeyi kesmez |
| `blocking_session_id = 0` | Bloklanma yok (en önemli gösterge) |
| `estimated_completion_time` | Shrink için güvenilir değil |

`percent_complete`, `reads`, `writes` artıyorsa işlem sağlıklıdır. 15–20 dakika hiç değişmiyorsa incele.

### 3.5 Kilit davranışı

- Veritabanı **kilitlenmez**; kullanıcılar çalışmaya devam eder.
- Shrink sayfa/obje bazında kısa süreli kilitler alır ve başlarken Sch-M kilidi ister. `WAIT_AT_LOW_PRIORITY` yalnızca bu başlangıç kilidini kapsar; sayfa taşırken oluşan kilit beklemelerini kapsamaz (bkz. 3.3).
- Yoğun disk I/O yapar → uygulama yavaşlayabilir. Bu yüzden mesai dışında çalıştırın.
- **Database backup ile aynı anda çalışamaz.** Backup job zamanlamasını kontrol edin.

### 3.6 Durdurmak

- SSMS'te **Cancel** veya başka pencereden `KILL <session_id>;`
- Yapılan iş **kaybolmaz** (sayfalar küçük, ayrı transaction'larla taşınır). Rollback saniyeler sürer.
- Adım ortasında kesilirse dosya boyutu hemen düşmeyebilir. Şununla boşalan kuyruğu bırakın:

```sql
DBCC SHRINKFILE (N'<DATA_FILE>', TRUNCATEONLY);
```

- Sonraki pencerede aynı script kaldığı yerden devam eder.

---

## 4. Shrink Sonrası Neden Index Bakımı Şart?

Shrink dosyanın **sonundan** başlar ve her sayfayı dosyanın **başındaki ilk boş yere** koyar. Index sayfalarının sırası tamamen **tersine döner**. Sonuç: büyük index'lerde fragmentasyon %90–100.

Bu nedenle shrink'ten sonra index bakımı yapılmazsa sorgu performansı (özellikle taramalar ve read-ahead) düşer.

---

## 5. Index Bakım Scripti (Edition'a Duyarlı)

| Edition | ≥ %30 fragmentasyon | %5–30 fragmentasyon |
|---|---|---|
| Enterprise / Developer | ONLINE + RESUMABLE REBUILD | REORGANIZE |
| Standard | REORGANIZE | REORGANIZE |

Script: [index_maintenance_after_shrink.sql](index_maintenance_after_shrink.sql). Hedef veritabanına bağlanıp (`USE <DB_NAME>`) çalıştırın. Ayarlar en üstte: `@MinPageCount` (1000), `@ReorganizePercent` (5), `@RebuildPercent` (30), `@MaxDop` (2), `@UpdateStatistics` (1). Ayrıntılar: [README](../README.md#index_maintenance_after_shrinksql).

- 1000 sayfadan küçük index'ler atlanır.
- Büyükten küçüğe işler (en ağır iş başta biter, ilerleme net görünür).
- Her index ayrı TRY/CATCH; biri hata verirse diğerleri devam eder.
- Online rebuild başlarken kilit için 1 dakikadan fazla beklerse kendini iptal eder (`WAIT_AT_LOW_PRIORITY`).
- Bu 1 dakikalık sınır rebuild'in **ortasını** kapsamaz. Uzun süre açık kalan bir transaction bir satırı kilitli tutuyorsa rebuild onu bekler. Testte 105 saniye bekledi, vazgeçmedi ve transaction bitince tamamlandı. Bu sırada diğer oturumlar beklemedi.
- Partition'lı index'lerde her partition ayrı değerlendirilir ve yalnızca dağınık olan partition işlenir.
- `text`, `ntext` veya `image` kolonu içeren index online rebuild edilemez; script bunun yerine REORGANIZE yapar.
- `RESUMABLE` desteklenmeyen index'ler (key'inde computed veya `rowversion` kolon olanlar) resumable olmadan online rebuild edilir. Başka bir resumable kısıtına takılan index'te de aynı şekilde tekrar denenir.
- Enterprise'ta `ALLOW_PAGE_LOCKS = OFF` olan index'ler REORGANIZE edilemediği için eşikten bağımsız online rebuild edilir; Standard'da atlanır. Bu index'lerde `MAXDOP` her zaman 1'dir: testte paralel rebuild'den sonra index hâlâ %33–55 dağınıktı, `MAXDOP = 1` ile %0 oldu.
- Sonunda REORGANIZE edilen index'lerin ve tek partition'ı rebuild edilen index'lerin istatistikleri güncellenir. Bütün index'in REBUILD'i istatistiği zaten günceller, bu ikisi güncellemez. Eski sürümdeki `sp_updatestats` bütün veritabanını dolaşıyordu.

### Script çıktısını okumak

| Satır | Anlam |
|---|---|
| `(n/toplam) REBUILD OK` / `REORGANIZE OK` | Başarılı |
| `REBUILD (not resumable) OK` | Resumable desteklenmediği için normal online rebuild yapıldı |
| `REORGANIZE (online rebuild not possible) OK` | Index'te `text`, `ntext` veya `image` kolonu var; online rebuild yerine REORGANIZE yapıldı |
| `... partition 3` | Partition'lı index'in yalnızca o partition'ı işlendi |
| `SKIPPED (ALLOW_PAGE_LOCKS = OFF ...)` | Standard edition: REORGANIZE yapılamaz, online rebuild de yok (bazı uygulamalarda normal) |
| `ERROR` | İncelenmeli; hata mesajı satırın sonunda. Tek başına tekrar çalıştırılabilir |
| `statistics OK` | REORGANIZE edilen ya da tek partition'ı rebuild edilen index'in istatistiği güncellendi |
| `Done.` | Tamamlandı |

Mesajlar `[1/5]` yerine `(1/5)` ile başlar: `sqlcmd` (ve Agent job çıktısı) mesajın başındaki köşeli parantezleri ODBC öneki sanıp siler.

### Durdurmak

- **REORGANIZE:** Cancel yeterli, yapılan iş korunur. Tekrar çalıştırıldığında zaten düzelen index'ler listeye girmez.
- **RESUMABLE REBUILD:** Cancel/KILL edilince **paused** durumda kalır ve kaynak tutar. Açık bırakmayın:

```sql
SELECT OBJECT_NAME(object_id) AS TableName, name, state_desc, percent_complete
FROM sys.index_resumable_operations;

-- devam:   ALTER INDEX [idx] ON [schema].[table] RESUME;
-- vazgeç:  ALTER INDEX [idx] ON [schema].[table] ABORT;
```

---

## 6. Sonuç Kontrolü

```sql
SELECT OBJECT_NAME(ps.object_id, DB_ID('<DB_NAME>')) AS TableName, i.name AS IndexName,
       CAST(ps.avg_fragmentation_in_percent AS DECIMAL(5,1)) AS Frag, ps.page_count
FROM sys.dm_db_index_physical_stats(DB_ID('<DB_NAME>'), NULL, NULL, NULL, 'LIMITED') ps
JOIN <DB_NAME>.sys.indexes i ON i.object_id = ps.object_id AND i.index_id = ps.index_id
WHERE ps.index_id > 0 AND ps.page_count >= 1000 AND ps.avg_fragmentation_in_percent >= 10
ORDER BY ps.avg_fragmentation_in_percent DESC;
```

Boş sonuç veya yalnızca birkaç satır %10–20 aralığında → iş tamam.

### REORGANIZE üstüne REBUILD gerekir mi?

Genelde **hayır**. Fragmentasyon zaten düşükse rebuild'in ek faydası (üst index seviyeleri, tam fill factor, FULLSCAN istatistik) çok küçüktür. Standard edition'da rebuild **offline** çalışır ve dosyaları yeniden büyütür.

Belirli sorgular yavaşsa, online alternatif:

```sql
UPDATE STATISTICS [schema].[table] WITH FULLSCAN;
```

---

## 7. Log Dosyası Küçülmüyorsa (VLF Sorunu)

Shrink ve REORGANIZE, SIMPLE recovery'de bile **tamamen loglanır**; log dosyası büyür. İçerisi checkpoint sonrası boşalır ama dosya kendiliğinden küçülmez.

Log dosyası **yalnızca sondan** küçülebilir ve **son aktif VLF**'nin gerisine inemez. `UsedMB` düşük olduğu halde shrink belli bir boyutta takılıyorsa sebep budur.

```sql
SELECT vlf_begin_offset/1048576 AS start_mb, vlf_size_mb, vlf_active
FROM sys.dm_db_log_info(DB_ID('<DB_NAME>'))
ORDER BY vlf_begin_offset;
```

Sonlarda `vlf_active = 1` varsa aktif kısmın ilerleyip dosya başına dönmesi gerekir. Bunu neyin sağladığı recovery modele bağlıdır.

**SIMPLE:** birkaç dakika arayla tekrarlayın:

```sql
USE <DB_NAME>;
CHECKPOINT;
DBCC SHRINKFILE (N'<LOG_FILE>', 1024);
```

**FULL veya BULK_LOGGED:** log'u yalnızca **log yedeği** boşaltır. Bu durumda `log_reuse_wait_desc` = `LOG_BACKUP` görürsünüz. Normal log yedeği job'ınızı çalıştırın, ardından `SHRINKFILE`'ı tekrarlayın; gerekirse ikisini bir kez daha yapın. Testte 328 MB'lık log dosyası, 64 MB hedefle:

| Yapılan | Sonuç |
|---|---|
| 3 kez `CHECKPOINT` + `SHRINKFILE` | 296 MB |
| 2 kez log yedeği + `SHRINKFILE` | 72 MB |

> Log yedeğini elle alıyorsanız dosyayı saklayın. O da yedek zincirinin parçasıdır; silinirse sonraki log yedekleriyle geri dönülemez.

Hâlâ inmiyorsa uzun süre açık kalan transaction'ı kontrol edin:

```sql
DBCC OPENTRAN ('<DB_NAME>');
```

> Log'un büyük kalması zararsızdır. Disk sıkıntısı yoksa dokunmamak da geçerli bir tercihtir.

---

## 8. Kalıcı Bakım

- Düzenli index bakım job'ı kurun (ör. haftalık): Ola Hallengren `IndexOptimize` veya uygulamanın kendi bakım görevi (SCCM için: *Site Maintenance → Rebuild Indexes*).
- Autogrowth'u yüzde yerine sabit MB yapın (data: 512 MB–1 GB, log: 512 MB).
- Shrink'i rutin bir işlem haline getirmeyin; yalnızca kalıcı büyük veri silme gibi tek seferlik durumlarda kullanın.

---

## Referans Ölçümler (bir örnek çalıştırma)

SQL Server 2022 Standard, sanal sunucu, SIMPLE recovery:

| İşlem | Değer |
|---|---|
| Data dosyası | ~42 GB → 8 GB (kullanılan ~5.7 GB) |
| Kademeli shrink (4 GB adım) | İlk adım uzun, sonraki adımlar ~3 dk |
| Shrink sonrası fragmentasyon | Büyük index'lerde %50–100 |
| REORGANIZE (59 index) | En büyük index (~32K sayfa) ~26 sn; toplam yaklaşık 10–15 dk |
| Log dosyası büyümesi | ~1 GB → ~4 GB |
