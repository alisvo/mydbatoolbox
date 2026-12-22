# PostgreSQL partitioning: büyük tabloyu offline ve online bölmek

Partitioning nedir, ne zaman işe yarar, çalışan büyük bir tablo kesintili ya da kesintisiz nasıl partition'lı hale getirilir ve sonrasında nasıl yönetilir.

Rakamlar Docker'da PostgreSQL 17.12 üzerinde ölçüldü. Dönüşüm adımları ve scriptler küçük bir kopyayla PostgreSQL 14, 16 ve 18'de de çalıştırıldı.

- **Test tablosu:** `orders`, 10 milyon satır, iki yıllık veri, 1.066 MB tablo + 496 MB index.
- **Yük:** dönüşüm sırasında tabloya saniyede yaklaşık 300 okuma ve 300 yazma (`INSERT`, `UPDATE`, `DELETE`) geldi.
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

Bütün faturaları tek bir dev klasöre koymak yerine her ay için ayrı klasör açmak gibidir. Uygulama yine tek bir `orders` tablosu görür; PostgreSQL satırı doğru klasöre kendisi koyar.

```
orders                  (ana tablo: veri tutmaz, yönlendirir)
 ├── orders_p202611     Kasım 2026 satırları
 ├── orders_p202612     Aralık 2026 satırları
 ├── orders_p202701     Ocak 2027 satırları
 └── orders_pdefault    hiçbirine uymayan satırlar
```

- **Partition key:** satırın hangi parçaya gideceğini belirleyen kolon. Burada `order_date`.
- **Partition:** her parça. Kendi başına normal bir tablodur; ayrı ayrı VACUUM edilir, silinir, yedeklenir.
- **Pruning (budama):** sorguda partition key varsa PostgreSQL ilgisiz parçalara hiç bakmaz.

| Tür | Neye göre böler | Tipik kullanım |
|---|---|---|
| `RANGE` | Aralık | Tarih: sipariş, log, hareket. En sık kullanılan |
| `LIST` | Değer listesi | Bölge, ülke, kiracı (tenant) |
| `HASH` | Hash değeri | Doğal bir aralık yokken satırları eşit dağıtmak |

```sql
CREATE TABLE demo_list (id int, region text) PARTITION BY LIST (region);
CREATE TABLE demo_list_tr PARTITION OF demo_list FOR VALUES IN ('TR', 'CY');
CREATE TABLE demo_list_eu PARTITION OF demo_list FOR VALUES IN ('DE', 'FR');

CREATE TABLE demo_hash (id int, v text) PARTITION BY HASH (id);
CREATE TABLE demo_hash_0 PARTITION OF demo_hash FOR VALUES WITH (MODULUS 2, REMAINDER 0);
CREATE TABLE demo_hash_1 PARTITION OF demo_hash FOR VALUES WITH (MODULUS 2, REMAINDER 1);
```

- `RANGE`'de üst sınır **dahil değildir**: `FROM ('2026-01-01') TO ('2026-02-01')` Ocak ayıdır, 1 Şubat sonraki partition'a gider.
- `HASH` yalnızca `id = 5` gibi eşitlikte budama yapar. `BETWEEN` testte bütün partition'ları okudu. `HASH`'te `DEFAULT` partition olamaz.

---

## 2. Ne zaman işe yarar?

**Asıl kazanç eski veriyi silmektir.** Bir aylık veri (yaklaşık 430.000 satır) iki yolla kaldırıldı:

| | Süre | WAL | Disk |
|---|---|---|---|
| Normal tabloda `DELETE` + `VACUUM` | 529 ms | 50 MB | Dosya küçülmez |
| Partition'ı `DETACH` + `DROP` | 17 ms | 1,5 MB | Hemen geri gelir |

**Sorgular otomatik hızlanmaz.** Aynı veri, tek tablo ve 28 aylık partition:

