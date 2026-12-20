# SQL Server'dan PostgreSQL'e geçiş: tds_fdw ile uçtan uca

Bir SQL Server 2022 veritabanının tablolarıyla, verisiyle, T-SQL koduyla ve Agent job'larıyla PostgreSQL 17'ye taşınması. Türkçe collation'ın (`Turkish_CI_AS`) PostgreSQL'de nasıl karşılandığı, veri yolunda sessizce kaybolan değerler, T-SQL'den PL/pgSQL'e çevirinin kalıpları ve taşınan verinin nasıl doğrulandığı.

Buradaki her rakam ve her bulgu lab'da ölçüldü:

| | |
|---|---|
| Kaynak | SQL Server 2022 CU27 (16.0.4315.2) Developer, Linux container, `Turkish_CI_AS`; karşılaştırma için `SQL_Latin1_General_CP1_CI_AS` ile küçük ikinci bir veritabanı |
| Hedef | PostgreSQL 17.12, Docker, ICU `tr-TR` |
| Araç | tds_fdw 2.0.6 (FreeTDS 1.3.17), pg_cron 1.6.8; pgloader 3.6.10 değerlendirildi, kullanılmadı ([1.2](#12-pgloader-denemesi)) |
| Veritabanı | `ExcoShop`: 21 tablo, 11 milyon satır, 1,5 GB; 10 procedure, 7 function, 4 trigger, 7 view (1'i indexed view), 2 Agent job |
| Makine | Dizüstü, Docker Desktop, 16 CPU, 32 GB; iki container aynı Docker ağında |

Kaynak bilerek zorlayıcı kuruldu: `money`/`smallmoney`, `datetime`/`datetime2(7)`/`smalldatetime`/`datetimeoffset`/`time(7)`, `hierarchyid`, `sql_variant`, `xml`, `text`/`ntext`/`image`, `rowversion`, `uniqueidentifier` + `NEWSEQUENTIALID()`, computed (kalıcı ve kalıcı olmayan) kolonlar, aylık partition, columnstore, filtered ve `INCLUDE`'lu index'ler, temporal tablo, indexed view, `INSTEAD OF` trigger, table-valued parameter, `OUTPUT` parametresi, iki sonuç seti dönen procedure, `MERGE`, cursor, `THROW`/`RAISERROR`, `FOR JSON`, `FORMAT(..., 'tr-TR')`; Türkçe metin, emoji ve uç değerler (0001 ve 9999 yılları, `money` sınırları, 7 haneli kesirli saniyeler).

Sonuç:

| | |
|---|---|
| Hedefin sıfırdan kurulması (`migrate.sh`) | 31 sn (veri 17 sn) |
| Veri profili | 575 metrik eşit, 1 metrik yakın (float toplamı), 0 fark |
| Fonksiyonel testler | 52 kontrolün 52'si iki tarafta aynı sonucu verdi |
| SQL davranış farkı testleri | 30 kalıbın 25'i farklı davranıyor ([7.4](#74-sql-davranış-farkları)) |

---

## Dosyalar

| Klasör / dosya | Ne |
|---|---|
| [source/](source/) | Lab'daki kaynak: veritabanları, tablolar, veri üretimi, T-SQL kodu, view ve job'lar, collation tabloları, örnek iş yükü; [source/run_source.sh](source/run_source.sh) hepsini sırayla çalıştırır ([9](#9-kaynak-labı-kurmak)) |
| [assessment/sqlserver_inventory.sql](assessment/sqlserver_inventory.sql) | Kaynak envanteri: collation, nesne sayıları, veri türleri, PostgreSQL'de özel ilgi isteyen özellikler, kod boyutu, en büyük tablolar |
| [pgloader/Dockerfile](pgloader/Dockerfile) | pgloader denemesinde kullanılan imaj (upstream pgloader + sqlcmd + psql) |
| [target/](target/) | Hedef PostgreSQL: ortam, şema, kısıtlar ve index'ler, FK'ler, çevrilmiş kod, view'lar, yetkiler, yükleme sonrası, job'lar |
| [data/tables/](data/tables/) | Tablo başına bir veri yükleme scripti (tds_fdw foreign table + `INSERT ... SELECT`) |
| [migrate.sh](migrate.sh) | Hedefin tamamını sırayla kuran script ([4](#4-geçişi-çalıştırmak)) |
| [validation/](validation/) | Veri profili karşılaştırması, fonksiyonel testler, SQL davranış farkı testleri, collation karşılaştırması, sorgu süreleri |

Scriptler yorum satırı içermez; açıklamalar bu dosyadadır. Parolalar hiçbir dosyada yoktur: sqlcmd scriptleri `-v`, psql scriptleri `-v` değişkeni, shell scriptleri ortam değişkeni alır.

---

## 1. Değerlendirme

### 1.1 Envanter

```bash
sqlcmd -C -S sqlhost -U sa -d ExcoShop -I -f 65001 -W -i assessment/sqlserver_inventory.sql
```

Bölümler:
- veritabanının collation'ı,
- nesne türlerine göre sayılar,
- kolonlarda kullanılan veri türleri,
- PostgreSQL'de karşılığı olmayan ya da elle ele alınması gereken özellikler: partition, columnstore, computed kolon, temporal tablo, indexed view, `INSTEAD OF` trigger, TVP, `OUTPUT` parametresi, T-SQL fonksiyonlu default'lar, `@@ROWCOUNT`/`@@TRANCOUNT`, cursor, `MERGE`, `FOR JSON`, `FORMAT()`, `TOP`, `XACT_ABORT`, Agent job'ları,
- kod boyutu (nesne türüne göre satır),
- en büyük tablolar.

Bu kaynakta 37 özellik satırı çıktı; aşağıdaki bölümlerin hepsi o listeden geliyor. Kod boyutu: procedure 233, view 76, trigger 74, function 83 satır.

### 1.2 pgloader denemesi

pgloader SQL Server'dan doğrudan şema + veri taşıyabilen tek açık kaynak araç. Bu kaynakta denendi ve veri yolu olarak kullanılmadı:

- Debian trixie paketi (pgloader 3.6.10, SBCL 2.5.2) SQL Server kaynağında ilk tablolarda çöktü (`is not of type VECTOR`, `Max connections reached TDS_MAX_CONN`). Upstream imaj (`ghcr.io/dimitri/pgloader`, SBCL 2.2.9) çalıştı; [pgloader/Dockerfile](pgloader/Dockerfile) bu imaja sqlcmd ve psql ekler.
- Sequence'leri yanlış okudu: `MINVALUE (0) must be less than MAXVALUE (-1)`. `ALTER SCHEMA 'Sales' RENAME TO 'sales'` sequence'lere uygulanmadı: `schema "Sales" does not exist`.
- T-SQL fonksiyonlu default'ları olduğu gibi kopyaladı: `function suser_sname() does not exist`, `function sysdatetime() does not exist`. Her biri için `CAST column ... drop default` yazmak gerekti.
- `sql_variant` desteklenmiyor: `not supported type SYB-VARIANT`, ardından `Unhandled memory fault` ve `%dbcancel fail`. O tabloyu `EXCLUDING TABLE NAMES LIKE 'LegacyNote' IN SCHEMA 'dbo'` ile dışarıda bırakmak bu kez `There is no applicable method for the generic function ... FIND-TABLE (NIL "Customer")` ile düştü.
- Sequence'ler kaldırılmış bir kopyada (sql_variant'sız tablolarla) çalıştığında varsayılan tür eşlemesi:

| SQL Server | pgloader'ın oluşturduğu | Sorun |
|---|---|---|
| `CustomerId` | `customerid` | (bu lab'da istenen de buydu) |
| `varchar(n)`, `char(n)` | `text` | uzunluk sınırı kayboluyor |
| `decimal(p,s)`, `money` | `numeric` | ölçek kayboluyor; `money` 12.3456 → 12.35 olarak geldi |
| `datetime`, `datetime2`, `smalldatetime` | `timestamptz` | saat dilimsiz değer sunucunun saat dilimiyle yorumlanıyor |
| `bit` | `boolean` | doğru |
| `hierarchyid`, `rowversion` | `bytea` | `hierarchyid` ikili biçimiyle geliyor, okunamaz |
| computed kolon | düz kolon | ifade kayboluyor |
| `int IDENTITY` | `int` | identity kayboluyor |
| `DEFAULT getdate()` | `CURRENT_TIMESTAMP` | doğru |

Bu yüzden şema elle yazıldı ([target/01_schema.sql](target/01_schema.sql)), veri tds_fdw ile taşındı ([5](#5-veri-tds_fdw)).

---

## 2. Hedef ortam

[target/00_environment.sql](target/00_environment.sql) superuser ile çalışır ve tekrar çalıştırılabilir:
- rolleri oluşturur: `shop_owner` (veritabanının sahibi, geçişi yapan), `shop_app`, `shop_report` (login), `shop_read`, `shop_write` (yetki rolleri); `shop_owner` parolasını `-v owner_password` değişkeninden verir,
- `excoshop` veritabanını ICU `tr-TR` ile oluşturur ([3](#3-collation-turkish_ci_as-ve-latin1)),
- `ltree` ve `tds_fdw` eklentilerini kurar,
- `tr_ci` ve `und_ci` collation'larını oluşturur,
- `mssql_source` sunucusunu (`-v mssql_host`) ve `shop_owner` için user mapping'i (`-v mssql_user`, `-v mssql_password`) kurar.

SQL ile yapılamayan ön koşullar:
- tds_fdw paketi (`postgresql-17-tds-fdw`, PGDG apt deposu). Lab'da `postgres:17` container'ına `apt-get install` ile kuruldu.
- pg_cron: `shared_preload_libraries = 'pg_cron'`. Bu lab'da pg_cron başka bir veritabanında (`cron.database_name = 'exco'`) kuruluydu; job'lar oradan `cron.schedule_in_database` ile `excoshop`'a yönlendirildi ([6.6](#66-agent-joblarından-pg_crona)).

tds_fdw'nin kaynağa bağlandığı login lab'da `sa` idi.

---

## 3. Collation: Turkish_CI_AS ve Latin1

Kaynak `Turkish_CI_AS`: büyük/küçük harf duyarsız, aksan duyarlı, Türkçe kurallar. Bu kurallarda `I`'nın küçüğü `ı`, `i`'nin büyüğü `İ`'dir. Bu yüzden:

| Unique kolona sırayla eklenen | `Turkish_CI_AS` | `SQL_Latin1_General_CP1_CI_AS` |
|---|---|---|
| `active`, `ACTIVE`, `Active` | eklendi, **eklendi**, kopya | eklendi, kopya, kopya |
| `istanbul`, `İSTANBUL`, `ISTANBUL` | eklendi, kopya, **eklendi** | eklendi, kopya, kopya |
| `ılık`, `ILIK` | eklendi, kopya | (`ilik` olarak saklandı) eklendi, kopya |
| `iğdir`, `IĞDIR`, `İĞDİR` | eklendi, **eklendi**, kopya | eklendi, kopya, kopya |
| `şişli`, `ŞİŞLİ`, `sisli` | eklendi, kopya, **eklendi** | eklendi, kopya, kopya |
| `code`, `code  ` | eklendi, kopya | eklendi, kopya |

Latin1 veritabanında `varchar` kolona yazılan Türkçe harfler kaynakta zaten değişmişti (code page 1252'de karşılıkları yok): 30 değerden 8'i `İstanbul → Istanbul`, `ılık → ilik`, `Iğdır → Igdir`, `Şişli → Sisli`, `Ağrı → Agri` gibi saklanmıştı. Taşıma bunu düzeltemez; `nvarchar` kolonlar sağlamdı.

### 3.1 PostgreSQL seçenekleri

[validation/collation_compare.sql](validation/collation_compare.sql) iki kaynak veritabanındaki sonuçları tds_fdw ile okur, aynı ekleme sırasını PostgreSQL'de üç collation ile tekrarlar:

| PostgreSQL collation | `Turkish_CI_AS` ile aynı sonuç | Latin1 ile aynı sonuç |
|---|---|---|
| `tr_ci` (`tr-TR-u-ks-level2`, nondeterministic) | **15/16** | 10/16 |
| `und_ci` (`und-u-ks-level2`, nondeterministic) | 8/16 | **15/16** |
| veritabanı varsayılanı (`tr-TR`, deterministic, büyük/küçük harf duyarlı) | 10/16 | 9/16 |

Her iki eşleşmede kalan tek fark sondaki boşluk ([3.3](#33-sondaki-boşluklar)). Sıralama: `tr_ci` ile 30 değerin sırası `Turkish_CI_AS` ile birebir aynı; `und_ci` Latin1 sırasından yalnızca `ılık`'ın yerinde ayrılıyor. Lab'ın önceki aşamasında `citext` ve `lower(kolon)` üzerinde unique index de denendi; ikisi de `ılık` ile `ILIK`'i farklı saydı.

Sonuç: Türkçe kaynak için `tr_ci`, Latin1 kaynak için `und_ci`. Yanlış seçim (Latin1 veriyi `tr_ci` ile, Türkçe veriyi `und_ci` ile taşımak) unique kısıtların davranışını değiştirir.

### 3.2 Bu geçişte seçilen

- Veritabanı varsayılanı ICU `tr-TR` (`LOCALE_PROVIDER icu ICU_LOCALE 'tr-TR'`): sıralama, `upper()`, `lower()` Türkçe kurallarla çalışır (`upper('istanbul ılık') = 'İSTANBUL ILIK'`, SQL Server ile aynı).
- `tr_ci` yalnızca kimlik niteliğindeki kolonlarda: müşteri kodu, e-posta, SKU, depo kodu, fatura numarası, çalışan e-postası. Unique kısıtlar ve `WHERE email = ...` aramaları SQL Server'daki gibi büyük/küçük harf duyarsız kalır, index kullanılır.
- Geri kalan metin kolonları deterministic `tr-TR`: **büyük/küçük harf duyarlı**. SQL Server'da `WHERE Name = N'ürün 1'` 1 satır bulurken PostgreSQL'de 0 bulur ([7.4](#74-sql-davranış-farkları)).

Neden her kolona `tr_ci` verilmedi: PostgreSQL 17 nondeterministic collation'da `LIKE` ve `ILIKE` çalıştırmaz (`nondeterministic collations are not supported for LIKE` / `ILIKE`). `tr_ci` kolonda desen araması gerekiyorsa sorgu içinde deterministic collation'a geçilir; bu SQL Server'daki `Turkish_CI_AS` `LIKE`'ıyla aynı sonucu verdi, ancak index kullanılmadı (seq scan):

```sql
SELECT ... FROM sales.customer WHERE email COLLATE "default" ILIKE 'SUKRU.YİLMAZ5@%';
```

(`'SUKRU.YILMAZ5@%'` iki tarafta da eşleşmez: Türkçe kuralda `I` ≠ `i`.)

### 3.3 Sondaki boşluklar

SQL Server karşılaştırmada sondaki boşlukları yok sayar (`'code' = 'code  '` doğru, unique kolonda kopya). PostgreSQL'de `varchar`/`text` için bunlar farklı değerlerdir; `tr_ci` de bunu değiştirmez. Yukarıdaki iki tabloda kalan tek fark buydu; `COUNT(DISTINCT)` kaynakta 23, `tr_ci` ile 24 çıktı (`'Ali  '` ile `'ali'`). Uygulamanın kimlik kolonlarına sonda boşlukla yazıp yazmadığı geçişten önce kontrol edilmeli.

### 3.4 Kimlik adlarında `LOWER()`

Türkçe collation'da `LOWER('Inventory')` = `'ınventory'`: SQL Server'da da, `tr-TR` varsayılanlı PostgreSQL'de de. Bu lab'da dört yerde hataya yol açtı:
- kaynaktan sequence adlarını `lower(name)` ile okuyan sorgu `InvoiceSeq`'i `ınvoiceseq` olarak döndürdü, eşleşmedi, sessizce atlandı,
- profil scripti kolon adlarını `ıd`, `customerıd` olarak yazdı,
- `tsql.datediff('MINUTE', ...)` `lower()` sonrası `'mınute'` oldu ve NULL döndü,
- `usp_countbystatus` şema/tablo adını `lower()` ile kuruyordu.

Düzeltme: SQL Server'da `LOWER(ad COLLATE Latin1_General_100_CI_AS)`, PostgreSQL'de `lower(ad COLLATE "C")`.

---

## 4. Geçişi çalıştırmak

```bash
export PG_SUPER_PWD=... OWNER_PWD=... MSSQL_PWD=...
PGHOST=pghost MSSQL_HOST=sqlhost MSSQL_USER=sa DROP_TARGET=yes ./migrate.sh
```

| Ortam değişkeni | Varsayılan | |
|---|---|---|
| `PGHOST`, `PGPORT` | `localhost`, `5432` | hedef |
| `MSSQL_HOST`, `MSSQL_USER` | `mssrc`, `sa` | kaynak (tds_fdw bu adrese PostgreSQL sunucusundan bağlanır) |
| `PARALLEL_TABLES` | 4 | aynı anda yüklenen tablo |
| `FIRST_TABLES` | büyük tablolar | önce başlatılan tablolar |
| `DROP_TARGET` | `no` | `yes` ise `excoshop` önce silinir |
| `CRON_DB` | `exco` | pg_cron'un kurulu olduğu veritabanı |

Adımlar ve süreleri:

| Adım | Script | Süre |
|---|---|---|
| Ortam | [target/00_environment.sql](target/00_environment.sql) | 0 sn |
| Şema | [target/01_schema.sql](target/01_schema.sql) | 0 sn |
| Veri (21 tablo, 4 paralel) | [data/tables/](data/tables/) | 17 sn (`orderline` 6 milyon satır 17 sn, `order` 12 sn, `payment` 9 sn) |
| PK, unique, check, index, `CLUSTER` | [target/03_constraints_indexes.sql](target/03_constraints_indexes.sql) | 7 sn |
| Foreign key'ler (doğrulamalı) | [target/04_foreign_keys.sql](target/04_foreign_keys.sql) | 5 sn |
| Kod | [target/05_code.sql](target/05_code.sql) | 1 sn |
| View'lar | [target/06_views.sql](target/06_views.sql) | 0 sn |
| Yetkiler | [target/07_security.sql](target/07_security.sql) | 0 sn |
| Sequence/identity senkronu, `ANALYZE` | [target/08_post_load.sql](target/08_post_load.sql) | 1 sn |
| Job'lar | [target/09_jobs.sql](target/09_jobs.sql) | 0 sn |
| **Toplam** | | **31 sn** |

Bir tablonun yüklemesi hata verirse `migrate.sh` durur, tablonun psql çıktısı `$WORK_DIR/<tablo>.log` dosyasındadır. Script tekrar çalıştırılabilir; `09_jobs.sql` aynı adlı job'u günceller, ikinci kopya oluşturmaz.

---

## 5. Veri: tds_fdw

Her tablo için [data/tables/](data/tables/) altındaki script:
1. kaynakta çalışacak bir `SELECT` ile foreign table tanımlar (`OPTIONS (query '...')`),
2. hedef tabloyu `TRUNCATE` eder,
3. `INSERT INTO hedef SELECT <dönüşümler> FROM src.<tablo>` çalıştırır.

Dönüşüm iki tarafta yapılır: kaynak sorgu her değeri kayıpsız bir metin ya da sayıya çevirir, PostgreSQL tarafı onu hedef türe cast eder.

### 5.1 Tür başına kaynak ifadesi

| SQL Server | Kaynak sorguda | PostgreSQL'de |
|---|---|---|
| `datetime` | `CONVERT(varchar(23), c, 126)` | `::timestamp(3)` |
| `datetime2(7)` | `CONVERT(varchar(26), c, 126)` (7. hane kesilir) | `::timestamp(6)` |
| `smalldatetime` | `CONVERT(varchar(19), c, 126)` | `::timestamp(0)` |
| `date` | `CONVERT(char(10), c, 23)` | `::date` |
| `datetimeoffset(7)` | `CONVERT(varchar(26), CAST(c AS datetime2(7)), 126) + DATENAME(tzoffset, c)` | `::timestamptz` |
| `time(7)` | `CONVERT(varchar(15), c)` | `::time(6)` |
| `float`, `real` | `CONVERT(varchar(30), c, 3)` | `::double precision`, `::real` |
| `money`, `smallmoney` | `CAST(c AS decimal(19,4))`, `decimal(10,4)` | `numeric` |
| `bit` | `CAST(c AS tinyint)` | `<> 0` |
| `uniqueidentifier` | `CONVERT(char(36), c)` | `::uuid` |
| `xml`, `text`, `ntext` | `CAST(c AS nvarchar(max))` | `::xml`, `text` |
| `image` | `CAST(c AS varbinary(max))` | `bytea` |
| `hierarchyid` | `c.ToString()` | `nullif(btrim(replace(c, '/', '.'), '.'), '')::ltree` |
| `sql_variant` | tarih türleri ISO metne, diğerleri `nvarchar(4000)`; türü ayrı kolona `SQL_VARIANT_PROPERTY(c, 'BaseType')` | `text` + `extra_basetype` |
| `varchar`, `nvarchar`, `varbinary` (boş değer olabilen) | `CASE WHEN c IS NULL THEN NULL ELSE N'~' + c END` (binary için `0x00 +`) | `substr(c, 2)` |

### 5.2 Sessiz veri kaybı riskleri

Bunların hiçbiri yükleme sırasında hata vermedi; hepsi profil karşılaştırmasıyla ya da uç değer tablosuyla bulundu.

| Durum | Ne oldu | Önlem |
|---|---|---|
| Foreign table kolon adı kaynak kolon adıyla büyük/küçük harf olarak eşleşmiyor | Yalnızca `WARNING: Table definition mismatch`; kolon **NULL** yüklendi | Kaynak sorguda her kolona küçük harfli alias: `CustomerId AS [customerid]`. `LINENO` T-SQL'de ayrılmış kelime, `[lineno]` olarak yazılmalı |
| Boş string (`''`) ve boş binary (`0x`) | tds_fdw sıfır uzunluklu değeri **NULL** olarak getirdi (bir müşteri e-postası, uç değer tablosunda 3 kolon) | Başına bir karakter ekleyip hedefte kesmek ([5.1](#51-tür-başına-kaynak-ifadesi) son satır) |
| tds_fdw oturumunun ayarları | `CONCAT_NULL_YIELDS_NULL`, `ANSI_NULLS`, `ANSI_WARNINGS`, `ANSI_PADDING`, `ARITHABORT`, `QUOTED_IDENTIFIER` hepsi **OFF**. İlk denemede `N'~' + NULL` NULL yerine `'~'` döndü, NULL e-postalar boş string oldu. Aynı nedenle `CAST(300 AS tinyint)` ve `1 / 0` tds_fdw üzerinden hata vermeden **NULL** döndü (sqlcmd'de `Msg 220 Arithmetic overflow`) | NULL kontrolü `CASE` ile açıkça yazıldı. tds_fdw'nin `sqlserver_ansi_mode 'true'` seçeneği 2.0.6'da `Redundant option` hatası verdi; sorgunun başına `SET ...;` eklemek de olmadı (tds_fdw ilk sonuç setini okuyor, `Foreign source returned 0 column(s)`) |
| `datetime` değerleri | FreeTDS'in varsayılan biçimi (`Dec 20 2026 12:00:00:AM`) PostgreSQL'e okunamadı | Kaynakta ISO biçimine `CONVERT(..., 126)` |
| 7 haneli kesirli saniye | PostgreSQL 6 haneye **yuvarlar**: `9999-12-31 23:59:59.9999999` → yıl 10000 hatası, `time` `23:59:59.9999999` → `24:00:00` | Kaynakta 26 karaktere kesmek (truncation) |
| `money` metne | SQL Server `CAST(money AS varchar)` 2 ondalık verir (12.3456 → 12.35) | `decimal(19,4)` olarak almak |

tds_fdw kaynak tarafındaki SQL hatasının metnini göstermiyor (`DB-Library error: DB #: 20018 ... Check messages from the SQL Server`). Hata veren foreign table sorgusu sqlcmd'de çalıştırılınca asıl mesaj görüldü (bu lab'da: `Msg 451 Cannot resolve collation conflict ... in UNION ALL`).

### 5.3 Sequence ve identity

[target/08_post_load.sql](target/08_post_load.sql) değerleri hedefteki `max()`'tan değil kaynaktan alır:
- sequence'ler: `sys.sequences.last_used_value` (hiç kullanılmamışsa NULL, dokunulmaz),
- identity'ler: `sys.identity_columns.last_value`.

Fark gerçek: kaynakta iş yükü bir müşteri ekleyip silmişti. `max(customerid)` 200000, SQL Server'ın identity'si 200001'deydi; `max()` ile senkron yapılsaydı PostgreSQL'deki bir sonraki müşteri 200001 olacaktı, SQL Server'da 200002. Fonksiyonel testte iki taraf da 200002 verdi.

### 5.4 Partition ve columnstore

`Sales.Order` SQL Server'da `OrderDate` üzerinde aylık partition'lı; hedefte 2 milyon satırla partition'sız bırakıldı ve bir kez `CLUSTER` ile `orderdate` sırasına dizildi. `OrderLine`'daki nonclustered columnstore'un karşılığı yok; etkisi [7.6](#76-sorgu-süreleri)'da.

---

## 6. Şema ve kod dönüşümü

### 6.1 Türler

| SQL Server | PostgreSQL | Not |
|---|---|---|
| `tinyint` | `smallint` + `CHECK (0..255)` | |
| `bit` | `boolean` | `WHERE IsActive = 1` PostgreSQL'de hata verir |
| `money`, `smallmoney` | `numeric(19,4)`, `numeric(10,4)` | |
| `float`, `real` | `double precision`, `real` | |
| `datetime`, `smalldatetime` | `timestamp(3)`, `timestamp(0)` | `datetime` 1/300 sn hassasiyetli; `.999` SQL Server'da bir sonraki güne yuvarlanır ([7.4](#74-sql-davranış-farkları)) |
| `datetime2(7)`, `time(7)` | `timestamp(6)`, `time(6)` | PostgreSQL en çok mikrosaniye |
| `datetimeoffset` | `timestamptz` | ofset saklanmaz, an korunur (UTC'ye normalize) |
| `varchar(n)`, `nvarchar(n)` | `varchar(n)` | veritabanı UTF-8, `nvarchar` ayrımı yok |
| `varchar(max)`, `nvarchar(max)`, `text`, `ntext` | `text` | |
| `char(n)`, `nchar(n)` | `char(n)` | |
| `varbinary`, `image`, `binary` | `bytea` | |
| `uniqueidentifier` | `uuid` | |
| `xml` | `xml` | |
| JSON (`nvarchar` + `ISJSON` check) | `jsonb` | anahtar sırası ve boşluklar normalize edilir |
| `hierarchyid` | `ltree` (`/1/3/` → `1.3`) | `GetLevel()` → `nlevel()`, gist index |
| `sql_variant` | `text` + tür kolonu | |
| `rowversion` | taşınmadı | |
| computed kolon | `GENERATED ALWAYS AS (...) STORED` | kalıcı olmayanlar da STORED oldu |

Kimlik adları alt çizgisiz küçük harfe çevrildi (`CustomerId` → `customerid`): uygulamanın tırnaksız SQL'i (`SELECT CustomerId FROM Sales.Customer`) PostgreSQL'de de çalışır, çünkü tırnaksız adlar küçük harfe katlanır. Köşeli parantezleri mekanik olarak çift tırnağa çevirmek çalışmaz: `Sales.[Order]` → `sales."Order"` hata verir (`relation "sales.Order" does not exist`), doğrusu `sales."order"` (`order` ayrılmış kelime).

### 6.2 Kısıtlar ve index'ler

- Filtered index → partial index (`WHERE email IS NOT NULL`), `INCLUDE` aynen.
- Clustered index → normal index; tablo bir kez `CLUSTER` ile dizildi (PostgreSQL sırayı korumaz).
- Columnstore → karşılığı yok, kaldırıldı.
- Nullable kolondaki unique: SQL Server tek bir NULL'a izin verir, PostgreSQL varsayılan olarak sınırsız. `hr.employee.email` için `UNIQUE NULLS NOT DISTINCT` (PostgreSQL 15+) kullanıldı; ikinci NULL iki tarafta da reddedildi.
- Temporal tablo → `productpricehistory` tablosu + `BEFORE UPDATE OR DELETE` trigger (UTC zaman, `9999-12-31 23:59:59.999` açık uç). `FOR SYSTEM_TIME AS OF` sorguları elle yazılmalı.
- Indexed view `vDailySales` → normal view (her sorguda hesaplanır).
- Synonym `dbo.Cust` → view `dbo.cust`.

### 6.3 T-SQL'den PL/pgSQL'e

| T-SQL | PostgreSQL | Bu lab'da |
|---|---|---|
| Table-valued parameter | composite tür dizisi, `unnest()` | `sales.orderitemtype[]` |
| `OUTPUT` parametresi | procedure'da `INOUT` | `CALL sales.usp_createorder(20, items, 'MOBILE', l_id)` |
| Sonuç seti dönen procedure | `RETURNS TABLE` fonksiyon | `usp_gettopcustomers`; `TOP (@N) WITH TIES` → `FETCH FIRST n ROWS WITH TIES` |
| İki sonuç seti dönen procedure | `RETURNS SETOF refcursor`, adlandırılmış cursor'lar | `usp_customersummary`: `customer` ve `orders` cursor'ları; istemci aynı transaction içinde `FETCH` eder |
| `THROW 50010, N'...', 1` | `RAISE EXCEPTION '...' USING ERRCODE = '50010'` | SQLSTATE 5 karakter; `50` sınıfını PostgreSQL kullanmıyor. `RAISERROR` mesajlı çağrı 50000 döner, hedefte `'50000'` |
| `SET XACT_ABORT ON` + `BEGIN TRAN`/`TRY`/`CATCH`/`ROLLBACK` | procedure çağrısı tek transaction; hata tüm işi geri alır | `usp_createorder`: 50013 hatasında sipariş satırı kalmadı, sequence değeri iki tarafta da harcandı |
| `OUTPUT inserted.x INTO @t` | `RETURNING x INTO` | |
| `@@ROWCOUNT` | `GET DIAGNOSTICS` / `FOUND` | |
| `MERGE` | `MERGE` (PostgreSQL 15+) | |
| Cursor ile satır satır `UPDATE` | tek `UPDATE` | `usp_recalcbalances`: 6667 müşteri, 6667 audit satırı, iki tarafta aynı |
| `DELETE TOP (1000)` döngüsü | `ctid` ile 1000'lik parça + `COMMIT` | `PRINT` → `RAISE NOTICE` |
| `sp_executesql` | `EXECUTE format('%I.%I') USING` | |
| `ROLLBACK` sonrası yaşayan table variable | procedure içinde `ROLLBACK; INSERT ...; COMMIT;` | aşağıda |
| `FORMAT(@x, 'N2', 'tr-TR')` | `translate(to_char(round(x, 2), 'FM999,...,990.00'), ',.', '.,')` | 8 değerde (yarım yuvarlama, negatif, `money` sınırı) aynı metin |
| `DATEDIFF` (sınır sayar) | `tsql.datediff` | `DATEDIFF(year, '2025-12-31', '2026-01-01')` = 1; `age()` ile 0 |
| `EOMONTH`, `DATEPART(weekday)` | `tsql.eomonth`, `tsql.weekday` | `weekday` `@@DATEFIRST`'e bağlı; `us_english` login'de 7 (Pazar = 1). Türkçe dilli login'de 1 olur |

`usp_CancelOrder` SQL Server'da iptal edilemeyen sipariş için önce bir table variable'a uyarı yazar, `ROLLBACK` eder, uyarıyı (table variable `ROLLBACK`'ten etkilenmediği için) `EventLog`'a yazar ve hatayı yeniden fırlatır. PostgreSQL karşılığı procedure içinde `ROLLBACK`, uyarı `INSERT`'ü, `COMMIT`, `RAISE`. Bunun iki sonucu var:
- procedure açık bir transaction içinden ya da `EXCEPTION` bloğu olan bir PL/pgSQL bloğundan çağrılamaz,
- `SECURITY DEFINER` olamaz (transaction kontrolü yasak); bu yüzden `shop_write`'a tablolara doğrudan yetki verildi ([target/07_security.sql](target/07_security.sql)).

Trigger'lar:

| SQL Server | PostgreSQL |
|---|---|
| `AFTER INSERT, UPDATE, DELETE` + `inserted`/`deleted` | statement trigger + transition table (`REFERENCING NEW TABLE AS new_rows`) |
| `IF UPDATE(Balance) OR UPDATE(Segment) ...` | `AFTER UPDATE OF balance, segment, ...`; kolon listeli trigger'da transition table kullanılamadığı için satır trigger'ı |
| `FOR JSON PATH, WITHOUT_ARRAY_WRAPPER` | `json_strip_nulls(json_build_object(...))::text`: metin birebir aynı (`{"segment":"CORP","balance":236.4505,...}`) |
| Kendi tablosunu güncelleyen `AFTER` trigger (`trgOrderDelivered`) | `BEFORE UPDATE` trigger'da `NEW.note := ...` |
| View üzerinde `INSTEAD OF UPDATE` | aynı (`FOR EACH ROW`) |

Default'lar:

| SQL Server | PostgreSQL | Fark |
|---|---|---|
| `GETDATE()`, `SYSDATETIME()` | `localtimestamp(3)`, `localtimestamp` | PostgreSQL'de transaction başlangıç zamanı; SQL Server'da ifadenin çalıştığı an ([7.4](#74-sql-davranış-farkları) `clock_inside_tx`) |
| `SYSUTCDATETIME()` | `clock_timestamp() AT TIME ZONE 'UTC'` | |
| `SUSER_SNAME()` | `session_user` | `current_user` `SECURITY DEFINER` fonksiyonun içinden yazılınca sahibi verirdi |
| `NEWSEQUENTIALID()` | `gen_random_uuid()` | artık sıralı değil |
| `NEXT VALUE FOR Sales.OrderSeq` | `nextval('sales.orderseq')` | |

### 6.4 View'lar

`ISNULL` → `coalesce`, `IIF` → `CASE`, `TOP 100 ... ORDER BY` → `ORDER BY ... LIMIT 100`, `JSON_VALUE` → `->>` / `#>>`, xml `.value()` → `xpath()`, `hierarchyid.ToString()` / `GetLevel()` → `ltree` metni / `nlevel()`. Kaynak ve hedefte view çıktıları karşılaştırıldı (kategori ağacı, ürün detayı, müşteri bazında kümülatif toplam, günlük satış 3285 satır): aynı.

### 6.5 Yetkiler

| SQL Server | PostgreSQL |
|---|---|
| login `exco_app`, `exco_report` | login rolleri `shop_app`, `shop_report` |
| veritabanı rolleri `ExcoRead`, `ExcoWrite` | `shop_read`, `shop_write` |
| `GRANT SELECT ON SCHEMA::Sales` | `GRANT USAGE ON SCHEMA` + `GRANT SELECT ON ALL TABLES IN SCHEMA` |
| `GRANT EXECUTE ON TYPE::Sales.OrderItemType` | `GRANT USAGE ON TYPE` |

PostgreSQL fonksiyon ve procedure'lerde varsayılan olarak `PUBLIC`'e `EXECUTE` verir; SQL Server vermez. [target/07_security.sql](target/07_security.sql) önce `REVOKE ... FROM PUBLIC` yapar. Tablolara yazan fonksiyonlar `SECURITY DEFINER` ve sabit `search_path` ile tanımlıdır.

### 6.6 Agent job'larından pg_cron'a

| Agent job | pg_cron |
|---|---|
| `ExcoShop - refresh balances`, her gün 02:00, `EXEC dbo.usp_RecalcBalances @Segment = 'VIP'` | `excoshop_refresh_balances`, `0 2 * * *`, `CALL dbo.usp_recalcbalances('VIP')` |
| `ExcoShop - purge events`, Pazar 03:00, `EXEC dbo.usp_PurgeEvents @Days = 90` | `excoshop_purge_events`, `0 3 * * 0`, `CALL dbo.usp_purgeevents(90)` |

- Job'lar pg_cron'un kurulu olduğu veritabanından `cron.schedule_in_database(ad, zaman, komut, 'excoshop', 'shop_owner')` ile tanımlanır.
- `cron.timezone` lab'da `GMT` idi: `0 2 * * *` Türkiye saatiyle 05:00'te çalışır. Agent job'ları SQL Server'ın yerel saatine göre çalışır.
- pg_cron job'u libpq ile `localhost`'a bağlanır. Lab'da `127.0.0.1` için `trust` vardı; tek dakikalık bir deneme job'u (`select 1`, `shop_owner` olarak) başarıyla çalıştı.

---

## 7. Doğrulama

### 7.1 Veri profili

```bash
sqlcmd -C -S sqlhost -U sa -d ExcoShop -I -h -1 -W -i validation/sqlserver_profile.sql > sqlserver.txt
psql -h pghost -U shop_owner -d excoshop -X -q -f validation/postgres_profile.sql > postgres.txt
python3 validation/compare_profiles.py sqlserver.txt postgres.txt 1e-12
```

Her tablo için satır sayısı, her kolon için iki tarafta aynı biçimde hesaplanan metrikler:

| Tür | Metrikler |
|---|---|
| sayı | count, sum, min, max (`decimal(38,s)` için toplam taşacağından değerlerin metin özeti) |
| `bit` / `boolean` | count, doğru sayısı |
| `float` / `real` | count, sum, min, max (`float8` olarak) |
| tarih | count, 1970'ten gün ya da mikrosaniye toplamı, min, max |
| metin | count, **UTF-8 bayt** toplamı, MD5'in ilk 32 bitinin toplamı |
| binary | count, bayt toplamı, MD5 özeti |
| JSON | count, üst düzey anahtar sayısı (jsonb metni normalize ettiği için) |
| `sql_variant` | değer ve tür için ayrı ayrı metin metrikleri |

Metin uzunluğu bilerek `LEN()` ile ölçülmedi: `LEN()` sondaki boşlukları saymaz (`LEN('abc   ')` = 3) ve `_SC` olmayan collation'da emoji'yi 2 sayar. Bayt uzunluğu kaynakta `DATALENGTH(CAST(CAST(c AS nvarchar(max)) COLLATE Latin1_General_100_CI_AS_SC_UTF8 AS varchar(max)))` ile, hedefte `octet_length(c)` ile ölçülür; MD5 iki tarafta aynı UTF-8 baytlar üzerinden alınır.

Sonuç: 576 metriğin 575'i eşit. Kalan: `riskscore` (`float`) toplamı 15. haneden sonra farklı, çünkü toplama sırası farklı. Süre: SQL Server 35 sn, PostgreSQL 8 sn.

Profil karşılaştırması bu lab'da boş string'lerin NULL'a döndüğünü yakaladı ([5.2](#52-sessiz-veri-kaybı-riskleri)); `money` ölçeği ve 7 haneli saniye yuvarlaması daha önce uç değer tablosunda (`dbo.EdgeValue`) görülmüştü.

Fonksiyonel testlerden sonra profil tekrar alındığında 13 metrik farklıydı; hepsi açıklanabilir: testlerin çalıştığı an (zaman damgası kolonları), yeni üretilen GUID'ler (`payment.reference`) ve testleri çalıştıran login'in adı (`auditlog.changedby`: `sa` ve `shop_owner`, 6672 yeni satırda 8'er bayt fark).

### 7.2 Fonksiyonel testler

```bash
sqlcmd -C -S sqlhost -U sa -d ExcoShop -I -f 65001 -h -1 -W -i validation/sqlserver_functional.sql > sqlserver_func.txt
psql -h pghost -U shop_owner -d excoshop -X -q -f validation/postgres_functional.sql > postgres_func.txt
python3 validation/compare_profiles.py --functional sqlserver_func.txt postgres_func.txt
```

İki script aynı senaryoları aynı sırayla çalıştırır ve `anahtar|değer` satırları üretir:
- fonksiyonlar: müşteri seviyesi, iş günü, tutar biçimi (`FORMAT`), e-posta maskeleme, dönem raporu (`EOMONTH`, `DATEADD`, `DATEDIFF`, `DATEPART`), `DATEDIFF` sınır davranışı,
- tablo fonksiyonları ve sonuç setleri: müşteri siparişleri, aylık satış, en iyi müşteriler (`WITH TIES`), iki sonuç setli müşteri özeti,
- sipariş akışı: oluşturma (TVP), dört hata kodu (50010–50013), hatadan sonra sequence, ödeme, tekrar ödeme hatası, kargo (`MERGE` ile stok), tekrar kargo hatası, kargolanmamış siparişi teslim etme hatası (50020), not ekleyen teslim trigger'ı,
- iptal: yeni sipariş, ödenmiş sipariş (ödeme iadesi), kargolanmış sipariş (50000 hatası, `ROLLBACK`'e rağmen yazılan uyarı satırı),
- bakiye yeniden hesaplama ve audit satırı sayısı, audit JSON metni, audit tetiklemeyen güncelleme, müşteri ekleme/silme (identity değerleri, cascade, I/D audit satırları),
- collation: müşteri kodunda büyük/küçük harf kopyası, `C-FT-I` ile `c-ft-i` (Türkçede farklı), `C-FT-İ` (kopya), e-postada `CAGRI...` (0) ve `CAGRİ...` (1), ikinci NULL e-postalı çalışan,
- `INSTEAD OF` trigger'lı view güncellemesi, temporal tabloda güncelleme ve silme, olay temizleme job'u.

Sonuç: 52/52 aynı. Süre: SQL Server 9 sn, PostgreSQL 1 sn.

Testler veriyi değiştirir; iki taraf da aynı durumdan başlamalıdır. Lab'da kaynak testten önce yedeklendi, tekrar için geri yüklendi.

### 7.3 Collation

[3.1](#31-postgresql-seçenekleri)'deki tablo [validation/collation_compare.sql](validation/collation_compare.sql) çıktısıdır. Script ayrıca taşınan `collationtest` tablosunu kaynakla satır satır karşılaştırır (aynı).

### 7.4 SQL davranış farkları

Uygulamanın kendi SQL'inde aranması gerekenler. [validation/sql_differences_sqlserver.sql](validation/sql_differences_sqlserver.sql) ve [validation/sql_differences_postgres.sql](validation/sql_differences_postgres.sql) ile ölçüldü; PostgreSQL tarafı, T-SQL'in en yakın karşılığıdır (`+` → `||`, `LEN` → `length`, `ISNULL` → `coalesce`):

| Test | SQL Server | PostgreSQL |
|---|---|---|
| `LEN('abc   ')`, `DATALENGTH` | 3, 6 | **6**, 6 |
| `'abc' = 'abc   '` | eşit | **eşit değil** |
| `ISNULL(@s varchar(2), 'abcdef')` | **`ab`** (ilk argümanın türü) | `abcdef` |
| `@s varchar + 1` | 2 | **hata**: `operator does not exist: character varying + integer` |
| `varchar_kolon = 42861` | 5 satır (örtük dönüşüm) | **hata**: `character varying = integer` |
| `CAST('' AS int)` | **0** | hata |
| `CAST('' AS datetime)` | **1900-01-01** | hata |
| `CONVERT(date, '20/12/2026', 103)` → `'20/12/2026'::date` | 2026-12-20 | **hata** (`DateStyle` ISO, MDY) |
| `bit_kolon = 1` | 193336 satır | **hata**: `boolean = integer` |
| `Name = N'ürün 1'` (deterministic kolon) | 1 | **0** |
| `Name LIKE N'ürün 1%'` | 11111 | **0** |
| `tr_ci` kolonda `LIKE` | 1 | **hata**: `nondeterministic collations are not supported for LIKE` |
| `COUNT(DISTINCT)` `Ankara`, `ANKARA`, `ankara` | 1 | **3** |
| `GROUP BY` `İzmir`, `izmir`, `IZMIR` | 2 | **3** |
| `ORDER BY n` (NULL'lı) | `N,1,2` | **`1,2,N`** |
| `ROUND(2.5e0)`, `ROUND(3.5e0)`, `ROUND(-2.5e0)` (float) | 3, 4, -3 | **2**, 4, **-2** (çifte yuvarlama) |
| `ROUND(2.5, 0)` (decimal) | 3.0 | 3 (aynı değer, farklı ölçek) |
| `CAST(money AS varchar)` | **12.35** | 12.3456 |
| `CAST(1234567.89e0 AS varchar)` | **1.23457e+006** | 1234567.89 |
| `CAST('2026-12-20T23:59:59.999' AS datetime)` | **2026-12-21 00:00:00.000** | 2026-12-20 23:59:59.999 |
| `datetime_kolon + 1` | bir gün sonrası | **hata**: `timestamp without time zone + integer` |
| `DATEDIFF(year, '2025-12-31', '2026-01-01')` / `age()` | 1 | **0** |
| `SELECT COUNT("CustomerId")` | çalışır | **hata**: `column "CustomerId" does not exist` |
| `Sales.[Order]` → `sales."Order"` | çalışır | **hata** |
| Transaction içinde hata, sonra `INSERT` ve `COMMIT` | 2 satır kalır (yalnızca hatalı ifade geri alınır) | **0 satır**: transaction iptal olur, `COMMIT` geri alır |
| Transaction içinde 1,1 sn arayla saat | ilerler | **aynı** (`now()` transaction başlangıcı) |

Aynı çıkanlar: `'a' + NULL` / `'a' || NULL` (NULL), `CONCAT('a', NULL, 'b')` (`ab`), `UPPER(N'istanbul ılık')` (`İSTANBUL ILIK`), `LOWER('Inventory')` (iki tarafta da `ınventory`), `Sales.[Order]` → `sales."order"`.

### 7.5 Yükleme sonrası kontroller

- `08_post_load.sql` çıktısı: her sequence ve identity için kaynak değer ve atanan değer.
- View'lar kaynakla karşılaştırıldı ([6.4](#64-viewlar)).
- pg_cron: `cron.job` ve `cron.job_run_details`.

### 7.6 Sorgu süreleri

[validation/perf_sqlserver.sql](validation/perf_sqlserver.sql) ve [validation/perf_postgres.sql](validation/perf_postgres.sql), ikinci çalıştırma. İki taraf aynı makinedeki container'lar; bu bir benchmark değil, dönüşüm sonrası beklenmedik yavaşlık kontrolü. Sonuç değerleri iki tarafta aynı.

| Sorgu | SQL Server | PostgreSQL |
|---|---|---|
| Müşteri başına ciro, ilk 100 (2 milyon sipariş) | 140 ms | 284 ms |
| Kategori başına ciro (6 milyon satır join; SQL Server'da columnstore) | 402 ms | 537 ms |
| Bir müşterinin siparişleri ve satırları (index) | 0 ms | 0,4 ms |
| E-postayla arama (`tr_ci` unique index, büyük harfle) | 0 ms | 0,1 ms (index only scan) |
| Aylık satış (multi-statement TVF → SQL fonksiyon) | 385 ms | 155 ms |
| Kategori ağacı (recursive CTE) | 12 ms | 0,4 ms |

---

## 8. Kesinti planı (offline geçiş)

Bu lab'da ölçülen sürelerle, kesinti:

1. Uygulamayı durdurun; SQL Server'da yazma olmadığını doğrulayın (`sys.dm_exec_sessions`, `sys.dm_exec_requests`). Agent job'larını kapatın.
2. `migrate.sh` (bu veritabanında 31 sn).
3. Profil karşılaştırması (SQL Server 35 sn, PostgreSQL 8 sn). Fonksiyonel testler veriyi değiştirdiği için kesintide değil, prova ortamında çalıştırılır.
4. tds_fdw'yi kaldırın: `DROP SCHEMA src CASCADE; DROP SERVER mssql_source CASCADE;` (user mapping'deki SQL Server parolası da gider).
5. Uygulama bağlantılarını PostgreSQL'e çevirin, uygulamanın kendi duman testini yapın.

Geri dönüş: SQL Server'a dokunulmadığı için bağlantıları geri çevirmek ve Agent job'larını açmak yeter; ancak PostgreSQL'e geçildikten sonra yazılan veri SQL Server'da yoktur. Geri dönüş kararı uygulama yazmaya başlamadan önce verilmeli.

Kesintiyi kısaltmanın yolları (büyük tabloları önceden taşıyıp kesintide yalnızca farkı almak ya da CDC) bu lab'da denenmedi.

---

## 9. Kaynak lab'ı kurmak

```bash
docker network create miglab
docker run -d --name mssrc --network miglab \
  -e ACCEPT_EULA=Y -e MSSQL_PID=developer -e MSSQL_SA_PASSWORD=... \
  -e MSSQL_COLLATION=Turkish_CI_AS -e MSSQL_AGENT_ENABLED=true -e MSSQL_MEMORY_LIMIT_MB=3072 \
  -v mssrc_data:/var/opt/mssql mcr.microsoft.com/mssql/server:2022-latest

docker cp source/. mssrc:/tmp/src/
docker exec -e SA_PWD=... -e APP_PWD=... -e PATH=/opt/mssql-tools18/bin:/usr/bin:/bin mssrc bash /tmp/src/run_source.sh
```

`MSSQL_COLLATION` sunucu collation'ıdır; `ExcoShop` onu, `ExcoShopLatin` kendi `COLLATE` tanımını kullanır. Süreler: veri üretimi ([source/03_data.sql](source/03_data.sql), `GENERATE_SERIES` ile her seferinde aynı veri) 143 sn, iş yükü ([source/07_workload.sql](source/07_workload.sql)) 34 sn, diğerleri birkaç saniye. [source/00_drop.sql](source/00_drop.sql) iki veritabanını, login'leri ve job'ları siler.

Hedef: `postgres:17` container'ı aynı ağda; tds_fdw ve pg_cron paketleri container'a kuruldu ([2](#2-hedef-ortam)). `migrate.sh` hedef container'ın içinden çalıştırıldı (`MSSQL_HOST=mssrc`).

---

## 10. Kapsam dışı

- Babelfish for PostgreSQL (PostgreSQL üzerinde TDS protokolü ve T-SQL; uygulamanın T-SQL'iyle bağlanmasını hedefler). Değiştirilmiş bir PostgreSQL gerektirir; bu lab'da denenmedi.
- Neredeyse kesintisiz geçiş (CDC, Debezium vb.)
- Linked server, CLR, Service Broker, full-text search, SSIS paketleri
- Uygulama kodunun (ADO.NET, Entity Framework) taranması
- Azure Database for PostgreSQL'e özel kısıtlar
