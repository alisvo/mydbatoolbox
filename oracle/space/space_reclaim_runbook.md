# Yer kazanma: shrink, move, sıkıştırma ve LOB dönüşümü

Silinen verinin yerini geri almak, tabloları ve index'leri yeniden düzenlemek, sıkıştırmak ve BasicFile LOB'ları SecureFile'a çevirmek için yöntemler. Hangisinin ne kazandırdığı, ne kadar sürdüğü, ne kadar redo ürettiği ve neyi kilitlediği.

Buradaki her rakam Oracle 19c (19.31 RU) CDB + PDB, Data Guard primary üzerinde ölçüldü. AL32UTF8 karakter seti, 8 KB blok, ASSM'li tablespace. Test verisi:
- **Sipariş tablosu:** 500.000 satır (104 MB), `(cust_id, status)` üzerinde bir index (12 MB). Satırların %75'i silindi.
- **Doküman tablosu:** 20.000 satır, her birinde 8000 karakterlik bir CLOB. Toplam 320 MB BasicFile LOB, satırların yarısı silindi.

Her yöntem aynı verinin ayrı bir kopyası üzerinde denendi.

---

## Lisans

Bazı yöntemler Enterprise Edition'a dahildir, bazıları ayrı satılan **Advanced Compression Option** (ACO) ister. Oracle'ın lisans dokümanına göre, Enterprise Edition'da:

| İşlem | Lisans |
|---|---|
| `SHRINK SPACE`, `MOVE`, `MOVE ONLINE`, `REBUILD ONLINE`, `DBMS_REDEFINITION` | Dahil |
| BasicFile'dan SecureFile'a **sıkıştırmasız** dönüşüm | Dahil |
| `ROW STORE COMPRESS BASIC` (tablo) | Dahil |
| Index prefix sıkıştırma (`COMPRESS` / `COMPRESS n`) | Dahil |
| `DBMS_COMPRESSION.GET_COMPRESSION_RATIO` (tahmin aracı) | Dahil |
| `ROW STORE COMPRESS ADVANCED` (tablo) | Advanced Compression gerekir |
| `COMPRESS ADVANCED LOW` / `HIGH` (index) | Advanced Compression gerekir |
| SecureFile `COMPRESS` ve `DEDUPLICATE` | Advanced Compression gerekir |

Standard Edition kullanıyorsanız hangi yöntemlerin kullanılabildiğini ayrıca kontrol edin; bu doküman yalnızca Enterprise Edition'da denendi.

**Bir kez denemek bile kayda geçer.** Lab'da ACO özellikleri yalnızca test tablolarında bir kez kullanıldı. Ardından PDB'nin `DBA_FEATURE_USAGE_STATISTICS` görünümünde şunlar "kullanıldı" olarak göründü:
- `Advanced Index Compression`
- `HeapCompression`
- `SecureFile Compression (user)`
- `SecureFile Deduplication (user)`

Nesneler silinse de bu kayıtlar kalır. ACO lisansınız yoksa bu özellikleri production'da "bir bakayım" diye bile çalıştırmayın.

```sql
SELECT name, detected_usages, currently_used, last_usage_date
FROM dba_feature_usage_statistics
WHERE (name LIKE '%Compression%' OR name LIKE '%SecureFile%' OR name LIKE '%Deduplication%')
  AND detected_usages > 0;
```

PDB'deki kullanım PDB'nin içinde sorgulanınca görünür.

---

## Scriptler

| Script | Ne gösterir |
|---|---|
| [segment_sizes.sql](segment_sizes.sql) | Bir şemanın en büyük 30 segmenti. LOB ve LOB index segmentlerini ait oldukları tabloya ve kolona eşler |
| [lob_inventory.sql](lob_inventory.sql) | LOB kolonları: BasicFile mı SecureFile mı, sıkıştırma, deduplication, boyut |
| [table_space_usage.sql](table_space_usage.sql) | Bir tablonun, index'lerinin ve LOB'larının ne kadar yer kapladığı, verinin aslında ne kadar yer gerektirdiği ve aradaki boş alan |
| [datafile_resize_check.sql](datafile_resize_check.sql) | Her datafile'ın ne kadar küçültülebileceği, hazır `RESIZE` komutları ve recycle bin'de yer tutan nesneler |