| Sorgu | Tek tablo | Partition'lı | Partition'lı, prepared statement |
|---|---|---|---|
| Müşterinin son bir aydaki siparişleri | 0,28 ms | **0,18 ms** | 0,08 ms (tek tablo 0,18) |
| Bir ayın toplamı | 29 ms | **24 ms** | 24 ms (tek tablo 29) |
| `WHERE id = ...`, tarih yok | **0,09 ms** | 0,43 ms | 0,13 ms (tek tablo 0,06) |
| Müşterinin bütün siparişleri, tarih yok | **0,31 ms** | 0,88 ms | 0,42 ms (tek tablo 0,18) |
| Bütün tabloyu toplama | **550 ms** | 603 ms | 574 ms (tek tablo 547) |

Sorguda partition key yoksa PostgreSQL bütün partition'ların index'ine tek tek bakar. Bu yüzden karar tablo boyutuna değil, sorgulara ve silme ihtiyacına bakılarak verilir.

| Partition'layın | Partition'lamayın |
|---|---|
| Belli bir yaştan eski veriyi düzenli siliyorsanız | Tek beklentiniz "sorgular hızlansın" ise; önce index'lere bakın |
| Sorguların çoğunda partition key varsa | Sorguların çoğu partition key içermiyorsa |
| Tablo bakımı (VACUUM, REINDEX) tek parça olarak yönetilemiyorsa | Tablo küçükse |

### 2.1 Kaç partition?

Tarihsiz `WHERE id = 77` sorgusunda partition sayısının etkisi:

| Partition | Planlama | Çalışma | Alınan kilit |
|---|---|---|---|
| 12 | 0,1 ms | 0,1 ms | 27 |
| 100 | 0,5 ms | 1,7 ms | 203 |
| 1.000 | 15 ms | 10 ms | 2.003 |
| 4.000 | 66 ms | 34 ms | 8.003 |

Partition key verildiğinde planlama 4.000 partition'da bile 0,2 ms'nin altında kaldı; yalnızca oturumun ilk sorgusu 18 ms sürdü. İhtiyacı karşılayan **en büyük** aralığı seçin: veriyi aylık siliyorsanız günlük değil aylık partition yeterlidir.

### 2.2 Budama çalışıyor mu?

`EXPLAIN` çıktısında yalnızca ilgili partition'lar görünmelidir. Kolonu bir fonksiyonun içine almak budamayı bozar:

| Koşul | Okunan partition | Süre |
|---|---|---|
| `order_date >= '2026-06-15' AND order_date < '2026-06-16'` | 1 | 1,3 ms |
| `order_date::date = '2026-06-15'` | 28 | 370 ms |
| `date_trunc('month', order_date) = '2026-06-01'` | 28 | 493 ms |
| `order_date >= now() - interval '7 days'` | 5 | 9 ms |

Son satırda planda `Subplans Removed: 23` yazar: `now()` değeri çalışma anında bilindiği için budama o anda yapılır.

---

## 3. Başlamadan önce

**Mevcut bir tablo `ALTER TABLE` ile partition'lı yapılamaz.** Her yöntem yeni bir partition'lı tablo oluşturur ve isimleri değiştirir. Bu yüzden önce şunlara bakın:

1. **Primary key değişecek.** Partition'lı tabloda primary key ve unique constraint'ler partition key'i içermek zorundadır: `(id)` yerine `(id, order_date)`.
   - Veritabanı artık `id`'nin tek başına tekrar etmesini engellemez. Testte aynı `id` iki ayrı aya yazılabildi. `id` bir sequence'tan geliyorsa pratikte sorun olmaz.
   - Uygulamadaki `ON CONFLICT (id)` hata verir; `ON CONFLICT (id, order_date)` olmalıdır.
   - E-posta gibi tarihten bağımsız bir kolonun tekilliği korunamaz.
2. **Bu tabloya foreign key veren tablolar.** `order_items.order_id → orders(id)` artık kurulamaz; `order_items` tablosunun da `order_date` taşıması gerekir. Dönüşümden önce çözün:
   - Yöntem 1, eski primary key silinemediği için hatayla durur.
   - Offline yöntem ve Yöntem 2 hata vermez ama foreign key **sessizce eski tabloyu göstermeye devam eder**. Testte yeni siparişin kalemleri eklenemedi: `Key (order_id)=(900000) is not present in table "orders_old"`.
