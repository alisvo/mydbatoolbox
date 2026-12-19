# Oracle'dan PostgreSQL'e geçiş: ora2pg ile uçtan uca

Bir Oracle 19c şemasının tablolarıyla, verisiyle ve PL/SQL koduyla PostgreSQL 17'ye taşınması. Hangi adımın ne kadar sürdüğü, ora2pg'nin neyi doğru, neyi yanlış çevirdiği, neyin elle yazılması gerektiği ve taşınan verinin nasıl doğrulandığı.

Buradaki her rakam ve her bulgu lab'da ölçüldü:

| | |
|---|---|
| Kaynak | Oracle 19c (19.31 RU), PDB, AL32UTF8, Data Guard primary; VMware VM, 2 vCPU, 6 GB |
| Hedef | PostgreSQL 17.12, Docker, `en_US.utf8` |
| Araç | ora2pg 25.0, DBD::Oracle 1.95, Oracle Instant Client 23.26 |
| Şema | `EXCO`: 20 tablo, 11 milyon satır, 2 GB; 3 package, 2 procedure, 2 function, 6 trigger, 8 view, 2 materialized view, 2 scheduler job |

Kaynak şema bilerek zorlayıcı kuruldu: hassasiyeti tanımsız `NUMBER`, `BINARY_DOUBLE`, saat dilimli zaman damgaları, `INTERVAL`, `CLOB`/`NCLOB`/`BLOB`, `XMLTYPE`, JSON, `LONG`, `UROWID`, object type, `VARRAY`, nested table, interval / reference / list-hash partition, IOT, global temporary table, identity, virtual ve invisible kolonlar, Türkçe metin ve uç değerler (NaN, Infinity, 0001 ve 9999 yılları).

---

## Dosyalar