Hepsi CDB root'tan `sqlplus / as sysdba` ile, ilk argüman PDB adı olarak çalışır:

```bash
sqlplus -s / as sysdba @segment_sizes.sql PDB1 APPUSER
sqlplus -s / as sysdba @lob_inventory.sql PDB1 %
sqlplus -s / as sysdba @table_space_usage.sql PDB1 APPUSER ORDERS
sqlplus -s / as sysdba @datafile_resize_check.sql PDB1 APP_DATA
```

---

## 1. Silmek yer açmaz

Bir tablodan satır silmek:
- **Segmentin boyutunu değiştirmez.** Lab'da satırların %75'i silindikten sonra tablo yine 104 MB, index yine 12 MB, LOB yine 320 MB'tı.
- Boşalan yer **yalnızca aynı segmente** sonradan eklenecek satırlar tarafından kullanılabilir.
- Tablespace'teki başka tablolar o yeri kullanamaz. Datafile diskte aynı boyutta kalır.

Yeri geri almanın iki adımı var:
1. **Segmenti küçültmek** (shrink, move, rebuild): Boşalan extent'ler tablespace'e döner, başka segmentler kullanabilir.
2. **Datafile'ı küçültmek** (`RESIZE`): Yer diske döner. Ancak dosyanın sonunda kullanılan bir extent kalmamışsa mümkündür; bkz. [bölüm 7](#7-yeri-diske-geri-vermek-datafile-resize).

---

## 2. Nerede yer var?

### 2.1 En büyük segmentler ve LOB'lar

```bash
sqlplus -s / as sysdba @segment_sizes.sql PDB1 SPC
sqlplus -s / as sysdba @lob_inventory.sql PDB1 SPC
```

```text
SEGMENT_TYPE  SEGMENT_NAME                   TABLE_NAME  COLUMN_NAME  TABLESPACE_NAME      MB
------------- ------------------------------ ----------- ------------ --------------- -------
LOBSEGMENT    SYS_LOB0000076022C00003$$      T_DOC       BODY         SPC_DATA          320.0
TABLE         T_ORD                          T_ORD                    SPC_DATA          104.0
INDEX         T_ORD_CUST                     T_ORD                    SPC_DATA           12.0

OWNER  TABLE_NAME  COLUMN_NAME  SECUREFILE COMPRESSION DEDUPLICATION IN_ROW     MB
------ ----------- ------------ ---------- ----------- ------------- ------ ------
SPC    T_DOC       BODY         NO         NONE        NONE          NO      320.0
```

`SECUREFILE = NO` olan LOB'lar BasicFile'dır. 19c'de `db_securefile` varsayılanı `PREFERRED` olduğundan yeni LOB'lar SecureFile oluşur; BasicFile'lar genellikle eski sürümlerden taşınmış tablolardır.

**CLOB'lar sanıldığından iki kat yer kaplar.** Çok baytlı karakter setlerinde (AL32UTF8 gibi) CLOB içeriği karakter başına 2 bayt (AL16UTF16) saklanır. Lab'da 8000 karakterlik 20.000 CLOB 320 MB tuttu: 20.000 × 8000 × 2 bayt.

### 2.2 Bir tablonun içindeki boş alan

```bash
sqlplus -s / as sysdba @table_space_usage.sql PDB1 SPC T_ORD
```

Silme sonrası sipariş tablosu:

```text
TYPE   SEGMENT                          SIZE_MB   NEED_MB   FREE_MB FREE%  METHOD
TABLE  T_ORD                              104.0      24.4      79.6    77  DBMS_SPACE: full 0, fs1-4 0/0/0/12500 blocks
INDEX  T_ORD_CUST                          12.0       3.0       9.0    75  CREATE_INDEX_COST, from table statistics
```