3. **View'lar ve yetkiler.** İsim değişince view'lar eski tabloyu okumaya devam eder; `GRANT`'ler yeni tabloya geçmez. View'ları yeniden oluşturun, yetkileri ve trigger'ları yeni tabloda tekrar tanımlayın.
4. **Partition key `NULL` olamaz.** Hiçbir aralık `NULL` değeri kabul etmez; `NULL` satırlar yalnızca `DEFAULT` partition'a girebilir. Primary key'de olduğu için kolon zaten `NOT NULL` olur.
5. **Saat dilimi.** Kolon `timestamptz` ise sınırlar, komutu çalıştıran oturumun saat dilimine göre kaydedilir. Testte Ocak partition'ı `Europe/Istanbul`, Şubat partition'ı `UTC` ile oluşturulunca arada 3 saatlik boşluk kaldı ve o aralıktaki satır hata aldı. Hep aynı değeri kullanın: `SET timezone = 'UTC';`

Tabloya bağlı nesneler:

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

| | Offline: kopyala | Online 1: mevcut tabloyu bağla | Online 2: trigger ile eşitle |
|---|---|---|---|
| Ne yapar | Yazmaları durdurup veriyi yeni tabloya kopyalar | Eski tabloyu olduğu gibi tek bir büyük partition yapar | Yeni tabloyu arka planda doldurur, sonra isimleri değiştirir |
| Uygulama ne kadar bekledi | Yazmalar **13 sn**; okumalar çalıştı | **6 ms** | **2–3 ms** |
| Yük altında en uzun yazma | 13,2 sn | 10 ms | 211 ms |
| Hazırlık | Yok | 3 sn | 29 sn kopyalama + 10 sn analiz ve kontrol |
| Ek disk (en yüksek) | 1,7 GB | 0,3 GB | 1,9 GB |
| WAL | 1,9 GB | 0,3 GB | 6,2 GB |
| Eski veri aylara bölünür mü | Evet | **Hayır**, sonradan bölünebilir | Evet |
| Geri dönüş | Eski tablo durur; geçişten sonraki yazmalar onda yoktur | Mümkün, birkaç adım | Kolay: eski tablo güncel tutulur |
| Zorluk | Kolay | Orta | Zor |

- **Bakım pencereniz varsa:** offline.
- **Kesinti yok, eski verinin tek parça kalması sorun değil:** Online 1. En ucuz yöntemdir.
- **Kesinti yok, eski veri de aylara bölünmeli:** Online 2.

Yöntemi önce verinin bir kopyasında deneyin. Örneklerdeki tablo, kolon ve tarihleri kendinizinkilerle değiştirin. `\gexec` ve `\gset` içeren bloklar psql ister; pgAdmin kullanıyorsanız PSQL Tool'u açın.

---

## 5. Offline: kopyala ve isim değiştir

Hepsi tek bir transaction'dır. Bir adım hata alırsa `ROLLBACK` ile her şey eski haline döner. psql'de çalıştırın; `\gexec` üretilen komutları çalıştırır.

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

- **Index ve foreign key'leri kopyalamadan sonra oluşturun.** Önce oluşturulduğunda yalnızca kopyalama 61 sn sürdü ve WAL 3,4 GB oldu; sonra oluşturulduğunda toplam 13 sn ve 1,9 GB.
- `SHARE ROW EXCLUSIVE` kilit yazmaları durdurur, okumalar sürer. Yalnızca sondaki isim değişimi okumaları da çok kısa bekletir; testte en uzun okuma 216 ms oldu.
- Bekleyen yazmalar `COMMIT`'ten sonra yeni tabloya gitti, hiçbiri hata almadı. Uygulamanızda sorgu zaman aşımı varsa önce uygulamayı durdurun.
- `setval` unutulursa yeni satırlar 1'den başlayan `id` alır.
- İki tablonun satır sayısını karşılaştırın, uygulamayı kontrol edin, birkaç gün sonra `DROP TABLE orders_old;` ile yeri geri alın.

---

## 6. Online 1: mevcut tabloyu partition olarak bağlamak

Veri hiç taşınmaz. Eski tablo "geçmiş" partition'ı olur, yeni aylar kendi partition'larına yazılır.

