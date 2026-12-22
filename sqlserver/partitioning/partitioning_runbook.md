# SQL Server partitioning: büyük tabloyu offline ve online bölmek

Partitioning nedir, ne zaman işe yarar, çalışan büyük bir tablo kesintili ya da kesintisiz nasıl partition'lı hale getirilir ve sonrasında nasıl yönetilir.

Dönüşüm ve sorgu rakamları Docker'da SQL Server 2022 Developer üzerinde ölçüldü. Buradaki bütün SQL blokları küçük bir kopyayla 2019, 2022 ve 2025'te çalıştırıldı; 2025'te Standard özellik kümesiyle de denendi.

- **Test tablosu:** `dbo.orders`, 10 milyon satır, iki yıllık veri, 878 MB tablo, 381 MB index. Clustered primary key `id`.
- **Yük:** dönüşüm sırasında tabloya saniyede 300 okuma ve 300 yazma (`INSERT`, `UPDATE`, `DELETE`) gönderildi. Recovery model `FULL`.
- Süreler bir dizüstü bilgisayara ait. Kendi sunucunuzda mutlak değerler değişir; yöntemler arasındaki fark yol gösterir.

**Nereden başlamalı?**

| İhtiyacınız | Bölüm |
|---|---|
| Partitioning'i hiç bilmiyorum | [1](#1-partitioning-nedir), [2](#2-ne-zaman-işe-yarar) |
| Mevcut tabloyu böleceğim | [3](#3-başlamadan-önce), sonra [4](#4-hangi-yöntem) |
| Tablo zaten partition'lı, bakımını yapacağım | [8](#8-günlük-bakım) |
| Bir hata aldım | [9](#9-sık-görülen-hatalar) |

---

## 1. Partitioning nedir?

Bütün faturaları tek bir dev klasöre koymak yerine her ay için ayrı klasör açmak gibidir. Uygulama yine tek bir `orders` tablosu görür; SQL Server satırı doğru klasöre kendisi koyar.

Üç parçadan oluşur:

| Parça | Görevi | Benzetme |
|---|---|---|
| **Partition function** | Sınırları tanımlar: hangi değer hangi numaralı partition'a gider | "Her ay ayrı klasör" kuralı |
| **Partition scheme** | Her partition'ın hangi filegroup'ta duracağını söyler | Klasörlerin hangi dolapta durduğu |
| **Tablo ya da index** | Bir scheme üzerinde, bir kolona göre oluşturulur | Faturaların kendisi |

```sql
CREATE PARTITION FUNCTION pf_demo (date) AS RANGE RIGHT FOR VALUES ('20260101', '20260201', '20260301');
CREATE PARTITION SCHEME ps_demo AS PARTITION pf_demo ALL TO ([PRIMARY]);
CREATE TABLE dbo.demo (id int NOT NULL, d date NOT NULL) ON ps_demo (d);
```

Üç sınır, dört partition demektir:

```
 partition 1   |  partition 2  |  partition 3  |  partition 4
 Ocak öncesi   |  Ocak         |  Şubat        |  Mart ve sonrası
            20260101        20260201        20260301
```

- **Tarih için `RANGE RIGHT` kullanın.** Sınır değeri sağdaki partition'a aittir: 1 Şubat, Şubat partition'ına gider. `RANGE LEFT`'te aynı değer Ocak partition'ına düşer.
- **Aralık dışı satır hata vermez.** Bütün değerler bir partition'a uyar: eski tarihler ilkine, ileri tarihler sonuncusuna, `NULL` ilkine gider. Bu yüzden yeni sınır eklemeyi unutmak sessizce son partition'ı büyütür ([8.2](#82-yeni-partition-eklemek)).
- **Partition elimination:** sorguda partition kolonu, **doğru veri tipiyle** varsa SQL Server ilgisiz partition'lara bakmaz ([2.1](#21-elimination-neden-çalışmıyor)).
- **Hizalı (aligned) index:** tabloyla aynı şekilde bölünmüş index. `SWITCH` ve partition bazında `TRUNCATE` için bütün index'ler hizalı olmalıdır.

---

## 2. Ne zaman işe yarar?

**Asıl kazanç eski veriyi silmektir.** Bir aylık veri (yaklaşık 430.000 satır) kaldırıldı:

| | Süre | Log |
|---|---|---|
| Normal tabloda `DELETE` | 5,8 sn | 182 MB |
| `TRUNCATE TABLE ... WITH (PARTITIONS (n))` | 1 ms'nin altında | 0,004 MB |
| Partition'ı `SWITCH` ile ayrı tabloya çıkarmak | 1 ms'nin altında | 0,004 MB |

**Sorgular otomatik hızlanmaz.** Aynı veri, tek tablo ve aylık partition'lar:

| Sorgu | Tek tablo | Partition'lı |
|---|---|---|
| Müşterinin son bir aydaki siparişleri | 0,27 ms | **0,06 ms** |
| Bir ayın toplamı | 80 ms | **15 ms** |
| Bir ayın toplamı, tarih **yanlış tiple** verilmiş ([2.1](#21-elimination-neden-çalışmıyor)) | 80 ms | 107 ms |
| `WHERE id = ... AND order_date = ...` | 0,013 ms | 0,013 ms |
| `WHERE id = ...`, tarih yok | **0,01 ms** | 0,08 ms |
| Müşterinin bütün siparişleri, tarih yok | **0,37 ms** | 0,60 ms |
| Bütün tabloyu toplama | **92 ms** | 116 ms |

Sorguda partition kolonu yoksa SQL Server bütün partition'ların index'ine tek tek bakar.

| Partition'layın | Partition'lamayın |
|---|---|
| Belli bir yaştan eski veriyi düzenli siliyor ya da arşivliyorsanız | Tek beklentiniz "sorgular hızlansın" ise; önce index'lere bakın |
| Bakımı (rebuild, sıkıştırma, istatistik) parça parça yapmak istiyorsanız | Sorguların çoğu partition kolonunu içermiyorsa |
| Toplu yüklemeyi `SWITCH` ile tabloya anında eklemek istiyorsanız | Tablo küçükse |

### 2.1 Elimination neden çalışmıyor?

Partition'lı tablolarda en sık gözden kaçan konu budur. Karşılaştırdığınız değerin tipi, kolonun tipiyle **birebir aynı** olmalıdır; hassasiyet (`(3)`) dahil. Değilse sorgu doğru sonuç verir ama bütün partition'lara bakar, hata ya da uyarı görünmez.

Aynı sorgunun okuduğu partition sayısı (29 partition, istenen veri tek partition'da):

| Kolon tipi | `>= '20260601'` | Aynı tipte değişken | `datetime2(7)` değişken | `datetime` değişken |
|---|---|---|---|---|
| `date` | 1 | 1 | **29** | **29** |
| `datetime` | 1 | 1 | **29** | 1 |
| `datetime2(0)`, `datetime2(3)` | **29** | 1 | **29** | **29** |
| `datetime2(7)` | 1 | 1 | 1 | **29** |

Sonuç 2019, 2022 ve 2025'te aynıydı. Fonksiyonlarda da kural değişmez:

| Koşul (kolon `datetime2(3)`) | Elimination |
|---|---|
| `order_date >= CAST('20260601' AS datetime2(3))` | Var |
| `order_date >= CAST(DATEADD(day, -7, SYSDATETIME()) AS datetime2(3))` | Var |
| `order_date >= DATEADD(day, -7, SYSDATETIME())` | **Yok** |
| `order_date >= DATEADD(day, -7, GETDATE())` | **Yok** |
| `CAST(order_date AS date) = '20260601'` | **Yok** |

**Ne yapmalı:**
- Prosedür ve uygulama parametrelerini kolonla aynı tipte tanımlayın.
- Yeni tablo tasarlıyorsanız `date` ya da `datetime2(7)` seçin; metinle yazılan tarihler bu tiplerde sorun çıkarmadı.
- Gerçek execution plan'da `Actual Partition Count` değerini kontrol edin.

### 2.2 Edition

| Özellik | Enterprise / Developer | Standard |
|---|---|---|
| Partition'lı tablo, `SWITCH`, `SPLIT`, `TRUNCATE ... WITH (PARTITIONS)` | Var | Var |
| `ONLINE = ON` ile index oluşturma ve rebuild | Var | **Yok** (`Msg 1712`) |

Standard'da kesintisiz dönüşüm için tek yol [Online 2](#7-online-2-trigger-ile-eşitle-arka-planda-doldur)'dir.

---

## 3. Başlamadan önce

1. **Primary key değişecek.** Partition'lı bir unique index, partition kolonunu içermek zorundadır: `(id)` yerine `(id, order_date)`.
   - Veritabanı artık `id`'nin tek başına tekrar etmesini engellemez. Testte aynı `id` iki ayrı aya yazılabildi. `id` `IDENTITY` ise pratikte sorun olmaz.
   - `id`'nin tekilliği şartsa yalnızca `[PRIMARY]` üzerinde, bölünmemiş bir `UNIQUE` index bırakabilirsiniz. Bedeli: index hizasız olur, `SWITCH` ve partition bazında `TRUNCATE` hata verir.
2. **Bu tabloya foreign key veren tablolar.**
   - Primary key, ona bağlı foreign key varken silinemez (`Msg 3725`).
   - Foreign key ile başvurulan tabloda `TRUNCATE` ve dışarı `SWITCH` çalışmaz. Eski veriyi hızlı silmek istiyorsanız bu foreign key'lerden vazgeçmeniz gerekir.
3. **Trigger eklenecekse `OUTPUT` kontrolü** (yalnızca Online 2). Uygulama `INSERT ... OUTPUT inserted.id` kullanıyorsa, tabloda trigger varken hata alır (`Msg 334`). Bazı ORM araçları bunu kendiliğinden kullanır; önce test ortamında deneyin.
4. **Log alanı.** Dönüşüm, tablonun kat kat fazlası log üretebilir ([4](#4-hangi-yöntem)). Log yedeği sıklığını ve disk alanını buna göre ayarlayın; Always On ikincilleri de bu log'u almak zorundadır.
5. **Yetkiler ve view'lar.** Tablo yerinde dönüştürülürse hiçbir şey değişmez. Yeni tablo + isim değişimi yönteminde view ve prosedürler yeni tabloyu ismiyle bulur, ama tabloya verilmiş `GRANT`'ler ve trigger'lar **taşınmaz**.

Tabloya bağlı nesneler:

```sql
SELECT 'foreign key' AS type, OBJECT_SCHEMA_NAME(parent_object_id) + '.' + OBJECT_NAME(parent_object_id) AS object
FROM sys.foreign_keys WHERE referenced_object_id = OBJECT_ID('dbo.orders')
UNION ALL
SELECT 'trigger', name FROM sys.triggers WHERE parent_id = OBJECT_ID('dbo.orders')
UNION ALL
SELECT 'grant', USER_NAME(grantee_principal_id) + ': ' + permission_name COLLATE DATABASE_DEFAULT
FROM sys.database_permissions WHERE class = 1 AND major_id = OBJECT_ID('dbo.orders')
UNION ALL
SELECT 'view or procedure', referencing_schema_name + '.' + referencing_entity_name
FROM sys.dm_sql_referencing_entities('dbo.orders', 'OBJECT');
```

---

## 4. Hangi yöntem?

| | Offline: yerinde | Offline: kopyala | Online 1: `ONLINE = ON` | Online 2: trigger ile eşitle |
|---|---|---|---|---|
| Edition | Hepsi | Hepsi | Enterprise | Hepsi |
| Uygulama ne kadar bekledi | Okuma ve yazma **16–32 sn** | Yazma **22–23 sn**, okuma çalıştı | Uzun kesinti yok | Geçişte **0,2 sn** |
| Yük altında en uzun yazma | 32 sn | 23 sn | 6 sn | 1 sn |
| Toplam süre | 16–32 sn | 22–23 sn | 5 dk | 2,5 dk |
| Uygulama hatası | Yok | Yok | **61 deadlock** (silmelerin %1,3'ü) | Yok |
| Log | 1,4 GB | 1,4 GB | **18,7 GB** | 5,8 GB |
| Ek disk (en yüksek) | 1,3 GB | 1,3 GB + 0,9 GB tempdb | 2,5 GB | 2,4 GB |
| Geri dönüş | Yeniden dönüştürmek gerekir | Eski tablo durur; geçişten sonraki yazmalar onda yoktur | Yeniden dönüştürmek gerekir | Kolay: eski tablo güncel tutulur |
| Zorluk | Kolay | Kolay | Orta | Zor |

- Log satırı, uygulamanın o süredeki kendi log'unu da içerir. Yerinde yöntemin süresi iki denemede 16 ve 32 sn çıktı; pencerenizi geniş tutun.
- **Bakım pencereniz varsa:** offline. Okumaların sürmesi ve eski tablonun yedek kalması için kopyalama yöntemini seçin.
- **Kesinti yok, clustered index primary key:** Online 2. En sık görülen tablo yapısı budur; bu testte `ONLINE = ON` hem daha uzun sürdü hem üç kat fazla log üretti hem de uygulamaya hata verdirdi.
- **Kesinti yok, Enterprise, clustered index primary key değil:** Online 1'in [kolay yolu](#61-clustered-index-primary-key-değilse).

Yöntemi önce verinin bir kopyasında deneyin. Örneklerdeki tablo, kolon ve tarihleri kendinizinkilerle değiştirin.

**Her yöntemin ilk adımı aynıdır:** function ve scheme. Bu blok 2025-01-01'den 2027-04-01'e kadar aylık 28 sınır, yani 29 partition oluşturur. Tabloya dokunmaz.

```sql
DECLARE @first date = '20250101', @months int = 28;
DECLARE @bounds nvarchar(max), @sql nvarchar(max);

SELECT @bounds = STRING_AGG(CONVERT(nvarchar(max), QUOTENAME(CONVERT(char(8), DATEADD(month, n, @first), 112), '''')), ', ')
                 WITHIN GROUP (ORDER BY n)
FROM (SELECT TOP (@months) ROW_NUMBER() OVER (ORDER BY object_id) - 1 AS n FROM sys.all_objects) x;

SET @sql = N'CREATE PARTITION FUNCTION pf_orders (datetime2(3)) AS RANGE RIGHT FOR VALUES (' + @bounds + N')';
EXEC (@sql);
CREATE PARTITION SCHEME ps_orders AS PARTITION pf_orders ALL TO ([PRIMARY]);
```

- Function'ın veri tipi kolonunkiyle **aynı** olmalıdır (`datetime2(3)`).
- İlk ve son partition boş kalsın diye sınırlar en eski veriden başlar, en yeniden sonra biter.

---

## 5. Offline

### 5.1 Yerinde: index'leri partition scheme üzerinde yeniden oluştur

En kısa yol. Tablo işlem boyunca tamamen kilitlidir.

```sql
SET XACT_ABORT ON;
SET LOCK_TIMEOUT 5000;
BEGIN TRANSACTION;
SELECT TOP (0) id FROM dbo.orders WITH (TABLOCKX, HOLDLOCK);

DROP INDEX IX_orders_customer ON dbo.orders;
DROP INDEX IX_orders_date ON dbo.orders;
ALTER TABLE dbo.orders DROP CONSTRAINT PK_orders;

ALTER TABLE dbo.orders ADD CONSTRAINT PK_orders PRIMARY KEY CLUSTERED (id, order_date) ON ps_orders (order_date);
CREATE INDEX IX_orders_customer ON dbo.orders (customer_id) ON ps_orders (order_date);
CREATE INDEX IX_orders_date ON dbo.orders (order_date) ON ps_orders (order_date);
COMMIT;
```

- Diğer index'leri **önce** silin. Clustered index değişince hepsi yeniden yazılır; dururlarsa aynı iş iki kez yapılır.
- `XACT_ABORT ON` sayesinde bir adım hata alırsa hepsi geri alınır ve tablo eski haline döner.

### 5.2 Kopyalayarak: okumalar açık kalır

Yeni tablo doldurulurken yalnızca yazmalar bekler. Eski tablo yedek olarak elde kalır.

```sql
CREATE TABLE dbo.orders_new (
  id          bigint IDENTITY(1,1) NOT NULL,
  customer_id int NOT NULL,
  order_date  datetime2(3) NOT NULL,
  status      varchar(10) NOT NULL,
  amount      decimal(12,2) NOT NULL,
  note        varchar(100) NULL,
  CONSTRAINT PK_orders_new PRIMARY KEY CLUSTERED (id, order_date) ON ps_orders (order_date)
) ON ps_orders (order_date);
ALTER TABLE dbo.orders_new WITH CHECK ADD CONSTRAINT FK_orders_new_customers
  FOREIGN KEY (customer_id) REFERENCES dbo.customers (id);
```

```sql
SET XACT_ABORT ON;
SET LOCK_TIMEOUT 5000;
BEGIN TRANSACTION;
SELECT TOP (0) id FROM dbo.orders WITH (TABLOCK, HOLDLOCK);

SET IDENTITY_INSERT dbo.orders_new ON;
INSERT INTO dbo.orders_new WITH (TABLOCK) (id, customer_id, order_date, status, amount, note)
SELECT id, customer_id, order_date, status, amount, note FROM dbo.orders;
SET IDENTITY_INSERT dbo.orders_new OFF;

CREATE INDEX IX_orders_customer ON dbo.orders_new (customer_id) ON ps_orders (order_date);
CREATE INDEX IX_orders_date ON dbo.orders_new (order_date) ON ps_orders (order_date);

DECLARE @last bigint = IDENT_CURRENT('dbo.orders');
DBCC CHECKIDENT ('dbo.orders_new', RESEED, @last) WITH NO_INFOMSGS;
EXEC sp_rename 'dbo.orders', 'orders_old';
EXEC sp_rename 'dbo.orders_new', 'orders';
COMMIT;
```

- **Foreign key'i kopyalamadan önce, boş tabloya ekleyin.** Transaction içinde eklenince testte `Msg 1222` (lock timeout) ile her şey geri alındı: foreign key `customers` tablosunda kilit ister, o kilidi de bizim beklettiğimiz `INSERT`'ler tutar.
- Bekleyen yazmalar `COMMIT`'ten sonra yeni tabloya gitti, hiçbiri hata almadı. Uygulamanızda sorgu zaman aşımı varsa önce uygulamayı durdurun.
- Yetkileri yeni tabloya verin. Birkaç gün sonra `DROP TABLE dbo.orders_old;` ile yeri geri alın.

---

## 6. Online 1: `ONLINE = ON` ile yerinde

Enterprise ya da Developer gerekir.

### 6.1 Clustered index primary key değilse

Kolay durum. Clustered index `order_date` üzerinde, primary key ayrı ve nonclustered ise her index tek komutla taşınır:

```sql
CREATE CLUSTERED INDEX CIX_orders ON dbo.orders (order_date)
  WITH (DROP_EXISTING = ON, ONLINE = ON) ON ps_orders (order_date);
CREATE INDEX IX_orders_customer ON dbo.orders (customer_id)
  WITH (DROP_EXISTING = ON, ONLINE = ON) ON ps_orders (order_date);
```

Testte 46 sn sürdü, 7,9 GB log üretti ve uygulama hata almadı. En uzun yazma 5,2 sn bekledi: online işlem başta ve sonda kısa bir kilit alır, o sırada kuyruk oluşabilir.

Primary key `[PRIMARY]` üzerinde, `id` tek başına unique olarak kalabilir; ama hizasızdır ([3](#3-başlamadan-önce)).

### 6.2 Clustered index primary key ise

Primary key'in kolonları `DROP_EXISTING` ile değiştirilemez (`Msg 1907`). Constraint'i silip yeniden oluşturmak gerekir. Arada `id` ile aramalar yavaşlamasın diye önce geçici bir index oluşturulur:

```sql
CREATE UNIQUE INDEX UX_orders_tmp ON dbo.orders (id, order_date) WITH (ONLINE = ON) ON ps_orders (order_date);

ALTER TABLE dbo.orders DROP CONSTRAINT PK_orders WITH (ONLINE = ON);

ALTER TABLE dbo.orders ADD CONSTRAINT PK_orders PRIMARY KEY CLUSTERED (id, order_date)
  WITH (ONLINE = ON) ON ps_orders (order_date);

CREATE INDEX IX_orders_customer ON dbo.orders (customer_id)
  WITH (DROP_EXISTING = ON, ONLINE = ON) ON ps_orders (order_date);
CREATE INDEX IX_orders_date ON dbo.orders (order_date)
  WITH (DROP_EXISTING = ON, ONLINE = ON) ON ps_orders (order_date);

DROP INDEX UX_orders_tmp ON dbo.orders;
```

- Testte 5 dakika sürdü, 18,7 GB log üretti. Constraint silinince tablo heap'e döner; tablo ve bütün index'ler iki kez yeniden yazılır.
- Uygulamanın 61 `DELETE` komutu deadlock hatası (`Msg 1205`) aldı, en uzun yazma 6 sn sürdü. Uygulamanız deadlock'ta yeniden denemiyorsa bu yöntemi kullanmayın.
- Adımlar ayrı ayrı tamamlanır. Arada durursa tablo çalışır durumda kalır; kaldığınız adımdan devam edin.

---

## 7. Online 2: trigger ile eşitle, arka planda doldur

Bütün edition'larda çalışır.

1. Yeni, boş partition'lı tablo oluşturulur.
2. Eski tabloya gelen her değişikliği yeni tabloya da yazan bir trigger eklenir.
3. Eski satırlar küçük parçalar halinde kopyalanır.
4. İki tablo karşılaştırılır.
5. İsimler değiştirilir.

**Adım 1: Yeni tablo.** [5.2](#52-kopyalayarak-okumalar-açık-kalır)'deki ilk blokla `orders_new`'i oluşturun, sonra index'lerini ekleyin:

```sql
CREATE INDEX IX_orders_customer ON dbo.orders_new (customer_id) ON ps_orders (order_date);
CREATE INDEX IX_orders_date ON dbo.orders_new (order_date) ON ps_orders (order_date);
```

**Adım 2: Trigger'lar.** İkincisi, geçişten sonra eski tabloyu güncel tutmak içindir ve şimdilik kapalıdır.

```sql
CREATE TRIGGER dbo.trg_orders_reverse ON dbo.orders_new WITH EXECUTE AS OWNER
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
  SET NOCOUNT ON;
  DELETE o FROM dbo.orders_old o JOIN deleted d ON d.id = o.id;
  IF EXISTS (SELECT 1 FROM inserted)
  BEGIN
    SET IDENTITY_INSERT dbo.orders_old ON;
    INSERT INTO dbo.orders_old (id, customer_id, order_date, status, amount, note)
    SELECT id, customer_id, order_date, status, amount, note FROM inserted;
    SET IDENTITY_INSERT dbo.orders_old OFF;
  END
END
GO
DISABLE TRIGGER dbo.trg_orders_reverse ON dbo.orders_new;
GO
CREATE TRIGGER dbo.trg_orders_sync ON dbo.orders WITH EXECUTE AS OWNER
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
  SET NOCOUNT ON;
  DELETE n FROM dbo.orders_new n JOIN deleted d ON d.id = n.id AND d.order_date = n.order_date;
  IF EXISTS (SELECT 1 FROM inserted)
  BEGIN
    SET IDENTITY_INSERT dbo.orders_new ON;
    INSERT INTO dbo.orders_new (id, customer_id, order_date, status, amount, note)
    SELECT id, customer_id, order_date, status, amount, note FROM inserted;
    SET IDENTITY_INSERT dbo.orders_new OFF;
  END
END
GO
```

- `EXECUTE AS OWNER` gereklidir: `IDENTITY_INSERT` tabloda `ALTER` yetkisi ister, uygulama kullanıcısında bu yoktur.
- `TRUNCATE TABLE` trigger'ı çalıştırmaz. Bu süre boyunca tabloda `TRUNCATE` ve kolon değişikliği yapmayın.

**Adım 3: Eski satırları kopyalamak.** Her parça ayrı `COMMIT` edilir.

```sql
CREATE PROCEDURE dbo.orders_backfill @from bigint, @to bigint, @batch int = 4000
AS
BEGIN
  SET NOCOUNT ON;
  SET DEADLOCK_PRIORITY LOW;
  SET LOCK_TIMEOUT 500;
  DECLARE @v bigint = @from, @end bigint;
  SET IDENTITY_INSERT dbo.orders_new ON;
  WHILE @v <= @to
  BEGIN
    SET @end = IIF(@v + @batch - 1 < @to, @v + @batch - 1, @to);
    BEGIN TRY
      BEGIN TRANSACTION;
      INSERT INTO dbo.orders_new (id, customer_id, order_date, status, amount, note)
      SELECT o.id, o.customer_id, o.order_date, o.status, o.amount, o.note
      FROM dbo.orders o WITH (REPEATABLEREAD)
      WHERE o.id BETWEEN @v AND @end
        AND NOT EXISTS (SELECT 1 FROM dbo.orders_new n WHERE n.id = o.id AND n.order_date = o.order_date);
      COMMIT;
      SET @v = @end + 1;
    END TRY
    BEGIN CATCH
      IF XACT_STATE() <> 0 ROLLBACK;
      IF ERROR_NUMBER() NOT IN (1205, 1222, 2627) THROW;
      RAISERROR ('batch starting at id %I64d will be retried', 0, 1, @v) WITH NOWAIT;
      WAITFOR DELAY '00:00:00.200';
    END CATCH
  END
END
GO
```

En büyük `id`'yi bulun, aralığı bölüp ayrı oturumlarda çalıştırın. Testte dört oturum 10 milyon satırı 143 saniyede kopyaladı:

```sql
SELECT MIN(id) AS min_id, MAX(id) AS max_id FROM dbo.orders;
EXEC dbo.orders_backfill 1, 2500000;
```

- **`REPEATABLEREAD`'i kaldırmayın.** Onsuz, kopyalama sırasında silinen satır yeni tabloda geri gelir. Testte `READ_COMMITTED_SNAPSHOT` kapalıyken de açıkken de bu oldu; ipucuyla fark çıkmadı.
- **`@batch` değerini 5.000'in altında tutun.** Tek komut yaklaşık 5.000 kilide ulaşınca SQL Server bütün tabloyu kilitlemeye geçebilir.
- Uygulamayla çakışınca geri çekilen kopyalama olur: testte 29 parça kendiliğinden yeniden denendi, uygulama hiç hata almadı. En uzun yazma 1 sn sürdü; 48.000 yazmanın %5'i 100 ms'yi geçti.
- Yarıda kalırsa aynı aralıkla yeniden başlatın; kopyalanmış satırlar atlanır.

**Adım 4: Kontrol.** `SNAPSHOT`, uygulama çalışırken iki tabloyu aynı andaki haliyle okur. Satır sayıları eşit, `different_rows` sıfır olmalıdır. Testte 6 sn sürdü.

```sql
ALTER DATABASE CURRENT SET ALLOW_SNAPSHOT_ISOLATION ON;
UPDATE STATISTICS dbo.orders_new;
GO
SET TRANSACTION ISOLATION LEVEL SNAPSHOT;
BEGIN TRANSACTION;
SELECT 'old' AS t, COUNT_BIG(*) AS row_count, SUM(amount) AS amount FROM dbo.orders
UNION ALL
SELECT 'new', COUNT_BIG(*), SUM(amount) FROM dbo.orders_new;

SELECT COUNT_BIG(*) AS different_rows
FROM (SELECT id, customer_id, order_date, status, amount, note FROM dbo.orders
      EXCEPT
      SELECT id, customer_id, order_date, status, amount, note FROM dbo.orders_new) x;
COMMIT;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
```

**Adım 5: Geçiş.** Testte kilit 0,2 sn tutuldu. Yetkileri önceden `orders_new`'e verin.

```sql
SET XACT_ABORT ON;
SET LOCK_TIMEOUT 2000;
DECLARE @last bigint;
BEGIN TRANSACTION;
SELECT TOP (0) id FROM dbo.orders WITH (TABLOCKX, HOLDLOCK);
DISABLE TRIGGER dbo.trg_orders_sync ON dbo.orders;
SET @last = IDENT_CURRENT('dbo.orders');
DBCC CHECKIDENT ('dbo.orders_new', RESEED, @last) WITH NO_INFOMSGS;
EXEC sp_rename 'dbo.orders', 'orders_old';
EXEC sp_rename 'dbo.orders_new', 'orders';
ENABLE TRIGGER dbo.trg_orders_reverse ON dbo.orders;
COMMIT;
```

`Msg 1222` (lock timeout) alırsanız işlem geri alınmıştır; tekrar deneyin. Eşitleme sürdüğü için veri kaybı olmaz.

**Geri dönüş.** Eski tablo güncel olduğu için yalnızca isimler geri değişir:

```sql
SET XACT_ABORT ON;
SET LOCK_TIMEOUT 2000;
DECLARE @last bigint;
BEGIN TRANSACTION;
SELECT TOP (0) id FROM dbo.orders WITH (TABLOCKX, HOLDLOCK);
DISABLE TRIGGER dbo.trg_orders_reverse ON dbo.orders;
SET @last = IDENT_CURRENT('dbo.orders');
DBCC CHECKIDENT ('dbo.orders_old', RESEED, @last) WITH NO_INFOMSGS;
EXEC sp_rename 'dbo.orders', 'orders_new';
EXEC sp_rename 'dbo.orders_old', 'orders';
COMMIT;
```

**Her şey yolundaysa**, birkaç gün sonra temizlik:

```sql
DROP TRIGGER dbo.trg_orders_reverse;
DROP TABLE dbo.orders_old;
DROP PROCEDURE dbo.orders_backfill;
```

`ALLOW_SNAPSHOT_ISOLATION`'ı yalnızca bunun için açtıysanız kapatın: `ALTER DATABASE CURRENT SET ALLOW_SNAPSHOT_ISOLATION OFF;`

---

## 8. Günlük bakım

### 8.1 Hangi komut kimi bekletir?

Bir oturum **başka bir partition'daki** satırı güncelleyip transaction'ı 4 saniye açık tuttu. O sırada bakım komutu, ardından başka bir oturumdan basit bir `SELECT` çalıştırıldı (SQL Server 2025, 8 çekirdek):

| Komut | Komut bekledi mi? | Arkadan gelen `SELECT` bekledi mi? |
|---|---|---|
| `SPLIT RANGE` (boş partition) | 3,3 sn | **2,7 sn** |
| `MERGE RANGE` (boş partition) | 3,5 sn | **2,9 sn** |
| `SWITCH` | 3,3 sn | **2,7 sn** |
| `SWITCH ... WAIT_AT_LOW_PRIORITY` | 3,3 sn | Hayır |
| `TRUNCATE TABLE ... WITH (PARTITIONS (n))` | 3,3 sn | **2,7 sn** |
| `ALTER INDEX ... REBUILD PARTITION = n` | 3,3 sn | **2,7 sn** |
| Aynısı, `ONLINE = ON` | 3,4 sn | Hayır |

- Bu komutların kendisi milisaniyeler sürer; tehlikeli olan kilidi **beklerken** arkada oluşan kuyruktur.
- Her birinden önce `SET LOCK_TIMEOUT 2000;` yazın. Testte 1.000 ms ile `SPLIT` 1 sn sonra vazgeçti, arkadaki `SELECT` 0,5 sn bekledi.
- 16 ve üzeri çekirdekte arkadan gelen sorgular bazen bekler bazen beklemez. Sebep SQL Server'ın kilitleri çekirdeklere bölmesidir. Tek bir denemede bekleme görmemeniz komutun güvenli olduğu anlamına gelmez.

### 8.2 Yeni partition eklemek

**Sınırı, tarihi gelmeden ekleyin.** `SPLIT`, yeni sınırın ötesindeki satırları taşır. 464.000 satırlık partition'da:

| `SPLIT` | Süre | Log |
|---|---|---|
| Yeni sınırdan sonra satır yok | 41 ms | 0 |
| Satırların yarısı yeni sınırdan sonra | 3,4 sn | 146 MB |

Taşıma sürerken tablo kilitlidir ve süre satır sayısıyla büyür.

[create_future_partitions.sql](create_future_partitions.sql) son sınırdan itibaren gereken komutları üretir. Kendisi hiçbir şeyi değiştirmez; çıktıyı inceleyip çalıştırın:

```sql
SET LOCK_TIMEOUT 2000;
ALTER PARTITION SCHEME [ps_orders] NEXT USED [PRIMARY];
ALTER PARTITION FUNCTION [pf_orders]() SPLIT RANGE (CONVERT(datetime2(3), '2027-05-01T00:00:00', 126));
```

- Her `SPLIT`'ten önce `NEXT USED` gerekir. Unutulursa `SPLIT` yapılmaz (`Msg 7710`).
- Aynı function'ı kullanan **bütün tablolar** bölünür. Her büyük tabloya kendi function'ını verin.

### 8.3 Eski partition'ı silmek

```sql
DECLARE @p int = $PARTITION.pf_orders('20250115');
SET LOCK_TIMEOUT 2000;
TRUNCATE TABLE dbo.orders WITH (PARTITIONS (@p));
ALTER PARTITION FUNCTION pf_orders() MERGE RANGE ('20250101');
```

- Partition numaraları `MERGE` ve `SPLIT` sonrası kayar. Numarayı elle yazmayın, `$PARTITION` ile bulun.
- `MERGE`'ten önce iki komşu partition'ın da boş olduğundan emin olun. İki dolu partition'ı birleştirmek testte 1 sn sürdü ve 69 MB log üretti.

**Arşivlemek istiyorsanız** `SWITCH` ile partition'ı ayrı bir tabloya çıkarın. Hedef tablo boş olmalı, aynı kolonlara, aynı index'lere sahip olmalı ve aynı filegroup'ta durmalıdır:

```sql
CREATE TABLE dbo.orders_archive (
  id          bigint NOT NULL,
  customer_id int NOT NULL,
  order_date  datetime2(3) NOT NULL,
  status      varchar(10) NOT NULL,
  amount      decimal(12,2) NOT NULL,
  note        varchar(100) NULL,
  CONSTRAINT PK_orders_archive PRIMARY KEY CLUSTERED (id, order_date)
);
CREATE INDEX IX_orders_customer ON dbo.orders_archive (customer_id);
CREATE INDEX IX_orders_date ON dbo.orders_archive (order_date);

DECLARE @p int = $PARTITION.pf_orders('20250215');
ALTER TABLE dbo.orders SWITCH PARTITION @p TO dbo.orders_archive
  WITH (WAIT_AT_LOW_PRIORITY (MAX_DURATION = 1 MINUTES, ABORT_AFTER_WAIT = SELF));
```

`WAIT_AT_LOW_PRIORITY` kuyruk oluşturmadan bekler; süre dolunca `SELF` komutu iptal eder.

### 8.4 Toplu veri yüklemek

Veriyi ayrı bir tabloya yükleyip anında tabloya ekleyebilirsiniz. Yüklenen tabloda, satırların o aralıkta olduğunu garanti eden bir `CHECK` şarttır; yoksa `Msg 4982` alırsınız:

```sql
ALTER TABLE dbo.orders_archive WITH CHECK ADD CONSTRAINT CK_orders_archive
  CHECK (order_date >= '20250201' AND order_date < '20250301');
ALTER TABLE dbo.orders_archive WITH CHECK ADD CONSTRAINT FK_orders_archive_customers
  FOREIGN KEY (customer_id) REFERENCES dbo.customers (id);
DECLARE @p int = $PARTITION.pf_orders('20250215');
ALTER TABLE dbo.orders_archive SWITCH TO dbo.orders PARTITION @p;
```

### 8.5 Rebuild, sıkıştırma ve istatistik

Bütün tablo yerine yalnızca gereken partition'ı işleyin:

| `ALTER INDEX PK_orders ... REBUILD` | Süre | Log |
|---|---|---|
| Bütün tablo | 5,2 sn | 733 MB |
| Tek partition | 0,8 sn | 39 MB |
| Tek partition, `DATA_COMPRESSION = PAGE` | 0,3 sn | 26 MB |

Artık değişmeyen eski aylar sıkıştırmaya en uygun olanlardır. Bir ayın verisi (tablo kısmı) 38 MB'tan 25 MB'a indi.

```sql
ALTER INDEX PK_orders ON dbo.orders REBUILD PARTITION = 10 WITH (ONLINE = ON, DATA_COMPRESSION = PAGE);
```

Standard'da `ONLINE = ON` kısmını çıkarın.

İstatistikler varsayılan olarak bütün tablo içindir. `INCREMENTAL` istatistik yalnızca değişen partition'ı okuyarak güncellenir; testte 1 sn yerine 0,1 sn sürdü:

```sql
CREATE STATISTICS ST_orders_status ON dbo.orders (status) WITH FULLSCAN, INCREMENTAL = ON;
UPDATE STATISTICS dbo.orders (ST_orders_status) WITH RESAMPLE ON PARTITIONS (24);
```

### 8.6 Lock escalation

Varsayılan ayar `TABLE`'dır: tek partition'da çok satır değiştiren bir komut **bütün tabloyu** kilitleyebilir. `AUTO`, kilidi o partition'da tutar.

Testte bir oturum Nisan partition'ında 20.000 satır güncelleyip transaction'ı 3 sn açık tuttu; başka bir oturum Ocak'taki bir satırı güncelledi:

| `LOCK_ESCALATION` | Alınan kilit | Ocak'taki güncelleme |
|---|---|---|
| `TABLE` (varsayılan) | Tabloda `X` | 2,1 sn bekledi |
| `AUTO` | Yalnızca partition'da `X` | Beklemedi |

```sql
ALTER TABLE dbo.orders SET (LOCK_ESCALATION = AUTO);
```

### 8.7 Kontrol scriptleri

| Script | Ne gösterir |
|---|---|
| [partition_candidates.sql](partition_candidates.sql) | Partition'lanabilecek büyük tablolar: tarih kolonları, clustered key, primary key, gelen foreign key'ler |
| [partition_overview.sql](partition_overview.sql) | Partition'lı tablolar ve her partition'ın sınırları, satır sayısı, boyutu, sıkıştırması, filegroup'u |
| [partition_problems.sql](partition_problems.sql) | Biten sınırlar, dolu son partition, hizasız index'ler |
| [create_future_partitions.sql](create_future_partitions.sql) | Gelecek partition'ların komutları |

[partition_problems.sql](partition_problems.sql)'i her gün çalıştırın. Ayrıntılar [README](../README.md#partitioning)'de.

---

## 9. Sık görülen hatalar

| Hata | Sebep ve çözüm |
|---|---|
| `Msg 1908` Partition columns for a unique index must be a subset of the index key | Unique index ya da primary key partition kolonunu içermiyor. [3](#3-başlamadan-önce) |
| `Msg 1907` Cannot recreate index | Primary key'in kolonları `DROP_EXISTING` ile değişmez. [6.2](#62-clustered-index-primary-key-ise) |
| `Msg 3725` The constraint is being referenced by table | Primary key'e bağlı foreign key var. [3](#3-başlamadan-önce) |
| `Msg 7710` does not have any next used filegroup | `SPLIT`'ten önce `ALTER PARTITION SCHEME ... NEXT USED` çalıştırın |
| `Msg 3756` / `Msg 7733` index is not partitioned | Hizasız index var. [partition_problems.sql](partition_problems.sql) hangisi olduğunu gösterir |
| `Msg 4712` / `Msg 4967` referenced by a FOREIGN KEY constraint | Tabloya başvuran foreign key varken `TRUNCATE` ve dışarı `SWITCH` yapılamaz |
| `Msg 4905` The target table must be empty | `SWITCH` hedefi boş olmalı |
| `Msg 4982` Check constraints of source table allow values that are not allowed by range | [8.4](#84-toplu-veri-yüklemek) |
| `Msg 1712` Online index operations can only be performed in Enterprise edition | Standard edition. [2.2](#22-edition) |
| `Msg 334` OUTPUT clause without INTO clause | Tabloda trigger var. [3](#3-başlamadan-önce) |
| `Msg 1222` Lock request time out period exceeded | `LOCK_TIMEOUT` doldu, komut hiçbir şeyi değiştirmedi; tekrar deneyin |

---

## 10. Dönüşüm sonrası kontrol listesi

- [ ] Satır sayısı öncekiyle aynı mı?
- [ ] Yeni `INSERT` doğru partition'a ve doğru `id` ile yazılıyor mu? `SELECT TOP (5) $PARTITION.pf_orders(order_date) AS p, * FROM dbo.orders ORDER BY id DESC;`
- [ ] [partition_problems.sql](partition_problems.sql) hizasız index gösteriyor mu?
- [ ] Yeni tablo yöntemi kullandıysanız `GRANT`'ler ve trigger'lar yeni tabloda mı?
- [ ] En sık çalışan sorguların planında `Actual Partition Count` beklediğiniz gibi mi? ([2.1](#21-elimination-neden-çalışmıyor))
- [ ] Gelecek sınırları ekleyen bir SQL Server Agent işi kuruldu mu?
- [ ] Log yedekleri ve Always On ikincilleri yetişti mi?
- [ ] Eski tablo ne zaman silinecek?
