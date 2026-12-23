# Oracle partitioning: büyük bir tabloyu parçalara bölmek

Bu doküman büyük bir tabloyu nasıl parçalara böleceğinizi (partitioning) anlatır. Sonunda şunları yapabiliyor olacaksınız:

- Bir tabloyu bölmenin **işe yarayıp yaramayacağına** karar vermek
- Çalışan bir tabloyu **kesintili** ya da **kesintisiz** olarak bölmek
- Bölünmüş tablonun **günlük bakımını** yapmak

Daha önce hiç partitioning kullanmamış olabilirsiniz. Önce kavramları, sonra adımları göreceksiniz. Her adımda ne yaptığımızı ve neden yaptığımızı okuyacak, ardından komutu çalıştıracaksınız.

> ⚠️ **Partitioning, Enterprise Edition'a ek ücretli bir seçenektir.** Lisanssız da çalışır ve sizi uyarmaz. Başlamadan önce [2.2](#22-lisans)'yi okuyun.

> Bütün süreler Oracle 19c Enterprise Edition (19.31, CDB + PDB, Data Guard primary) üzerinde, 2 vCPU'lu bir sanal makinede ölçüldü. SQL blokları aynı ortamda çalıştırıldı. Sizin sunucunuzda süreler farklı çıkar. Yöntemler arasındaki fark ise yol gösterir.

### Nereden başlamalı?