```
orders
 ├── orders_hist        2027 öncesinin tamamı (eski tablo)
 ├── orders_p202701
 └── orders_p202702
```

**Adım 1: Hazırlık. Uygulama çalışmaya devam eder.** Sınır olarak gelecekteki bir ay başını seçin; burada `2027-01-01`.

```sql
SET timezone = 'UTC';
CREATE UNIQUE INDEX CONCURRENTLY orders_id_date_uq ON orders (id, order_date);

SET lock_timeout = '2s';
ALTER TABLE orders ADD CONSTRAINT orders_hist_ck CHECK (order_date < '2027-01-01') NOT VALID;
ALTER TABLE orders VALIDATE CONSTRAINT orders_hist_ck;
```

- `CHECK`, PostgreSQL'e "bu tabloda sınırı aşan satır yok" bilgisini önceden verir; bağlarken tabloyu taramasına gerek kalmaz.
- Bu andan geçişe kadar `2027-01-01` ve sonrası tarihli satırlar **reddedilir**. Uygulama ileri tarihli kayıt giriyorsa sınırı daha ileri seçin.

**Adım 2: Geçiş. Tek transaction, testte 6 ms.** psql'de çalıştırın; `\gset` sonucu bir değişkene alır.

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

- `canceling statement due to lock timeout` alırsanız `ROLLBACK;` yazıp tekrar deneyin. Uzun süren bir sorgu kilidi tutuyordur; `lock_timeout` uygulamanın arkada birikmesini önler.
- Ana tablodaki her index'in eski tabloda aynısı olmalıdır. Eksik olan, kilit altında baştan oluşturulur.
- **Hazırlık atlanırsa** (index ve `CHECK` yoksa) aynı geçiş 2,1 sn sürdü ve bu sürede okuma dahil her şey bekledi. Süre tablo boyutuyla büyür.
- Yetkileri (`GRANT`) aynı transaction içinde yeni tabloya verin.

**Geçmişi sonradan bölmek (isteğe bağlı).** Bir ayı ayırmak testte 1,7 sn kilit tuttu; bu sürede tabloya erişilemez. Sakin bir saatte, ay ay yapın:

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

Çoğu durumda buna gerek yoktur: saklama süresi dolunca `orders_hist` tek seferde silinir.

**Geri dönüş.** Yeni partition'lara (`orders_p202701` ve sonrası) satır yazılmadıysa ve geçmiş bölünmediyse:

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

1. Yeni, boş partition'lı tablo oluşturulur.
2. Eski tabloya gelen her değişikliği yeni tabloya da yazan bir trigger eklenir.
3. Eski satırlar küçük parçalar halinde kopyalanır.
4. İki tablo karşılaştırılır.
5. İsimler değiştirilir.

**Adım 1: Yeni tablo.** Index ve primary key baştan gerekir; trigger ile kopyalama çakışınca `ON CONFLICT` bunları kullanır.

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

**Adım 2: Eşitleme trigger'ı.**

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

Trigger satır bazındadır, `TRUNCATE` komutunu yakalamaz. Bu süre boyunca tabloda `TRUNCATE` ve kolon değişikliği yapmayın.

**Adım 3: Eski satırları kopyalamak.** Her parça ayrı `COMMIT` edilir.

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

En büyük `id`'yi bulun, aralığı bölüp ayrı oturumlarda çalıştırın. Testte dört oturum 10 milyon satırı 29 saniyede kopyaladı:

```sql
SELECT min(id), max(id) FROM orders;
SET lock_timeout = '500ms';
CALL orders_backfill(1, 2500000);
```

- **`FOR SHARE`'i kaldırmayın.** Onsuz, kopyalama sırasında silinen ya da tarihi değişen satır yeni tabloda geri gelir. Testte iki satırda da bu oldu; `FOR SHARE` ile fark çıkmadı.
- Karşılığında, o anda kopyalanan parçadaki satırları güncelleyen uygulama parça bitene kadar bekler. Testte yaklaşık 40.000 yazmadan 13'ü 100 ms'yi geçti, en uzunu 211 ms sürdü. Beklemeyi azaltmak için `p_batch` değerini küçültün.
- Uygulama birden çok satırı tek transaction'da güncelliyorsa kopyalama ile deadlock oluşabilir. `lock_timeout = '500ms'` sayesinde geri çekilen kopyalama olur: testte uygulama hata almadı, parça yeniden denendi.
- Yarıda kalırsa aynı aralıkla yeniden başlatın; kopyalanmış satırlar atlanır.