Doküman tablosu (yarısı silinmiş BasicFile LOB):

```text
TYPE   SEGMENT                          SIZE_MB   NEED_MB   FREE_MB FREE%  METHOD
LOB    SYS_LOB0000076036C00003$$          320.0     152.6     167.4    52  BasicFile BODY, data from DBMS_LOB.GETLENGTH
```

`NEED_MB`, verinin yeniden düzenlendikten sonra yaklaşık ne kadar yer kaplayacağıdır. Her segment türü için farklı hesaplanır, çünkü lab'da `DBMS_SPACE.SPACE_USAGE` yalnızca tablolarda doğru sonuç verdi:

| Segment | Nasıl hesaplanıyor | Neden |
|---|---|---|
| Tablo | `DBMS_SPACE.SPACE_USAGE`'ın blok doluluk aralıkları (fs1–fs4), her aralığın üst sınırıyla | Lab'da tahmin 24,4 MB, move sonrası gerçek boyut 25 MB çıktı |
| Index | `DBMS_SPACE.CREATE_INDEX_COST`: index bugün sıfırdan oluşturulsa ne kadar yer tutardı (tablo istatistiklerinden) | `SPACE_USAGE` index'te silinmiş girdileri göstermedi: %75'i silinmiş index'in bütün blokları "full" göründü |
| BasicFile LOB | `SUM(DBMS_LOB.GETLENGTH)`; CLOB için gerekirse × 2 | `SPACE_USAGE` yarısı silinmiş LOB'u da tamamen dolu gösterdi |
| SecureFile LOB | Aynı veri boyutu, ayrıca `SPACE_USAGE`'ın SecureFile sürümünden kullanılan ve süresi dolmuş alan | |

Dikkat:
- **Index tahmini istatistiğe dayanır.** Silme sonrası istatistik toplanmamışsa yanlış olur. Lab'da silinmemiş bir PK index'i için 12 MB tahmin etti, gerçek boyut 8 MB'tı. Tahminin büyük çıkması güvenli taraftır.
- **LOB tahmini bütün satırları okur.** Çok büyük tablolarda yoğun olmayan bir saatte çalıştırın.
- **İstatistikten ipucu.** Silme sonrası istatistik toplanınca `dba_indexes.leaf_blocks` aynı kaldı (1463), `num_rows` dörtte birine indi (125.000). Satır sayısı düştüğü halde leaf blok sayısı düşmeyen index'ler adaydır.

---

## 3. Tablo: shrink mi, move mu?

