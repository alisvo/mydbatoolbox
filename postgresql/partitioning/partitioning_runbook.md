# PostgreSQL partitioning: büyük bir tabloyu parçalara bölmek

Bu doküman büyük bir tabloyu nasıl parçalara böleceğinizi (partitioning) anlatır. Sonunda şunları yapabiliyor olacaksınız:

- Bir tabloyu bölmenin **işe yarayıp yaramayacağına** karar vermek
- Çalışan bir tabloyu **kesintili** ya da **kesintisiz** olarak bölmek
- Bölünmüş tablonun **günlük bakımını** yapmak

Daha önce hiç partitioning kullanmamış olabilirsiniz. Önce kavramları, sonra adımları göreceksiniz. Her adımda ne yaptığımızı ve neden yaptığımızı okuyacak, ardından komutu çalıştıracaksınız.

> Süreler PostgreSQL 17.12 üzerinde, bir dizüstü bilgisayarda ölçüldü. Dönüşüm adımları ve scriptler PostgreSQL 14, 16 ve 18'de de çalıştırıldı. Sizin sunucunuzda süreler farklı çıkar. Yöntemler arasındaki fark ise yol gösterir.

### Nereden başlamalı?

| Durumunuz | Okuyun |
|---|---|
| Partitioning'i hiç bilmiyorum | [Büyük resim](#büyük-resim), [1](#1-partitioning-nedir), [2](#2-ne-zaman-işe-yarar) |
| Mevcut tabloyu böleceğim | [3](#3-başlamadan-önce), sonra [4](#4-hangi-yöntem) |
| Tablo zaten bölünmüş, bakımını yapacağım | [8](#8-günlük-bakım) |
| Bir hata aldım | [9](#9-sık-görülen-hatalar) |

---

## Büyük resim

Bütün faturalarınızı tek bir dev klasörde tuttuğunuzu düşünün. Bir faturayı bulmak da eski faturaları atmak da zordur. Her ay için ayrı bir klasör açarsanız ikisi de kolaylaşır. Partitioning, tabloya aynı şeyi yapar.

```mermaid
flowchart LR
    U([Uygulama]) --> O["orders<br/>ana tablo, veri tutmaz"]
    O --> A[("orders_p202611<br/>Kasım 2026")]
    O --> B[("orders_p202612<br/>Aralık 2026")]
    O --> C[("orders_p202701<br/>Ocak 2027")]
    O -.-> D[("orders_pdefault<br/>hiçbirine uymayanlar")]
```

Uygulama yine tek bir `orders` tablosu görür. PostgreSQL her satırı doğru parçaya kendisi koyar.

### Bilmeniz gereken kelimeler

| Kelime | Anlamı |
|---|---|
| **Ana tablo** | Uygulamanın kullandığı tablo. Kendisi veri tutmaz, satırları parçalara yönlendirir |
| **Partition** | Parçalardan her biri. Kendi başına normal bir tablodur |
| **Partition key** | Satırın hangi parçaya gideceğini belirleyen kolon. Bu dokümanda `order_date` |
| **Pruning (budama)** | PostgreSQL'in, sorguyla ilgisi olmayan parçalara hiç bakmaması |
| **`DEFAULT` partition** | Hiçbir parçaya uymayan satırların gittiği yer |
| **`ATTACH` / `DETACH`** | Bir tabloyu ana tabloya parça olarak bağlamak / parçayı ana tablodan ayırmak |
| **Transaction** | Ya hepsi olan ya hiçbiri olmayan komut grubu. `BEGIN` ile başlar, `COMMIT` ile kalıcı olur, `ROLLBACK` ile geri alınır |
| **Kilit (lock)** | Bir işlem sürerken başkalarının aynı tabloda çakışan bir iş yapmasını engeller |
| **`lock_timeout`** | Komutun kilit için en fazla ne kadar bekleyeceği. Süre dolunca komut vazgeçer |
| **WAL** | PostgreSQL'in her değişikliği yazdığı kayıt. Büyük işlemler çok WAL üretir; diskte yer kaplar ve replikalara gönderilir |
| **`ANALYZE`** | Tablodaki verinin özetini (istatistik) çıkarır. PostgreSQL sorgunun nasıl çalışacağına bu özete bakarak karar verir |

### Örnek ortam

Dokümandaki bütün komutlar bu isimleri kullanır. Kendi tablonuzun adını, kolonlarını ve tarihlerini yazmayı unutmayın.

| | |
|---|---|
| Bölünecek tablo | `orders`: `id`, `customer_id`, `order_date`, `status`, `amount`, `note` |
| Bağlı olduğu tablo | `customers` (`customer_id` için foreign key) |
| Partition key | `order_date`, tipi `timestamptz` |
| Bölme şekli | Her ay ayrı partition |
| Test verisi | 10 milyon satır, iki yıllık; 1.066 MB tablo ve 496 MB index |
| Test sırasındaki yük | Saniyede yaklaşık 300 okuma ve 300 yazma (`INSERT`, `UPDATE`, `DELETE`) |

---

## 1. Partitioning nedir?

Partition'lar normal tablolar gibidir. Her birini ayrı ayrı bakıma alabilir, yedekleyebilir ya da silebilirsiniz. Tabloyu üç şekilde bölebilirsiniz:

| Tür | Neye göre böler | Tipik kullanım |
|---|---|---|
| `RANGE` | Aralık | Tarih: sipariş, log, hareket. En sık kullanılan |
| `LIST` | Değer listesi | Bölge, ülke, kiracı (tenant) |
| `HASH` | Hash değeri | Doğal bir aralık yokken satırları eşit dağıtmak |

Bu doküman `RANGE` üzerinden gider, çünkü büyük tablolar çoğunlukla tarihe göre büyür. Diğer ikisi şöyle görünür:

```sql
CREATE TABLE demo_list (id int, region text) PARTITION BY LIST (region);
CREATE TABLE demo_list_tr PARTITION OF demo_list FOR VALUES IN ('TR', 'CY');
CREATE TABLE demo_list_eu PARTITION OF demo_list FOR VALUES IN ('DE', 'FR');

CREATE TABLE demo_hash (id int, v text) PARTITION BY HASH (id);
CREATE TABLE demo_hash_0 PARTITION OF demo_hash FOR VALUES WITH (MODULUS 2, REMAINDER 0);
CREATE TABLE demo_hash_1 PARTITION OF demo_hash FOR VALUES WITH (MODULUS 2, REMAINDER 1);
```

**Bilmeniz gereken iki kural:**

- **`RANGE`'de üst sınır dahil değildir.** `FROM ('2026-01-01') TO ('2026-02-01')` Ocak ayıdır. 1 Şubat tarihli satır sonraki partition'a gider.
- **`HASH` yalnızca eşitlikte işe yarar.** `id = 5` yazarsanız PostgreSQL tek partition'a bakar. `BETWEEN` yazarsanız hepsine bakar. Ayrıca `HASH`'te `DEFAULT` partition olamaz.

---

## 2. Ne zaman işe yarar?

### En büyük kazanç: eski veriyi silmek

Bölünmüş bir tabloda eski bir ayı silmek, satırları tek tek silmek değil, bir klasörü atmaktır. Bir aylık veriyi (yaklaşık 430.000 satır) iki yolla sildik:

| Yöntem | Süre | WAL | Diskteki yer |
|---|---|---|---|
| Normal tabloda `DELETE` + `VACUUM` | 529 ms | 50 MB | Dosya küçülmez |
| Partition'ı `DETACH` + `DROP` | **17 ms** | **1,5 MB** | Hemen geri gelir |

### Sorgular kendiliğinden hızlanmaz

Bu en sık yanlış bilinen noktadır. Sorguda partition key **varsa** PostgreSQL yalnızca ilgili parçaya bakar ve hızlanabilir. **Yoksa** bütün partition'ların index'ine tek tek bakmak zorunda kalır ve yavaşlar.

Aynı veriyi bir kez tek tablo, bir kez de 28 aylık partition olarak sorguladık:

| Sorgu | Tarih var mı? | Tek tablo | Partition'lı |
|---|---|---|---|
| Müşterinin son bir aydaki siparişleri | Var | 0,28 ms | **0,18 ms** |
| Bir ayın toplamı | Var | 29 ms | **24 ms** |
| `WHERE id = ...` | Yok | **0,09 ms** | 0,43 ms |
| Müşterinin bütün siparişleri | Yok | **0,31 ms** | 0,88 ms |
| Bütün tabloyu toplama | Yok | **550 ms** | 603 ms |

<details>
<summary>Uygulamanız prepared statement kullanıyorsa</summary>

Prepared statement, planı bir kez hazırlanıp tekrar tekrar kullanılan sorgudur. Süreler kısalır ama sonuç değişmez: tarih yoksa tek tablo daha hızlıdır.

| Sorgu | Tek tablo | Partition'lı |
|---|---|---|
| Müşterinin son bir aydaki siparişleri | 0,18 ms | **0,08 ms** |
| Bir ayın toplamı | 29 ms | **24 ms** |
| `WHERE id = ...` | **0,06 ms** | 0,13 ms |
| Müşterinin bütün siparişleri | **0,18 ms** | 0,42 ms |
| Bütün tabloyu toplama | **547 ms** | 574 ms |

</details>

### Karar tablosu

| Partition'layın | Partition'lamayın |
|---|---|
| Belli bir yaştan eski veriyi düzenli siliyorsanız | Tek beklentiniz "sorgular hızlansın" ise; önce index'lere bakın |
| Sorguların çoğunda partition key varsa | Sorguların çoğu partition key içermiyorsa |
| Tablo bakımı (VACUUM, REINDEX) tek parça olarak yönetilemiyorsa | Tablo küçükse |

Kısacası karar tablonun boyutuna göre değil, **sorgularınıza ve silme ihtiyacınıza** göre verilir.

### 2.1 Kaç partition?

Partition sayısı arttıkça tarih içermeyen sorgular yavaşlar. `WHERE id = 77` sorgusunda ölçtük:

| Partition sayısı | Sorguyu planlama | Çalıştırma | Alınan kilit |
|---|---|---|---|
| 12 | 0,1 ms | 0,1 ms | 27 |
| 100 | 0,5 ms | 1,7 ms | 203 |
| 1.000 | 15 ms | 10 ms | 2.003 |
| 4.000 | 66 ms | 34 ms | 8.003 |

Sorguda partition key olduğunda bu sorun yoktur. 4.000 partition'da bile planlama 0,2 ms'nin altında kaldı. Yalnızca oturumun ilk sorgusu 18 ms sürdü.

**Ne seçmeli?** İhtiyacınızı karşılayan **en büyük** aralığı seçin. Veriyi ay ay siliyorsanız aylık partition yeterlidir; günlük partition'a gerek yoktur.

### 2.2 Budama çalışıyor mu?

Sorgunuzun başına `EXPLAIN` yazıp çalıştırın. Çıktıda **yalnızca ilgili partition'ların** adını görmelisiniz. Bütün partition'lar listeleniyorsa budama çalışmıyordur.

En sık sebep, tarih kolonunu bir fonksiyonun içine almaktır:

| Koşul | Okunan partition | Süre | |
|---|---|---|---|
| `order_date >= '2026-06-15' AND order_date < '2026-06-16'` | 1 | 1,3 ms | ✅ |
| `order_date >= now() - interval '7 days'` | 5 | 9 ms | ✅ |
| `order_date::date = '2026-06-15'` | 28 | 370 ms | ❌ |
| `date_trunc('month', order_date) = '2026-06-01'` | 28 | 493 ms | ❌ |

**Kural:** kolonu yalın bırakın, başlangıç ve bitiş tarihini siz verin.

`now()` kullanan sorgunun planında `Subplans Removed: 23` yazar. Bu iyi haberdir: `now()` değeri ancak sorgu çalışırken bilinir, PostgreSQL de 23 partition'ı o anda elemiştir.

---

## 3. Başlamadan önce

**Mevcut bir tablo tek komutla bölünemez.** PostgreSQL'de bunu yapan bir `ALTER TABLE` yoktur. Bütün yöntemler aynı fikre dayanır: yeni bir partition'lı tablo oluşturulur, sonra isimler değiştirilir.

Bu yüzden dönüşümden önce beş şeyi kontrol edin.

### 3.1 Primary key değişecek

Partition'lı tabloda primary key ve unique constraint'ler partition key'i **içermek zorundadır**. `(id)` yerine `(id, order_date)` olur. Bunun üç sonucu vardır:

- **Veritabanı artık `id`'nin tekrar etmesini engellemez.** Testte aynı `id` iki ayrı aya yazılabildi. `id` bir sequence'tan geliyorsa pratikte sorun olmaz.
- **Uygulamadaki `ON CONFLICT (id)` hata verir.** `ON CONFLICT (id, order_date)` olarak değiştirilmelidir.
- **Tarihle ilgisi olmayan bir kolonun tekilliği korunamaz.** Örneğin e-posta adresinin tek olmasını veritabanı artık garanti edemez.

### 3.2 Başka tablolar bu tabloya bağlı mı?

`order_items.order_id → orders(id)` gibi bir foreign key artık kurulamaz. `order_items` tablosunun da `order_date` taşıması gerekir. Bunu dönüşümden **önce** çözün, çünkü yöntemler farklı davranır:

- **Online 1** hatayla durur, çünkü eski primary key silinemez.
- **Offline ve Online 2** hata vermez, ama foreign key **sessizce eski tabloyu göstermeye devam eder**. Testte yeni siparişin kalemleri eklenemedi: `Key (order_id)=(900000) is not present in table "orders_old"`.

### 3.3 View, yetki ve trigger'lar

Bunlar yeni tabloya kendiliğinden geçmez:

- View'lar, isim değişse bile **eski tabloyu** okumaya devam eder. Yeniden oluşturun.
- Yetkileri (`GRANT`) ve trigger'ları yeni tabloda tekrar tanımlayın.

### 3.4 Partition key boş olamaz

Hiçbir aralık `NULL` değeri kabul etmez. `NULL` satırlar yalnızca `DEFAULT` partition'a girebilir. Kolon zaten primary key'e gireceği için `NOT NULL` olacaktır. Tabloda `NULL` tarihli satır varsa önce onları düzeltin.

### 3.5 Hep aynı saat dilimini kullanın

Kolon `timestamptz` ise partition sınırları, komutu çalıştıran oturumun saat dilimine göre kaydedilir. Testte Ocak partition'ını `Europe/Istanbul`, Şubat partition'ını `UTC` ile oluşturduk. Arada 3 saatlik bir boşluk kaldı ve o aralıktaki satır hata aldı.

Bu yüzden komutların başında hep aynı satırı göreceksiniz: `SET timezone = 'UTC';`

### 3.6 Tabloya bağlı nesneleri listeleyin

📍 **psql** · yalnızca okur

Aşağıdaki sorgu tabloya bağlı foreign key'leri, view'ları, trigger'ları ve yetkileri gösterir. Çıktıyı saklayın; dönüşümden sonra bu listeyle kontrol edeceksiniz.

```sql
SELECT 'foreign key' AS type, conrelid::regclass::text AS object
FROM pg_constraint
WHERE confrelid = 'orders'::regclass AND contype = 'f' AND conparentid = 0
UNION ALL
SELECT DISTINCT 'view', r.ev_class::regclass::text
FROM pg_depend d
JOIN pg_rewrite r ON r.oid = d.objid
WHERE d.classid = 'pg_rewrite'::regclass AND d.refobjid = 'orders'::regclass
UNION ALL
SELECT 'trigger', tgname FROM pg_trigger WHERE tgrelid = 'orders'::regclass AND NOT tgisinternal
UNION ALL
SELECT DISTINCT 'grant', grantee || ': ' || privilege_type
FROM information_schema.role_table_grants WHERE table_name = 'orders';
```

---

## 4. Hangi yöntem?

Üç soruyla karar verin:

```mermaid
flowchart TD
    A{"Yazmaları bir süre<br/>durdurabilir misiniz?"} -- Evet --> OFF["Offline<br/>(bölüm 5)"]
    A -- Hayır --> B{"Eski veri de aylara<br/>bölünmeli mi?"}
    B -- "Hayır, tek parça kalabilir" --> ON1["Online 1<br/>(bölüm 6)"]
    B -- Evet --> ON2["Online 2<br/>(bölüm 7)"]
```

| Yöntem | Ne yapar | Zorluk |
|---|---|---|
| [Offline](#5-offline-kopyala-ve-isim-değiştir) | Yazmaları durdurur, veriyi yeni tabloya kopyalar | Kolay |
| [Online 1](#6-online-1-mevcut-tabloyu-partition-olarak-bağlamak) | Eski tabloyu olduğu gibi tek bir büyük partition yapar | Orta |
| [Online 2](#7-online-2-trigger-ile-eşitle-arka-planda-doldur) | Yeni tabloyu arka planda doldurur, sonra isimleri değiştirir | Zor |

Aynı tablo üzerinde ölçtüklerimiz:

| | Offline | Online 1 | Online 2 |
|---|---|---|---|
| Uygulama ne kadar bekledi | Yazmalar **13 sn**; okumalar çalıştı | **6 ms** | **2–3 ms** |
| Yük altında en uzun yazma | 13,2 sn | 10 ms | 211 ms |
| Hazırlık | Yok | 3 sn | 29 sn kopyalama + 10 sn analiz ve kontrol |
| Ek disk (en yüksek) | 1,7 GB | 0,3 GB | 1,9 GB |
| WAL | 1,9 GB | 0,3 GB | 6,2 GB |
| Eski veri aylara bölünür mü | Evet | **Hayır**, sonradan bölünebilir | Evet |
| Geri dönüş | Eski tablo durur, ama geçişten sonraki yazmalar onda yoktur | Mümkün, birkaç adım | Kolay: eski tablo güncel tutulur |

**Çalıştırmadan önce:**

- Yöntemi önce verinin **bir kopyasında** deneyin.
- Komutları **psql** ile çalıştırın. Bazı bloklarda yalnızca psql'in tanıdığı iki komut var: `\gexec` (sorgunun ürettiği komutları çalıştırır) ve `\gset` (sorgunun sonucunu bir değişkene alır). pgAdmin kullanıyorsanız PSQL Tool'u açın.

---

## 5. Offline: kopyala ve isim değiştir

En anlaşılır yöntem budur. Yeni tabloyu oluşturur, veriyi kopyalar ve isimleri değiştiririz. Bu sırada yazmalar bekler, okumalar çalışır.

### Adım 1 — Tabloyu dönüştürün

📍 **psql** · 🔴 yazmalar işlem bitene kadar bekler (testte 13 sn)

Uygulamanızda sorgu zaman aşımı varsa önce uygulamayı durdurun. Sonra bloğun tamamını çalıştırın:

```sql
SET timezone = 'UTC';
SET lock_timeout = '2s';

BEGIN;
LOCK TABLE orders IN SHARE ROW EXCLUSIVE MODE;

CREATE TABLE orders_new (
  id          bigint GENERATED ALWAYS AS IDENTITY,
  customer_id int NOT NULL,
  order_date  timestamptz NOT NULL,
  status      text NOT NULL,
  amount      numeric(12,2) NOT NULL,
  note        text
) PARTITION BY RANGE (order_date);

SELECT format('CREATE TABLE orders_p%s PARTITION OF orders_new FOR VALUES FROM (%L) TO (%L)',
              to_char(m, 'YYYYMM'), m::date, (m + interval '1 month')::date)
FROM generate_series(timestamp '2025-01-01', timestamp '2027-03-01', interval '1 month') m \gexec

CREATE TABLE orders_pdefault PARTITION OF orders_new DEFAULT;

INSERT INTO orders_new OVERRIDING SYSTEM VALUE SELECT * FROM orders;

ALTER TABLE orders_new ADD CONSTRAINT orders_new_pkey PRIMARY KEY (id, order_date);
CREATE INDEX orders_new_customer_idx ON orders_new (customer_id);
CREATE INDEX orders_new_date_idx ON orders_new (order_date);
ALTER TABLE orders_new ADD CONSTRAINT orders_new_customer_fk
  FOREIGN KEY (customer_id) REFERENCES customers;

SELECT setval(pg_get_serial_sequence('orders_new', 'id'), (SELECT last_value FROM orders_id_seq));
ALTER TABLE orders RENAME TO orders_old;
ALTER TABLE orders_new RENAME TO orders;
COMMIT;

ANALYZE orders;
```

**Bu blok sırayla ne yapıyor?**

| Sıra | Komut | Ne işe yarar |
|---|---|---|
| 1 | `LOCK TABLE` | Yazmaları durdurur. Okumalar devam eder |
| 2 | `CREATE TABLE orders_new` | Aynı kolonlarla boş bir partition'lı tablo açar |
| 3 | `SELECT format(...) \gexec` | Ocak 2025'ten Mart 2027'ye kadar her ay için bir partition oluşturur |
| 4 | `INSERT ... SELECT` | Bütün satırları kopyalar. `OVERRIDING SYSTEM VALUE`, `id` değerlerini aynen korur |
| 5 | `ADD CONSTRAINT`, `CREATE INDEX` | Primary key, index ve foreign key'i ekler |
| 6 | `setval` | `id` sayacını kaldığı yerden devam ettirir. Unutulursa yeni satırlar 1'den başlayan `id` alır |
| 7 | `RENAME` | Eski tablo `orders_old`, yeni tablo `orders` olur |

Bir adım hata verirse `ROLLBACK;` yazın. Hepsi tek bir transaction olduğu için her şey eski haline döner.

> **Index'leri neden kopyalamadan sonra oluşturuyoruz?** Dolu tabloya index eklemek, her satırda index'i güncellemekten çok daha ucuzdur. Index'ler önce oluşturulduğunda yalnızca kopyalama 61 sn sürdü ve 3,4 GB WAL üretti. Sonra oluşturulduğunda işin tamamı 13 sn sürdü ve 1,9 GB WAL üretti.

**Beklerken uygulamada ne oldu?** Bekleyen yazmalar `COMMIT`'ten sonra yeni tabloya gitti, hiçbiri hata almadı. Sondaki isim değişimi okumaları da çok kısa bekletir; testte en uzun okuma 216 ms sürdü.

### Adım 2 — Kontrol edin ve temizleyin

1. İki tablonun satır sayısını karşılaştırın. Aynı olmalıdır.
2. Uygulamayı deneyin ve [kontrol listesini](#10-dönüşüm-sonrası-kontrol-listesi) uygulayın.
3. Birkaç gün sonra eski tabloyu silip yeri geri alın: `DROP TABLE orders_old;`

---

## 6. Online 1: mevcut tabloyu partition olarak bağlamak

En ucuz kesintisiz yöntem budur, çünkü **veri hiç taşınmaz**. Eski tablonuz olduğu gibi "geçmiş" partition'ı olur. Yeni aylar kendi partition'larına yazılır.

```
orders
 ├── orders_hist        2027 öncesinin tamamı (eski tablo)
 ├── orders_p202701
 └── orders_p202702
```

### Adım 1 — Hazırlık

📍 **psql** · 🟢 uygulama çalışmaya devam eder (testte 3 sn)

Önce bir **sınır tarihi** seçin. Geçmiş ile yeni partition'lar bu tarihte ayrılır. Gelecekteki bir ay başı olmalıdır; burada `2027-01-01`.

```sql
SET timezone = 'UTC';
CREATE UNIQUE INDEX CONCURRENTLY orders_id_date_uq ON orders (id, order_date);

SET lock_timeout = '2s';
ALTER TABLE orders ADD CONSTRAINT orders_hist_ck CHECK (order_date < '2027-01-01') NOT VALID;
ALTER TABLE orders VALIDATE CONSTRAINT orders_hist_ck;
```

Burada iki şey hazırlıyoruz:

- **Yeni primary key'in index'i.** Geçiş sırasında baştan oluşturmak uzun sürer, bu yüzden şimdiden hazırlıyoruz.
- **Bir `CHECK` kuralı.** PostgreSQL'e "bu tabloda sınırı aşan satır yok" bilgisini verir. Böylece geçişte bütün tabloyu taraması gerekmez.

> ⚠️ Bu andan geçişe kadar `2027-01-01` ve sonrası tarihli satırlar **reddedilir**. Uygulamanız ileri tarihli kayıt giriyorsa daha ileri bir sınır seçin.

### Adım 2 — Geçiş

📍 **psql** · 🟡 okuma ve yazma çok kısa bekler (testte 6 ms)

Tabloya verilmiş yetkiler (`GRANT`) varsa, onları yeni tabloya veren satırları `COMMIT` satırının hemen üstüne ekleyin. Sonra bloğun tamamını çalıştırın:

```sql
SET timezone = 'UTC';
BEGIN;
SET LOCAL lock_timeout = '2s';
LOCK TABLE orders IN ACCESS EXCLUSIVE MODE;
SELECT last_value AS seq FROM orders_id_seq \gset

ALTER TABLE orders RENAME TO orders_hist;
ALTER TABLE orders_hist ALTER COLUMN id DROP IDENTITY;
ALTER TABLE orders_hist DROP CONSTRAINT orders_pkey;
ALTER TABLE orders_hist ADD CONSTRAINT orders_hist_pkey PRIMARY KEY USING INDEX orders_id_date_uq;

CREATE TABLE orders (
  id          bigint GENERATED ALWAYS AS IDENTITY,
  customer_id int NOT NULL,
  order_date  timestamptz NOT NULL,
  status      text NOT NULL,
  amount      numeric(12,2) NOT NULL,
  note        text
) PARTITION BY RANGE (order_date);
ALTER TABLE orders ADD CONSTRAINT orders_part_pkey PRIMARY KEY (id, order_date);
CREATE INDEX orders_part_customer_idx ON orders (customer_id);
CREATE INDEX orders_part_date_idx ON orders (order_date);
ALTER TABLE orders ADD CONSTRAINT orders_customer_fk FOREIGN KEY (customer_id) REFERENCES customers;
SELECT setval(pg_get_serial_sequence('orders', 'id'), :seq);

ALTER TABLE orders ATTACH PARTITION orders_hist FOR VALUES FROM (MINVALUE) TO ('2027-01-01');
CREATE TABLE orders_p202701 PARTITION OF orders FOR VALUES FROM ('2027-01-01') TO ('2027-02-01');
CREATE TABLE orders_p202702 PARTITION OF orders FOR VALUES FROM ('2027-02-01') TO ('2027-03-01');
COMMIT;

ALTER TABLE orders_hist DROP CONSTRAINT orders_hist_ck;
ANALYZE orders;
```

**Bu blok sırayla ne yapıyor?**

| Sıra | Ne yapılıyor | Neden |
|---|---|---|
| 1 | Tablo kilitlenir, `id` sayacının son değeri saklanır | Geçiş sırasında kimse yeni satır yazmasın |
| 2 | Eski tablonun adı `orders_hist` olur | `orders` adı yeni tabloya kalsın |
| 3 | Eski tablonun primary key'i, 1. adımda hazırlanan index ile değiştirilir | Ana tablonunkiyle aynı olmalı |
| 4 | Boş, partition'lı `orders` tablosu oluşturulur | Uygulama artık bunu kullanacak |
| 5 | `setval` ile sayaç devam ettirilir | Yeni `id`'ler eskilerle çakışmasın |
| 6 | `ATTACH PARTITION` ile eski tablo bağlanır | Geçmiş verinin tamamı tek partition olur |
| 7 | Ocak ve Şubat 2027 partition'ları açılır | Yeni satırların yeri hazır olsun |

**Takılırsanız:**

- **`canceling statement due to lock timeout`**: uzun süren bir sorgu tabloyu tutuyordur. `ROLLBACK;` yazıp tekrar deneyin. Bu sınır sizi korur: komut sonsuza kadar bekleseydi uygulamanın sorguları arkasında birikirdi.
- **Geçiş uzun sürüyorsa**: ana tabloda olup eski tabloda olmayan bir index vardır. Eksik index kilit altında baştan oluşturulur. İki tablonun index'leri aynı olmalıdır.

> **1. adımı atlamayın.** Index ve `CHECK` hazırlanmadan yapılan aynı geçiş 2,1 sn sürdü. Bu sürede okumalar dahil her şey bekledi. Süre, tablo büyüdükçe artar.

Sırada yeni partition'ların düzenli eklenmesi var. Bu blok yalnızca iki ay açar; devamı için: [8.2](#82-yeni-partition-eklemek).

### İsteğe bağlı: geçmişi sonradan bölmek

Çoğu durumda gerekmez. Saklama süresi dolunca `orders_hist` tek seferde silinir.

Yine de bölmek isterseniz ay ay ilerleyin. Aşağıdaki blok Ocak 2025'i ayırır.

📍 **psql** · 🔴 tabloya erişilemez (testte ay başına 1,7 sn), sakin bir saat seçin

```sql
SET timezone = 'UTC';
BEGIN;
SET LOCAL lock_timeout = '2s';
ALTER TABLE orders DETACH PARTITION orders_hist;
CREATE TABLE orders_p202501 (LIKE orders INCLUDING DEFAULTS INCLUDING CONSTRAINTS);
WITH moved AS (DELETE FROM orders_hist WHERE order_date < '2025-02-01' RETURNING *)
INSERT INTO orders_p202501 SELECT * FROM moved;
ALTER TABLE orders ATTACH PARTITION orders_p202501 FOR VALUES FROM (MINVALUE) TO ('2025-02-01');
ALTER TABLE orders ATTACH PARTITION orders_hist FOR VALUES FROM ('2025-02-01') TO ('2027-01-01');
COMMIT;
```

Blok, geçmiş partition'ını ayırır, bir aylık satırı yeni bir tabloya taşır ve ikisini de geri bağlar.

### Geri dönüş

Şu iki koşul sağlanıyorsa eski haline dönebilirsiniz:

- Yeni partition'lara (`orders_p202701` ve sonrası) henüz satır yazılmadı.
- Geçmiş bölünmedi.

📍 **psql**

```sql
CREATE UNIQUE INDEX CONCURRENTLY orders_id_uq ON orders_hist (id);

BEGIN;
SET LOCAL lock_timeout = '2s';
LOCK TABLE orders IN ACCESS EXCLUSIVE MODE;
SELECT last_value AS seq FROM orders_id_seq \gset
ALTER TABLE orders DETACH PARTITION orders_hist;
ALTER TABLE orders RENAME TO orders_part;
ALTER TABLE orders_hist RENAME TO orders;
ALTER TABLE orders ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY;
SELECT setval(pg_get_serial_sequence('orders', 'id'), :seq);
ALTER TABLE orders DROP CONSTRAINT orders_hist_pkey;
ALTER TABLE orders ADD CONSTRAINT orders_pkey PRIMARY KEY USING INDEX orders_id_uq;
COMMIT;
```

---

## 7. Online 2: trigger ile eşitle, arka planda doldur

En uzun yöntem budur, ama hem kesintisizdir hem de geçmişi aylara böler. Fikir şu: yeni tabloyu arka planda doldururken, eski tabloya gelen her değişikliği yeni tabloya da yazarız. İki tablo eşitlenince isimleri değiştiririz.

```mermaid
flowchart LR
    U([Uygulama]) --> E[("orders<br/>eski tablo")]
    E == "trigger: yeni değişiklikler" ==> Y[("orders_new<br/>partition'lı")]
    E -. "kopyalama: eski satırlar" .-> Y
```

| Adım | Ne yapıyoruz | Uygulama |
|---|---|---|
| 1 | Boş partition'lı tabloyu oluştur | 🟢 Çalışır |
| 2 | Eşitleme trigger'ını ekle | 🟢 Çalışır |
| 3 | Eski satırları parça parça kopyala | 🟢 Çalışır, bazı yazmalar kısa bekler |
| 4 | İki tabloyu karşılaştır | 🟢 Çalışır |
| 5 | İsimleri değiştir | 🟡 2–3 ms bekler |

> ⚠️ Adım 2'den adım 5'e kadar tabloda `TRUNCATE` ve kolon değişikliği **yapmayın**. Trigger bunları yeni tabloya yansıtmaz.

### Adım 1 — Yeni tabloyu oluşturun

📍 **psql**

Offline yöntemin tersine, burada index ve primary key'i **baştan** oluşturuyoruz. Trigger ile kopyalama aynı satıra denk gelirse PostgreSQL bunu primary key sayesinde anlar.

```sql
SET timezone = 'UTC';
CREATE TABLE orders_new (
  id          bigint GENERATED ALWAYS AS IDENTITY,
  customer_id int NOT NULL,
  order_date  timestamptz NOT NULL,
  status      text NOT NULL,
  amount      numeric(12,2) NOT NULL,
  note        text
) PARTITION BY RANGE (order_date);

SELECT format('CREATE TABLE orders_p%s PARTITION OF orders_new FOR VALUES FROM (%L) TO (%L)',
              to_char(m, 'YYYYMM'), m::date, (m + interval '1 month')::date)
FROM generate_series(timestamp '2025-01-01', timestamp '2027-03-01', interval '1 month') m \gexec
CREATE TABLE orders_pdefault PARTITION OF orders_new DEFAULT;

ALTER TABLE orders_new ADD CONSTRAINT orders_new_pkey PRIMARY KEY (id, order_date);
CREATE INDEX orders_new_customer_idx ON orders_new (customer_id);
CREATE INDEX orders_new_date_idx ON orders_new (order_date);
ALTER TABLE orders_new ADD CONSTRAINT orders_new_customer_fk
  FOREIGN KEY (customer_id) REFERENCES customers;
```

### Adım 2 — Eşitleme trigger'ını ekleyin

📍 **psql**

Trigger, bir tabloda değişiklik olunca kendiliğinden çalışan koddur. Bu trigger `orders`'a gelen her `INSERT`, `UPDATE` ve `DELETE`'i `orders_new`'e de uygular.

```sql
CREATE FUNCTION orders_sync() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP = 'DELETE' OR (TG_OP = 'UPDATE' AND (OLD.id, OLD.order_date) IS DISTINCT FROM (NEW.id, NEW.order_date)) THEN
    DELETE FROM orders_new WHERE id = OLD.id AND order_date = OLD.order_date;
  END IF;
  IF TG_OP <> 'DELETE' THEN
    INSERT INTO orders_new (id, customer_id, order_date, status, amount, note)
    OVERRIDING SYSTEM VALUE
    VALUES (NEW.id, NEW.customer_id, NEW.order_date, NEW.status, NEW.amount, NEW.note)
    ON CONFLICT (id, order_date) DO UPDATE
      SET customer_id = EXCLUDED.customer_id, status = EXCLUDED.status,
          amount = EXCLUDED.amount, note = EXCLUDED.note;
  END IF;
  RETURN NULL;
END $$;

SET lock_timeout = '2s';
CREATE TRIGGER orders_sync_trg AFTER INSERT OR UPDATE OR DELETE ON orders
  FOR EACH ROW EXECUTE FUNCTION orders_sync();
```

### Adım 3 — Eski satırları kopyalayın

📍 **psql**

Bütün satırları tek seferde kopyalamak uzun süre kilit tutar. Bu yüzden küçük parçalarla ilerliyoruz. Aşağıdaki procedure her seferinde 20.000 `id`'lik bir aralığı kopyalar ve hemen `COMMIT` eder.

```sql
CREATE PROCEDURE orders_backfill(p_from bigint, p_to bigint, p_batch int DEFAULT 20000) LANGUAGE plpgsql AS $$
DECLARE
  v bigint := p_from;
BEGIN
  WHILE v <= p_to LOOP
    BEGIN
      INSERT INTO orders_new (id, customer_id, order_date, status, amount, note)
      OVERRIDING SYSTEM VALUE
      SELECT id, customer_id, order_date, status, amount, note
      FROM orders
      WHERE id >= v AND id < least(v + p_batch, p_to + 1)
      FOR SHARE
      ON CONFLICT (id, order_date) DO NOTHING;
      v := v + p_batch;
    EXCEPTION WHEN lock_not_available OR deadlock_detected THEN
      RAISE NOTICE 'batch starting at id % will be retried', v;
      PERFORM pg_sleep(0.2);
    END;
    COMMIT;
  END LOOP;
END $$;
```

Şimdi en küçük ve en büyük `id`'yi bulun, aralığı bölün ve her parçayı **ayrı bir psql oturumunda** başlatın. İlk oturum şöyle görünür:

```sql
SELECT min(id), max(id) FROM orders;
SET lock_timeout = '500ms';
CALL orders_backfill(1, 2500000);
```

Testte dört oturum, 10 milyon satırı 29 saniyede kopyaladı.

**Bilmeniz gerekenler:**

- **`FOR SHARE`'i kaldırmayın.** Kopyalanan satırları kısa süre kilitler. Bu olmadan, kopyalama sırasında silinen ya da tarihi değişen satır yeni tabloda geri gelir. Testte bunu iki satırda da gördük; `FOR SHARE` ile fark çıkmadı.
- **Bazı güncellemeler kısa süre bekler.** Uygulama o anda kopyalanan bir satırı güncellemek isterse parçanın bitmesini bekler. Testte yaklaşık 40.000 yazmadan 13'ü 100 ms'yi geçti, en uzunu 211 ms sürdü. Bekleme sorun olursa `p_batch` değerini küçültün.
- **Çakışmada geri çekilen kopyalamadır.** Uygulama tek transaction'da birden çok satır güncelliyorsa ikisi birbirini bekleyip kilitlenebilir (deadlock). `lock_timeout = '500ms'` sayesinde kopyalama vazgeçer ve o parçayı yeniden dener. Testte uygulama hata almadı.
- **Yarıda kalırsa** aynı aralıkla yeniden başlatın. Kopyalanmış satırlar atlanır.

### Adım 4 — İki tabloyu karşılaştırın

📍 **psql** · testte 7 sn

Bu sorgu iki tablonun satır sayısını ve bütün içeriğinin bir özet değerini hesaplar. Uygulama çalışırken de doğru sonuç verir, çünkü iki tablo tam olarak aynı andaki haliyle okunur.

```sql
ANALYZE orders_new;
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT 'old' AS t, count(*), sum(hashtextextended(o::text, 0)) FROM orders o
UNION ALL
SELECT 'new', count(*), sum(hashtextextended(n::text, 0)) FROM orders_new n;
COMMIT;
```

**Görmeniz gereken:** `old` ve `new` satırlarındaki iki sayı da **aynıdır**. Farklıysa geçiş yapmayın.

### Adım 5 — Geçiş

📍 **psql** · 🟡 uygulama çok kısa bekler (testte 2–3 ms)

Önce yetkileri `orders_new` tablosuna verin. Sonra bloğu çalıştırın:

```sql
CREATE FUNCTION orders_reverse_sync() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    DELETE FROM orders_old WHERE id = OLD.id;
  ELSE
    INSERT INTO orders_old (id, customer_id, order_date, status, amount, note)
    OVERRIDING SYSTEM VALUE
    VALUES (NEW.id, NEW.customer_id, NEW.order_date, NEW.status, NEW.amount, NEW.note)
    ON CONFLICT (id) DO UPDATE
      SET customer_id = EXCLUDED.customer_id, order_date = EXCLUDED.order_date,
          status = EXCLUDED.status, amount = EXCLUDED.amount, note = EXCLUDED.note;
  END IF;
  RETURN NULL;
END $$;

BEGIN;
SET LOCAL lock_timeout = '2s';
LOCK TABLE orders IN ACCESS EXCLUSIVE MODE;
DROP TRIGGER orders_sync_trg ON orders;
SELECT setval(pg_get_serial_sequence('orders_new', 'id'), (SELECT last_value FROM orders_id_seq));
ALTER TABLE orders RENAME TO orders_old;
ALTER TABLE orders_new RENAME TO orders;
CREATE TRIGGER orders_reverse_trg AFTER INSERT OR UPDATE OR DELETE ON orders
  FOR EACH ROW EXECUTE FUNCTION orders_reverse_sync();
COMMIT;
```

Blok, eşitleme trigger'ını kaldırır, `id` sayacını aktarır ve isimleri değiştirir. Ayrıca ters yönde çalışan **ikinci bir trigger** ekler. Bu trigger eski tabloyu güncel tutar, böylece bir sorun çıkarsa veri kaybetmeden geri dönebilirsiniz.

**Kilit zaman aşımı alırsanız** `ROLLBACK;` yazıp tekrar deneyin. Eşitleme hâlâ sürdüğü için veri kaybı olmaz.

### Geri dönüş

📍 **psql**

Eski tablo güncel olduğu için yalnızca isimler geri değişir:

```sql
BEGIN;
SET LOCAL lock_timeout = '2s';
LOCK TABLE orders IN ACCESS EXCLUSIVE MODE;
DROP TRIGGER orders_reverse_trg ON orders;
SELECT setval(pg_get_serial_sequence('orders_old', 'id'), (SELECT last_value FROM orders_new_id_seq));
ALTER TABLE orders RENAME TO orders_new;
ALTER TABLE orders_old RENAME TO orders;
COMMIT;
```

### Temizlik

📍 **psql**

Her şey yolundaysa birkaç gün sonra eski tabloyu ve yardımcı kodları silin. Bundan sonra geri dönüş yoktur.

```sql
DROP TRIGGER orders_reverse_trg ON orders;
DROP TABLE orders_old;
DROP FUNCTION orders_sync(), orders_reverse_sync();
DROP PROCEDURE orders_backfill(bigint, bigint, int);
```

---

## 8. Günlük bakım

Bölünmüş bir tablo iki düzenli iş ister: **yeni partition eklemek** ve **eskileri silmek**. İkisi de çok kısa sürer. Ama yanlış komutu seçerseniz uygulama bekler.

### 8.1 Hangi komut kimi bekletir?

Tehlikeli olan komutun kendisi değil, **kilit beklerken arkasında oluşan kuyruktur**. Bunu görmek için bir oturumda tabloyu okuyan bir transaction'ı 4 saniye açık tuttuk. O sırada bakım komutunu, ardından başka bir oturumdan basit bir `SELECT` çalıştırdık:

| Komut | Komut bekledi mi? | Arkadan gelen `SELECT` bekledi mi? |
|---|---|---|
| `CREATE TABLE ... PARTITION OF` | 3,3 sn | **2,9 sn** |
| `CREATE TABLE` + `ATTACH PARTITION` | Hayır | Hayır |
| `ATTACH PARTITION`, tabloda `DEFAULT` partition varken | 3,3 sn | **2,9 sn** (`DEFAULT`'u okuyan sorgu) |
| `DETACH PARTITION` | 3,3 sn | **2,9 sn** |
| `DETACH PARTITION ... CONCURRENTLY` | 3,3 sn | Hayır |
| `DROP TABLE` (partition) | 3,3 sn | **2,9 sn** |

**Akılda tutmanız gereken üç kural:**

1. Partition eklerken önce tabloyu oluşturun, sonra `ATTACH` ile bağlayın.
2. Partition ayırırken `DETACH ... CONCURRENTLY` kullanın.
3. Her birinden önce `SET lock_timeout = '2s';` yazın.

### 8.2 Yeni partition eklemek

> ⚠️ **En sık yaşanan arıza, gelecek ayın partition'ını oluşturmayı unutmaktır.** Ay başında bütün `INSERT`'ler hata alır. `DEFAULT` partition varsa hata yerine satırlar orada birikir.

[create_future_partitions.sql](create_future_partitions.sql) son partition'dan başlayarak gereken komutları üretir. Kendisi hiçbir şeyi değiştirmez. Çıktıyı inceleyin, sonra çalıştırın. Ürettiği komutlar şöyle görünür:

```sql
SET lock_timeout = '2s';
CREATE TABLE orders_p202703 (LIKE orders INCLUDING ALL EXCLUDING IDENTITY);
ALTER TABLE orders ATTACH PARTITION orders_p202703 FOR VALUES FROM ('2027-03-01 00:00:00+00') TO ('2027-04-01 00:00:00+00');
```

- **`EXCLUDING IDENTITY` neden var?** Bu olmadan PostgreSQL 17 hata verir: `table ... being attached contains an identity column`.
- **Tablonuzun foreign key'i varsa** `ATTACH`, bağlı olduğu tabloyu da (`customers`) kısa süre yazmaya kapatır.

### 8.3 Eski partition'ı silmek

Önce partition'ı ana tablodan ayırın, sonra silin:

```sql
ALTER TABLE orders DETACH PARTITION orders_p202501 CONCURRENTLY;
DROP TABLE orders_p202501;
```

İki komutun arasında partition normal bir tablodur. Saklamak istiyorsanız silmeden önce `pg_dump` ile arşivleyin.

**`CONCURRENTLY` için üç uyarı:**

- Transaction bloğu (`BEGIN ... COMMIT`) içinde çalışmaz.
- Tabloda `DEFAULT` partition varsa çalışmaz: `cannot detach partitions concurrently when a default partition exists`. Bu durumda `lock_timeout` verip düz `DETACH` kullanın.
- Yarıda kesilirse partition'ın verisi ana tablodan **görünmez olur** ve başka bir partition `CONCURRENTLY` ile ayrılamaz. İşi tamamlamak için: `ALTER TABLE orders DETACH PARTITION orders_p202501 FINALIZE;`

### 8.4 DEFAULT partition: iyi mi kötü mü?

| Artısı | Eksisi |
|---|---|
| Aralık dışı satır hata almaz | `DETACH ... CONCURRENTLY` kullanılamaz |
| | `ATTACH`, `DEFAULT`'u kilitler ve tarar |
| | İçinde o aya ait satır varsa yeni partition eklenemez |

Yani `DEFAULT`, hatayı önler ama bakımı zorlaştırır. Kullanıyorsanız **hep boş kaldığını** izleyin.

**İçinde satır biriktiyse** o ayın partition'ını oluşturup satırları oraya taşıyın. Örnek, Nisan 2027 içindir:

```sql
SET timezone = 'UTC';
BEGIN;
SET LOCAL lock_timeout = '2s';
ALTER TABLE orders DETACH PARTITION orders_pdefault;
CREATE TABLE orders_p202704 PARTITION OF orders FOR VALUES FROM ('2027-04-01') TO ('2027-05-01');
WITH moved AS (
  DELETE FROM orders_pdefault
  WHERE order_date >= '2027-04-01' AND order_date < '2027-05-01'
  RETURNING *)
INSERT INTO orders OVERRIDING SYSTEM VALUE SELECT * FROM moved;
ALTER TABLE orders ATTACH PARTITION orders_pdefault DEFAULT;
COMMIT;
```

Blok, `DEFAULT`'u ayırır, Nisan partition'ını açar, satırları taşır ve `DEFAULT`'u geri bağlar.

### 8.5 Kesintisiz index eklemek

Normal tabloda kullandığınız `CREATE INDEX CONCURRENTLY`, ana tabloda çalışmaz. Bunun yerine üç adım gerekir:

1. Ana tabloda yalnızca boş bir index **tanımı** oluşturun.
2. Her partition'da index'i `CONCURRENTLY` ile oluşturun.
3. Partition'ların index'lerini ana tablodaki tanıma bağlayın.

```sql
CREATE INDEX orders_status_idx ON ONLY orders (status);

SELECT format('CREATE INDEX CONCURRENTLY %I ON %s (status)', c.relname || '_status_idx', c.oid::regclass)
FROM pg_inherits i JOIN pg_class c ON c.oid = i.inhrelid
WHERE i.inhparent = 'orders'::regclass \gexec

SELECT format('ALTER INDEX orders_status_idx ATTACH PARTITION %I', c.relname || '_status_idx')
FROM pg_inherits i JOIN pg_class c ON c.oid = i.inhrelid
WHERE i.inhparent = 'orders'::regclass \gexec
```

Bütün partition'lar bağlanınca ana index kendiliğinden geçerli olur. Sonradan eklenen partition'lar bu index'i otomatik alır.

### 8.6 İstatistikler

PostgreSQL'in otomatik bakımı (autovacuum) partition'ları analiz eder, ama **ana tabloyu etmez**. Bu yüzden sorgu planları yanlış tahminlere dayanabilir. Testte, içinde 10 farklı değer olan bir kolon için PostgreSQL 200 grup tahmin etti. `ANALYZE`'dan sonra doğru sayıyı, 10'u buldu.

Bu komutu haftalık bir işe bağlayın:

```sql
ANALYZE orders;
```

### 8.7 Otomatikleştirmek: pg_partman

pg_partman, partition ekleme ve silme işini sizin yerinize yapan bir eklentidir (extension). Örnek, 5.5.1 sürümüyle denendi. Aylık bölünen bir `events` tablosu oluşturur, 3 ay ilerisini hazır tutar ve 12 aydan eskisini siler:

```sql
CREATE SCHEMA partman;
CREATE EXTENSION pg_partman SCHEMA partman;

CREATE TABLE events (
  id bigint GENERATED ALWAYS AS IDENTITY,
  created timestamptz NOT NULL,
  payload text,
  PRIMARY KEY (id, created)
) PARTITION BY RANGE (created);

SELECT partman.create_parent(p_parent_table => 'public.events', p_control => 'created',
                             p_interval => '1 month', p_premake => 3);

UPDATE partman.part_config
SET retention = '12 months', retention_keep_table = false, infinite_time_partitions = true
WHERE parent_table = 'public.events';

CALL partman.run_maintenance_proc();
```

**Dikkat edin:**

- **`run_maintenance_proc()` düzenli çalışmalıdır**, örneğin cron ile. Çalışmazsa yeni partition oluşmaz.
- **`retention_keep_table = false` süresi dolan partition'ları siler.** `true` yazarsanız yalnızca ana tablodan ayırır.
- **pg_partman bir `DEFAULT` partition oluşturur.** İçinde satır olup olmadığına bakmak için: `SELECT * FROM partman.check_default();`

`DEFAULT`'ta satır birikmişse aşağıdaki sorgu onları doğru partition'a taşır. `id` kolonu `GENERATED ALWAYS` ise son parametre şarttır:

```sql
SELECT partman.partition_data_time('public.events', p_batch_count => 100, p_override_system_value => true);
```

### 8.8 Kontrol scriptleri

| Script | Ne gösterir |
|---|---|
| [partition_candidates.sql](partition_candidates.sql) | Partition'lanabilecek büyük tablolar: tarih kolonları, primary key, gelen foreign key'ler |
| [partition_overview.sql](partition_overview.sql) | Partition'lı tablolar: key, partition sayısı, boyut, ilk ve son sınır |
| [partition_problems.sql](partition_problems.sql) | Biten partition'lar, dolu `DEFAULT`, yarım kalmış `DETACH`, geçersiz index, eski istatistik |
| [create_future_partitions.sql](create_future_partitions.sql) | Gelecek partition'ların komutları |

[partition_problems.sql](partition_problems.sql)'i her gün çalıştırın. **Boş dönmelidir.** Ayrıntılar [README](../README.md#partitioning)'de.

---

## 9. Sık görülen hatalar

Aldığınız mesajı sol sütunda bulun:

| Hata | Sebep ve çözüm |
|---|---|
| `no partition of relation "..." found for row` | Satırın tarihine uyan partition yok. [8.2](#82-yeni-partition-eklemek) |
| `unique constraint on partitioned table must include all partitioning columns` | Primary key ya da unique, partition key'i içermiyor. [3](#3-başlamadan-önce) |
| `partition "..." would overlap partition "..."` | Aralıklar çakışıyor. Mevcut sınırlara bakın: `\d+ orders` |
| `updated partition constraint for default partition "..." would be violated by some row` | O aralığın satırları `DEFAULT`'ta. [8.4](#84-default-partition-iyi-mi-kötü-mü) |
| `cannot detach partitions concurrently when a default partition exists` | [8.3](#83-eski-partitionı-silmek) |
| `partition "..." already pending detach` | Yarım kalmış `DETACH CONCURRENTLY`; `FINALIZE` ile bitirin |
| `table "..." being attached contains an identity column` | `LIKE ... EXCLUDING IDENTITY` kullanın ya da `ALTER COLUMN id DROP IDENTITY` |
| `cannot create index on partitioned table "..." concurrently` | [8.5](#85-kesintisiz-index-eklemek) |
| `there is no unique constraint matching given keys for referenced table` | Foreign key yalnızca `id`'yi gösteriyor; `(id, order_date)` olmalı |
| `removing partition "..." violates foreign key constraint` | Partition'daki satırlara başka tablodan başvuru var; önce o satırları silin |

---

## 10. Dönüşüm sonrası kontrol listesi

**Hemen kontrol edin:**

- [ ] Satır sayısı eski tabloyla aynı mı?
- [ ] Yeni satır doğru partition'a ve doğru `id` ile yazılıyor mu? `SELECT tableoid::regclass, * FROM orders ORDER BY id DESC LIMIT 5;`
- [ ] Yetkiler, view'lar ve trigger'lar yeni tabloda mı? ([3.6](#36-tabloya-bağlı-nesneleri-listeleyin)'daki listeyle karşılaştırın)
- [ ] Bağlı tabloların foreign key'leri yeni tabloyu mu gösteriyor?
- [ ] `ANALYZE orders;` çalıştı mı?
- [ ] En sık çalışan sorguların `EXPLAIN` çıktısında yalnızca ilgili partition'lar mı görünüyor?

**Sonrası için kurun:**

- [ ] Gelecek partition'ları oluşturan iş
- [ ] Haftalık `ANALYZE orders;` işi
- [ ] Günlük [partition_problems.sql](partition_problems.sql) kontrolü (boş dönmeli)
- [ ] Eski tablonun silineceği tarih