**Adım 4: Kontrol.** Uygulama çalışırken de doğru sonuç verir, çünkü iki tablo aynı anlık görüntüden okunur. İki satır aynı olmalıdır. Testte 7 sn sürdü.

```sql
ANALYZE orders_new;
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT 'old' AS t, count(*), sum(hashtextextended(o::text, 0)) FROM orders o
UNION ALL
SELECT 'new', count(*), sum(hashtextextended(n::text, 0)) FROM orders_new n;
COMMIT;
```

**Adım 5: Geçiş.** Yetkileri önceden `orders_new`'e verin. İkinci trigger, geri dönebilmek için eski tabloyu güncel tutar.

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

Kilit zaman aşımı alırsanız `ROLLBACK;` yazıp tekrar deneyin; eşitleme sürdüğü için veri kaybı olmaz.

**Geri dönüş.** Eski tablo güncel olduğu için yalnızca isimler geri değişir:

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

**Her şey yolundaysa**, birkaç gün sonra temizlik:

```sql
DROP TRIGGER orders_reverse_trg ON orders;
DROP TABLE orders_old;
DROP FUNCTION orders_sync(), orders_reverse_sync();
DROP PROCEDURE orders_backfill(bigint, bigint, int);
```

---

## 8. Günlük bakım

### 8.1 Hangi komut kimi bekletir?

Bir oturum tabloyu okuyan transaction'ı 4 saniye açık tuttu. O sırada bakım komutu, ardından başka bir oturumdan basit bir `SELECT` çalıştırıldı:

