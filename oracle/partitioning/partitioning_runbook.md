# Oracle partitioning: büyük tabloyu offline ve online bölmek

Partitioning nedir, ne zaman işe yarar, çalışan büyük bir tablo kesintili ya da kesintisiz nasıl partition'lı hale getirilir ve sonrasında nasıl yönetilir.

Bütün rakamlar Oracle 19c Enterprise Edition (19.31, CDB + PDB, Data Guard primary) üzerinde ölçüldü. Buradaki SQL blokları da aynı ortamda, küçük bir kopyayla çalıştırıldı.

- **Test tablosu:** `ORDERS`, 3 milyon satır, iki yıllık veri, index'leriyle 429 MB. Primary key `id`.
- **Yük:** dönüşüm sırasında tabloya saniyede yaklaşık 100 okuma ve 100 yazma (`INSERT`, `UPDATE`, `DELETE`) gönderildi. `FORCE LOGGING` açık.
- Süreler 2 vCPU'lu bir sanal makineye ait. Kendi sunucunuzda mutlak değerler değişir; yöntemler arasındaki fark yol gösterir.

**Nereden başlamalı?**

| İhtiyacınız | Bölüm |
|---|---|
| Partitioning'i hiç bilmiyorum | [1](#1-partitioning-nedir), [2](#2-ne-zaman-işe-yarar) |
| Mevcut tabloyu böleceğim | [3](#3-başlamadan-önce), sonra [4](#4-hangi-yöntem) |
| Tablo zaten partition'lı, bakımını yapacağım | [8](#8-günlük-bakım) |
| Bir hata aldım | [9](#9-sık-görülen-hatalar) |

---

## 1. Partitioning nedir?

Bütün faturaları tek bir dev klasöre koymak yerine her ay için ayrı klasör açmak gibidir. Uygulama yine tek bir `ORDERS` tablosu görür; Oracle satırı doğru klasöre kendisi koyar.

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

İkinci satır için partition yoktu; Oracle Şubat partition'ını `INSERT` sırasında kendisi oluşturdu. Buna **interval partitioning** denir.

- **Sınır değeri üstteki partition'a aittir.** `VALUES LESS THAN (DATE '2026-02-01')` 1 Şubat'ı içermez.
- **Otomatik oluşan partition'ların adı `SYS_P123` gibidir.** Adı bilmeniz gerekmez: `PARTITION FOR (DATE '2026-02-15')` o tarihi içeren partition'ı bulur.
- **Local index**, tabloyla aynı şekilde bölünür: her partition'ın kendi index parçası olur.
- **Global index** bütün tabloyu tek parça olarak kapsar.
- **Partition pruning:** sorguda partition kolonu uygun şekilde varsa Oracle ilgisiz partition'lara bakmaz ([2.1](#21-pruning-neden-çalışmıyor)).

| Tür | Ne zaman |
|---|---|
| `RANGE` + `INTERVAL` | Tarihe göre büyüyen tablolar. Bu dokümanın konusu |
| `LIST` | Sabit değerler: ülke, şube. `AUTOMATIC` ile yeni değere yeni partition açılır |
| `HASH` | Doğal bir aralık yoksa satırları eşit dağıtmak için |
| `REFERENCE` | Alt tabloyu üst tabloyla aynı şekilde bölmek için ([8.4](#84-alt-tablo-varsa)) |

---

## 2. Ne zaman işe yarar?

**Asıl kazanç eski veriyi silmektir.** Bir aylık veri (yaklaşık 129.000 satır) silindi:

| | Süre | Redo |
|---|---|---|
| Normal tabloda `DELETE` | 1.356 ms | 76 MB |
| `DROP PARTITION ... UPDATE INDEXES` | 23 ms | 0,04 MB |
| Global index'in sonradan temizlenmesi ([8.3](#83-eski-partitionı-silmek)) | 471 ms | 30 MB |

**Sorgular otomatik hızlanmaz.** Aynı veri, tek tablo ve aylık partition'lar:

| Sorgu | Tek tablo | Partition'lı |
|---|---|---|
| Müşterinin son 30 gündeki siparişleri | 0,41 ms | **0,21 ms** |
| Bir ayın toplamı | 13,4 ms | **5,6 ms** |
| `WHERE id = ...` (global primary key) | 0,23 ms | 0,21 ms |
| Müşterinin bütün siparişleri, tarih yok | 0,35 ms | 0,40 ms |
| Bütün tabloyu toplama | 162 ms | 168 ms |

| Partition'layın | Partition'lamayın |
|---|---|
| Belli bir yaştan eski veriyi düzenli siliyor ya da arşivliyorsanız | Tek beklentiniz "sorgular hızlansın" ise; önce index'lere bakın |
| Bakımı (taşıma, sıkıştırma, istatistik) parça parça yapmak istiyorsanız | Sorguların çoğu partition kolonunu içermiyorsa |
| Toplu yüklenen veriyi tabloya anında eklemek istiyorsanız | Tablo küçükse |

### 2.1 Pruning neden çalışmıyor?

Sorgu doğru sonuç verir ama bütün partition'lara bakar; hata ya da uyarı görünmez. İki sık sebebi vardır: kolona fonksiyon uygulamak ve `DATE` kolonunu `TIMESTAMP` bir ifadeyle karşılaştırmak.

Aynı sorguların okuduğu partition sayısı (25 partition, istenen veri bir partition'da):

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

`SYSTIMESTAMP` ile yazılan "son 7 gün" sorgusu 327 ms, `SYSDATE` ile yazılanı 2,9 ms sürdü.

**Ne yapmalı:**
- Kolonu yalın bırakın, aralığı değerle verin: `order_date >= DATE '2026-06-01' AND order_date < DATE '2026-07-01'`.
- "Son 7 gün" için `SYSDATE` kullanın.
- Planda `PSTART` ve `PSTOP` kolonlarına bakın. İlk partition'dan sonuncuya kadar gidiyorsa pruning yoktur. Interval tabloda son partition yerine `1048575` yazar; aşağıdaki sorguda `1` ve `1048575` görürsünüz:

```sql
EXPLAIN PLAN FOR
SELECT COUNT(*) FROM sales_demo WHERE TRUNC(sale_date) = DATE '2026-02-01';
SELECT * FROM TABLE(DBMS_XPLAN.DISPLAY(format => 'BASIC PARTITION PREDICATE'));
```

### 2.2 Lisans

Partitioning, Enterprise Edition'a **ek ücretli bir seçenektir**. Özellik lisanssız da çalışır, sizi uyarmaz. Partition'lı tablo oluşturmadan önce lisansınızı doğrulayın. Kullanım `DBA_FEATURE_USAGE_STATISTICS`'e kaydedilir:

```sql
SELECT name, detected_usages, currently_used, last_usage_date
FROM dba_feature_usage_statistics
WHERE name LIKE 'Partitioning%';
```

---

## 3. Başlamadan önce

1. **Primary key değişmek zorunda değil.** `id` primary key'i global index olarak kalabilir; `id`'nin tekilliği korunur ve `id` ile arama yavaşlamaz. Bedeli: partition silerken `UPDATE INDEXES` yazmayı unutmamak ([8.3](#83-eski-partitionı-silmek)). Unique bir index'in **local** olması için partition kolonunu içermesi gerekir (`ORA-14039`).
2. **Bu tabloya foreign key veren tablolar.** Dönüşüme engel değildir (exchange yöntemi hariç), ama sonrasında dolu bir partition'da `DROP`, `TRUNCATE` ve `EXCHANGE` `ORA-02266` verir. Çözüm: [8.4](#84-alt-tablo-varsa).
3. **Partition kolonunda `NULL` olamaz.** Interval tabloda `ORA-14300` alırsınız. Dönüşümden önce kontrol edin.
4. **Hatalı tarihler.** `2206-05-01` gibi bir yazım hatası interval tabloda sessizce o aya bir partition açar. Önce en eski ve en yeni tarihe bakın.
5. **Yer.** Dönüşüm sırasında eski ve yeni kopya bir arada durur; 429 MB'lık tablo en yüksekte yaklaşık 1 GB'a çıktı.
6. **Redo.** Dönüşüm, tablonun kendisi kadar ya da fazlası redo üretir. FRA'da yer olduğundan ve Data Guard standby'ının yetiştiğinden emin olun.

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

---

## 4. Hangi yöntem?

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

- **Çoğu durumda Online 1.** Tek komut, hiçbir bağımlı nesne kaybolmaz.
- **Bakım pencereniz varsa:** offline `MODIFY`. Yarı sürede biter, daha az redo üretir.
- **Dönüşümü adım adım kontrol etmek, son adımdan önce yeni tabloyu incelemek istiyorsanız:** Online 2.
- **Tablo çok büyükse, yeniden yazacak yer ya da redo kapasitesi yoksa:** exchange. Geçmiş tek parça kalır, yeni aylar ayrı partition'lara gider.

Yöntemi önce verinin bir kopyasında deneyin. Örneklerdeki tablo, kolon ve tarihleri kendinizinkilerle değiştirin.

---

## 5. `ALTER TABLE ... MODIFY`: yerinde dönüşüm

### 5.1 Offline

Okumalar çalışır, yazmalar işlem boyunca bekler.

```sql
ALTER SESSION SET DDL_LOCK_TIMEOUT = 5;

ALTER TABLE orders MODIFY
  PARTITION BY RANGE (order_date) INTERVAL (NUMTOYMINTERVAL(1, 'MONTH'))
  (PARTITION p_before_2025 VALUES LESS THAN (DATE '2025-01-01'))
  UPDATE INDEXES (orders_customer_ix LOCAL, orders_date_ix LOCAL, orders_pk GLOBAL);
```

### 5.2 Online

Tek fark `ONLINE` kelimesidir. Yazmalar işlem sırasında da çalışır.

```sql
ALTER SESSION SET DDL_LOCK_TIMEOUT = 5;

ALTER TABLE orders MODIFY
  PARTITION BY RANGE (order_date) INTERVAL (NUMTOYMINTERVAL(1, 'MONTH'))
  (PARTITION p_before_2025 VALUES LESS THAN (DATE '2025-01-01'))
  ONLINE
  UPDATE INDEXES (orders_customer_ix LOCAL, orders_date_ix LOCAL, orders_pk GLOBAL);
```

İkisi için de:

- İlk partition'ın sınırını **en eski verinizden önceye** koyun. Kalan aylar kendiliğinden oluşur; ilk partition boş kalır.
- `UPDATE INDEXES` listesinde her index'in türünü açıkça yazın: tarih ve müşteri index'leri `LOCAL`, primary key `GLOBAL`.
- Aylık interval'de sınır ayın 29, 30 ya da 31'i olamaz (`ORA-14767`). Ayın ilk gününü kullanın.
- Index adları, constraint'ler, trigger, `GRANT` ve tabloya gelen foreign key'ler testte olduğu gibi kaldı.

Dönüşümden sonra istatistik toplayın:

```sql
EXEC DBMS_STATS.GATHER_TABLE_STATS(USER, 'ORDERS')
```

---

## 6. `DBMS_REDEFINITION`: adım adım online

Oracle, siz yeni tabloyu hazırlarken eski tablodaki değişiklikleri kaydeder ve son adımda iki tablonun yerini değiştirir.

**Adım 1: Uygun mu?** Hata vermezse uygundur.

```sql
EXEC DBMS_REDEFINITION.CAN_REDEF_TABLE(USER, 'ORDERS', DBMS_REDEFINITION.CONS_USE_PK)
```

**Adım 2: Yeni tablo ve ilk kopya.** `NOT NULL`'ları yazmayın; adım 4 onları da kopyalar.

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

**Adım 3: Local index'ler.** Kendiniz oluşturup eskisiyle eşleştirin; böylece geçişte adları da değişir.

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

**Adım 4: Geri kalan her şey.** Primary key, constraint'ler, trigger'lar ve yetkiler kopyalanır. `errors` sıfır olmalıdır; değilse `DBA_REDEFINITION_ERRORS`'a bakın.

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

**Adım 5: Eşitle ve kontrol et.** Bu noktada `orders_new`'i inceleyebilirsiniz; uygulama hâlâ eski tabloyu kullanır.

```sql
EXEC DBMS_REDEFINITION.SYNC_INTERIM_TABLE(USER, 'ORDERS', 'ORDERS_NEW')
EXEC DBMS_STATS.GATHER_TABLE_STATS(USER, 'ORDERS_NEW')
SELECT (SELECT COUNT(*) FROM orders) AS old_rows, (SELECT COUNT(*) FROM orders_new) AS new_rows FROM dual;
```

Uygulama yazmaya devam ettiği için sayılar biraz farklı olabilir; son adım kalan farkı kapatır.

**Vazgeçmek isterseniz**, adım 6'dan önce:

```sql
EXEC DBMS_REDEFINITION.ABORT_REDEF_TABLE(USER, 'ORDERS', 'ORDERS_NEW')
DROP TABLE orders_new CASCADE CONSTRAINTS PURGE;
```

**Adım 6: Geçiş.** Testte 1,3 sn sürdü.

```sql
EXEC DBMS_REDEFINITION.FINISH_REDEF_TABLE(USER, 'ORDERS', 'ORDERS_NEW')
```

- Eski, bölünmemiş tablo artık `ORDERS_NEW` adıyla durur ve güncellenmez.
- Tabloyu kullanan view ve trigger'lar `INVALID` görünür. Oracle ilk kullanımda kendisi derler; isterseniz `EXEC DBMS_UTILITY.COMPILE_SCHEMA(USER, FALSE)` ile önceden derleyin.

Birkaç gün sonra eski tabloyu silin. Tabloya gelen foreign key varsa onun kapalı bir kopyası da oluşmuştur, bu yüzden `CASCADE CONSTRAINTS` gerekir:

```sql
DROP TABLE orders_new CASCADE CONSTRAINTS PURGE;
```

---

## 7. `EXCHANGE`: veriyi taşımadan geçiş

Boş bir partition'lı tablo hazırlanır ve mevcut tablo, onun **tek partition'ı** haline getirilir. Satırlar kopyalanmaz.

**Kısıtlar:**
- Geçmiş tek partition'da kalır. O partition'ın tamamı eskiyene kadar silemezsiniz; isterseniz sonradan `SPLIT` ile bölün.
- Primary key `(id, order_date)` olur; veritabanı `id`'nin tek başına tekrarını engellemez.
- Tabloya gelen foreign key varsa çalışmaz (`ORA-02273`, `ORA-02266`).
- Trigger ve `GRANT`'leri yeni tabloya kendiniz ekleyin.

**Adım 1: Hazırlık.** Uygulama çalışırken yapılır. Sınırı (`2027-01-01`) en yeni verinizden sonraya, bir sonraki ayın başına koyun. O tarihe kadar gelen satırlar da geçmiş partition'ına gider.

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

`CHECK`, bütün satırların sınırın altında olduğunu garanti eder. Adım 2'deki `WITHOUT VALIDATION` satırları kontrol etmez; bu yüzden `CHECK`'i atlamayın.

**Adım 2: Geçiş.** Tek bir script olarak çalıştırın. İlk satır önemlidir: bir adım hata verirse script durur. Durmazsa boş tablo `ORDERS` adını alabilir.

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

Uygulama bu komutlar sürerken (testte yaklaşık 0,5 sn) `ORA-00942` alır. Yeniden denemiyorsa kısa süre durdurun. Script yarıda kalırsa ve exchange henüz yapılmadıysa `ALTER TABLE orders_hist RENAME TO orders;` uygulamayı geri açar; primary key'in yerinde olduğunu kontrol edin.

**Geri dönüş.** Sınırdan sonraki tarihe satır gelmediyse:

```sql
ALTER TABLE orders RENAME TO orders_part;
ALTER TABLE orders_part EXCHANGE PARTITION p_history WITH TABLE orders_hist INCLUDING INDEXES WITHOUT VALIDATION;
ALTER TABLE orders_hist RENAME TO orders;
```

---

## 8. Günlük bakım

### 8.1 Hangi komut kimi bekletir?

Bir oturum Ekim partition'ında bir satırı güncelleyip transaction'ı 4 saniye açık tuttu. O sırada bakım komutu, ardından başka oturumlardan `INSERT` ve `SELECT` çalıştırıldı:

| Komut | Komut bekledi mi? | Uygulama bekledi mi? |
|---|---|---|
| **Başka** partition'da `DROP`, `TRUNCATE`, `EXCHANGE`, `MOVE` | Hayır | Hayır |
| Aynı partition'da `MOVE` | Evet | O partition'a `INSERT` **4 sn** bekledi |
| Aynı partition'da `MOVE ... ONLINE` | Evet | Hayır |
| Aynı partition'da `SPLIT ... ONLINE` | Evet | Hayır |
| `CREATE INDEX ... LOCAL` | Evet | **Bütün** partition'lara `INSERT` 4 sn bekledi |
| `CREATE INDEX ... LOCAL ONLINE` | Evet | Hayır |

- `SELECT` hiçbirinde beklemedi.
- `DDL_LOCK_TIMEOUT` varsayılan olarak 0'dır: kilit alınamazsa komut hemen `ORA-00054` verir. Bakımdan önce `ALTER SESSION SET DDL_LOCK_TIMEOUT = 5;` yazın.

### 8.2 Yeni partition eklemek

**Interval tabloda hiçbir şey yapmanız gerekmez.** `ADD PARTITION` zaten hata verir (`ORA-14760`).

**Interval olmayan `RANGE` tablo** için en iyi çözüm interval'e geçmektir. Veri taşınmaz, bundan sonraki partition'lar kendiliğinden oluşur:

```sql
CREATE TABLE logs_demo (id NUMBER, log_date DATE NOT NULL)
PARTITION BY RANGE (log_date)
(PARTITION p202611 VALUES LESS THAN (DATE '2026-12-01'),
 PARTITION p202612 VALUES LESS THAN (DATE '2027-01-01'));

ALTER TABLE logs_demo SET INTERVAL (NUMTOYMINTERVAL(1, 'MONTH'));
```

Tabloda `MAXVALUE` partition'ı varsa `SET INTERVAL` hata verir (`ORA-14759`). Partition boşsa önce onu silin.

**Interval'e geçemiyorsanız** partition'ları önceden ekleyin. [create_future_partitions.sql](create_future_partitions.sql) gereken komutları üretir, kendisi hiçbir şeyi değiştirmez. `MAXVALUE` partition'ı yoksa `ADD`, varsa `SPLIT` üretir:

```sql
CREATE TABLE audit_demo (id NUMBER, audit_date DATE NOT NULL)
PARTITION BY RANGE (audit_date)
(PARTITION p202612 VALUES LESS THAN (DATE '2027-01-01'),
 PARTITION pmax VALUES LESS THAN (MAXVALUE));

ALTER TABLE audit_demo SPLIT PARTITION pmax AT (DATE '2027-02-01')
  INTO (PARTITION p202701, PARTITION pmax) ONLINE;
```

Partition'lar biterse `MAXVALUE` olmayan tabloda `INSERT`'ler `ORA-14400` alır; `MAXVALUE` olan tabloda satırlar sessizce o partition'da birikir.

### 8.3 Eski partition'ı silmek

```sql
ALTER SESSION SET DDL_LOCK_TIMEOUT = 5;
ALTER TABLE orders DROP PARTITION FOR (DATE '2025-01-15') UPDATE INDEXES;
```

- **`UPDATE INDEXES`'i unutmayın.** Yazmazsanız global index `UNUSABLE` olur ve sonraki `INSERT`'ler `ORA-01502` alır. Düzeltmek için: `ALTER INDEX orders_pk REBUILD ONLINE;`
- Komut hızlıdır, çünkü global index'teki eski kayıtlar o anda silinmez; index `VALID` kalır ama `ORPHANED_ENTRIES = YES` görünür. Oracle'ın gece işi (`PMO_DEFERRED_GIDX_MAINT_JOB`) bunları temizler. Beklemek istemezseniz:

```sql
EXEC DBMS_PART.CLEANUP_GIDX(USER, 'ORDERS')
SELECT index_name, status, orphaned_entries FROM user_indexes WHERE table_name = 'ORDERS' AND partitioned = 'NO';
```

- Temizlenecek kayıt yoksa `CLEANUP_GIDX` `ORA-20000: No global index segments were cleaned` verir; bu bir sorun değildir.
- Tabloda tek partition kaldıysa silinemez (`ORA-14083`).

**Arşivlemek istiyorsanız** partition'ı ayrı bir tabloyla yer değiştirin. `FOR EXCHANGE`, kolonları birebir aynı olan boş tabloyu oluşturur; index'leri ve foreign key'i siz eklersiniz:

```sql
CREATE TABLE orders_202502 FOR EXCHANGE WITH TABLE orders;
CREATE INDEX orders_202502_customer_ix ON orders_202502 (customer_id);
CREATE INDEX orders_202502_date_ix ON orders_202502 (order_date);
ALTER TABLE orders_202502 ADD CONSTRAINT orders_202502_customers_fk FOREIGN KEY (customer_id) REFERENCES customers;

ALTER TABLE orders EXCHANGE PARTITION FOR (DATE '2025-02-15') WITH TABLE orders_202502
  INCLUDING INDEXES WITHOUT VALIDATION UPDATE INDEXES;
```

129.000 satırlık partition testte 0,2–0,3 sn'de çıktı. Partition boş olarak kalır, isterseniz `DROP` edin.

### 8.4 Alt tablo varsa

`ORDERS`'a foreign key veren bir `ORDER_ITEMS` tablosu varken dolu bir partition silinemez ve `EXCHANGE` edilemez (`ORA-02266`), alt satırları önceden silmiş olsanız bile. Foreign key'i kısa süre kapatmanız gerekir:

```sql
DELETE FROM order_items WHERE order_id IN (SELECT id FROM orders PARTITION FOR (DATE '2025-03-15'));
COMMIT;
ALTER TABLE order_items DISABLE CONSTRAINT order_items_fk;
ALTER TABLE orders DROP PARTITION FOR (DATE '2025-03-15') UPDATE INDEXES;
ALTER TABLE order_items ENABLE NOVALIDATE CONSTRAINT order_items_fk;
ALTER TABLE order_items MODIFY CONSTRAINT order_items_fk VALIDATE;
```

Foreign key kapalıyken veritabanı hatalı alt satırları engellemez; bunu sakin bir saatte yapın. Son satır hata verirse böyle bir satır girmiştir.

**Yeni tablolarda** daha iyi çözüm reference partitioning'dir. Alt tablo, üst tablonun partition'larını izler; üst partition silinince alt satırlar da gider:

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

### 8.5 Toplu veri yüklemek

Veriyi ayrı bir tabloya yükleyip tek komutla ekleyebilirsiniz. Örnek, yukarıda arşivlenen Şubat verisini geri ekler:

```sql
ALTER TABLE orders_202502 ADD CONSTRAINT orders_202502_pk PRIMARY KEY (id) DISABLE VALIDATE;

ALTER TABLE orders EXCHANGE PARTITION FOR (DATE '2025-02-15') WITH TABLE orders_202502
  INCLUDING INDEXES WITH VALIDATION UPDATE INDEXES;
```

- **`DISABLE VALIDATE` primary key şarttır.** Primary key'i global olan tabloya dolu tablo eklerken constraint hiç yoksa `ORA-14130`, normal bir primary key varsa `ORA-14098` alırsınız.
- Bu constraint'i veriyi yükledikten **sonra** ekleyin; varken tabloya yazılamaz (`ORA-25128`).
- **`WITH VALIDATION` kullanın.** Yanlış aya ait satırları `ORA-14099` ile reddeder. Testte `WITHOUT VALIDATION` ile Mart verisi Eylül partition'ına eklendi: hata çıkmadı, ama tarihe göre sorgu bu satırları bulamadı.
- Tabloya gelen foreign key varsa önce [8.4](#84-alt-tablo-varsa)'teki gibi kapatın (`ORA-02266`).
- Testte 129.000 satır 0,1–0,25 sn'de eklendi, yaklaşık 16 MB redo üretti.

### 8.6 Taşıma, sıkıştırma ve istatistik

Artık değişmeyen eski aylar sıkıştırmaya en uygun olanlardır:

```sql
ALTER TABLE orders MOVE PARTITION FOR (DATE '2025-06-15') ROW STORE COMPRESS BASIC ONLINE;
```

- `ONLINE` index'leri de güncel tutar ve yazmaları durdurmaz, ama yavaştır: bir partition 11 sn sürdü, `ONLINE` olmadan 1,5 sn.
- Kazanç veriye bağlıdır; testte bloklar yalnızca %14 azaldı. Yer kazanma yöntemlerinin karşılaştırması ve lisansları: [space_reclaim_runbook.md](../space/space_reclaim_runbook.md).

İstatistikte `INCREMENTAL`, yalnızca değişen partition'ları okur. Testte bir partition değiştikten sonra toplama 7,1 sn yerine 1,4 sn sürdü:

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

[partition_problems.sql](partition_problems.sql)'i her gün çalıştırın. Ayrıntılar [README](README.md)'de.

---

## 9. Sık görülen hatalar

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

- [ ] Satır sayısı öncekiyle aynı mı?
- [ ] `UNUSABLE` index var mı? [partition_problems.sql](partition_problems.sql)
- [ ] Yeni `INSERT` doğru partition'a gidiyor mu? `SELECT COUNT(*) FROM orders PARTITION FOR (DATE '2026-12-22');`
- [ ] Exchange kullandıysanız trigger'lar ve `GRANT`'ler yeni tabloda mı?
- [ ] İstatistikler toplandı mı?
- [ ] En sık çalışan sorguların planında `PSTART` / `PSTOP` beklediğiniz gibi mi? ([2.1](#21-pruning-neden-çalışmıyor))
- [ ] Eski partition'ları silen işin komutunda `UPDATE INDEXES` var mı?
- [ ] Data Guard standby'ı yetişti mi, FRA doluluğu normale döndü mü?
- [ ] Redefinition kullandıysanız eski tablo ne zaman silinecek?