| Durumunuz | Okuyun |
|---|---|
| Partitioning'i hiç bilmiyorum | [Büyük resim](#büyük-resim), [1](#1-partitioning-nedir), [2](#2-ne-zaman-işe-yarar) |
| Mevcut tabloyu böleceğim | [3](#3-başlamadan-önce), sonra [4](#4-hangi-yöntem) |
| Tablo zaten bölünmüş, bakımını yapacağım | [8](#8-günlük-bakım) |
| Sorgum bölünmüş tabloda yavaş | [2.1](#21-pruning-neden-çalışmıyor) |
| Bir hata aldım | [9](#9-sık-görülen-hatalar) |

---

## Büyük resim

Bütün faturalarınızı tek bir dev klasörde tuttuğunuzu düşünün. Bir faturayı bulmak da eski faturaları atmak da zordur. Her ay için ayrı bir klasör açarsanız ikisi de kolaylaşır. Partitioning, tabloya aynı şeyi yapar.

```mermaid
flowchart LR
    U([Uygulama]) --> O["ORDERS<br/>tek tablo gibi görünür"]
    O --> A[("2025 öncesi")]
    O --> B[("Ocak 2025")]
    O --> C[("Şubat 2025")]
    O -.-> D[("Yeni aylar<br/>Oracle kendisi açar")]
```

Uygulama yine tek bir `ORDERS` tablosu görür. Oracle her satırı doğru parçaya kendisi koyar. Yeni bir ay başladığında o ayın parçasını da kendisi açabilir.

### Bilmeniz gereken kelimeler

| Kelime | Anlamı |
|---|---|
| **Partition** | Tablonun parçalarından her biri |
| **Partition kolonu** | Satırın hangi parçaya gideceğini belirleyen kolon. Bu dokümanda `order_date` |
| **Interval partitioning** | Yeni bir aya ait ilk satır gelince Oracle'ın o ayın partition'ını kendisinin açması |
| **`MAXVALUE` partition** | Üst sınırı olmayan son partition. Hiçbirine uymayan ileri tarihler buraya gider |
| **Partition pruning** | Oracle'ın, sorguyla ilgisi olmayan parçalara hiç bakmaması |
| **Local index** | Tabloyla aynı şekilde bölünmüş index. Her partition'ın kendi index parçası olur |
| **Global index** | Bütün tabloyu tek parça olarak kapsayan index |
| **`EXCHANGE`** | Bir partition ile normal bir tablonun, veri taşınmadan yer değiştirmesi |
| **DDL** | Tablonun yapısını değiştiren komutlar: `ALTER`, `DROP`, `CREATE` |
| **Kilit (lock)** | Bir işlem sürerken başkalarının aynı veride çakışan bir iş yapmasını engeller |
| **Redo** | Oracle'ın her değişikliği yazdığı kayıt. Büyük işlemler çok redo üretir |
| **FRA** | Fast Recovery Area. Arşivlenen redo'nun ve yedeklerin durduğu alan |

### Örnek ortam

Dokümandaki bütün komutlar bu isimleri kullanır. Kendi tablonuzun adını, kolonlarını ve tarihlerini yazmayı unutmayın.

| | |
|---|---|
| Bölünecek tablo | `ORDERS`: `id`, `customer_id`, `order_date`, `status`, `amount`, `note` |
| Primary key | `ORDERS_PK`, `id` üzerinde |
| Diğer index'ler | `ORDERS_CUSTOMER_IX`, `ORDERS_DATE_IX` |
| Bağlı olduğu tablo | `CUSTOMERS` (`customer_id` için foreign key) |
| Partition kolonu | `order_date`, tipi `DATE` |
| Bölme şekli | Her ay ayrı partition |
| Test verisi | 3 milyon satır, iki yıllık; index'leriyle 429 MB |
| Test sırasındaki yük | Saniyede yaklaşık 100 okuma ve 100 yazma (`INSERT`, `UPDATE`, `DELETE`). `FORCE LOGGING` açık |

Komutları **tablonun sahibi olan kullanıcıyla**, SQL\*Plus'ta çalıştırın.

---

## 1. Partitioning nedir?

En iyisi küçük bir örnekle görmek. Aşağıdaki blok aylık bölünen bir tablo oluşturur ve yalnızca **bir** partition tanımlar: 2026 öncesi. Sonra iki satır ekler; biri Aralık 2025, diğeri Şubat 2026 tarihlidir.

```sql
CREATE TABLE sales_demo (id NUMBER, sale_date DATE NOT NULL)
PARTITION BY RANGE (sale_date) INTERVAL (NUMTOYMINTERVAL(1, 'MONTH'))
(PARTITION p_before_2026 VALUES LESS THAN (DATE '2026-01-01'));

INSERT INTO sales_demo VALUES (1, DATE '2025-12-31');
INSERT INTO sales_demo VALUES (2, DATE '2026-02-01');
COMMIT;

SELECT partition_position, partition_name, interval, high_value
FROM user_tab_partitions WHERE table_name = 'SALES_DEMO' ORDER BY partition_position;
```

**Görmeniz gereken:** iki partition. Şubat 2026 için bir partition yoktu; Oracle onu `INSERT` sırasında kendisi açtı. Buna **interval partitioning** denir.

**Bilmeniz gereken üç kural:**

- **Sınır değeri partition'a dahil değildir.** `VALUES LESS THAN (DATE '2026-02-01')` 1 Şubat'ı içermez. O gün bir sonraki partition'a gider.
- **Oracle'ın açtığı partition'ların adı `SYS_P123` gibidir.** Adı bilmeniz gerekmez. `PARTITION FOR (DATE '2026-02-15')` yazın, Oracle o tarihi içeren partition'ı bulur.
- **Index'ler iki türlüdür.** Local index tabloyla birlikte bölünür, bakımı kolaydır. Global index tek parça kalır. Hangisinin nerede kullanılacağını dönüşüm adımlarında göreceksiniz.

Tabloyu başka şekillerde de bölebilirsiniz:

| Tür | Ne zaman |
|---|---|
| `RANGE` + `INTERVAL` | Tarihe göre büyüyen tablolar. Bu dokümanın konusu |
| `LIST` | Sabit değerler: ülke, şube. `AUTOMATIC` ile yeni değere yeni partition açılır |
| `HASH` | Doğal bir aralık yoksa satırları eşit dağıtmak için |
| `REFERENCE` | Alt tabloyu üst tabloyla aynı şekilde bölmek için ([8.4](#84-alt-tablo-varsa)) |

---

## 2. Ne zaman işe yarar?

### En büyük kazanç: eski veriyi silmek

Bölünmüş bir tabloda eski bir ayı silmek, satırları tek tek silmek değil, bir klasörü atmaktır. Bir aylık veriyi (yaklaşık 129.000 satır) sildik:

| | Süre | Redo |
|---|---|---|
| Normal tabloda `DELETE` | 1.356 ms | 76 MB |
| `DROP PARTITION ... UPDATE INDEXES` | 23 ms | 0,04 MB |
| Global index'in sonradan temizlenmesi ([8.3](#83-eski-partitionı-silmek)) | 471 ms | 30 MB |

Son satır, partition silindikten sonra global index'te kalan kayıtların temizliğidir. Uygulama bunu beklemez.

### Sorgular kendiliğinden hızlanmaz

Bu en sık yanlış bilinen noktadır. Sorguda partition kolonu **varsa** Oracle yalnızca ilgili parçaya bakar ve hızlanabilir. **Yoksa** hız kazanmazsınız.

| Sorgu | Tarih var mı? | Tek tablo | Partition'lı |
|---|---|---|---|
| Müşterinin son 30 gündeki siparişleri | Var | 0,41 ms | **0,21 ms** |
| Bir ayın toplamı | Var | 13,4 ms | **5,6 ms** |
| `WHERE id = ...` (global primary key) | Yok | 0,23 ms | 0,21 ms |
| Müşterinin bütün siparişleri | Yok | **0,35 ms** | 0,40 ms |
| Bütün tabloyu toplama | Yok | **162 ms** | 168 ms |

### Karar tablosu

| Partition'layın | Partition'lamayın |
|---|---|
| Belli bir yaştan eski veriyi düzenli siliyor ya da arşivliyorsanız | Tek beklentiniz "sorgular hızlansın" ise; önce index'lere bakın |
| Bakımı (taşıma, sıkıştırma, istatistik) parça parça yapmak istiyorsanız | Sorguların çoğu partition kolonunu içermiyorsa |
| Toplu yüklenen veriyi tabloya anında eklemek istiyorsanız | Tablo küçükse |

### 2.1 Pruning neden çalışmıyor?

**Bu bölümü atlamayın.** Pruning çalışmadığında sorgu yine doğru sonuç verir. Hata ya da uyarı görmezsiniz, yalnızca yavaşlık görürsünüz.

İki sık sebebi vardır:

1. Kolonu bir fonksiyonun içine almak: `TRUNC(order_date)` gibi.
2. `DATE` tipindeki kolonu `TIMESTAMP` tipinde bir değerle karşılaştırmak.

Aşağıdaki tabloda aynı sorgunun kaç partition okuduğu yazıyor. Tabloda 25 partition var ve aranan veri tek bir partition'da. Yani `1` iyi, **`25`** kötüdür:

| Koşul | `DATE` kolon | `TIMESTAMP` kolon |
|---|---|---|
| `>= DATE '2026-06-01'` | 1 | 1 |
| `DATE` ya da `TIMESTAMP` tipinde bind değişkeni | 1 | 1 |
| `>= SYSDATE - 7` | 1 | 1 |
| `>= CAST(SYSTIMESTAMP - INTERVAL '7' DAY AS DATE)` | 1 | 1 |
| `>= TO_TIMESTAMP('2026-06-01', 'YYYY-MM-DD')` | **25** | 1 |
| `>= SYSTIMESTAMP - INTERVAL '7' DAY` | **25** | **25** |
| `TRUNC(order_date) = DATE '2026-06-15'` | **25** | **25** |
| `TO_CHAR(order_date, 'YYYY-MM') = '2026-06'` | **25** | **25** |

Fark küçük değildir: "son 7 gün" sorgusu `SYSTIMESTAMP` ile 327 ms, `SYSDATE` ile 2,9 ms sürdü.

**Ne yapmalı?**

- Kolonu yalın bırakın, aralığı değerle verin: `order_date >= DATE '2026-06-01' AND order_date < DATE '2026-07-01'`
- "Son 7 gün" gibi koşullarda `SYSDATE` kullanın.

**Nasıl kontrol edilir?** Sorgunun planına bakın. `PSTART` okunan ilk partition'ı, `PSTOP` son partition'ı gösterir. Baştan sona gidiyorsa pruning yoktur.

Aşağıdaki sorgu, 1. bölümdeki `sales_demo` tablosunda bilerek yanlış yazılmıştır:

```sql
EXPLAIN PLAN FOR
SELECT COUNT(*) FROM sales_demo WHERE TRUNC(sale_date) = DATE '2026-02-01';
SELECT * FROM TABLE(DBMS_XPLAN.DISPLAY(format => 'BASIC PARTITION PREDICATE'));
```

**Görmeniz gereken:** `PSTART` altında `1`, `PSTOP` altında `1048575`. Bu sayı, interval tablolarda "son partition'a kadar" demektir. Yani pruning çalışmıyor.

### 2.2 Lisans

Partitioning, Enterprise Edition'a **ek ücretli bir seçenektir**. Oracle lisansınızı kontrol etmez, özellik lisanssız da çalışır. Ama her kullanım kaydedilir. Bölünmüş bir tablo oluşturmadan önce lisansınızı doğrulayın.

Veritabanında daha önce kullanılmış mı, bakın. Bu sorgu DBA görünümlerini okuma yetkisi ister:

```sql
SELECT name, detected_usages, currently_used, last_usage_date
FROM dba_feature_usage_statistics
WHERE name LIKE 'Partitioning%';
```

---

## 3. Başlamadan önce

Dönüşümden önce altı şeyi kontrol edin. İlk ikisi tasarımla, diğerleri veri ve kapasiteyle ilgilidir.

### 3.1 Primary key'e dokunmanız gerekmez

`id` primary key'i **global index** olarak kalabilir. `id` tek olmaya devam eder ve `id` ile arama yavaşlamaz. Tek bedeli, partition silerken `UPDATE INDEXES` yazmayı unutmamaktır ([8.3](#83-eski-partitionı-silmek)).

Unique bir index'in **local** olmasını isterseniz partition kolonunu içermesi gerekir. Yoksa `ORA-14039` alırsınız.

### 3.2 Başka tablolar bu tabloya bağlı mı?

Gelen foreign key'ler dönüşüme engel değildir (exchange yöntemi hariç). Ama sonrasında dolu bir partition'da `DROP`, `TRUNCATE` ve `EXCHANGE` `ORA-02266` verir. Çözümü [8.4](#84-alt-tablo-varsa)'te.

### 3.3 Boş tarih var mı?

Partition kolonunda `NULL` olamaz. Interval tabloda `ORA-14300` alırsınız. Boş tarihleri dönüşümden önce düzeltin.

### 3.4 Hatalı tarih var mı?

`2206-05-01` gibi bir yazım hatası, interval tabloda sessizce o aya bir partition açar. Önce tablodaki en eski ve en yeni tarihe bakın.

### 3.5 Yer var mı?

Dönüşüm sırasında tablonun eski ve yeni kopyası bir arada durur. Testte 429 MB'lık tablo, en yüksekte yaklaşık 1 GB yer kapladı.

### 3.6 Redo için hazır mısınız?

Dönüşüm, tablonun kendisi kadar ya da daha fazla redo üretir. FRA'da yer olduğundan emin olun. Data Guard kullanıyorsanız standby'ın yetişebildiğini de kontrol edin.

### 3.7 Kontrol sorguları

📍 **SQL\*Plus** · yalnızca okur

İlk sorgu boş ve hatalı tarihleri gösterir. İkincisi tabloya bağlı foreign key'leri, trigger'ları, yetkileri ve tabloyu kullanan nesneleri listeler. Çıktıyı saklayın; dönüşümden sonra bu listeyle kontrol edeceksiniz.

```sql
SELECT COUNT(*) AS row_count, COUNT(*) - COUNT(order_date) AS null_dates,
       MIN(order_date) AS min_date, MAX(order_date) AS max_date
FROM orders;

SELECT 'foreign key from ' || c.owner || '.' || c.table_name AS dependency, c.constraint_name AS name
FROM all_constraints p
JOIN all_constraints c ON c.r_owner = p.owner AND c.r_constraint_name = p.constraint_name
WHERE p.owner = USER AND p.table_name = 'ORDERS' AND p.constraint_type IN ('P', 'U') AND c.constraint_type = 'R'
UNION ALL
SELECT 'trigger', trigger_name FROM user_triggers WHERE table_name = 'ORDERS'
UNION ALL
SELECT 'grant to ' || grantee, privilege FROM user_tab_privs WHERE owner = USER AND table_name = 'ORDERS'
UNION ALL
SELECT 'used by ' || type, name FROM user_dependencies WHERE referenced_owner = USER AND referenced_name = 'ORDERS';
```

**Görmeniz gereken:** `null_dates` **0** olmalıdır. `min_date` ve `max_date` mantıklı tarihler olmalıdır.

---

## 4. Hangi yöntem?

```mermaid
flowchart TD
    A{"Tablonun ikinci bir kopyası için<br/>yer ve redo kapasitesi var mı?"} -- Hayır --> X["EXCHANGE<br/>(bölüm 7)"]
    A -- Evet --> B{"Yazmaları bir süre<br/>durdurabilir misiniz?"}
    B -- Evet --> OFF["Offline MODIFY<br/>(bölüm 5.1)"]
    B -- Hayır --> C{"Geçişten önce yeni tabloyu<br/>incelemek ister misiniz?"}
    C -- Hayır --> ON1["Online 1: MODIFY ... ONLINE<br/>(bölüm 5.2)"]
    C -- Evet --> ON2["Online 2: DBMS_REDEFINITION<br/>(bölüm 6)"]
```

**Kararsızsanız Online 1'i seçin.** Tek komuttur ve tabloya bağlı hiçbir nesne kaybolmaz.

Aynı tablo üzerinde ölçtüklerimiz:

| | Offline: `MODIFY` | Online 1: `MODIFY ... ONLINE` | Online 2: `DBMS_REDEFINITION` | Hızlı geçiş: `EXCHANGE` |
|---|---|---|---|---|
| Uygulama ne kadar bekledi | Yazma **9 sn**, okuma çalıştı | En uzun yazma 1,7 sn | En uzun yazma 1,8 sn | En uzun yazma 0,1 sn |
| Uygulama hatası | Yok | Yok | Yok | Yaklaşık 0,5 sn boyunca **`ORA-00942`** (90 adet) |
| Toplam süre | 9 sn | 20 sn | 29 sn | 3 sn |
| Redo | 440 MB | 628 MB | 445 MB | 79 MB |
| En yüksek yer kullanımı (başlangıç 429 MB) | 917 MB | 1.021 MB | 1.019 MB | 501 MB |
| Eski veri aylara bölünür mü? | Evet | Evet | Evet | **Hayır**, tek partition'da kalır |
| Primary key | `id` kalır | `id` kalır | `id` kalır | `(id, order_date)` olur |
| Trigger, `GRANT`, gelen foreign key | Kalır | Kalır | Kopyalanır | Trigger ve `GRANT` taşınmaz; gelen foreign key varsa **çalışmaz** |
| Vazgeçmek | Yeniden dönüştürmek gerekir | Yeniden dönüştürmek gerekir | Son adıma kadar iptal edilir | İsimler geri değiştirilir |
| Zorluk | Çok kolay | Çok kolay | Orta | Orta |

- **Offline** yarı sürede biter ve daha az redo üretir. Bakım pencereniz varsa iyi seçimdir.
- **Online 2** adım adım ilerler. Son adıma kadar vazgeçebilirsiniz.
- **EXCHANGE** veriyi hiç taşımaz. Çok büyük tablolar içindir. Bedeli, geçmişin tek parça kalması ve geçişte uygulamanın kısa süre hata almasıdır.

Yöntemi önce verinin **bir kopyasında** deneyin.

---

## 5. `ALTER TABLE ... MODIFY`: yerinde dönüşüm

Oracle'da mevcut bir tabloyu tek komutla bölebilirsiniz. İki sürümü vardır; tek fark `ONLINE` kelimesidir.

### 5.1 Offline

📍 **SQL\*Plus** · 🔴 yazmalar işlem bitene kadar bekler (testte 9 sn), okumalar çalışır

```sql
ALTER SESSION SET DDL_LOCK_TIMEOUT = 5;

ALTER TABLE orders MODIFY
  PARTITION BY RANGE (order_date) INTERVAL (NUMTOYMINTERVAL(1, 'MONTH'))
  (PARTITION p_before_2025 VALUES LESS THAN (DATE '2025-01-01'))
  UPDATE INDEXES (orders_customer_ix LOCAL, orders_date_ix LOCAL, orders_pk GLOBAL);
```

### 5.2 Online

📍 **SQL\*Plus** · 🟢 okuma ve yazma çalışmaya devam eder (testte en uzun yazma 1,7 sn)

```sql
ALTER SESSION SET DDL_LOCK_TIMEOUT = 5;

ALTER TABLE orders MODIFY
  PARTITION BY RANGE (order_date) INTERVAL (NUMTOYMINTERVAL(1, 'MONTH'))
  (PARTITION p_before_2025 VALUES LESS THAN (DATE '2025-01-01'))
  ONLINE
  UPDATE INDEXES (orders_customer_ix LOCAL, orders_date_ix LOCAL, orders_pk GLOBAL);
```

### Komutu kendinize uyarlayın

| Parça | Ne anlama geliyor | Dikkat edin |
|---|---|---|
| `DDL_LOCK_TIMEOUT = 5` | Kilit için en fazla 5 sn bekle | Yazmazsanız, kilit o anda alınamadığında komut `ORA-00054` verebilir |
| `INTERVAL (... 'MONTH')` | Her ay için ayrı partition aç | Yalnızca ilk partition'ı siz yazarsınız, kalanını Oracle açar |
| `VALUES LESS THAN (DATE '2025-01-01')` | İlk partition'ın sınırı | **En eski verinizden önceye** koyun; ilk partition boş kalır |
| `UPDATE INDEXES (...)` | Her index'in türü | Hepsini yazın: tarih ve müşteri index'leri `LOCAL`, primary key `GLOBAL` |

Aylık interval'de sınır, ayın 29, 30 ya da 31'i olamaz (`ORA-14767`). Ayın ilk gününü kullanın.

Testte index adları, constraint'ler, trigger, yetkiler ve tabloya gelen foreign key'ler olduğu gibi kaldı.

### Dönüşümden sonra

İstatistikleri toplayın. Oracle, sorguların nasıl çalışacağına bunlara bakarak karar verir:

```sql
EXEC DBMS_STATS.GATHER_TABLE_STATS(USER, 'ORDERS')
```

Sonra [kontrol listesini](#10-dönüşüm-sonrası-kontrol-listesi) uygulayın.

---

## 6. `DBMS_REDEFINITION`: adım adım online

Bu yöntemde yeni tabloyu siz hazırlarsınız. O sırada Oracle, eski tablodaki değişiklikleri kaydeder. Son adımda iki tablonun yerini değiştirir.

| Adım | Ne yapıyoruz | Uygulama |
|---|---|---|
| 1 | Tablo uygun mu? | 🟢 Çalışır |
| 2 | Yeni tabloyu oluştur, ilk kopyayı al | 🟢 Çalışır |
| 3 | Local index'leri ekle | 🟢 Çalışır |
| 4 | Primary key, trigger ve yetkileri kopyala | 🟢 Çalışır |
| 5 | Eşitle ve kontrol et | 🟢 Çalışır |
| 6 | Tabloların yerini değiştir | 🟡 Kısa bekler |

Yük altında en uzun yazma 1,8 sn sürdü. Adım 6'ya kadar istediğiniz an [vazgeçebilirsiniz](#vazgeçmek-isterseniz).

### Adım 1 — Tablo uygun mu?

Bu yöntem, tablonun sahibine ek yetki verilmesini ister. Testteki kullanıcıda `EXECUTE ON DBMS_REDEFINITION`, `CREATE TABLE`, `CREATE MATERIALIZED VIEW` ve `CREATE TRIGGER` yetkileri vardı. Eksikse DBA'dan isteyin.

📍 **SQL\*Plus**

```sql
EXEC DBMS_REDEFINITION.CAN_REDEF_TABLE(USER, 'ORDERS', DBMS_REDEFINITION.CONS_USE_PK)
```

**Görmeniz gereken:** hata yoksa tablo uygundur.

### Adım 2 — Yeni tablo ve ilk kopya

📍 **SQL\*Plus**

Kolonlara `NOT NULL` yazmayın. 4. adım onları da kopyalar.

```sql
CREATE TABLE orders_new (
  id          NUMBER(12) DEFAULT orders_seq.NEXTVAL,
  customer_id NUMBER(10),
  order_date  DATE,
  status      VARCHAR2(10),
  amount      NUMBER(12,2),
  note        VARCHAR2(100)
)
PARTITION BY RANGE (order_date) INTERVAL (NUMTOYMINTERVAL(1, 'MONTH'))
(PARTITION p_before_2025 VALUES LESS THAN (DATE '2025-01-01'));

EXEC DBMS_REDEFINITION.START_REDEF_TABLE(USER, 'ORDERS', 'ORDERS_NEW')
```

### Adım 3 — Local index'ler

📍 **SQL\*Plus**

Index'leri kendiniz oluşturun, sonra eskileriyle eşleştirin. Eşleştirme sayesinde geçişte index adları da değişir ve yeni tablo eski adları alır.

```sql
CREATE INDEX orders_new_customer_ix ON orders_new (customer_id) LOCAL;
CREATE INDEX orders_new_date_ix ON orders_new (order_date) LOCAL;

BEGIN
  DBMS_REDEFINITION.REGISTER_DEPENDENT_OBJECT(USER, 'ORDERS', 'ORDERS_NEW',
    DBMS_REDEFINITION.CONS_INDEX, USER, 'ORDERS_CUSTOMER_IX', 'ORDERS_NEW_CUSTOMER_IX');
  DBMS_REDEFINITION.REGISTER_DEPENDENT_OBJECT(USER, 'ORDERS', 'ORDERS_NEW',
    DBMS_REDEFINITION.CONS_INDEX, USER, 'ORDERS_DATE_IX', 'ORDERS_NEW_DATE_IX');
END;
/
```

### Adım 4 — Geri kalan her şey

📍 **SQL\*Plus**

Oracle; primary key, constraint, trigger ve yetkileri kopyalar.

```sql
SET SERVEROUTPUT ON
DECLARE
  n PLS_INTEGER;
BEGIN
  DBMS_REDEFINITION.COPY_TABLE_DEPENDENTS(USER, 'ORDERS', 'ORDERS_NEW',
    copy_indexes => DBMS_REDEFINITION.CONS_ORIG_PARAMS, copy_triggers => TRUE, copy_constraints => TRUE,
    copy_privileges => TRUE, ignore_errors => FALSE, num_errors => n);
  DBMS_OUTPUT.PUT_LINE('errors: ' || n);
END;
/
```

**Görmeniz gereken:** `errors: 0`. Sıfır değilse sebebini `DBA_REDEFINITION_ERRORS` görünümünde bulursunuz.

### Adım 5 — Eşitleyin ve kontrol edin

📍 **SQL\*Plus**

```sql
EXEC DBMS_REDEFINITION.SYNC_INTERIM_TABLE(USER, 'ORDERS', 'ORDERS_NEW')
EXEC DBMS_STATS.GATHER_TABLE_STATS(USER, 'ORDERS_NEW')
SELECT (SELECT COUNT(*) FROM orders) AS old_rows, (SELECT COUNT(*) FROM orders_new) AS new_rows FROM dual;
```

Bu noktada `orders_new` tablosunu rahatça inceleyebilirsiniz. Uygulama hâlâ eski tabloyu kullanır.

Uygulama yazmaya devam ettiği için iki satır sayısı biraz farklı olabilir. Son adım kalan farkı kapatır.

### Vazgeçmek isterseniz

📍 **SQL\*Plus** · yalnızca adım 6'dan önce

```sql
EXEC DBMS_REDEFINITION.ABORT_REDEF_TABLE(USER, 'ORDERS', 'ORDERS_NEW')
DROP TABLE orders_new CASCADE CONSTRAINTS PURGE;
```

### Adım 6 — Geçiş

📍 **SQL\*Plus** · testte 1,3 sn

```sql
EXEC DBMS_REDEFINITION.FINISH_REDEF_TABLE(USER, 'ORDERS', 'ORDERS_NEW')
```

Artık `ORDERS` bölünmüş tablodur. Eski tablo `ORDERS_NEW` adıyla durur ve **güncellenmez**. İsimler yer değiştirdiği için bu ilk bakışta şaşırtıcı olabilir.

Tabloyu kullanan view ve trigger'lar `INVALID` görünebilir. Endişelenmeyin, Oracle ilk kullanımda kendisi derler. Beklemek istemezseniz: `EXEC DBMS_UTILITY.COMPILE_SCHEMA(USER, FALSE)`

### Temizlik

📍 **SQL\*Plus**

Birkaç gün sonra eski tabloyu silin. Tabloya gelen foreign key varsa Oracle onun kapalı bir kopyasını da oluşturmuştur; `CASCADE CONSTRAINTS` bu yüzden gerekir.

```sql
DROP TABLE orders_new CASCADE CONSTRAINTS PURGE;
```

---

## 7. `EXCHANGE`: veriyi taşımadan geçiş

Boş bir partition'lı tablo hazırlarız. Sonra mevcut tabloyu, onun **tek partition'ı** haline getiririz. Satırlar kopyalanmaz, yalnızca iki tablo yer değiştirir. Bu yüzden tablo ne kadar büyük olursa olsun az yer ve az redo kullanır.

**Önce bu kısıtların sizin için sorun olmadığından emin olun:**

| Kısıt | Ne demek |
|---|---|
| Geçmiş tek partition'da kalır | Tamamı eskiyene kadar silemezsiniz. İsterseniz sonradan `SPLIT` ile bölün |
| Primary key `(id, order_date)` olur | Veritabanı `id`'nin tek başına tekrarını engellemez |
| Tabloya gelen foreign key olamaz | Varsa bu yöntem çalışmaz (`ORA-02273`, `ORA-02266`) |
| Trigger ve yetkiler taşınmaz | Yeni tabloya kendiniz ekleyin |

### Adım 1 — Hazırlık

📍 **SQL\*Plus** · 🟢 uygulama çalışmaya devam eder

Önce bir **sınır tarihi** seçin. En yeni verinizden sonraki ayın başı olmalıdır; burada `2027-01-01`. O tarihe kadar gelen satırlar da geçmiş partition'ına gider.

```sql
CREATE UNIQUE INDEX orders_id_date_ux ON orders (id, order_date) ONLINE;

CREATE TABLE orders_part (
  id          NUMBER(12) DEFAULT orders_seq.NEXTVAL NOT NULL,
  customer_id NUMBER(10) NOT NULL,
  order_date  DATE NOT NULL,
  status      VARCHAR2(10) NOT NULL,
  amount      NUMBER(12,2) NOT NULL,
  note        VARCHAR2(100)
)
PARTITION BY RANGE (order_date) INTERVAL (NUMTOYMINTERVAL(1, 'MONTH'))
(PARTITION p_history VALUES LESS THAN (DATE '2027-01-01'));

CREATE UNIQUE INDEX orders_part_id_date_ux ON orders_part (id, order_date) LOCAL;
CREATE INDEX orders_part_customer_ix ON orders_part (customer_id) LOCAL;
CREATE INDEX orders_part_date_ix ON orders_part (order_date) LOCAL;
ALTER TABLE orders_part ADD CONSTRAINT orders_part_pk PRIMARY KEY (id, order_date) USING INDEX orders_part_id_date_ux;
ALTER TABLE orders_part ADD CONSTRAINT orders_part_customers_fk FOREIGN KEY (customer_id) REFERENCES customers;

ALTER TABLE orders ADD CONSTRAINT orders_date_ck CHECK (order_date < DATE '2027-01-01') ENABLE NOVALIDATE;
ALTER TABLE orders MODIFY CONSTRAINT orders_date_ck VALIDATE;
```

Bu blok üç şey hazırlar: yeni primary key'in index'i, aynı kolon ve index'lere sahip boş bir partition'lı tablo ve eski tabloda bir `CHECK` kuralı.

> ⚠️ **`CHECK` kuralını atlamayın.** Bütün satırların sınırın altında olduğunu garanti eder. 2. adımdaki `WITHOUT VALIDATION` satırları tek tek kontrol etmez; tek güvenceniz bu kuraldır.

### Adım 2 — Geçiş

📍 **SQL\*Plus** · 🔴 uygulama yaklaşık 0,5 sn `ORA-00942` (tablo yok) hatası alır

Uygulamanız hata alınca yeniden denemiyorsa kısa süre durdurun. Sonra komutları **tek bir script olarak** çalıştırın:

```sql
WHENEVER SQLERROR EXIT FAILURE
ALTER SESSION SET DDL_LOCK_TIMEOUT = 5;
ALTER TABLE orders RENAME TO orders_hist;
ALTER TABLE orders_hist DROP CONSTRAINT orders_pk DROP INDEX;
ALTER TABLE orders_hist ADD CONSTRAINT orders_hist_pk PRIMARY KEY (id, order_date) USING INDEX orders_id_date_ux;
ALTER TABLE orders_hist DROP CONSTRAINT orders_date_ck;
ALTER TABLE orders_part EXCHANGE PARTITION p_history WITH TABLE orders_hist INCLUDING INDEXES WITHOUT VALIDATION;
ALTER TABLE orders_part RENAME TO orders;
```

**İlk satır önemlidir.** Bir adım hata verirse script'i durdurur. Durmazsa boş tablo `ORDERS` adını alabilir.

**Script yarıda kalırsa** ve exchange henüz yapılmadıysa şu komut uygulamayı geri açar: `ALTER TABLE orders_hist RENAME TO orders;` Sonra primary key'in yerinde olduğunu kontrol edin.

### Geri dönüş

📍 **SQL\*Plus** · yalnızca sınırdan sonraki bir tarihe satır gelmediyse

```sql
ALTER TABLE orders RENAME TO orders_part;
ALTER TABLE orders_part EXCHANGE PARTITION p_history WITH TABLE orders_hist INCLUDING INDEXES WITHOUT VALIDATION;
ALTER TABLE orders_hist RENAME TO orders;
```

---

## 8. Günlük bakım

Interval kullanıyorsanız yeni partition'ları Oracle açar. Size kalan düzenli iş, **eski partition'ları silmektir**.

### 8.1 Hangi komut kimi bekletir?

Bir oturumda Ekim partition'ında bir satırı güncelleyip transaction'ı 4 saniye açık tuttuk. O sırada bakım komutunu, ardından başka oturumlardan `INSERT` ve `SELECT` çalıştırdık:

| Komut | Komut bekledi mi? | Uygulama bekledi mi? |
|---|---|---|
| **Başka** partition'da `DROP`, `TRUNCATE`, `EXCHANGE`, `MOVE` | Hayır | Hayır |
| Aynı partition'da `MOVE` | Evet | O partition'a `INSERT` **4 sn** bekledi |
| Aynı partition'da `MOVE ... ONLINE` | Evet | Hayır |
| Aynı partition'da `SPLIT ... ONLINE` | Evet | Hayır |
| `CREATE INDEX ... LOCAL` | Evet | **Bütün** partition'lara `INSERT` 4 sn bekledi |
| `CREATE INDEX ... LOCAL ONLINE` | Evet | Hayır |

`SELECT` hiçbirinde beklemedi.

**Akılda tutmanız gereken iki kural:**

1. Komutun `ONLINE` seçeneği varsa kullanın. Uygulamayı bekletmez.
2. Bakımdan önce `ALTER SESSION SET DDL_LOCK_TIMEOUT = 5;` yazın. Varsayılan değer 0'dır: kilit o anda alınamazsa komut hiç beklemeden `ORA-00054` verir.

### 8.2 Yeni partition eklemek

Önce tablonuzun hangi durumda olduğuna bakın:

| Tablo | Ne yapmalı |
|---|---|
| Interval | **Hiçbir şey.** Oracle kendisi açar. `ADD PARTITION` zaten hata verir (`ORA-14760`) |
| Interval değil | Interval'e geçirin (aşağıda) |
| Interval'e geçemiyor | Partition'ları önceden siz ekleyin (aşağıda) |

**Interval'e geçirmek.** Veri taşınmaz, bundan sonraki partition'lar kendiliğinden oluşur:

```sql
CREATE TABLE logs_demo (id NUMBER, log_date DATE NOT NULL)
PARTITION BY RANGE (log_date)
(PARTITION p202611 VALUES LESS THAN (DATE '2026-12-01'),
 PARTITION p202612 VALUES LESS THAN (DATE '2027-01-01'));

ALTER TABLE logs_demo SET INTERVAL (NUMTOYMINTERVAL(1, 'MONTH'));
```

Tabloda `MAXVALUE` partition'ı varsa `SET INTERVAL` hata verir (`ORA-14759`). O partition boşsa önce onu silin.

**Partition'ları önceden eklemek.** [create_future_partitions.sql](create_future_partitions.sql) gereken komutları üretir. Kendisi hiçbir şeyi değiştirmez. `MAXVALUE` partition'ı yoksa `ADD`, varsa `SPLIT` komutu yazar. `SPLIT` örneği:

```sql
CREATE TABLE audit_demo (id NUMBER, audit_date DATE NOT NULL)
PARTITION BY RANGE (audit_date)
(PARTITION p202612 VALUES LESS THAN (DATE '2027-01-01'),
 PARTITION pmax VALUES LESS THAN (MAXVALUE));

ALTER TABLE audit_demo SPLIT PARTITION pmax AT (DATE '2027-02-01')
  INTO (PARTITION p202701, PARTITION pmax) ONLINE;
```

> ⚠️ **Partition'lar biterse ne olur?** `MAXVALUE` olmayan tabloda `INSERT`'ler `ORA-14400` hatası alır. `MAXVALUE` olan tabloda hata görmezsiniz, satırlar sessizce o partition'da birikir.

### 8.3 Eski partition'ı silmek

```sql
ALTER SESSION SET DDL_LOCK_TIMEOUT = 5;
ALTER TABLE orders DROP PARTITION FOR (DATE '2025-01-15') UPDATE INDEXES;
```

> ⚠️ **`UPDATE INDEXES` yazmayı unutmayın.** Yazmazsanız global index `UNUSABLE` olur ve sonraki `INSERT`'ler `ORA-01502` alır. Olduysa düzeltmek için: `ALTER INDEX orders_pk REBUILD ONLINE;`

**Komut neden bu kadar hızlı?** Global index'teki eski kayıtlar o anda silinmez. Index `VALID` kalır ve çalışır, ama `ORPHANED_ENTRIES = YES` görünür. Oracle'ın gece işi (`PMO_DEFERRED_GIDX_MAINT_JOB`) bu kayıtları temizler. Geceyi beklemek istemezseniz:

```sql
EXEC DBMS_PART.CLEANUP_GIDX(USER, 'ORDERS')
SELECT index_name, status, orphaned_entries FROM user_indexes WHERE table_name = 'ORDERS' AND partitioned = 'NO';
```

**Takılırsanız:**

- `ORA-20000: No global index segments were cleaned`: temizlenecek kayıt yoktur, sorun değildir.
- `ORA-14083`: tabloda tek partition kalmıştır, o silinemez.

**Silmek yerine arşivlemek istiyorsanız** partition'ı `EXCHANGE` ile ayrı bir tabloya çıkarın. `FOR EXCHANGE`, kolonları birebir aynı olan boş bir tablo oluşturur. Index'leri ve foreign key'i siz eklersiniz:

```sql
CREATE TABLE orders_202502 FOR EXCHANGE WITH TABLE orders;
CREATE INDEX orders_202502_customer_ix ON orders_202502 (customer_id);
CREATE INDEX orders_202502_date_ix ON orders_202502 (order_date);
ALTER TABLE orders_202502 ADD CONSTRAINT orders_202502_customers_fk FOREIGN KEY (customer_id) REFERENCES customers;

ALTER TABLE orders EXCHANGE PARTITION FOR (DATE '2025-02-15') WITH TABLE orders_202502
  INCLUDING INDEXES WITHOUT VALIDATION UPDATE INDEXES;
```

129.000 satırlık partition testte 0,2–0,3 sn'de çıktı. Tabloda yerine boş bir partition kalır; isterseniz `DROP` edin.

### 8.4 Alt tablo varsa

`ORDER_ITEMS` tablosunun `ORDERS`'a foreign key ile bağlı olduğunu düşünün. Bu durumda dolu bir partition silinemez ve `EXCHANGE` edilemez (`ORA-02266`). Alt satırları önceden silmiş olsanız bile sonuç değişmez. Foreign key'i kısa süre kapatmanız gerekir:

```sql
DELETE FROM order_items WHERE order_id IN (SELECT id FROM orders PARTITION FOR (DATE '2025-03-15'));
COMMIT;
ALTER TABLE order_items DISABLE CONSTRAINT order_items_fk;
ALTER TABLE orders DROP PARTITION FOR (DATE '2025-03-15') UPDATE INDEXES;
ALTER TABLE order_items ENABLE NOVALIDATE CONSTRAINT order_items_fk;
ALTER TABLE order_items MODIFY CONSTRAINT order_items_fk VALIDATE;
```

Blok önce alt satırları siler, foreign key'i kapatır, partition'ı siler ve foreign key'i geri açar. Son satır bütün verinin kurala uyduğunu yeniden doğrular.

> ⚠️ Foreign key kapalıyken veritabanı hatalı alt satırları engellemez. Bunu sakin bir saatte yapın. Son satır hata verirse arada böyle bir satır girmiştir.

**Yeni tablo tasarlıyorsanız** daha iyi bir yol vardır: **reference partitioning**. Alt tablo, üst tablonun partition'larını izler. Üst partition silinince alt satırlar da gider:

```sql
CREATE TABLE invoices_demo (id NUMBER CONSTRAINT invoices_demo_pk PRIMARY KEY, invoice_date DATE NOT NULL)
PARTITION BY RANGE (invoice_date) INTERVAL (NUMTOYMINTERVAL(1, 'MONTH'))
(PARTITION p1 VALUES LESS THAN (DATE '2026-01-01'));

CREATE TABLE invoice_lines_demo (invoice_id NUMBER NOT NULL, line_no NUMBER,
  CONSTRAINT invoice_lines_demo_fk FOREIGN KEY (invoice_id) REFERENCES invoices_demo (id))
PARTITION BY REFERENCE (invoice_lines_demo_fk);

INSERT INTO invoices_demo VALUES (1, DATE '2026-03-03');
INSERT INTO invoice_lines_demo VALUES (1, 1);
COMMIT;

ALTER TABLE invoices_demo DROP PARTITION FOR (DATE '2026-03-03') UPDATE INDEXES;
SELECT COUNT(*) AS remaining_lines FROM invoice_lines_demo;
```

**Görmeniz gereken:** `remaining_lines` **0**. Üst partition ile birlikte alt satır da silindi.

### 8.5 Toplu veri yüklemek

`EXCHANGE` ters yönde de çalışır: veriyi ayrı bir tabloya yükler, hazır olunca tek komutla asıl tabloya eklersiniz. Örnek, yukarıda arşivlenen Şubat verisini geri ekler:

```sql
ALTER TABLE orders_202502 ADD CONSTRAINT orders_202502_pk PRIMARY KEY (id) DISABLE VALIDATE;

ALTER TABLE orders EXCHANGE PARTITION FOR (DATE '2025-02-15') WITH TABLE orders_202502
  INCLUDING INDEXES WITH VALIDATION UPDATE INDEXES;
```

Testte 129.000 satır 0,1–0,25 sn'de eklendi ve yaklaşık 16 MB redo üretti.

**Dikkat edin:**

- **`DISABLE VALIDATE` primary key şarttır**, çünkü asıl tablonun primary key'i global'dir. Constraint hiç yoksa `ORA-14130`, normal bir primary key varsa `ORA-14098` alırsınız.
- **Bu constraint'i veriyi yükledikten sonra ekleyin.** Constraint varken tabloya yazılamaz (`ORA-25128`).
- **`WITH VALIDATION` kullanın.** Yanlış aya ait satırları `ORA-14099` ile reddeder. Testte `WITHOUT VALIDATION` ile Mart verisini Eylül partition'ına ekledik: hata çıkmadı, ama tarihe göre sorgu bu satırları bulamadı.
- **Tabloya gelen foreign key varsa** önce [8.4](#84-alt-tablo-varsa)'teki gibi kapatın (`ORA-02266`).

### 8.6 Taşıma, sıkıştırma ve istatistik

**Sıkıştırma** için en uygun yer, artık değişmeyen eski aylardır:

```sql
ALTER TABLE orders MOVE PARTITION FOR (DATE '2025-06-15') ROW STORE COMPRESS BASIC ONLINE;
```

- `ONLINE` index'leri de günceller ve yazmaları durdurmaz, ama yavaştır. Bir partition 11 sn sürdü; `ONLINE` olmadan 1,5 sn.
- Kazanç veriye bağlıdır. Testte bloklar yalnızca %14 azaldı. Yer kazanma yöntemlerinin karşılaştırması ve lisansları: [space_reclaim_runbook.md](../space/space_reclaim_runbook.md).

**İstatistikte** `INCREMENTAL` ayarı, yalnızca değişen partition'ları okur. Testte bir partition değiştikten sonra toplama 7,1 sn yerine 1,4 sn sürdü:

```sql
EXEC DBMS_STATS.SET_TABLE_PREFS(USER, 'ORDERS', 'INCREMENTAL', 'TRUE')
EXEC DBMS_STATS.GATHER_TABLE_STATS(USER, 'ORDERS')
```

### 8.7 Kontrol scriptleri

| Script | Ne gösterir |
|---|---|
| [partition_candidates.sql](partition_candidates.sql) | Partition'lanabilecek büyük tablolar: tarih kolonları, primary key, gelen foreign key'ler |
| [partition_overview.sql](partition_overview.sql) | Partition'lı tablolar ve bir tablonun her partition'ının sınırı, satır sayısı, boyutu |
| [partition_problems.sql](partition_problems.sql) | Biten partition'lar, dolu `MAXVALUE`, `UNUSABLE` index'ler, uzak gelecekteki partition'lar |
| [create_future_partitions.sql](create_future_partitions.sql) | Gelecek partition'ların komutları |

[partition_problems.sql](partition_problems.sql)'i her gün çalıştırın. Nasıl çalıştırılacağı [README](README.md)'de.

---

## 9. Sık görülen hatalar

Aldığınız `ORA` numarasını sol sütunda bulun:

| Hata | Sebep ve çözüm |
|---|---|
| `ORA-14400` inserted partition key does not map to any partition | O tarih için partition yok. [8.2](#82-yeni-partition-eklemek) |
| `ORA-14300` partitioning key maps to a partition outside maximum permitted number of partitions | Interval tabloda partition kolonu `NULL` |
| `ORA-14402` updating partition key column would cause a partition change | Tarih güncellenince satır başka partition'a geçmeli: `ALTER TABLE ... ENABLE ROW MOVEMENT` |
| `ORA-14039` partitioning columns must form a subset of key columns of a UNIQUE index | Local unique index partition kolonunu içermiyor. [3](#3-başlamadan-önce) |
| `ORA-01502` index or partition of such index is in unusable state | `UPDATE INDEXES` unutulmuş. [8.3](#83-eski-partitionı-silmek) |
| `ORA-14074` partition bound must collate higher than that of the last partition | Son sınırdan önceye ya da `MAXVALUE` varken `ADD PARTITION`; `SPLIT` kullanın |
| `ORA-14760` ADD PARTITION is not permitted on Interval partitioned objects | Gerek yok; partition kendiliğinden oluşur |
| `ORA-14759` SET INTERVAL is not legal on this table | `MAXVALUE` partition'ı var. [8.2](#82-yeni-partition-eklemek) |
| `ORA-14767` Cannot specify this interval with existing high bounds | Aylık interval'de sınır 29, 30 ya da 31. gün |
| `ORA-14083` cannot drop the only partition of a partitioned table | Tabloda tek partition var; `TRUNCATE PARTITION` kullanın |
| `ORA-02266` unique/primary keys in table referenced by enabled foreign keys | [8.4](#84-alt-tablo-varsa) |
| `ORA-14098` / `ORA-14130` mismatch in ALTER TABLE EXCHANGE PARTITION | İki tablonun index ya da constraint'leri farklı. [8.5](#85-toplu-veri-yüklemek) |
| `ORA-14099` all rows in table do not qualify for specified partition | Tabloda başka aya ait satır var |
| `ORA-00054` resource busy | Partition'da açık transaction var, komut hiçbir şeyi değiştirmedi. `DDL_LOCK_TIMEOUT` verip tekrar deneyin |

---

## 10. Dönüşüm sonrası kontrol listesi

**Hemen kontrol edin:**

- [ ] Satır sayısı öncekiyle aynı mı?
- [ ] `UNUSABLE` index var mı? [partition_problems.sql](partition_problems.sql) gösterir
- [ ] Yeni satır doğru partition'a gidiyor mu? Bugünün tarihini yazın: `SELECT COUNT(*) FROM orders PARTITION FOR (DATE '2026-12-22');`
- [ ] Exchange kullandıysanız trigger'lar ve yetkiler yeni tabloda mı? ([3.7](#37-kontrol-sorguları)'deki listeyle karşılaştırın)
- [ ] İstatistikler toplandı mı?
- [ ] En sık çalışan sorguların planında `PSTART` / `PSTOP` beklediğiniz gibi mi? ([2.1](#21-pruning-neden-çalışmıyor))
- [ ] Data Guard standby'ı yetişti mi, FRA doluluğu normale döndü mü?

**Sonrası için kurun:**

- [ ] Eski partition'ları silen iş (komutunda `UPDATE INDEXES` olmalı)
- [ ] Günlük [partition_problems.sql](partition_problems.sql) kontrolü
- [ ] Redefinition kullandıysanız eski tablonun silineceği tarih