| Komut | Komut bekledi mi? | Arkadan gelen `SELECT` bekledi mi? |
|---|---|---|
| `CREATE TABLE ... PARTITION OF` | 3,3 sn | **2,9 sn** |
| `CREATE TABLE` + `ATTACH PARTITION` | Hayır | Hayır |
| `ATTACH PARTITION`, tabloda `DEFAULT` partition varken | 3,3 sn | **2,9 sn** (`DEFAULT`'u okuyan sorgu) |
| `DETACH PARTITION` | 3,3 sn | **2,9 sn** |
| `DETACH PARTITION ... CONCURRENTLY` | 3,3 sn | Hayır |
| `DROP TABLE` (partition) | 3,3 sn | **2,9 sn** |

Kural: ekleme için `ATTACH`, çıkarma için `DETACH ... CONCURRENTLY`, her birinden önce `SET lock_timeout = '2s';`.

### 8.2 Yeni partition eklemek

**En sık yaşanan arıza, gelecek ayın partition'ını oluşturmayı unutmaktır.** O gün bütün `INSERT`'ler hata alır ya da satırlar `DEFAULT`'ta birikir.

[create_future_partitions.sql](create_future_partitions.sql) son partition'dan itibaren gereken komutları üretir. Kendisi hiçbir şeyi değiştirmez; çıktıyı inceleyip çalıştırın:

```sql
SET lock_timeout = '2s';
CREATE TABLE orders_p202703 (LIKE orders INCLUDING ALL EXCLUDING IDENTITY);
ALTER TABLE orders ATTACH PARTITION orders_p202703 FOR VALUES FROM ('2027-03-01 00:00:00+00') TO ('2027-04-01 00:00:00+00');
```

- `EXCLUDING IDENTITY` olmadan PostgreSQL 17 hata verir: `table ... being attached contains an identity column`.
- Tablonun foreign key'i varsa `ATTACH` hedef tabloyu (`customers`) da kısa süre yazmaya kapatan bir kilit alır.

### 8.3 Eski partition'ı silmek

```sql
ALTER TABLE orders DETACH PARTITION orders_p202501 CONCURRENTLY;
DROP TABLE orders_p202501;
```

- `DETACH` sonrası partition normal bir tablodur; silmeden önce `pg_dump` ile arşivleyebilirsiniz.
- Tabloda `DEFAULT` partition varsa `CONCURRENTLY` çalışmaz: `cannot detach partitions concurrently when a default partition exists`. Düz `DETACH`'i `lock_timeout` ile kullanın.
- `CONCURRENTLY` transaction bloğunda çalışmaz. Yarıda kesilirse partition'ın verisi ana tablodan **görünmez olur** ve başka partition `CONCURRENTLY` ayrılamaz. Tamamlamak için: `ALTER TABLE orders DETACH PARTITION orders_p202501 FINALIZE;`

### 8.4 DEFAULT partition: iyi mi kötü mü?

| Artısı | Eksisi |
|---|---|
| Aralık dışı satır hata almaz | `DETACH ... CONCURRENTLY` kullanılamaz |
| | `ATTACH`, `DEFAULT`'u kilitler ve tarar |
| | İçinde o aya ait satır varsa yeni partition eklenemez |

Kullanıyorsanız boş kaldığını izleyin. İçinde satır biriktiyse, örneğin Nisan 2027:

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

### 8.5 Kesintisiz index eklemek

Ana tabloda `CREATE INDEX CONCURRENTLY` çalışmaz. Önce ana tabloda boş bir index tanımı, sonra her partition'da index oluşturulur ve bağlanır:

```sql
CREATE INDEX orders_status_idx ON ONLY orders (status);

SELECT format('CREATE INDEX CONCURRENTLY %I ON %s (status)', c.relname || '_status_idx', c.oid::regclass)
FROM pg_inherits i JOIN pg_class c ON c.oid = i.inhrelid
WHERE i.inhparent = 'orders'::regclass \gexec

SELECT format('ALTER INDEX orders_status_idx ATTACH PARTITION %I', c.relname || '_status_idx')
FROM pg_inherits i JOIN pg_class c ON c.oid = i.inhrelid
WHERE i.inhparent = 'orders'::regclass \gexec
```

Bütün partition'lar bağlanınca ana index kendiliğinden geçerli olur. Yeni eklenen partition'lar bu index'i otomatik alır.

### 8.6 İstatistikler

Autovacuum partition'ları analiz eder ama **ana tabloyu etmez**. Testte ana tablonun istatistiği yokken PostgreSQL 10 farklı değer olan kolon için 200 grup tahmin etti; `ANALYZE` sonrası doğru değeri, 10'u buldu. Haftalık bir işle çalıştırın:

```sql
ANALYZE orders;
```

### 8.7 Otomatikleştirmek: pg_partman

Partition ekleme ve silmeyi otomatik yapan extension. pg_partman 5.5.1 ile denendi:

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

- `run_maintenance_proc()` düzenli çalışmalıdır (cron gibi). Çalışmazsa yeni partition oluşmaz.
- `retention_keep_table = false` süresi dolan partition'ları **siler**. `true` yalnızca ayırır.
- pg_partman bir `DEFAULT` partition oluşturur. İçinde satır var mı: `SELECT * FROM partman.check_default();`
- `DEFAULT`'taki satırları yerine taşır. `id` `GENERATED ALWAYS` ise son parametre şarttır:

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

[partition_problems.sql](partition_problems.sql)'i her gün çalıştırın; boş dönmelidir. Ayrıntılar [README](../README.md#partitioning)'de.

---

## 9. Sık görülen hatalar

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

- [ ] Satır sayısı eski tabloyla aynı mı?
- [ ] Yeni `INSERT` doğru partition'a ve doğru `id` ile yazılıyor mu? `SELECT tableoid::regclass, * FROM orders ORDER BY id DESC LIMIT 5;`
- [ ] `GRANT`'ler, view'lar ve trigger'lar yeni tabloda mı?
- [ ] Gelen foreign key'ler yeni tabloyu mu gösteriyor?
- [ ] En sık çalışan sorguların `EXPLAIN` çıktısında budama görünüyor mu?
- [ ] `ANALYZE orders;` çalıştı mı ve düzenli çalışması için iş kuruldu mu?
- [ ] Gelecek partition'ları oluşturan iş kuruldu mu, [partition_problems.sql](partition_problems.sql) boş dönüyor mu?
- [ ] Eski tablo ne zaman silinecek?
