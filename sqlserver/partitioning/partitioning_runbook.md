# SQL Server partitioning: büyük bir tabloyu parçalara bölmek

Bu doküman büyük bir tabloyu nasıl parçalara böleceğinizi (partitioning) anlatır. Sonunda şunları yapabiliyor olacaksınız:

- Bir tabloyu bölmenin **işe yarayıp yaramayacağına** karar vermek
- Çalışan bir tabloyu **kesintili** ya da **kesintisiz** olarak bölmek
- Bölünmüş tablonun **günlük bakımını** yapmak

Daha önce hiç partitioning kullanmamış olabilirsiniz. Önce kavramları, sonra adımları göreceksiniz. Her adımda ne yaptığımızı ve neden yaptığımızı okuyacak, ardından komutu çalıştıracaksınız.

> Dönüşüm ve sorgu süreleri SQL Server 2022 Developer üzerinde, bir dizüstü bilgisayarda ölçüldü. Bütün SQL blokları 2019, 2022 ve 2025'te çalıştırıldı; 2025'te Standard özellik kümesiyle de denendi. Sizin sunucunuzda süreler farklı çıkar. Yöntemler arasındaki fark ise yol gösterir.

### Nereden başlamalı?

| Durumunuz | Okuyun |
|---|---|
| Partitioning'i hiç bilmiyorum | [Büyük resim](#büyük-resim), [1](#1-partitioning-nedir), [2](#2-ne-zaman-işe-yarar) |
| Mevcut tabloyu böleceğim | [3](#3-başlamadan-önce), sonra [4](#4-hangi-yöntem) |
| Tablo zaten bölünmüş, bakımını yapacağım | [8](#8-günlük-bakım) |
| Sorgum bölünmüş tabloda yavaş | [2.1](#21-elimination-neden-çalışmıyor) |
| Bir hata aldım | [9](#9-sık-görülen-hatalar) |

---

## Büyük resim

Bütün faturalarınızı tek bir dev klasörde tuttuğunuzu düşünün. Bir faturayı bulmak da eski faturaları atmak da zordur. Her ay için ayrı bir klasör açarsanız ikisi de kolaylaşır. Partitioning, tabloya aynı şeyi yapar.

```mermaid
flowchart LR
    U([Uygulama]) --> O["dbo.orders<br/>tek tablo gibi görünür"]
    O --> A[("Partition 1<br/>Ocak öncesi")]
    O --> B[("Partition 2<br/>Ocak")]
    O --> C[("Partition 3<br/>Şubat")]
    O --> D[("Partition 4<br/>Mart ve sonrası")]
```

Uygulama yine tek bir `orders` tablosu görür. SQL Server her satırı doğru parçaya kendisi koyar.

### Bilmeniz gereken kelimeler

| Kelime | Anlamı |
|---|---|
| **Partition** | Tablonun parçalarından her biri. Adı yoktur, numarası vardır |
| **Partition kolonu** | Satırın hangi parçaya gideceğini belirleyen kolon. Bu dokümanda `order_date` |
| **Partition function** | Parçaların sınırlarını tanımlayan kural |
| **Partition scheme** | Her parçanın hangi filegroup'ta duracağını söyleyen kural |
| **Filegroup** | Veritabanı dosyalarının toplandığı grup. Varsayılanı `[PRIMARY]` |
| **Partition elimination** | SQL Server'ın, sorguyla ilgisi olmayan parçalara hiç bakmaması |
| **Clustered index** | Tablonun kendisini sıralı tutan index. Bir tabloda en fazla bir tane olur |
| **Hizalı (aligned) index** | Tabloyla aynı şekilde bölünmüş index |
| **`SPLIT` / `MERGE`** | Yeni bir sınır eklemek / bir sınırı kaldırmak |
| **`SWITCH`** | Bir partition'ı veriyi taşımadan başka bir tabloya geçirmek |
| **Transaction** | Ya hepsi olan ya hiçbiri olmayan komut grubu |
| **Log** | Veritabanının her değişikliği yazdığı dosya. Büyük işlemler çok log üretir |
| **Kilit (lock)** | Bir işlem sürerken başkalarının aynı veride çakışan bir iş yapmasını engeller |
| **Deadlock** | İki işlemin birbirini beklemesi. SQL Server birini iptal eder ve o işlem hata alır |

### Örnek ortam

Dokümandaki bütün komutlar bu isimleri kullanır. Kendi tablonuzun adını, kolonlarını ve tarihlerini yazmayı unutmayın.

| | |
|---|---|
| Bölünecek tablo | `dbo.orders`: `id`, `customer_id`, `order_date`, `status`, `amount`, `note` |
| Clustered primary key | `PK_orders`, `id` üzerinde |
| Diğer index'ler | `IX_orders_customer`, `IX_orders_date` |
| Bağlı olduğu tablo | `dbo.customers` (`customer_id` için foreign key) |
| Partition kolonu | `order_date`, tipi `datetime2(3)` |
| Bölme şekli | Her ay ayrı partition |
| Test verisi | 10 milyon satır, iki yıllık; 878 MB tablo ve 381 MB index |
| Test sırasındaki yük | Saniyede 300 okuma ve 300 yazma (`INSERT`, `UPDATE`, `DELETE`). Recovery model `FULL` |

---

## 1. Partitioning nedir?

SQL Server'da bölünmüş bir tablo üç parçadan oluşur. Klasör benzetmesiyle:

| Parça | Görevi | Benzetme |
|---|---|---|
| **Partition function** | Sınırları tanımlar: hangi değer hangi numaralı partition'a gider | "Her ay ayrı klasör" kuralı |
| **Partition scheme** | Her partition'ın hangi filegroup'ta duracağını söyler | Klasörlerin hangi dolapta durduğu |
| **Tablo ya da index** | Bir scheme üzerinde, bir kolona göre oluşturulur | Faturaların kendisi |

Bunları sırayla oluşturursunuz: önce kural, sonra dolap, en son tablo.

```sql
CREATE PARTITION FUNCTION pf_demo (date) AS RANGE RIGHT FOR VALUES ('20260101', '20260201', '20260301');
CREATE PARTITION SCHEME ps_demo AS PARTITION pf_demo ALL TO ([PRIMARY]);
CREATE TABLE dbo.demo (id int NOT NULL, d date NOT NULL) ON ps_demo (d);
```

Bu örnekte üç sınır var. Üç sınır, **dört** partition demektir:

```
 partition 1   |  partition 2  |  partition 3  |  partition 4
 Ocak öncesi   |  Ocak         |  Şubat        |  Mart ve sonrası
            20260101        20260201        20260301
```

**Bilmeniz gereken üç kural:**

- **Tarih için `RANGE RIGHT` kullanın.** Sınır değeri sağdaki partition'a aittir, yani 1 Şubat Şubat partition'ına gider. `RANGE LEFT` yazarsanız aynı satır Ocak partition'ına düşer.
- **Aralık dışı satır hata vermez.** Eski tarihler ve `NULL` ilk partition'a, ileri tarihler son partition'a gider. Bu rahatlatıcı görünür ama bir tuzaktır: yeni sınır eklemeyi unutursanız son partition sessizce büyür ([8.2](#82-yeni-partition-eklemek)).
- **Bütün index'leri hizalı tutun.** Partition'ları hızlıca boşaltmak (`TRUNCATE`) ya da taşımak (`SWITCH`) için bu şarttır.

---

## 2. Ne zaman işe yarar?

### En büyük kazanç: eski veriyi silmek

Bölünmüş bir tabloda eski bir ayı silmek, satırları tek tek silmek değil, bir klasörü atmaktır. Bir aylık veriyi (yaklaşık 430.000 satır) kaldırdık:

| | Süre | Log |
|---|---|---|
| Normal tabloda `DELETE` | 5,8 sn | 182 MB |
| `TRUNCATE TABLE ... WITH (PARTITIONS (n))` | 1 ms'nin altında | 0,004 MB |
| Partition'ı `SWITCH` ile ayrı tabloya çıkarmak | 1 ms'nin altında | 0,004 MB |

### Sorgular kendiliğinden hızlanmaz

Bu en sık yanlış bilinen noktadır. Sorguda partition kolonu **varsa** SQL Server yalnızca ilgili parçaya bakar ve hızlanabilir. **Yoksa** bütün partition'ların index'ine tek tek bakmak zorunda kalır ve yavaşlar.

| Sorgu | Tarih var mı? | Tek tablo | Partition'lı |
|---|---|---|---|
| Müşterinin son bir aydaki siparişleri | Var | 0,27 ms | **0,06 ms** |
| Bir ayın toplamı | Var | 80 ms | **15 ms** |
| `WHERE id = ... AND order_date = ...` | Var | 0,013 ms | 0,013 ms |
| Bir ayın toplamı | Var, ama **yanlış tiple** ([2.1](#21-elimination-neden-çalışmıyor)) | **80 ms** | 107 ms |
| `WHERE id = ...` | Yok | **0,01 ms** | 0,08 ms |
| Müşterinin bütün siparişleri | Yok | **0,37 ms** | 0,60 ms |
| Bütün tabloyu toplama | Yok | **92 ms** | 116 ms |

### Karar tablosu

| Partition'layın | Partition'lamayın |
|---|---|
| Belli bir yaştan eski veriyi düzenli siliyor ya da arşivliyorsanız | Tek beklentiniz "sorgular hızlansın" ise; önce index'lere bakın |
| Bakımı (rebuild, sıkıştırma, istatistik) parça parça yapmak istiyorsanız | Sorguların çoğu partition kolonunu içermiyorsa |
| Toplu yüklemeyi `SWITCH` ile tabloya anında eklemek istiyorsanız | Tablo küçükse |

### 2.1 Elimination neden çalışmıyor?

**Bu bölümü atlamayın.** Bölünmüş tablolarda en sık gözden kaçan konu budur.

Kural kısadır: karşılaştırdığınız değerin tipi, kolonun tipiyle **birebir aynı** olmalıdır. Parantez içindeki hassasiyet de (`(3)` gibi) buna dahildir. Aynı değilse sorgu doğru sonuç verir, ama bütün partition'lara bakar. Hata ya da uyarı görmezsiniz; yalnızca yavaşlık görürsünüz.

Aşağıdaki tabloda aynı sorgunun kaç partition okuduğu yazıyor. Tabloda 29 partition var ve aranan veri tek bir partition'da. Yani `1` iyi, **`29`** kötüdür:

| Kolon tipi | `>= '20260601'` | Aynı tipte değişken | `datetime2(7)` değişken | `datetime` değişken |
|---|---|---|---|---|
| `date` | 1 | 1 | **29** | **29** |
| `datetime` | 1 | 1 | **29** | 1 |
| `datetime2(0)`, `datetime2(3)` | **29** | 1 | **29** | **29** |
| `datetime2(7)` | 1 | 1 | 1 | **29** |

Örneğin üçüncü satır şunu söyler: kolonunuz `datetime2(3)` ise tarihi metin olarak (`'20260601'`) yazmak bile elimination'ı bozar. Sonuç 2019, 2022 ve 2025'te aynıydı.

Fonksiyonlarda da kural değişmez:

| Koşul (kolon `datetime2(3)`) | Elimination |
|---|---|
| `order_date >= CAST('20260601' AS datetime2(3))` | Var |
| `order_date >= CAST(DATEADD(day, -7, SYSDATETIME()) AS datetime2(3))` | Var |
| `order_date >= DATEADD(day, -7, SYSDATETIME())` | **Yok** |
| `order_date >= DATEADD(day, -7, GETDATE())` | **Yok** |
| `CAST(order_date AS date) = '20260601'` | **Yok** |

**Ne yapmalı?**

1. Prosedür ve uygulama parametrelerini **kolonla aynı tipte** tanımlayın.
2. Değer bir fonksiyondan geliyorsa sonucu `CAST` ile kolonun tipine çevirin. Kolonun kendisini `CAST` içine almayın.
3. Yeni bir tablo tasarlıyorsanız `date` ya da `datetime2(7)` seçin. Metin olarak yazılan tarihler bu tiplerde sorun çıkarmadı.

**Nasıl kontrol edilir?** Sorguyu gerçek execution plan ile çalıştırın ve `Actual Partition Count` değerine bakın. Beklediğinizden büyükse tipleri kontrol edin.

### 2.2 Edition

Partitioning bütün edition'larda vardır. Fark, index'leri tablo çalışırken yenileyebilmektedir:

| Özellik | Enterprise / Developer | Standard |
|---|---|---|
| Partition'lı tablo, `SWITCH`, `SPLIT`, `TRUNCATE ... WITH (PARTITIONS)` | Var | Var |
| `ONLINE = ON` ile index oluşturma ve rebuild | Var | **Yok** (`Msg 1712`) |

Standard'da kesintisiz dönüşümün tek yolu [Online 2](#7-online-2-trigger-ile-eşitle-arka-planda-doldur)'dir.

---

## 3. Başlamadan önce

Dönüşümden önce beş şeyi kontrol edin.

### 3.1 Primary key değişecek

Bölünmüş bir unique index, partition kolonunu **içermek zorundadır**. `(id)` yerine `(id, order_date)` olur.

- **Veritabanı artık `id`'nin tekrar etmesini engellemez.** Testte aynı `id` iki ayrı aya yazılabildi. `id` kolonu `IDENTITY` ise pratikte sorun olmaz.
- **`id`'nin tek olması şartsa** `[PRIMARY]` üzerinde, bölünmemiş bir `UNIQUE` index bırakabilirsiniz. Bedeli vardır: index hizasız olur, `SWITCH` ve partition bazında `TRUNCATE` hata verir.

### 3.2 Başka tablolar bu tabloya bağlı mı?

Başka bir tablo foreign key ile bu tabloya bağlıysa iki sonucu vardır:

- Primary key silinemez (`Msg 3725`).
- `TRUNCATE` ve dışarı `SWITCH` çalışmaz. Eski veriyi hızlı silmek istiyorsanız bu foreign key'lerden vazgeçmeniz gerekir.

### 3.3 Uygulama `OUTPUT` kullanıyor mu?

Bu yalnızca Online 2 için önemlidir, çünkü o yöntem tabloya trigger ekler. Uygulama `INSERT ... OUTPUT inserted.id` kullanıyorsa, tabloda trigger varken hata alır (`Msg 334`). Bazı ORM araçları bunu siz fark etmeden yapar. Önce test ortamında deneyin.

### 3.4 Log için yer var mı?

Dönüşüm, tablonun kat kat fazlası log üretebilir. [Bölüm 4](#4-hangi-yöntem)'te ölçülen değerler var. Log yedeği sıklığını ve disk alanını buna göre ayarlayın. Always On kullanıyorsanız ikinciller de bu log'un tamamını almak zorundadır.

### 3.5 Yetki, view ve trigger'lar

- **Tabloyu yerinde dönüştürürseniz** hiçbir şey değişmez.
- **Yeni tablo + isim değişimi** yönteminde view ve prosedürler yeni tabloyu ismiyle bulur. Ama yetkiler (`GRANT`) ve trigger'lar **taşınmaz**; yeni tabloda tekrar tanımlayın.

### 3.6 Tabloya bağlı nesneleri listeleyin

📍 **SSMS** · yalnızca okur

Aşağıdaki sorgu tabloya bağlı foreign key'leri, trigger'ları, yetkileri, view ve prosedürleri gösterir. Çıktıyı saklayın; dönüşümden sonra bu listeyle kontrol edeceksiniz.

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

```mermaid
flowchart TD
    A{"Uygulamayı bir süre<br/>bekletebilir misiniz?"} -- Evet --> B{"Bu sırada okumalar<br/>çalışmalı mı?"}
    B -- Hayır --> M1["Offline, yerinde<br/>(bölüm 5.1)"]
    B -- Evet --> M2["Offline, kopyalayarak<br/>(bölüm 5.2)"]
    A -- Hayır --> C{"Enterprise var ve<br/>clustered index,<br/>primary key değil mi?"}
    C -- "İkisi de doğru" --> M3["Online 1, kolay yol<br/>(bölüm 6.1)"]
    C -- "Biri bile yanlış" --> M4["Online 2<br/>(bölüm 7)"]
```

Aynı tablo üzerinde ölçtüklerimiz:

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

**Tabloyu okurken:**

- Yerinde yöntemin süresi iki denemede 16 ve 32 sn çıktı. Bakım pencerenizi geniş tutun.
- Log değerleri, uygulamanın o sürede ürettiği kendi log'unu da içerir.
- **En sık görülen tablo yapısı, clustered index'in primary key olduğu yapıdır.** Bu yapıda `ONLINE = ON` kötü bir seçim çıktı: daha uzun sürdü, üç kat fazla log üretti ve uygulamaya hata verdirdi. Online 2'yi seçin.
- Offline yöntemlerde kararsızsanız kopyalamayı seçin. Okumalar sürer, eski tablo da yedek olarak elinizde kalır.

Yöntemi önce verinin **bir kopyasında** deneyin.

### Ortak ilk adım: function ve scheme

📍 **SSMS** · 🟢 tabloya dokunmaz

Hangi yöntemi seçerseniz seçin önce bölme kuralını oluşturursunuz. Bu blok 2025-01-01'den 2027-04-01'e kadar her ay için bir sınır yazar. Toplam 28 sınır, yani 29 partition olur.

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

**Kendinize uyarlarken:**

- Function'ın veri tipi kolonunuzunkiyle **aynı** olmalıdır. Burada `datetime2(3)`.
- Sınırlar en eski verinizle başlasın, en yeni verinizden sonra bitsin. Böylece ilk ve son partition boş kalır ve ileride bakım kolay olur.

---

## 5. Offline

### 5.1 Yerinde: index'leri partition scheme üzerinde yeniden oluştur

En kısa yol budur. SQL Server'da tablonun nerede durduğunu clustered index belirler. Onu partition scheme üzerinde yeniden oluşturunca tablo bölünmüş olur.

📍 **SSMS** · 🔴 okuma ve yazma işlem bitene kadar bekler (testte 16–32 sn)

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

**Bu blok sırayla ne yapıyor?**

| Sıra | Ne yapılıyor | Neden |
|---|---|---|
| 1 | Tablo tamamen kilitlenir | İşlem sırasında kimse yazmasın |
| 2 | Diğer index'ler silinir | Clustered index değişince hepsi yeniden yazılır. Dururlarsa aynı iş iki kez yapılır |
| 3 | Primary key silinir, `(id, order_date)` olarak yeniden oluşturulur | Tablo bu adımda bölünür |
| 4 | Diğer index'ler aynı scheme üzerinde oluşturulur | Hizalı olsunlar |

Bir adım hata alırsa `XACT_ABORT ON` sayesinde hepsi geri alınır ve tablo eski haline döner.

### 5.2 Kopyalayarak: okumalar açık kalır

Bu yöntemde yeni bir tablo doldurulur, sonra isimler değişir. Yalnızca yazmalar bekler. Eski tablo yedek olarak elinizde kalır.

**Adım 1 — Boş tabloyu oluşturun**

📍 **SSMS** · 🟢 uygulama çalışmaya devam eder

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

> **Foreign key'i neden şimdi ekliyoruz?** 2. adımdaki transaction'ın içinde eklediğimizde `Msg 1222` (lock timeout) aldık ve her şey geri alındı. Foreign key, `customers` tablosunda kilit ister. O kilidi ise bizim beklettiğimiz `INSERT`'ler tutar.

**Adım 2 — Kopyalayın ve isimleri değiştirin**

📍 **SSMS** · 🔴 yazmalar işlem bitene kadar bekler (testte 22–23 sn)

Uygulamanızda sorgu zaman aşımı varsa önce uygulamayı durdurun. Sonra bloğun tamamını çalıştırın:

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

| Sıra | Ne yapılıyor | Neden |
|---|---|---|
| 1 | Tabloya paylaşımlı kilit konur | Yazmalar dursun, okumalar sürsün |
| 2 | Satırlar kopyalanır. `IDENTITY_INSERT ON`, `id` değerlerini aynen korur | Eski `id`'ler değişmesin |
| 3 | Index'ler oluşturulur | Hizalı olsunlar |
| 4 | `CHECKIDENT`, `id` sayacını kaldığı yere getirir | Yeni `id`'ler eskilerle çakışmasın |
| 5 | İsimler değiştirilir | Uygulama yeni tabloyu kullansın |

Bekleyen yazmalar `COMMIT`'ten sonra yeni tabloya gitti, hiçbiri hata almadı.

**Adım 3 — Bitirin**

1. Yetkileri yeni tabloya verin.
2. [Kontrol listesini](#10-dönüşüm-sonrası-kontrol-listesi) uygulayın.
3. Birkaç gün sonra eski tabloyu silip yeri geri alın: `DROP TABLE dbo.orders_old;`

---

## 6. Online 1: `ONLINE = ON` ile yerinde

`ONLINE = ON`, index oluşturulurken tablonun kullanılmaya devam etmesini sağlar. **Enterprise ya da Developer** edition gerekir.

Önce tablonuzun hangi durumda olduğuna bakın: clustered index primary key'in kendisi mi, yoksa ayrı bir index mi?

### 6.1 Clustered index primary key değilse

Kolay durum budur. Örneğin clustered index `order_date` üzerindedir, primary key ise ayrı ve nonclustered'dır. Her index tek komutla taşınır:

📍 **SSMS** · 🟢 uygulama çalışır, başta ve sonda kısa bekleme olur

```sql
CREATE CLUSTERED INDEX CIX_orders ON dbo.orders (order_date)
  WITH (DROP_EXISTING = ON, ONLINE = ON) ON ps_orders (order_date);
CREATE INDEX IX_orders_customer ON dbo.orders (customer_id)
  WITH (DROP_EXISTING = ON, ONLINE = ON) ON ps_orders (order_date);
```

Testte 46 sn sürdü ve 7,9 GB log üretti. Uygulama hata almadı. En uzun yazma 5,2 sn bekledi, çünkü online işlem başta ve sonda kısa bir kilit alır ve o sırada kuyruk oluşabilir.

Primary key `[PRIMARY]` üzerinde, yalnızca `id` ile kalabilir. Ama hizasızdır; bunun bedeli [3.1](#31-primary-key-değişecek)'de anlatılıyor.

### 6.2 Clustered index primary key ise

> ⚠️ Bu yol çalışır ama önermiyoruz. Testte 5 dakika sürdü, 18,7 GB log üretti ve uygulamanın 61 `DELETE` komutu deadlock hatası (`Msg 1205`) aldı. En uzun yazma 6 sn sürdü. Uygulamanız deadlock'ta yeniden denemiyorsa kullanmayın. Yerine: [Online 2](#7-online-2-trigger-ile-eşitle-arka-planda-doldur).

Primary key'in kolonları tek komutla değiştirilemez (`Msg 1907`). Silip yeniden oluşturmak gerekir. Arada `id` ile aramalar yavaşlamasın diye önce geçici bir index oluşturulur:

📍 **SSMS** · 🟡 uygulama çalışır, bazı komutlar bekler ya da hata alır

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

**Neden bu kadar pahalı?** Primary key silinince tablo sırasız bir yığına (heap) dönüşür. Sonra yeniden sıralanır. Yani tablo ve bütün index'ler iki kez yazılır.

**Yarıda kalırsa** tablo çalışır durumda kalır. Her komut kendi başına tamamlanır; kaldığınız komuttan devam edin.

---

## 7. Online 2: trigger ile eşitle, arka planda doldur

Bütün edition'larda çalışır. Fikir şu: yeni tabloyu arka planda doldururken, eski tabloya gelen her değişikliği yeni tabloya da yazarız. İki tablo eşitlenince isimleri değiştiririz.

```mermaid
flowchart LR
    U([Uygulama]) --> E[("orders<br/>eski tablo")]
    E == "trigger: yeni değişiklikler" ==> Y[("orders_new<br/>partition'lı")]
    E -. "kopyalama: eski satırlar" .-> Y
```

| Adım | Ne yapıyoruz | Uygulama |
|---|---|---|
| 1 | Boş partition'lı tabloyu oluştur | 🟢 Çalışır |
| 2 | Eşitleme trigger'larını ekle | 🟢 Çalışır |
| 3 | Eski satırları parça parça kopyala | 🟢 Çalışır, bazı yazmalar kısa bekler |
| 4 | İki tabloyu karşılaştır | 🟢 Çalışır |
| 5 | İsimleri değiştir | 🟡 0,2 sn bekler |

> ⚠️ Adım 2'den adım 5'e kadar tabloda `TRUNCATE` ve kolon değişikliği **yapmayın**. Trigger bunları yeni tabloya yansıtmaz.

### Adım 1 — Yeni tabloyu oluşturun

📍 **SSMS**

Önce [5.2](#52-kopyalayarak-okumalar-açık-kalır)'nin 1. adımındaki blokla `orders_new` tablosunu oluşturun. Sonra index'lerini ekleyin:

```sql
CREATE INDEX IX_orders_customer ON dbo.orders_new (customer_id) ON ps_orders (order_date);
CREATE INDEX IX_orders_date ON dbo.orders_new (order_date) ON ps_orders (order_date);
```

### Adım 2 — Trigger'ları ekleyin

📍 **SSMS**

Trigger, bir tabloda değişiklik olunca kendiliğinden çalışan koddur. İki tane ekliyoruz:

- **`trg_orders_sync`**: `orders`'a gelen her değişikliği `orders_new`'e de uygular. Hemen çalışmaya başlar.
- **`trg_orders_reverse`**: geçişten sonra tersini yapar ve eski tabloyu güncel tutar. Geri dönebilmek içindir. **Şimdilik kapalıdır.**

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

**`EXECUTE AS OWNER` neden var?** Trigger `IDENTITY_INSERT` kullanır ve bu, tabloda `ALTER` yetkisi ister. Uygulama kullanıcısında bu yetki yoktur.

### Adım 3 — Eski satırları kopyalayın

📍 **SSMS**

Bütün satırları tek seferde kopyalamak uzun süre kilit tutar. Bu yüzden küçük parçalarla ilerliyoruz. Aşağıdaki prosedür her seferinde 4.000 `id`'lik bir aralığı kopyalar ve hemen `COMMIT` eder.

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

Şimdi en küçük ve en büyük `id`'yi bulun, aralığı bölün ve her parçayı **ayrı bir sorgu penceresinde** başlatın. İlk pencere şöyle görünür:

```sql
SELECT MIN(id) AS min_id, MAX(id) AS max_id FROM dbo.orders;
EXEC dbo.orders_backfill 1, 2500000;
```

Testte dört pencere, 10 milyon satırı 143 saniyede kopyaladı.

**Bilmeniz gerekenler:**

- **`REPEATABLEREAD`'i kaldırmayın.** Bu olmadan, kopyalama sırasında silinen satır yeni tabloda geri gelir. Testte `READ_COMMITTED_SNAPSHOT` kapalıyken de açıkken de bunu gördük. `REPEATABLEREAD` ile fark çıkmadı.
- **`@batch` değerini 5.000'in altında tutun.** Tek komut yaklaşık 5.000 kilide ulaşınca SQL Server bütün tabloyu kilitleyebilir.
- **Çakışmada geri çekilen kopyalamadır.** Testte 29 parça kendiliğinden yeniden denendi, uygulama hiç hata almadı. En uzun yazma 1 sn sürdü; 48.000 yazmanın %5'i 100 ms'yi geçti.
- **Yarıda kalırsa** aynı aralıkla yeniden başlatın. Kopyalanmış satırlar atlanır.

### Adım 4 — İki tabloyu karşılaştırın

📍 **SSMS** · testte 6 sn

`SNAPSHOT`, iki tabloyu tam olarak aynı andaki haliyle okur. Bu yüzden uygulama çalışırken de doğru sonuç verir.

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

**Görmeniz gereken:** `old` ve `new` satırları **aynıdır**, `different_rows` ise **0**'dır. Farklıysa geçiş yapmayın.

### Adım 5 — Geçiş

📍 **SSMS** · 🟡 uygulama çok kısa bekler (testte 0,2 sn)

Önce yetkileri `orders_new` tablosuna verin. Sonra bloğu çalıştırın:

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

Blok tabloyu kilitler, eşitleme trigger'ını kapatır, `id` sayacını aktarır, isimleri değiştirir ve ters yöndeki trigger'ı açar.

**`Msg 1222` (lock timeout) alırsanız** işlem geri alınmıştır; tekrar deneyin. Eşitleme hâlâ sürdüğü için veri kaybı olmaz.

### Geri dönüş

📍 **SSMS**

Eski tablo güncel olduğu için yalnızca isimler geri değişir:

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

### Temizlik

📍 **SSMS**

Her şey yolundaysa birkaç gün sonra eski tabloyu ve yardımcı kodları silin. Bundan sonra geri dönüş yoktur.

```sql
DROP TRIGGER dbo.trg_orders_reverse;
DROP TABLE dbo.orders_old;
DROP PROCEDURE dbo.orders_backfill;
```

4. adımda açılan `ALLOW_SNAPSHOT_ISOLATION` ayarını yalnızca bu iş için açtıysanız kapatın: `ALTER DATABASE CURRENT SET ALLOW_SNAPSHOT_ISOLATION OFF;`

---

## 8. Günlük bakım

Bölünmüş bir tablo iki düzenli iş ister: **yeni sınır eklemek** ve **eski partition'ları silmek**. İkisi de çok kısa sürer. Ama yanlış zamanda çalıştırırsanız uygulama bekler.

### 8.1 Hangi komut kimi bekletir?

Tehlikeli olan komutun kendisi değil, **kilit beklerken arkasında oluşan kuyruktur**. Bunu görmek için bir oturumda **başka bir partition'daki** satırı güncelleyip transaction'ı 4 saniye açık tuttuk. O sırada bakım komutunu, ardından başka bir oturumdan basit bir `SELECT` çalıştırdık (SQL Server 2025, 8 çekirdek):

| Komut | Komut bekledi mi? | Arkadan gelen `SELECT` bekledi mi? |
|---|---|---|
| `SPLIT RANGE` (boş partition) | 3,3 sn | **2,7 sn** |
| `MERGE RANGE` (boş partition) | 3,5 sn | **2,9 sn** |
| `SWITCH` | 3,3 sn | **2,7 sn** |
| `SWITCH ... WAIT_AT_LOW_PRIORITY` | 3,3 sn | Hayır |
| `TRUNCATE TABLE ... WITH (PARTITIONS (n))` | 3,3 sn | **2,7 sn** |
| `ALTER INDEX ... REBUILD PARTITION = n` | 3,3 sn | **2,7 sn** |
| Aynısı, `ONLINE = ON` | 3,4 sn | Hayır |

**Ne yapmalı?**

- Her bakım komutundan önce `SET LOCK_TIMEOUT 2000;` yazın. Komut 2 saniye içinde kilidi alamazsa vazgeçer ve kuyruk dağılır. Testte 1.000 ms ile `SPLIT` 1 sn sonra vazgeçti, arkadaki `SELECT` yalnızca 0,5 sn bekledi.
- `SWITCH` için `WAIT_AT_LOW_PRIORITY`, rebuild için `ONLINE = ON` kullanın. Bunlar arkadakileri bekletmez.

> **"Denedim, bekletmedi" demek yeterli değildir.** 16 ve üzeri çekirdekte arkadan gelen sorgular bazen bekler, bazen beklemez. SQL Server bu sunucularda kilitleri çekirdeklere böler ve sonuç şansa bağlıdır.

### 8.2 Yeni partition eklemek

> ⚠️ **Yeni sınırı, tarihi gelmeden ekleyin.** Geç kalırsanız satırlar son partition'da birikir ve `SPLIT` bunları taşımak zorunda kalır. Taşıma sırasında tablo kilitlidir.

464.000 satırlık bir partition'da farkı ölçtük:

| `SPLIT` | Süre | Log |
|---|---|---|
| Yeni sınırdan sonra satır yok | 41 ms | 0 |
| Satırların yarısı yeni sınırdan sonra | 3,4 sn | 146 MB |

Süre, satır sayısıyla birlikte büyür.

[create_future_partitions.sql](create_future_partitions.sql) son sınırdan başlayarak gereken komutları üretir. Kendisi hiçbir şeyi değiştirmez. Çıktıyı inceleyin, sonra çalıştırın. Ürettiği komutlar şöyle görünür:

```sql
SET LOCK_TIMEOUT 2000;
ALTER PARTITION SCHEME [ps_orders] NEXT USED [PRIMARY];
ALTER PARTITION FUNCTION [pf_orders]() SPLIT RANGE (CONVERT(datetime2(3), '2027-05-01T00:00:00', 126));
```

- **Her `SPLIT`'ten önce `NEXT USED` gerekir.** Yeni partition'ın hangi filegroup'ta duracağını söyler. Unutulursa `SPLIT` yapılmaz (`Msg 7710`).
- **Aynı function'ı kullanan bütün tablolar bölünür.** Bu yüzden her büyük tabloya kendi function'ını verin.

### 8.3 Eski partition'ı silmek

Önce partition'ı boşaltın, sonra sınırını kaldırın:

```sql
DECLARE @p int = $PARTITION.pf_orders('20250115');
SET LOCK_TIMEOUT 2000;
TRUNCATE TABLE dbo.orders WITH (PARTITIONS (@p));
ALTER PARTITION FUNCTION pf_orders() MERGE RANGE ('20250101');
```

- **Partition numarasını elle yazmayın.** Numaralar her `MERGE` ve `SPLIT`'ten sonra kayar. `$PARTITION` doğru numarayı tarihten bulur.
- **`MERGE`'ten önce iki komşu partition'ın da boş olduğundan emin olun.** İki dolu partition'ı birleştirmek testte 1 sn sürdü ve 69 MB log üretti.

**Silmek yerine arşivlemek istiyorsanız** partition'ı `SWITCH` ile ayrı bir tabloya çıkarın. Veri taşınmaz, yalnızca sahibi değişir. Hedef tablo şu şartları sağlamalıdır:

- Boş olmalı
- Aynı kolonlara ve aynı index'lere sahip olmalı
- Aynı filegroup'ta durmalı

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

`WAIT_AT_LOW_PRIORITY`, komutun kuyruk oluşturmadan beklemesini sağlar. Süre dolunca `ABORT_AFTER_WAIT = SELF` komutun kendisini iptal eder.

### 8.4 Toplu veri yüklemek

`SWITCH` ters yönde de çalışır: veriyi ayrı bir tabloya yükler, hazır olunca tek komutla asıl tabloya eklersiniz. Uygulama yükleme sırasında hiçbir şey hissetmez.

Tek şart, yüklenen tablodaki satırların doğru aralıkta olduğunu garanti eden bir `CHECK` kuralıdır. Yoksa `Msg 4982` alırsınız. Örnek, yukarıda arşivlenen Şubat verisini geri ekler:

```sql
ALTER TABLE dbo.orders_archive WITH CHECK ADD CONSTRAINT CK_orders_archive
  CHECK (order_date >= '20250201' AND order_date < '20250301');
ALTER TABLE dbo.orders_archive WITH CHECK ADD CONSTRAINT FK_orders_archive_customers
  FOREIGN KEY (customer_id) REFERENCES dbo.customers (id);
DECLARE @p int = $PARTITION.pf_orders('20250215');
ALTER TABLE dbo.orders_archive SWITCH TO dbo.orders PARTITION @p;
```

### 8.5 Rebuild, sıkıştırma ve istatistik

Bütün tablo yerine yalnızca gereken partition'ı işleyin. Fark büyüktür:

| `ALTER INDEX PK_orders ... REBUILD` | Süre | Log |
|---|---|---|
| Bütün tablo | 5,2 sn | 733 MB |
| Tek partition | 0,8 sn | 39 MB |
| Tek partition, `DATA_COMPRESSION = PAGE` | 0,3 sn | 26 MB |

**Sıkıştırma** için en uygun yer, artık değişmeyen eski aylardır. Bir ayın verisi (tablo kısmı) 38 MB'tan 25 MB'a indi:

```sql
ALTER INDEX PK_orders ON dbo.orders REBUILD PARTITION = 10 WITH (ONLINE = ON, DATA_COMPRESSION = PAGE);
```

Standard edition kullanıyorsanız `ONLINE = ON` kısmını çıkarın.

**İstatistikler** varsayılan olarak bütün tablo için tutulur. `INCREMENTAL` istatistikte yalnızca değişen partition okunur; testte güncelleme 1 sn yerine 0,1 sn sürdü:

```sql
CREATE STATISTICS ST_orders_status ON dbo.orders (status) WITH FULLSCAN, INCREMENTAL = ON;
UPDATE STATISTICS dbo.orders (ST_orders_status) WITH RESAMPLE ON PARTITIONS (24);
```

### 8.6 Lock escalation

Bir komut çok satır değiştirince SQL Server binlerce küçük kilit yerine tek büyük kilide geçer. Buna **lock escalation** denir. Varsayılan ayarda (`TABLE`) bu büyük kilit **bütün tabloyu** kapsar. `AUTO` ayarında ise yalnızca o partition'ı.

Testte bir oturum Nisan partition'ında 20.000 satır güncelleyip transaction'ı 3 sn açık tuttu. Başka bir oturum Ocak'taki bir satırı güncelledi:

| `LOCK_ESCALATION` | Alınan kilit | Ocak'taki güncelleme |
|---|---|---|
| `TABLE` (varsayılan) | Tabloda `X` | 2,1 sn bekledi |
| `AUTO` | Yalnızca partition'da `X` | Beklemedi |

Ayarı değiştirmek için:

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

Aldığınız `Msg` numarasını sol sütunda bulun:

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

**Hemen kontrol edin:**

- [ ] Satır sayısı öncekiyle aynı mı?
- [ ] Yeni satır doğru partition'a ve doğru `id` ile yazılıyor mu? `SELECT TOP (5) $PARTITION.pf_orders(order_date) AS p, * FROM dbo.orders ORDER BY id DESC;`
- [ ] [partition_problems.sql](partition_problems.sql) hizasız index gösteriyor mu?
- [ ] Yeni tablo yöntemi kullandıysanız yetkiler ve trigger'lar yeni tabloda mı? ([3.6](#36-tabloya-bağlı-nesneleri-listeleyin)'daki listeyle karşılaştırın)
- [ ] En sık çalışan sorguların planında `Actual Partition Count` beklediğiniz gibi mi? ([2.1](#21-elimination-neden-çalışmıyor))
- [ ] Log yedekleri ve Always On ikincilleri yetişti mi?

**Sonrası için kurun:**

- [ ] Gelecek sınırları ekleyen bir SQL Server Agent işi
- [ ] Günlük [partition_problems.sql](partition_problems.sql) kontrolü
- [ ] Eski tablonun silineceği tarih