Aynı tablo (%75'i silinmiş, 104 MB, 125.000 satır kalmış, 12 MB index) üzerinde:

| Yöntem | Süre | Tablo | Index | Redo | DML sırasında |
|---|---|---|---|---|---|
| `SHRINK SPACE COMPACT` + `SHRINK SPACE CASCADE` | 2,6 + 1,2 sn | 24,9 MB | 3,2 MB | **147 + 33 = 180 MB** | Ölçülmedi |
| `MOVE ONLINE` | 6,8 sn | 25 MB | 4 MB, `VALID` | 36 MB | Devam eder (UPDATE 0,01 sn) |
| `MOVE` (offline) | 0,6 sn | 25 MB | **`UNUSABLE`** | 26 MB | Bekler (UPDATE 3,7 sn bekledi) |

### 3.1 `SHRINK SPACE`

```sql
ALTER TABLE t_ord ENABLE ROW MOVEMENT;
ALTER TABLE t_ord SHRINK SPACE COMPACT;
ALTER TABLE t_ord SHRINK SPACE CASCADE;
```

- Satırları segmentin başına taşır, sonra boşalan kısmı bırakır. `COMPACT` yalnızca taşır, alanı bırakmaz; ikinci komut alanı bırakır. Lab'da sürenin ve redo'nun çoğu ilk adımdaydı (2,6 sn ve 147 MB'a karşı 1,2 sn ve 33 MB).
- `CASCADE` tabloya bağlı index'leri de küçültür.
- Satırların ROWID'leri değişir; bu yüzden `ROW MOVEMENT` açılmalıdır.
- **Çok redo üretir.** Satırlar tek tek silinip eklenir. Lab'da 25 MB'lık veri için 180 MB redo üretti, `MOVE ONLINE`'ın beş katı. Data Guard'da bu redo standby'a gider ve FRA'da arşiv olarak yer kaplar.

### 3.2 `MOVE ONLINE`

```sql
ALTER TABLE t_ord MOVE ONLINE;
```

- Tabloyu yeni extent'lere kopyalar, index'leri de bakımını yaparak taşır. Index'ler `VALID` kalır.
- Lab'da move sırasında başka bir oturumun UPDATE'i beklemeden çalıştı.
- İşlem süresince tablonun yeni kopyası için tablespace'te **ek yer gerekir**. Lab'da 25 MB'lık yeni kopya.
- Sıkıştırma da aynı komutla verilir (bkz. [5](#5-tablo-sıkıştırma)).

### 3.3 `MOVE` (offline)

```sql
ALTER TABLE t_ord MOVE;
```

En hızlısı, ama:
- İşlem süresince **DML bekler.** Lab'da 1 milyon satırlık tablo taşınırken UPDATE 3,7 saniye bekledi.
- Bütün index'ler `UNUSABLE` olur ve segmentleri silinir (`user_segments`'te görünmezler).
- `UNUSABLE` unique ya da primary key index'i olan tabloya **INSERT yapılamaz**:

  ```text
  ORA-01502: index 'SPC.O_PK_PK' or partition of such index is in unusable state
  ```

  Unique olmayan index'i `UNUSABLE` olan tabloya INSERT çalıştı, o index'in kolonuna göre filtreleyen sorgu da hata vermedi.
- Hemen ardından index'leri yeniden oluşturun:

  ```sql
  ALTER INDEX t_ord_cust REBUILD ONLINE;
  ```

Offline move'u yalnızca bakım penceresinde, index'leri hemen rebuild edecek şekilde kullanın. Diğer durumlarda `MOVE ONLINE` hem daha güvenli hem de redo açısından shrink'ten ucuzdur.

---

## 4. Index: coalesce, shrink, rebuild

Aynı index (%75'i silinmiş tablonun 12 MB'lık index'i, 125.000 girdi) üzerinde sırayla:

| Komut | Süre | Segment | Leaf blok | Redo |
|---|---|---|---|---|
| Başlangıç | | 12 MB | 1463 | |
| `ALTER INDEX ... COALESCE` | 0,55 sn | **12 MB** | 386 | 29,6 MB |
| `ALTER INDEX ... SHRINK SPACE` | 1,4 sn | 3,2 MB | | 5,2 MB |
| `ALTER INDEX ... REBUILD ONLINE` | 0,2 sn | 4 MB | 384 | 3,2 MB |

- **`COALESCE`** yarı boş leaf blokları birleştirir ama segmenti küçültmez; boşalan bloklar index'in içinde kalır. Index'in daha az blok okumasını sağlar, tablespace'e yer vermez.
- **`SHRINK SPACE`** birleştirir ve boşalan alanı tablespace'e verir.
- **`REBUILD ONLINE`** index'i sıfırdan yazar. En az redo'yu üretti. Sonuç `PCTFREE` (varsayılan %10) kadar boşlukla oluştuğundan shrink'ten biraz büyük çıktı.

### Index sıkıştırma

```sql
ALTER INDEX o_basic_i REBUILD ONLINE COMPRESS;
ALTER INDEX o_adv_i REBUILD ONLINE COMPRESS ADVANCED LOW;
```

İki kolonlu `(cust_id, status)` index'inde ikisi de 4 MB'ı 2 MB'a indirdi. Prefix sıkıştırma (`COMPRESS`, kolon sayısı verilmezse unique olmayan index'te bütün kolonlar) ek lisans istemez; `COMPRESS ADVANCED` ACO ister. Prefix sıkıştırma, baştaki kolonlarda çok tekrar eden değer olan index'lerde işe yarar.

---

## 5. Tablo sıkıştırma

### 5.1 Önce tahmin

`DBMS_COMPRESSION` tablonun bir örneğini geçici olarak sıkıştırıp oranı ölçer. Tablonun kendisine dokunmaz (PDB içinde):

```sql
SET SERVEROUTPUT ON
DECLARE
  b_cmp NUMBER; b_unc NUMBER; r_cmp NUMBER; r_unc NUMBER; ratio NUMBER; str VARCHAR2(200);
BEGIN
  DBMS_COMPRESSION.GET_COMPRESSION_RATIO('SPC_DATA', 'SPC', 'O_ADV', NULL, DBMS_COMPRESSION.COMP_ADVANCED,
    b_cmp, b_unc, r_cmp, r_unc, ratio, str, 1000000, DBMS_COMPRESSION.OBJTYPE_TABLE);
  DBMS_OUTPUT.PUT_LINE(str || ': ratio ' || ratio || ', blocks ' || b_unc || ' -> ' || b_cmp);
END;
/
```

```text
"Compress Advanced": ratio 3.4, blocks 544 -> 159
```

İlk argüman, deneme için kullanılacak geçici tablonun tablespace'idir. Index için `COMP_INDEX_ADVANCED_LOW` ve `OBJTYPE_INDEX` verilir; lab'da oran 1,9 çıktı (gerçekleşen 2).

### 5.2 BASIC ve ADVANCED

```sql
ALTER TABLE o_basic MOVE ONLINE ROW STORE COMPRESS BASIC;
ALTER TABLE o_adv MOVE ONLINE ROW STORE COMPRESS ADVANCED;
```

25 MB'lık (yeniden düzenlenmiş) tablo üzerinde:

| | Move sonrası | Redo | Ardından normal INSERT ile 125.000 satır |
|---|---|---|---|
| Sıkıştırmasız | 25 MB | 36 MB | +25 MB (50 MB) |
| `COMPRESS BASIC` | 6 MB | 17 MB | **+22 MB (28 MB)** |
| `COMPRESS ADVANCED` (ACO) | 8 MB | 18 MB | +7 MB (15 MB) |

**`BASIC` normal DML'i sıkıştırmaz.** Move ile yeniden yazılan satırlar sıkıştırıldı. Normal INSERT ile gelen satırlar sıkıştırılmadı; tablo neredeyse sıkıştırmasız hızda büyüdü. Bu yüzden `BASIC`, artık değişmeyen arşiv ve geçmiş tabloları içindir. Sürekli DML alan tablolarda sıkıştırmanın kalıcı olması için `ADVANCED` (ACO) gerekir.

Tablonun durumu: `SELECT table_name, compression, compress_for FROM dba_tables WHERE ...;`

---

## 6. LOB: BasicFile'dan SecureFile'a

Yarısı silinmiş 320 MB'lık BasicFile CLOB (gerçek veri 152,6 MB) üzerinde, her yöntem ayrı bir kopyada:

| Yöntem | Süre | Sonuç | Redo |
|---|---|---|---|
| BasicFile `SHRINK SPACE` (LOB `RETENTION` modunda) | 7–18 sn | **320 → 314 MB, kazanç yok** | Her denemede 175–218 MB |
| BasicFile `SHRINK SPACE` (`PCTVERSION 0` ile) | 8,2 sn | 158 MB | 205 MB |
| `MOVE ONLINE LOB ... STORE AS SECUREFILE` | 13,6 sn | 160 MB | 171 MB |
| `DBMS_REDEFINITION.REDEF_TABLE` ile SecureFile | 50 sn | 176 MB | 164 MB |
| `MOVE ONLINE ... SECUREFILE (COMPRESS MEDIUM DEDUPLICATE)` (ACO) | 8,6 sn | 2,1 MB | 15 MB |

### 6.1 BasicFile shrink ve RETENTION tuzağı

```sql
ALTER TABLE d_shrink MODIFY LOB (body) (SHRINK SPACE);
```

Lab'da bu komut dört kez çalıştırıldı, son ikisi silmeden 15 dakikadan (`undo_retention` = 900 sn) fazla sonra. Her seferinde yaklaşık 180 MB redo üretti ama LOB 314 MB'ın altına inmedi. LOB `RETENTION` modundaydı (`dba_lobs.retention_type = YES`, varsayılan). Silinen LOB'ların eski sürümleri tutulmaya devam etti.

LOB `PCTVERSION 0` yapılınca aynı komut LOB'u 158 MB'a indirdi:

```sql
ALTER TABLE d_shrink MODIFY LOB (body) (PCTVERSION 0);
ALTER TABLE d_shrink MODIFY LOB (body) (SHRINK SPACE);
ALTER TABLE d_shrink MODIFY LOB (body) (RETENTION);
```

`PCTVERSION 0`, LOB'un eski sürümlerinin hiç tutulmaması demektir. Shrink bitince `RETENTION`'a geri alın. Lab'da geri alındıktan sonra `dba_lobs` yine `RETENTION 900` gösterdi.

BasicFile'da kalmanın bir sebebi yoksa SecureFile'a çevirmek hem yeri geri alır hem de bu tuzaktan kurtarır.

### 6.2 `MOVE ONLINE` ile SecureFile'a

```sql
ALTER TABLE d_sf MOVE ONLINE LOB (body) STORE AS SECUREFILE;
```

- 320 MB'lık BasicFile LOB 160 MB'lık SecureFile oldu.
- Tablo ve index'ler `VALID` kaldı.
- Tek komut ve online olduğu için ilk tercih budur.
- Yeni LOB için tablespace'te verinin kendisi kadar ek yer gerekir.

### 6.3 `DBMS_REDEFINITION` ile

12.2'den beri tek adımlı bir yöntem var:

```sql
EXEC DBMS_REDEFINITION.REDEF_TABLE(uname => 'SPC', tname => 'D_REDEF', lob_store_as => 'SECUREFILE')
```

- Lab'da move'dan yavaştı (50 saniye, sonuç 176 MB).
- Primary key, grant'ler ve trigger taşındı.
- **Trigger `INVALID` kaldı.** İlk INSERT'te kendiliğinden derlendi ve doğru çalıştı. Yine de işlemden sonra geçersiz nesnelere bakın.
- `DBMS_REDEFINITION`, `MOVE ONLINE`'ın yapamadığı değişiklikler (kolon ekleme/çıkarma, partition'a çevirme) aynı anda yapılacaksa tercih edilir. Yalnızca LOB'u çevirmek için `MOVE ONLINE` yeterli.

### 6.4 SecureFile sıkıştırma ve deduplication (ACO)

Önce tahmin (PDB içinde; örnek sayısı tablodaki LOB sayısından büyük olursa `ORA-20000: Compression Advisor sample size exceeds the total number of non-null lobs` verir):

```sql
DECLARE
  b_cmp NUMBER; b_unc NUMBER; lobcnt NUMBER; ratio NUMBER; str VARCHAR2(200);
BEGIN
  DBMS_COMPRESSION.GET_COMPRESSION_RATIO('SPC_DATA', 'SPC', 'D_SFC', 'BODY', NULL,
    DBMS_COMPRESSION.COMP_LOB_MEDIUM, b_cmp, b_unc, lobcnt, ratio, str, 5000);
  DBMS_OUTPUT.PUT_LINE(str || ': ratio ' || ratio || ', lobs ' || lobcnt);
END;
/
```

```sql
ALTER TABLE d_sfc MOVE ONLINE LOB (body) STORE AS SECUREFILE (COMPRESS MEDIUM DEDUPLICATE);
```

Lab'da 320 MB → 2,1 MB oldu. **Bu rakam gerçekçi değil:** test verisi 200 farklı dokümanın tekrarından oluşuyordu ve hep aynı metni içeriyordu. Gerçek oranı kendi verinizde tahmin aracıyla ölçün.

### 6.5 SecureFile LOB'larda 19c'de shrink yok

```sql
ALTER TABLE d_sf MODIFY LOB (body) (SHRINK SPACE);
```

```text
ORA-10635: Invalid segment or tablespace type
```

`ALTER TABLE ... SHRINK SPACE CASCADE` hata vermedi. SecureFile LOB'un alanını geri almanın yolu yeniden `MOVE ONLINE LOB (...) STORE AS SECUREFILE`'dır. Lab'da 5000 LOB silinip hemen 5000 yenisi eklendiğinde boşalan alan tamamen yeniden kullanılmadı ve LOB 160 MB'tan 176 MB'a büyüdü. Ardından yapılan move onu yeniden 160 MB'a indirdi.

---

## 7. Yeri diske geri vermek: datafile resize

Segmentleri küçültmek tablespace'te yer açar ama datafile diskte aynı boyutta kalır. Datafile ancak **en sondaki kullanılan extent'e kadar** küçültülebilir.

```bash
sqlplus -s / as sysdba @datafile_resize_check.sql PDB1 SPC_DATA
```

```text
TABLESPACE_NAME  FILE_NAME                                           SIZE_MB   HWM_MB  SAVABLE_MB
---------------- ------------------------------------------------- --------- -------- -----------
SPC_DATA         /u01/oradata/.../o1_mf_spc_data_ol74ctw1_.dbf         2,400    2,323          77
```

Testlerden sonra dosya 2400 MB'tı ve içi büyük ölçüde boştu. Ama yalnızca 77 MB küçültülebiliyordu. Dosyanın sonunda ne olduğuna bakmak için (PDB içinde):

```sql
SELECT * FROM (
  SELECT e.owner, e.segment_name, e.segment_type, e.block_id,
         ROUND((e.block_id + e.blocks - 1) * 8 / 1024) end_mb
  FROM dba_extents e JOIN dba_data_files f ON f.file_id = e.file_id
  WHERE f.tablespace_name = 'SPC_DATA'
  ORDER BY e.block_id DESC)
WHERE ROWNUM <= 8;
```

```text
OWNER  SEGMENT_NAME               SEGMENT_TYPE   BLOCK_ID  END_MB
------ -------------------------- ------------ ---------- -------
SPC    SYS_IL0000076036C00003$$   LOBINDEX         297216    2323
SPC    SYS_LOB0000076040C00003$$  LOBSEGMENT       185728    1459
```

Tek bir LOB index extent'i (1 MB) dosyanın sonunda duruyordu; ondan önceki segment 1459 MB'ta bitiyordu. Bu, [6.1'de](#61-basicfile-shrink-ve-retention-tuzağı) shrink edilen BasicFile LOB'un index'iydi. `RESIZE 1500M` reddedildi:

```text
ORA-03297: file contains used data beyond requested RESIZE value
```

### 7.1 Recycle bin tuzağı

Sondaki extent'in tablosu `DROP TABLE` ile (purge'süz) silindi. Script ve `DBA_EXTENTS` artık o extent'i göstermedi; dosyanın 1459 MB'a inebileceğini söyledi. Ama `RESIZE 1460M` yine `ORA-03297` verdi. Silinen tablo recycle bin'deydi ve extent'leri hâlâ yer tutuyordu. `DBA_EXTENTS` recycle bin'deki nesneleri göstermez.

Script bu yüzden recycle bin'de yer tutan nesneleri de listeler:

```text
TABLESPACE_NAME   OBJECTS RECYCLEBIN_MB
---------------- -------- -------------
SPC_DATA                4           162
```

Recycle bin boşaltılınca resize çalıştı (2400 → 1460 MB):

```sql
PURGE TABLESPACE spc_data;
```

Recycle bin'deki nesne `FLASHBACK TABLE ... TO BEFORE DROP` ile geri alınabilecek son kopyadır. Purge etmeden önce kimsenin ona ihtiyacı olmadığından emin olun.

### 7.2 Sondaki segmenti taşımak

Dosyanın sonunda canlı bir segment varsa onu taşıyın. Lab'da sondaki SecureFile LOB taşındı ve yeni extent'leri dosyanın daha önündeki boş yere yazıldı:

```sql
ALTER TABLE d_sf MOVE ONLINE LOB (body) STORE AS SECUREFILE;
```

LOB 1459 MB'ta bitiyordu; taşındıktan sonra 981 MB'ta bitti. Sondaki nesne artık 1018 MB'ta biten bir tabloydu ve scriptin ürettiği komut çalıştı:

```sql
ALTER DATABASE DATAFILE '/u01/oradata/.../o1_mf_spc_data_ol74ctw1_.dbf' RESIZE 1018M;
```

Gerekirse aynı adım sondaki bir sonraki segment için tekrarlanır. Standby'daki karşılık gelen datafile da redo ile 1018 MB'a indi; standby'da ayrıca bir şey yapmak gerekmedi.

`datafile_resize_check.sql` `DBA_EXTENTS`'i okur. Çok sayıda extent'i olan büyük veritabanlarında yavaş çalışabilir.

---

## 8. Redo ve Data Guard

Yer kazanma işlemleri bol redo üretir. Primary'de üretilen her redo standby'a gider ve FRA'da arşiv olarak yer kaplar. Lab'da ölçülenler:

| İşlem | Kazanılan veri | Üretilen redo |
|---|---|---|
| Tablo `SHRINK SPACE COMPACT` + `CASCADE` | 25 MB tablo | 180 MB |
| Tablo `MOVE ONLINE` | 25 MB tablo | 36 MB |
| Tablo `MOVE ONLINE ... COMPRESS BASIC` | 25 → 6 MB | 17 MB |
| Index `COALESCE` / `SHRINK` / `REBUILD ONLINE` | 12 MB → 12 / 3,2 / 4 MB | 30 / 5 / 3 MB |
| BasicFile LOB `SHRINK SPACE` (her deneme) | 0–157 MB | 175–218 MB |
| LOB `MOVE ONLINE ... SECUREFILE` | 160 MB LOB | 171 MB |

Bir oturumun ürettiği redo:

```sql
SELECT ROUND(value/1048576, 1) redo_mb FROM v$mystat m JOIN v$statname n ON n.statistic# = m.statistic#
WHERE n.name = 'redo size';
```

Büyük bir yeniden düzenlemeden önce:
- FRA'da yeterli yer olduğuna bakın ([ORA- rehberi §7](../problems/ora_errors_quick_guide.md#7-fra-dolu-arşivleme-durdu-ora-00257--ora-19809--ora-16038)).
- Standby'ın redo'yu takip edebileceğine bakın.
- Tabloları tek seferde değil, birer birer yapın.

---

## 9. Sonrası

- **`UNUSABLE` index kalmadı mı?**

  ```sql
  SELECT owner, index_name, status FROM dba_indexes WHERE status = 'UNUSABLE';
  ```

- **Geçersiz nesne kalmadı mı?** (`DBMS_REDEFINITION` sonrası trigger'lar)

  ```sql
  SELECT owner, object_name, object_type FROM dba_objects WHERE status = 'INVALID';
  ```

- **Değişen LOB ayarları geri alındı mı?** (`PCTVERSION` → `RETENTION`)
- **ACO kullanılmadı mı?** Lisans yoksa `DBA_FEATURE_USAGE_STATISTICS`'e bakın.
- **Datafile'lar küçültüldü mü?** `datafile_resize_check.sql`