| Klasör / dosya | Ne |
|---|---|
| [source/](source/) | Lab'daki kaynak şema: kullanıcılar, tablolar, veri üretimi, PL/SQL, view ve job'lar, örnek iş yükü (`00_drop.sql` hepsini siler) |
| [assessment/oracle_inventory.sql](assessment/oracle_inventory.sql) | Kaynak envanteri: nesne sayıları, kullanılan veri türleri, PostgreSQL'de özel ilgi isteyen özellikler, PL/SQL boyutu, en büyük tablolar |
| [ora2pg/Dockerfile](ora2pg/Dockerfile) | ora2pg + DBD::Oracle + Instant Client (sqlplus dahil) imajı |
| [ora2pg/ora2pg.conf](ora2pg/ora2pg.conf) | Kullanılan ora2pg ayarları ([3](#3-ora2pg-ayarları)) |
| [data/export_object_tables.sql](data/export_object_tables.sql) | Object type ve collection kolonlu tabloları CSV olarak çıkaran sqlplus scripti ([5.3](#53-object-type-ve-collection-kolonları)) |
| [target/](target/) | Hedef PostgreSQL: ortam, şema, kısıtlar, FK'ler, elle çevrilmiş kod, view'lar, yetkiler, yükleme sonrası ve job'lar |
| [migrate.sh](migrate.sh) | Hedefin tamamını sırayla kuran script ([4](#4-geçişi-çalıştırmak)) |
| [validation/](validation/) | Veri profili karşılaştırması, fonksiyonel testler, SQL davranış farkı testleri, sorgu süreleri |

Scriptler yorum satırı içermez; açıklamalar bu dosyadadır. Parolalar hiçbir dosyada yoktur: sqlplus scriptleri argüman, psql scriptleri `-v` değişkeni, `migrate.sh` ortam değişkeni alır.

---

## 1. Değerlendirme

### 1.1 Envanter

```bash
sqlplus system@//oracle-host:1521/pdb1 @assessment/oracle_inventory.sql EXCO
```

Bu şemada bulduğu ve PostgreSQL'de karşılığı farklı olan özellikler: autonomous transaction, bitmap / reverse key / sıkıştırılmış index, sequence'ten default, deferrable FK, global temporary table, IS JSON check, identity (ALWAYS ve BY DEFAULT), IOT, invisible ve virtual kolonlar, LONG, UROWID, iki materialized view (biri fast refresh) ve MV log, nested table, object type / collection, dört partition türü, pipelined function, synonym'ler (private, başka şemada private, public), scheduler job'lar, compound ve INSTEAD OF trigger, DBMS_ASSERT / DBMS_LOB / DBMS_OUTPUT kullanımı.

### 1.2 ora2pg maliyet raporu

```bash
ora2pg -c ora2pg.conf -t SHOW_REPORT --estimate_cost
```

Sonuç: 185 birim, "yaklaşık 3 kişi-gün", seviye **B-5** ("kod yeniden yazımı gerekir"). Rapor şunları doğru öngördü: global temporary table, reverse key index ve job'lar taşınmaz; bitmap index `btree_gin`'e döner; synonym'ler view olur; materialized view'lar yalnızca tam yenilenir. Package'ların içindeki BULK COLLECT, FORALL, MERGE, CONNECT BY ve DBMS_ paketlerini maliyete ekledi; trigger'ların kod boyutunu `0 bytes` gösterdi.

---

## 2. Hedef ortam

[target/00_environment.sql](target/00_environment.sql) superuser ile çalışır ve tekrar çalıştırılabilir:
- rolleri (`exco`, `exco_rpt`, `exco_read`, `exco_write`) ve `exco` veritabanını oluşturur, `exco` parolasını `-v exco_password` değişkeninden verir,
- `exco_rpt` için `search_path = exco, public` ayarlar (synonym'lerin yerine, [6.6](#66-synonym-global-temporary-table-job)),
- autonomous transaction için `dblink` ve kendi veritabanına dönen `exco_loopback` sunucusunu kurar ([6.3](#63-autonomous-transaction)),
- `pg_cron` eklentisini kurar.

SQL ile yapılamayan iki ön koşul:

```
shared_preload_libraries = 'pg_cron'
cron.database_name = 'exco'
```

ve `pg_hba.conf`'ta loopback bağlantısının parola istemesi (dblink, superuser olmayan kullanıcının parolasız bağlantısını reddeder; Docker imajında `127.0.0.1` için `trust` vardı):

```
host    exco    exco    127.0.0.1/32    scram-sha-256
```

Bu satır `127.0.0.1 ... trust` satırının **üstünde** olmalı.

---

## 3. ora2pg ayarları

**Yapılandırmayı sıfırdan yazmayın.** Bu çalışmada önce yalnızca değiştirilmek istenen ayarları içeren kısa bir dosya kullanıldı ve iki ayar sessizce farklı davrandı:

| Ayar | Şablondaki değer | Dosyada yokken ora2pg'nin yaptığı |
|---|---|---|
| `ENABLE_MICROSECOND` | `1` | Zaman damgalarının saniye altı kısmını **attı**: `00:04:30.415` → `00:04:30` |
| `PACKAGE_AS_SCHEMA` | `1` | Package'ları şema yerine `pkg_order_create_order` gibi önekli adlarla çevirdi |

Şablondaki yorum ikisi için de "varsayılan" diyor. `ora2pg --init_project` ile üretilen tam şablondan başlayıp değiştirin. [ora2pg/ora2pg.conf](ora2pg/ora2pg.conf)'taki her ayar açıkça yazılmıştır.

Varsayılanlarla yapılan ilk dönüşüm ile kullanılan ayarlar:

| Oracle | ora2pg varsayılanı | Kullanılan | Neden |
|---|---|---|---|
| `NUMBER` (hassasiyetsiz) | `bigint` | `numeric` (`DEFAULT_NUMERIC numeric`) | `bigint` ondalıkları keser, `1.23e125` sığmaz |
| `BINARY_DOUBLE` / `BINARY_FLOAT` | `numeric` | `double precision` / `real` | Aynı ikili gösterim, NaN ve Infinity korunur |
| `RAW(32)` | `uuid` | `bytea` (`MODIFY_TYPE`) | 32 baytlık ham değer uuid değildir; `RAW(16)` + `SYS_GUID()` için `uuid` doğru |
| `UROWID` / `ROWID` | `oid` | `text` | Satır adresleri PostgreSQL'de anlamsız; yalnızca bilgi olarak saklandı |
| JSON tutan `CLOB` | `text` + bozuk check | `jsonb` (`MODIFY_TYPE`) | Check constraint `attributes::coalesce(json::text, '')` diye geçersiz SQL'e döndü; `jsonb` geçersiz JSON'u zaten kabul etmez |
| `VARRAY`, nested table | Oracle sözdizimi / içinde dizi olan composite | `varchar(30)[]`, `varchar(40)[]` | Elle |
| `DATE` | `timestamp(0)` | Aynı | Oracle DATE saat de tutar |
| `TIMESTAMP(9)`, `INTERVAL DAY(9) TO SECOND(9)` | `(9)` / `(6)` | `(6)` | PostgreSQL en çok mikrosaniye tutar; nanosaniyeler zaman damgasında kesildi, interval'de yuvarlandı ([7.2](#72-veri-profili)) |
| `TIMESTAMP WITH TIME ZONE` | `timestamptz` | Aynı | An korunur, **bölge adı kaybolur** (`Europe/Istanbul` → UTC'ye çevrilmiş an) |
| `TIMESTAMP WITH LOCAL TIME ZONE` | `timestamptz` | Aynı | |
| `NUMBER(10,-2)` | `decimal(10,-2)` | Aynı | Negatif scale PostgreSQL 15'ten beri destekleniyor |
| Constraint adları | Adsız `PRIMARY KEY` | `KEEP_PKEY_NAMES 1` | Hata mesajında constraint adına bakan uygulamalar için |

---

## 4. Geçişi çalıştırmak

```bash
docker build -t ora2pg-lab ora2pg/
docker run --rm --network <pg ağı> \
  -v "$PWD":/mig -v /backup/exco_run:/work \
  -e ORACLE_PWD -e EXCO_PWD -e PG_SUPER_PWD -e WORK_DIR=/work \
  ora2pg-lab bash /mig/migrate.sh
```

[migrate.sh](migrate.sh) adımları sırayla çalıştırır, her birinin süresini `timings.log`'a yazar ve ilk hatada durur. `DROP_TARGET=yes` verilirse önce `exco` veritabanını siler. Bağlantı ayarları: `PGHOST`, `PGPORT`, `ORACLE_USER`, `ORACLE_CONNECT`, `PARALLEL_TABLES`, `JOBS`.

| Adım | Dosya | Süre |
|---|---|---|
| Ortam | `target/00_environment.sql` (superuser) | 0 sn |
| Şema: tablolar, tipler, sequence'ler, partition'lar | `target/01_schema.sql` | 0 sn |
| Veri: ora2pg COPY | `ora2pg -t COPY -P 4 -j 2` | **720 sn** |
| Veri: object tipli iki tablo | `data/export_object_tables.sql` + `\copy` | 1 sn |
| PK, unique, check, index | `target/03_constraints_indexes.sql` | 8 sn |
| Foreign key'ler | `target/04_foreign_keys.sql` | 6 sn |
| Kod | `target/05_code.sql` | 0 sn |
| View, materialized view, INSTEAD OF trigger | `target/06_views.sql` | 0 sn |
| Yetkiler | `target/07_security_jobs.sql` | 0 sn |
| Sequence / identity senkronizasyonu, ANALYZE | `target/08_post_load.sql` | 5 sn |
| pg_cron job'ları | `target/09_jobs.sql` (superuser) | 0 sn |

Toplam **12 dakika 20 saniye**. Index ve FK'ler veriden **sonra** kurulur: 6 milyon satırlık tablo dahil hepsi 14 saniyede bitti ve FK doğrulaması yüklenen verinin bütünlüğünü de sınadı.

---

## 5. Veri

### 5.1 ora2pg COPY

Tablo bazında (`-P 4` paralel tablo, `-j 2` PostgreSQL'e yazan süreç):

| Tablo | Satır | Süre | Satır/sn |
|---|---|---|---|
| `order_items` | 6.000.580 | 90 sn | 66.673 |
| `orders` | 2.000.290 | 38 sn | 52.639 |
| `payments` | 1.800.150 | 33 sn | 54.550 |
| `invoices` (BLOB) | 533.333 | 688 sn | 775 |
| `customers` (CLOB) | 200.000 | 268 sn | 746 |
| `products` (CLOB, BLOB, XMLTYPE) | 20.000 | 78 sn | 256 |
| `documents` (NCLOB, 2 MB'a kadar BLOB) | 1.500 | 16 sn | 93 |

LOB kolonu olan tablolar LOB'suzlardan **70–90 kat** yavaş aktı; `invoices`'ta 533 bin satırın yalnızca 1.066'sında PDF olmasına rağmen. Toplam süreyi bu tek tablo belirledi.

`invoices` tek başına yüklendiğinde (diğer tablolar yokken):

| Ayar | Süre | Satır/sn |
|---|---|---|
| Varsayılan (`USE_LOB_LOCATOR 1`, `BLOB_LIMIT 200`) | **325 sn** | 1.666 |
| `USE_LOB_LOCATOR 0` (LOB satırla birlikte okunur) | 516 sn | 1.033 |
| `USE_LOB_LOCATOR 0`, `BLOB_LIMIT 5000` | 488 sn | 1.094 |
| Tam çalıştırmada, 3 tabloyla paralel (`-P 4`) | 688 sn | 775 |

LOB ayarlarını değiştirmek hızlandırmadı; belirleyici olan paralellikti. 2 çekirdekli Oracle VM'inde dört tablo birlikte okunurken LOB'lu tablo tek başına okunduğundan iki kat yavaş aktı. LOB'lu büyük tabloları ayrı bir ora2pg çalıştırmasında, önce ya da LOB'suz tablolar bittikten sonra taşımak toplam süreyi kısaltabilir; bu sıralama lab'da ayrıca denenmedi.

### 5.2 Partition'lı tablolar

ora2pg veriyi Oracle'daki partition adlarıyla (`sys_p395` …) yazmaya çalıştı; hedefte partition yapısı farklı olduğu için `relation "sys_p395" does not exist` ile durdu. `DISABLE_PARTITION 1` veriyi ana tabloya yazdırır, PostgreSQL satırları kendi partition'larına dağıtır.

### 5.3 Object type ve collection kolonları

ora2pg bu kolonlarda üç hata yaptı:
- object type içindeki Türkçe metin bozuldu (`Ağrı` → `AÄrÄ±`),
- composite değeri `({...})` gibi PostgreSQL'in kabul etmediği bir biçimde yazdı,
- boş `VARRAY`'i `()`, NULL nested table'ı boş string olarak gönderdi.

Bu iki tablo (`contacts`, `warehouses`) ora2pg'nin dışında bırakıldı (`-e CONTACTS,WAREHOUSES`). [data/export_object_tables.sql](data/export_object_tables.sql) değerleri Oracle tarafında PostgreSQL'in composite (`("…","…")`) ve dizi (`{"…"}`) metin biçiminde üretip CSV'ye yazar; `\copy ... (format csv)` ile yüklenir. NULL ile boş dizi ayrımı korundu (50.000 satırda 12.500 boş dizi, 12.500 NULL).

**sqlplus'ın `NLS_LANG`'i tanımlı olmalı.** İlk otomatik çalıştırmada sqlplus, `NLS_LANG` olmayan bir container'dan çalıştı; Oracle veriyi ASCII'ye çevirdi: `İletişim Kişisi` → `?letisim Kisisi`, `Ağrı` → `A?r?`. Satır sayısı ve metin uzunlukları tutuyordu; yalnızca içerik hash'i yakaladı ([7](#7-doğrulama)). `NLS_LANG=AMERICAN_AMERICA.AL32UTF8` artık imajda ve `migrate.sh`'te.

### 5.4 Sequence ve identity

Veri, identity kolonlarına değer vererek yüklenir; sequence'ler yerinde kalır. [target/08_post_load.sql](target/08_post_load.sql) her identity'yi ve iki bağımsız sequence'i tablodaki en büyük değere getirir. Oracle'da `orders_seq`'in değeri cache yüzünden 2.361.285, tablodaki en büyük `order_id` 2.000.290'dı; ora2pg `TEST` bunu fark olarak gösterir.

---

## 6. Şema ve kod dönüşümü

Tablolar ora2pg çıktısından başlanıp [target/](target/) altında elle düzeltildi; kodun neredeyse tamamı elle yazıldı. Aşağıdaki her madde ora2pg'nin bu şemada ürettiği çıktıya dayanır.

### 6.1 Tablolar, kısıtlar, index'ler

| Oracle | ora2pg | Yapılan |
|---|---|---|
| `DEFAULT USER` | `DEFAULT 'user'` (sabit metin!) | `DEFAULT current_user` |
| `DEFAULT SYS_GUID()` | `uuid-ossp` eklentisi + `uuid_generate_v4()` | `gen_random_uuid()` (eklenti gerekmez) |
| `DEFAULT SYSDATE` / `SYSTIMESTAMP` | `statement_timestamp()` | `localtimestamp(0)` / `current_timestamp` |
| Virtual kolon | `GENERATED ALWAYS AS (...) STORED` | Aynı; PostgreSQL 17'de virtual generated kolon yok, değer diskte tutulur |
| Invisible kolon | Normal kolon | Aynı; `SELECT *` artık bu kolonu da döndürür |
| IOT | Normal tablo + PK | Aynı, üstüne `CLUSTER stock USING stock_pk` (bir kerelik sıralama) |
| Bitmap index | `USING gin(status)` (btree_gin ister) | Normal B-tree |
| Reverse key index | Taşınmadı | Normal B-tree (`uuid` değerleri zaten dağınık) |
| Sıkıştırılmış index | Normal index | Aynı (B-tree tekrar eden değerleri kendisi sıkıştırır) |
| Nested table | Gizli `sys_c008726` unique index'i taşındı | Alınmadı |
| Global temporary table | Taşınmadı | Kodda kullanılmadığı için alınmadı ([6.6](#66-synonym-global-temporary-table-job)) |

### 6.2 Partition

| Oracle | ora2pg | Sorun | Yapılan |
|---|---|---|---|
| `orders`: aylık interval | O güne kadar oluşmuş 37 partition, Oracle'ın sistem adlarıyla | PostgreSQL'de interval partition yok, gelecek aylar için partition açılmaz; PK `(order_id, order_date)` olmak zorunda, bu yüzden `order_id`'ye FK kurulamaz | **Partition'sız**; 2 milyon satır için gerekmiyor |
| `order_items`: reference | `Unsupported partition type 'REFERENCE'`; PK'ya ve FK'ye tabloda olmayan `order_date` kolonu eklendi | Script çalışmaz | Partition'sız |
| `invoices`: range | 4 partition | `invoice_no` tekilliği `(invoice_no, invoice_date)` oldu | Kabul edildi: **aynı fatura numarası farklı tarihle iki kez girilebilir** |
| `payments`: list-hash | 3 × 4 partition | PK `(payment_id, method)` | Kabul edildi; partition adları anlamlı verildi |

PostgreSQL'de partition'lı tablodaki her unique ve primary key partition anahtarını içermek zorundadır. Partition'ı korumak bu şemada iş kuralı kaybı demekti; tablo boyutu gerektirmedikçe partition'sız taşımak daha güvenli.

### 6.3 Autonomous transaction

`pkg_util.log_event` ana transaction geri alınsa da kaydını bırakmalı. ora2pg dblink ile çevirdi ama bağlantı dizesinde parola yoktu (`user=current_user`); parola isteyen bir sunucuda çalışmaz. Kullanılan yöntem:
- `pkg_util.log_event_local` kaydı yazar,
- `pkg_util.log_event` onu `dblink_exec('exco_loopback', ...)` ile ayrı bir bağlantıda çağırır; parola `exco_loopback` sunucusunun user mapping'indedir.

Testte iptal edilemeyen bir sipariş geri alındığında uyarı kaydı iki tarafta da kaldı. Her çağrı yeni bir bağlantı açar: 100 log çağrısı dblink ile 662 ms, aynı transaction içinde yazınca 1,8 ms sürdü. Sık çağrılan yerlerde gerçekten bağımsız commit gerekip gerekmediğine bakın.

### 6.4 PL/SQL'den PL/pgSQL'e

| Oracle | ora2pg | Elle yazılan |
|---|---|---|
| Package | Önekli fonksiyonlar (`PACKAGE_AS_SCHEMA` yokken) | Her package bir şema: `pkg_order.create_order(...)` çağrısı aynı kaldı |
| Package değişkeni | `set_config` / `current_setting` | Aynı, okumak için `pkg_order.g_last_order_id()` |
| Package sabiti | `current_setting('pkg_util.c_app_name')` (önce `SET` edilmesi gerekir) | `IMMUTABLE` fonksiyon |
| `RAISE_APPLICATION_ERROR(-20010, ...)` | `RAISE ... USING ERRCODE = '45010'` | Aynı; uygulama artık `ORA-20010` yerine SQLSTATE `45010` yakalar |
| `PRAGMA EXCEPTION_INIT` | Package değişkeni sanıldı (`pkg_order.pragma = ''`) | `WHEN SQLSTATE '45010'` |
| Record + associative array parametre | `%type`'lı `CREATE TYPE` (geçersiz), `.count`/`.first` kaldı | Composite tip dizisi: `pkg_order.t_item[]`, `cardinality()` |
| `BULK COLLECT` + `FORALL MERGE` | Olduğu gibi kaldı | Tek `MERGE`; aynı ürün iki satırda olursa diye kaynak `GROUP BY` ile toplandı |
| Pipelined function | `RETURNS SETOF t_sales_tab` (yanlış tip) | `RETURNS TABLE (...)`, çağrı `FROM pkg_report.sales_by_month(...)` |
| `SYS_REFCURSOR` | `refcursor` | Aynı; PostgreSQL'de cursor transaction içinde okunmalı |
| `EXECUTE IMMEDIATE ... USING` | `:s` bind'i ve `dbms_assert` kaldı | `format('%I')` + `$1` |
| `CONNECT BY` | `c.prior`, `c.level`, `connect_by_isleaf` kalan bozuk recursive CTE | Recursive CTE, sıralama için yol dizisi, yaprak için `NOT EXISTS` |
| `DBMS_OUTPUT.PUT_LINE` | `RAISE NOTICE` | Aynı |
| `DBMS_LOB.GETLENGTH(clob)` | `octet_length` (bayt) | `length` (karakter); Türkçe metinde sonuç farklıydı |
| `TO_CHAR(n, fmt, 'NLS_NUMERIC_CHARACTERS=...')` | Üçüncü argüman kaldı | `translate(to_char(...), ',.', '.,')`; sunucu locale'inden bağımsız `1.234.567,89` |
| `ADD_MONTHS`, `MONTHS_BETWEEN`, `LAST_DAY` | `+ interval`, `age()` | `oracompat` şemasında Oracle davranışını taklit eden fonksiyonlar ([6.5](#65-davranış-farkları)) |
| `NUMBER` parametre / dönüş | `bigint` | `numeric` (`order_total` ve `format_amount` ondalık kaybediyordu) |
| `SYSDATE` | Package'ta `clock_timestamp()`, trigger'da `statement_timestamp()` | `localtimestamp` |
| Definer rights | `SECURITY DEFINER` (iyi) | Aynı + `SET search_path = exco, pg_temp`; **trigger fonksiyonları da** `SECURITY DEFINER` |

### 6.5 Davranış farkları

Kodu çevirirken korunması gereken, gözden kaçması kolay farklar:

**`UPDATING('BALANCE')`.** ora2pg `NEW.balance IS DISTINCT FROM OLD.balance` yaptı: yalnızca değer değişince doğru. Oracle'da kolon `SET`'te geçtiği an doğrudur. PostgreSQL'in `AFTER UPDATE OF balance, segment, ...` sözdizimi Oracle ile aynı anlamdadır. Testte `UPDATE customers SET balance = balance` iki tarafta da 10 audit kaydı üretti, `SET phone = phone` hiç üretmedi.

**NULL ile birleştirme.** Oracle'da `note || ' Teslim: '` `note` NULL iken `' Teslim: '` verir; PostgreSQL'de NULL. Trigger ve package'larda `concat()` kullanıldı.

**Compound trigger.** ora2pg çevirmedi. Satır başına toplanıp deyim sonunda işlenen sipariş numaraları yerine **transition table** kullanan üç statement trigger (`REFERENCING NEW TABLE AS new_rows`).

**Trigger yetkisi.** Oracle'da trigger sahibinin yetkisiyle çalışır. PostgreSQL'de tetikleyen kullanıcının yetkisiyle; `exco_write` ile müşteri güncelleyen biri `audit_log`'a yazamazdı. Trigger fonksiyonları `SECURITY DEFINER`.

**Hatadan sonra yarım kalan iş.** Oracle'da bir procedure hatayla çıktığında içindeki önceki `INSERT`'ler geri alınmaz; çağıran blok hatayı yakalarsa sipariş başlığı transaction'da kalır. PostgreSQL'de `EXCEPTION` bloğu kendi içindeki her şeyi geri alır. Testte ürünü olmayan sipariş Oracle'da 1 başlık kaydı bıraktı, PostgreSQL'de 0.

**Ay sonu tarihleri.** `oracompat` fonksiyonları ile PostgreSQL'in kendi aritmetiği:

| | Oracle | `oracompat` | PostgreSQL `+ interval` |
|---|---|---|---|
| `ADD_MONTHS('2024-02-29', 1)` | 2024-03-31 | 2024-03-31 | 2024-03-29 |
| `ADD_MONTHS('2024-03-31', -1)` | 2024-02-29 | 2024-02-29 | 2024-02-29 |
| `MONTHS_BETWEEN('2024-03-31', '2024-02-29')` | 1 | 1 | `age()`: 1 ay 2 gün |
| `MONTHS_BETWEEN('2024-03-15', '2024-02-10 12:00')` | 1,1451612903 | 1,1451612903 | |

### 6.6 Synonym, global temporary table, job

| Oracle | Yapılan |
|---|---|
| Private synonym `exco.cust` | `CREATE VIEW cust AS SELECT * FROM customers` (basit view olduğu için yazılabilir) |
| `exco_rpt`'teki synonym'ler | `ALTER ROLE exco_rpt SET search_path = exco, public` |
| Public synonym `exco_orders` | `public.exco_orders` view'u |
| Global temporary table | PostgreSQL'de geçici tablo her oturumda yeniden oluşturulmalı (`CREATE TEMP TABLE IF NOT EXISTS ... ON COMMIT DELETE ROWS`); bu şemada kullanılmıyordu |
| Materialized view (complete) | `CREATE MATERIALIZED VIEW` + unique index |
| Materialized view (fast refresh) + MV log | `REFRESH MATERIALIZED VIEW CONCURRENTLY`; her yenilemede tamamı hesaplanır, MV log'un karşılığı yok |
| `DBMS_SCHEDULER` job'ları | `cron.schedule_in_database(..., 'exco', 'exco')` |

### 6.7 Yetkiler

**PostgreSQL yeni fonksiyonlarda `EXECUTE` yetkisini PUBLIC'e verir.** Oracle'da grant olmadan kimse çalıştıramaz. Fonksiyonlar `SECURITY DEFINER` olduğu için bu, herkese tablo sahibinin yetkisini vermek olurdu. [target/07_security_jobs.sql](target/07_security_jobs.sql) önce PUBLIC'ten geri alır (`ALTER DEFAULT PRIVILEGES` ile ileride oluşturulacaklar dahil), sonra yalnızca Oracle'daki grant'lerin karşılığını verir. Sequence'ten default alan `orders` için `exco_write`'a `USAGE ON SEQUENCE orders_seq` da gerekir.

---

## 7. Doğrulama

### 7.1 ora2pg testleri

| Test | Ne yaptı | Değerlendirme |
|---|---|---|
| `-t TEST` | Nesne, kolon, kısıt, index, trigger ve sequence sayılarını karşılaştırır | Kullanışlı; bulduğu farkların hepsi bilinçli kararlardı (package'ların ayrı şemada olması, bölünen trigger'lar, sequence cache'i, alınmayan gizli index) |
| `-t TEST_COUNT` | Satır sayıları | "same number of rows" |
| `-t TEST_DATA` | Her tablodan PK sırasıyla 10.000 satırı metin olarak karşılaştırır | Bu şemada çoğunlukla yanlış alarm: `3.4443681012268224E-001` ile `0.344436810122682`, `10:00:01 -04:00` ile `14:00:01+00` farklı sayıldı |

### 7.2 Veri profili

[validation/oracle_profile.sql](validation/oracle_profile.sql) ve [validation/postgres_profile.sql](validation/postgres_profile.sql) her tablo ve kolon için türüne göre aynı ölçümleri üretir, [validation/compare_profiles.py](validation/compare_profiles.py) karşılaştırır:

| Tür | Ölçümler |
|---|---|
| Tüm tablolar | Satır sayısı |
| Sayı | Dolu satır, toplam, en küçük, en büyük |
| Ondalıklı (float) | Dolu satır, NaN ve Infinity hariç toplam, NaN sayısı, Infinity sayısı |
| Metin, CLOB | Dolu satır, karakter uzunluğu toplamı, içerik hash'i (her değerin MD5'inin ilk 8 hanesinin toplamı: sıradan bağımsız) |
| CHAR | Aynısı, sağdaki boşluklar atılarak |
| RAW, BLOB, `uuid` | Dolu satır, bayt toplamı, içerik hash'i |
| Tarih ve zaman damgası | Dolu satır, UTC'ye göre saniye toplamı, en küçük, en büyük |
| Interval | Dolu satır, saniye ya da ay toplamı |
| Object, collection, XML, JSON | Dolu satır |

```bash
sqlplus exco@//oracle-host:1521/pdb1 @validation/oracle_profile.sql EXCO > oracle.txt
psql -d exco -c "SET profile.schema = 'exco'" -f validation/postgres_profile.sql > postgres.txt
python validation/compare_profiles.py oracle.txt postgres.txt
```

Oracle tarafını şemanın sahibi (`EXCO`) çalıştırdı; LOB hash'i için `DBMS_CRYPTO` üzerinde `EXECUTE` yetkisi gerekir ([source/01_users.sql](source/01_users.sql) bunu verir).

Bu karşılaştırma iki gerçek veri kaybını yakaladı; ikisini de satır sayıları ve ora2pg'nin testleri göstermedi:
- `ENABLE_MICROSECOND` eksikken saniye altı kısımların atılması ([3](#3-ora2pg-ayarları)),
- `NLS_LANG` eksikken Türkçe karakterlerin bozulması ([5.3](#53-object-type-ve-collection-kolonları)).

Son kurulumda 523 ölçümün 511'i birebir eşit çıktı, **hiçbiri uyumsuz** değildi; kalan 6 "yakın" sonuç ve Oracle'da ölçülemeyen 2 kolon aşağıdaki beklenen farklardır. Oracle tarafı 20 sn, PostgreSQL tarafı 8 sn sürdü.

Beklenen, düzeltilmeyen farklar:

| Kolon | Fark | Sebep |
|---|---|---|
| `edge_values.t_ts`, `t_tstz` | `13:45:10.123456789` → `13:45:10.123456` | Zaman damgalarında saniyenin 6. hanesinden sonrası **kesildi** |
| `edge_values.i_ds` | `-999999999 23:59:59.999999999` → `-999999999 days -24:00:00`; `0.000000001` sn → 0 | Interval'lerde mikrosaniyeye **yuvarlandı** |
| `edge_values.d_date`, `t_ts` (0001-01-01) | Saniye toplamında 2 günlük fark | Oracle 1582 öncesinde Jülyen, PostgreSQL Gregoryen takvim kullanır; tarih aynı görünür, gün sayısı farklıdır |
| `edge_values.n_free` | Toplamın son haneleri | Oracle `NUMBER` en çok 38 anlamlı hane tutar, PostgreSQL `numeric` sınırsız |
| `risk_score`, `discount_rate` | 15. hanede fark | Ondalıklı sayıların toplama sırası |
| `customers.last_login` | Bölge adı | `timestamptz` an saklar, `Europe/Istanbul` bilgisini saklamaz |
| `legacy_notes.note_text` (LONG), `row_ref` (UROWID) | Oracle'da ölçülmedi | LONG SQL fonksiyonlarına verilemez; UROWID taşınması anlamsız |

### 7.3 Fonksiyonel testler

[validation/oracle_functional.sql](validation/oracle_functional.sql) ve [validation/postgres_functional.sql](validation/postgres_functional.sql) aynı girdilerle fonksiyonları, package'ları, view'ları, materialized view'ları ve yazma akışlarını (sipariş, ödeme, kargo, teslim, iptal, beklenen hatalar, INSTEAD OF trigger) çalıştırır. Yazma testleri sonunda geri alınır; autonomous log kayıtları kalır.

```bash
python validation/compare_profiles.py --functional oracle_func.txt postgres_func.txt
```

58 testin 57'si iki tarafta aynı sonucu verdi. Aralarında: `oracompat` ile ay sonu tarihleri, `1.234.567,89 TRY` biçimi, CLOB özetinin karakter sayısı, refcursor'dan dönen ilk 5 müşteri, view ve materialized view toplamları, VIP indirimiyle sipariş tutarı, kargo sonrası stok, `UPDATE OF` ile audit sayısı, autonomous log ve beklenen hata kodları (`-20010`, `-20013`, `-20015`, `-20020` ↔ SQLSTATE `45010`, `45013`, `45015`, `45020`). Tek fark beklenen davranış farkıdır: hata yakalandıktan sonra Oracle'da yarım sipariş kaydı kaldı, PostgreSQL'de kalmadı ([6.5](#65-davranış-farkları)).

### 7.4 SQL davranış farkları

Uygulamanın kendi SQL'inde aranması gerekenler. [validation/sql_differences_oracle.sql](validation/sql_differences_oracle.sql) ve [validation/sql_differences_postgres.sql](validation/sql_differences_postgres.sql) ile ölçüldü:

| Test | Oracle | PostgreSQL |
|---|---|---|
| `'' IS NULL` | doğru | **yanlış**: boş string NULL değildir |
| `'a' \|\| NULL` | `a` | **NULL** |
| `LENGTH('')` | NULL | 0 |
| `5 / 2` | 2,5 | **2** (tam sayı bölmesi) |
| `GREATEST(1, NULL, 3)` | NULL | **3** |
| `DECODE(NULL, NULL, 'eq', 'ne')` → `CASE WHEN NULL = NULL` | `eq` | **`ne`** |
| `SUBSTR('abcdef', -3)` | `def` | **`abcdef`** |
| `varchar_kolon = 34001` | 4 satır (örtük dönüşüm) | **hata**: `operator does not exist: character varying = integer` |
| `order_date + 1` (DATE → `timestamp(0)`) | bir gün sonrası | **hata**: `timestamp without time zone + integer` |
| `max(order_date) - min(order_date)` | `13.0002` (gün) | `13 days 00:00:17` (interval) |
| Transaction içinde hata, sonra devam | Yalnızca hatalı deyim geri alınır; commit 2 satır yazdı | **`current transaction is aborted`**; commit hiçbir şey yazmadı |
| Türkçe sıralama | İkili: `Can,Ilgın,Oya,Selin,Zeynep,ali,Çiğdem,Ömer,İsmail,Şebnem` | `en_US.utf8`: `ali,Can,Çiğdem,Ilgın,İsmail,Ömer,Oya,Şebnem,Selin,Zeynep` |
| `ROUND(2.5)`, `ROUND(-2.5)` | 3, -3 | 3, -3 |
| `ROUND(2.5)` ondalıklı (`BINARY_DOUBLE` / `float8`) | 2 | 2 |
| `UPPER('istanbul ılık')`, `LOWER('İSTANBUL IŞIK')` | `ISTANBUL ILIK`, `istanbul işik` | Aynı (ikisi de Türkçe kuralını uygulamaz) |
| NULL'lar `ORDER BY ... DESC`'te | başta | başta |

Sıralama için:
- Oracle'daki ikili sırayı korumak: `COLLATE "C"`; testte Oracle ile birebir aynı sırayı verdi.
- Doğru Türkçe sıralama: `COLLATE "tr-TR-x-icu"` → `ali,Can,Çiğdem,Ilgın,İsmail,Oya,Ömer,Selin,Şebnem,Zeynep`. Bu collation `upper('i')`'yi `İ`, `lower('I')`'yı `ı` yapar.

### 7.5 Sorgu süreleri

Aynı sorgular, ikinci çalıştırma. Donanımlar farklıdır (Oracle 2 vCPU'lu VM, PostgreSQL dizüstündeki Docker); bu bir benchmark değil, dönüşüm sonrası beklenmedik yavaşlık kontrolüdür.

| Sorgu | Oracle | PostgreSQL |
|---|---|---|
| Müşteri başına ciro, ilk 100 (2 milyon satır, 196 bin grup) | 0,15 sn | 1,24 sn; `work_mem = 64MB` ile 0,79 sn |
| Kategori başına ciro (6 milyon satır join) | 0,82 sn | 0,49 sn (paralel sorgu) |
| Bir müşterinin siparişleri (index) | 0,00 sn | 0,2 ms |
| `lower(email)` ile arama (function-based index) | 0,00 sn | 0,1 ms |

İlk sorguda PostgreSQL varsayılan `work_mem` (4 MB) ile gruplamayı diske taşıdı (`external merge Disk: 5184kB`). Oracle PGA'yı kendisi ayarlar; PostgreSQL'de `work_mem` ve paralellik ayarları geçişten sonra ayrıca ele alınmalı.

---

## 8. Kesinti planı (offline geçiş)

Bu lab'da ölçülen sürelerle, kesinti:

1. Uygulamayı durdurun; Oracle'da yazma olmadığını doğrulayın (`v$session`, son işlem zamanları).
2. `migrate.sh` (bu şemada 12 dakika 20 saniye; LOB'lu tablolar belirleyici).
3. Profil karşılaştırması (Oracle 20 sn, PostgreSQL 8 sn) ve fonksiyonel testler.
4. Uygulama bağlantılarını PostgreSQL'e çevirin, uygulamanın kendi duman testini yapın.

Geri dönüş: Oracle'a dokunulmadığı için bağlantıları geri çevirmek yeter; ancak PostgreSQL'e geçildikten sonra yazılan veri Oracle'da yoktur. Geri dönüş kararı uygulama yazmaya başlamadan önce verilmeli.

Kesintiyi kısaltmanın yolları (büyük tabloları önceden taşıyıp kesintide yalnızca farkı almak ya da CDC) bu lab'da denenmedi.

---

## 9. Kaynak lab'ı kurmak

[source/](source/) altındaki scriptler PDB1'de, sırayla:

```bash
export NLS_LANG=AMERICAN_AMERICA.AL32UTF8
sqlplus / as sysdba            @source/01_users.sql <parola>
sqlplus exco@//host:1521/pdb1  @source/02_types_tables.sql
sqlplus exco@//host:1521/pdb1  @source/03_data.sql
sqlplus exco@//host:1521/pdb1  @source/04_plsql.sql
sqlplus exco@//host:1521/pdb1  @source/05_views_jobs.sql
sqlplus / as sysdba            @source/06_synonyms.sql
sqlplus exco@//host:1521/pdb1  @source/07_workload.sql
```

`03_data.sql` `dbms_random.seed(42)` ile her seferinde aynı veriyi üretir. `00_drop.sql` hepsini siler.

Veri üretimi Data Guard'lı lab'da birkaç GB redo üretti; primary'de ve standby'da 20 GB'lık FRA doldu ve yükleme `log file switch (archiving needed)` beklemesinde durdu. Primary'de standby'a uygulanmış arşivler silindi (`CONFIGURE ARCHIVELOG DELETION POLICY TO APPLIED ON ALL STANDBY` + `DELETE ARCHIVELOG ALL`), standby'da FRA sınırı büyütüldü. Test ortamına büyük veri yüklerken FRA'yı izleyin.

---

## 10. Kapsam dışı

- Neredeyse kesintisiz geçiş (CDC, Debezium vb.)
- Spatial (`SDO_GEOMETRY` → PostGIS)
- Azure Database for PostgreSQL'e özel kısıtlar (eklenti listesi, superuser olmayan admin, `pg_hba.conf`'a erişim)
- Uygulama kodunun (JDBC, ORM) taranması
