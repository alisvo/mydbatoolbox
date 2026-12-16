# Veritabanı yavaş veya takıldı: ilk müdahale

"Sistem yavaş" veya "uygulama dondu" denildiğinde ilk dakikalarda sırayla ne yapılacağı. Amaç kök sebebi kesin olarak bulmak değil; neyin zamanı yediğini görmek, varsa engeli kaldırmak ve sonraki inceleme için kanıt toplamak.

Bu dokümandaki her adım, Oracle 19c (19.31 RU) CDB + PDB üzerinde ilgili durum gerçekten oluşturularak denendi:
- iki oturumla CPU yükü,
- üç oturumluk bir kilit zinciri,
- istatistik bozulması yüzünden değişen bir plan,
- `ALTER SYSTEM SUSPEND`.

---

## Lisans

Teşhis araçlarının bir kısmı Enterprise Edition'a ek, ayrı satılan paketler gerektirir. Kullanmadan önce lisansınızı bilin.

| Araç | Gerekli lisans |
|---|---|
| `V$SESSION`, `V$SQL`, `V$SQLSTATS`, `DBMS_XPLAN.DISPLAY_CURSOR`, `oradebug hanganalyze` | Ek lisans gerekmez |
| SQL plan baseline (`DBMS_SPM`), `DBMS_STATS.RESTORE_TABLE_STATS`, `DBMS_SHARED_POOL.PURGE` | Ek lisans gerekmez |
| `V$ACTIVE_SESSION_HISTORY` (ASH), `DBA_HIST_*`, AWR ve ASH raporları | Diagnostics Pack |
| SQL Monitor (`V$SQL_MONITOR`), SQL Tuning Advisor | Tuning Pack |

`control_management_pack_access` parametresi hangi paketlerin kullanılabildiğini gösterir; varsayılanı `DIAGNOSTIC+TUNING`'dir. Lisansınız yoksa bu parametreyi `NONE` yapmanız önerilir.

Bu klasördeki üç script yalnızca ek lisans gerektirmeyen görünümleri kullanır:

| Script | Ne gösterir |
|---|---|
| [active_sessions.sql](active_sessions.sql) | Şu an aktif oturumların neyi beklediğinin özeti, ve aktif oturumlarla başkasını bekleten boştaki oturumların listesi |
| [blocking_tree.sql](blocking_tree.sql) | Kilit zinciri ağaç olarak, kilitli nesne, kök engelleyici oturumlar ve onlar için hazır `CANCEL SQL` / `KILL SESSION` komutları |
| [top_sql_now.sql](top_sql_now.sql) | `V$SESSION`'ı saniyede bir örnekleyerek (varsayılan 30 saniye) zamanın hangi SQL'e ve hangi beklemeye gittiği. ASH'in lisanssız, kısa süreli karşılığı |

Üçü de CDB root'tan `sqlplus / as sysdba @<script>` ile çalıştırılır ve bütün PDB'leri görür. `top_sql_now.sql` örnekleme süresini parametre olarak alır: `@top_sql_now.sql 15`.

---

## 1. İlk iki dakika: veritabanı ne yapıyor?

```bash
sqlplus -s / as sysdba @active_sessions.sql
```

İlk tablo, aktif oturumların ne yaptığını gruplar. `ON CPU`, oturumun beklemediği, çalıştığı anlamına gelir. Lab'da iki oturum ağır bir sorgu çalıştırırken çıktı şöyleydi:

```
CONTAINER  WAIT_CLASS     EVENT                                      SESSIONS
---------- -------------- ---------------------------------------- ----------
PDB1       ON CPU         ON CPU                                            2
```

İkinci tablo her oturumu gösterir:
- `sql_id`,
- beklediği olay ve süresi (`wait_s`),
- mevcut çağrının süresi (`call_s`),
- kim tarafından bekletildiği (`blocker`, `final_blocker`),
- program ve makine.

Başkasını bekleten oturumlar **boşta (`INACTIVE`) olsalar bile** listeye girer. Tipik örnek: commit'i unutulmuş bir transaction.

Neye göre yön verilir:

| Gördüğünüz | Sonraki adım |
|---|---|
| Çok sayıda `enq: TX - row lock contention`, dolu `blocker` kolonu | [Bölüm 2](#2-kilit-zinciri) |
| `ON CPU` veya I/O beklemeleri, aynı birkaç `sql_id` | [Bölüm 3](#3-zamanı-hangi-sql-yiyor) |
| Tek bir SQL eskisinden çok daha yavaş | [Bölüm 4](#4-plan-değişikliği) |
| Normal bağlantı bile zorlukla açılıyor, her şey duruyor | [Bölüm 5](#5-takılmış-veritabanı-hanganalyze) |

Ayrıca kontrol edilecek: CPU sayısı (`top_sql_now.sql` başlığında yazar), sunucunun kendisi (`top`, `vmstat`, `iostat`) ve alert log. Ortalama aktif oturum sayısı sürekli CPU sayısının üzerindeyse sunucu yetişemiyor demektir.

---

## 2. Kilit zinciri

```bash
sqlplus -s / as sysdba @blocking_tree.sql
```

Lab'da kurulan zincir:
- **A:** İki satırı güncelleyip commit etmeden boşta bekliyor.
- **B:** Başka bir satırı kilitleyip A'nın satırını bekliyor.
- **C:** B'nin satırını bekliyor.

Çıktı:

```
TREE        CONTAINER  SERIAL# USERNAME STATUS   EVENT                           WAIT_S SQL_ID        LOCKED_OBJECT
----------- ---------- ------- -------- -------- ------------------------------- ------ ------------- -------------
289         PDB1         34452 PERF     INACTIVE SQL*Net message from client        309 91acq8uy049mg
  38        PDB1         15092 PERF     ACTIVE   enq: TX - row lock contention      163 6yrb7kkf2gaz4 PERF.ORDERS
    282     PDB1          5375 PERF     ACTIVE   enq: TX - row lock contention      305 b6gk0bz21x9yf PERF.ORDERS
```

- **Ağacın en solundaki oturum kök engelleyicidir.** Bu örnekte 309 saniyedir boşta (`INACTIVE`, `SQL*Net message from client`), yani bir transaction açık bırakılmış.
- **`LOCKED_OBJECT`:** Bekleyen oturumun hangi tablodaki satırı beklediği.
- **`SQL_ID`:** Boştaki oturum için son çalıştırdığı SQL'dir (`prev_sql_id`). Kilidi hangi işlemin aldığını gösterir.

Script'in ikinci kısmı kök engelleyicinin programını, makinesini, OS kullanıcısını ve kaç oturumu beklettiğini gösterir. Bu bilgilerle uygulama ekibine "şu makinedeki şu program commit etmiyor" diyebilirsiniz. Son kısım hazır komutları üretir:

```sql
alter system cancel sql '289,34452';
alter system kill session '289,34452' immediate;
```

**`CANCEL SQL` ile `KILL SESSION` farkı (lab'da görüldü):**

- **`ALTER SYSTEM CANCEL SQL 'sid,serial#'` (18c+):** Oturumun **o an çalışan** SQL'ini durdurur, oturum açık kalır. Oturumdaki kullanıcı `ORA-01013: user requested cancel of current operation` alır.
  - **Transaction'ı geri almaz, aldığı kilitleri bırakmaz.** Lab'da ortadaki B'nin bekleyen `UPDATE`'i iptal edildi; B'nin önceden kilitlediği satırı bekleyen C beklemeye devam etti, B boşta bekleyen yeni kök oldu.
  - **Boştaki bir oturumda işe yaramaz**, çünkü çalışan bir SQL'i yoktur.
- **`ALTER SYSTEM KILL SESSION 'sid,serial#' IMMEDIATE`:** Oturumu sonlandırır, transaction geri alınır, kilitler bırakılır.
  - **CDB root'tan PDB'deki bir oturum için de çalıştı**; container değiştirmeye gerek yok.
  - B kill edilince zincir tamamen çözüldü.

Kill etmeden önce, kök engelleyicinin ne yaptığını ve sahibini (program, makine) not edin. Büyük bir transaction'ın geri alınması uzun sürebilir; o sırada kilitler hâlâ tutulur.

---

## 3. Zamanı hangi SQL yiyor?

### 3.1 Lisans gerektirmeyen yol

```bash
sqlplus -s / as sysdba @top_sql_now.sql 15
```

Lab'da, iki oturum ağır bir sorguyu çalıştırırken:

```
15 seconds sampled, once per second, 30 samples. Average active sessions: 2.0. CPUs: 2.

Samples   %    Container  SQL_ID        Event / ON CPU                            SQL text
------- -----  ---------- ------------- ----------------------------------------- ----------------------------------------
     30  100%  PDB1       19tsq1amng48p ON CPU                                    SELECT COUNT(*) FROM PERF.NUMS A, PERF.NUMS B WHERE MOD(A.N
```

**Ortalama aktif oturum (average active sessions):** Örnek sayısının saniye sayısına bölümü, yani aynı anda kaç oturumun ortalama olarak iş yaptığı. Bu örnekte 2 CPU'lu sunucuda 2,0; CPU tamamen dolu.

### 3.2 ASH ile (Diagnostics Pack gerekir)

ASH, aktif oturumları saniyede bir kendisi örnekler. Geriye dönük bakılabilir, olay başladıktan sonra script çalıştırmak gerekmez:

```sql
SELECT nvl(c.name, '-') container, h.sql_id, nvl(h.event, 'ON CPU') event, count(*) samples,
       round(count(*) / (5 * 60), 2) avg_active_sessions
  FROM v$active_session_history h
  LEFT JOIN v$containers c ON c.con_id = h.con_id
 WHERE h.sample_time > systimestamp - INTERVAL '5' MINUTE
 GROUP BY nvl(c.name, '-'), h.sql_id, nvl(h.event, 'ON CPU')
 ORDER BY samples DESC
 FETCH FIRST 10 ROWS ONLY;
```

Lab'da aynı yük altında `19tsq1amng48p` / `ON CPU` en üstteydi.

### 3.3 Bulunan SQL hakkında

Çalıştırma başına süre, CPU ve okunan blok; her child cursor ve planı için ayrı:

```sql
SELECT child_number, plan_hash_value, executions,
       round(elapsed_time / nullif(executions, 0) / 1000) ms_per_exec,
       round(cpu_time / nullif(executions, 0) / 1000) cpu_ms_per_exec,
       round(buffer_gets / nullif(executions, 0)) gets_per_exec,
       to_char(last_active_time, 'YYYY-MM-DD HH24:MI:SS') last_active
  FROM v$sql
 WHERE sql_id = '19tsq1amng48p';
```

Çalışan plan (tahmini değil, gerçekten kullanılan):

```sql
SELECT * FROM table(dbms_xplan.display_cursor('19tsq1amng48p', NULL, 'TYPICAL'));
```

Bind değişkenli sorgularda `'TYPICAL +PEEKED_BINDS +NOTE'` planın hangi bind değerine göre seçildiğini ve baseline kullanılıp kullanılmadığını da gösterir.

---

## 4. Plan değişikliği

**Belirti:** Dün hızlı çalışan bir sorgu bugün yavaş; kodda değişiklik yok. Lab'da bir tablonun istatistikleri, tablo boşken toplanmış gibi (0 satır) ayarlandı ve bind değişkenli bir sorgu şöyle değişti:

| | Plan | Okunan blok / çalıştırma | Süre / çalıştırma |
|---|---|---|---|
| Önce | `2050863288`, indeks | 13 | 0,4 ms |
| Sonra | `630573765`, full table scan | 15.507 | 23 ms |

### 4.1 Teşhis

Bölüm 3.3'teki sorgu. Aynı `sql_id` için farklı `plan_hash_value`'lar ve aralarındaki `gets_per_exec` farkı plan değişikliğini gösterir. Eski plan artık cache'te olmayabilir; AWR varsa (Diagnostics Pack) `DBA_HIST_SQLSTAT`'ta geçmiş planlar görünür.

İstatistik ne zaman değişti:

```sql
SELECT stats_update_time FROM dba_tab_stats_history
 WHERE owner = 'PERF' AND table_name = 'ORDERS' ORDER BY stats_update_time;

SELECT num_rows, blocks, last_analyzed FROM dba_tab_statistics
 WHERE owner = 'PERF' AND table_name = 'ORDERS';
```

### 4.2 Düzeltme A: istatistikleri önceki haline döndürmek

Sebep istatistikse kalıcı çözüm budur. Değişiklikten hemen önceki ana dönülür:

```sql
DECLARE
  v_ts TIMESTAMP WITH TIME ZONE;
BEGIN
  SELECT max(stats_update_time) INTO v_ts
    FROM dba_tab_stats_history WHERE owner = 'PERF' AND table_name = 'ORDERS';
  dbms_stats.restore_table_stats('PERF', 'ORDERS',
                                 as_of_timestamp => v_ts - INTERVAL '1' SECOND,
                                 no_invalidate   => FALSE);
END;
/
```

Lab'da tablo ve **indeks** istatistikleri birlikte eski değerlerine döndü (500.000 satır). Sorgu bir sonraki çalışmasında indeksli plana geçti (14 blok/çalıştırma).

İstatistiklerin tekrar bozulmaması için sebebi de bulun. Örneğin istatistik boşaltılmış bir staging tablosunda toplanıyorsa, o tablonun istatistiklerini kilitlemek gerekebilir (`DBMS_STATS.LOCK_TABLE_STATS`).

### 4.3 Düzeltme B: SQL plan baseline ile iyi plana sabitlemek

İstatistikleri değiştiremediğinizde veya hemen bir çözüm gerektiğinde. İyi plan cache'te yoksa hint'li bir sorguyla üretilir ve orijinal sorgunun baseline'ına eklenir.

1. Hint'li sorguyu çalıştırıp iyi planın `sql_id` ve `plan_hash_value`'sunu alın. **Hint'li sorgu, orijinaliyle aynı tablo adlarını ve takma adlarını kullanmalı**, sadece hint farklı olmalı:

   ```sql
   SELECT /*+ index(orders orders_cust_ix) */ /* plan_fix */ sum(amount) FROM perf.orders WHERE customer_id = :c;

   SELECT sql_id, plan_hash_value FROM v$sql
    WHERE sql_text LIKE 'SELECT /*+ index(orders orders_cust_ix) */ /* plan_fix */%';
   ```

   Lab'da ilk denemede hint'li sorgu tabloya `o` takma adını veriyordu (`FROM perf.orders o`, hint `index(o ...)`), orijinalde takma ad yoktu. Baseline oluştu ama kullanılmadı; `DISPLAY_CURSOR` notunda şu yazdı: `Failed to use SQL plan baseline for this statement`. Takma ad eşitlenince çalıştı.

2. Orijinal sorgunun mevcut (kötü) planını yükleyip baseline'ı oluşturun, sonra o planı kapatın. Ardından iyi planı aynı `sql_handle`'a ekleyin:

   ```sql
   DECLARE
     v_handle VARCHAR2(30);
     n        PLS_INTEGER;
   BEGIN
     n := dbms_spm.load_plans_from_cursor_cache(sql_id => '076hvb7fbns5z');
     SELECT sql_handle INTO v_handle FROM dba_sql_plan_baselines
      WHERE sql_text LIKE 'select /* plan_test */%' AND rownum = 1;
     FOR p IN (SELECT plan_name FROM dba_sql_plan_baselines WHERE sql_handle = v_handle) LOOP
       n := dbms_spm.alter_sql_plan_baseline(sql_handle => v_handle, plan_name => p.plan_name,
                                             attribute_name => 'ENABLED', attribute_value => 'NO');
     END LOOP;
     n := dbms_spm.load_plans_from_cursor_cache(sql_id          => '1ssd5xgb0mfzv',
                                                plan_hash_value => 2050863288,
                                                sql_handle      => v_handle);
   END;
   /
   ```

   `076hvb7fbns5z` orijinal sorgu, `1ssd5xgb0mfzv` hint'li sorgu, `2050863288` iyi plan.

3. Kontrol: sorgu bir sonraki çalışmasında baseline'ı kullanmalı.

   ```sql
   SELECT child_number, plan_hash_value, sql_plan_baseline FROM v$sql WHERE sql_id = '076hvb7fbns5z';
   SELECT * FROM table(dbms_xplan.display_cursor('076hvb7fbns5z', NULL, 'BASIC +NOTE'));
   ```

   Lab'da yeni child cursor `2050863288` planıyla açıldı (23 blok/çalıştırma); notta `SQL plan baseline SQL_PLAN_... used for this statement` yazdı.

Baseline, sorunun kalıcı çözümü değil bir bandajdır. Kök sebep giderilince kaldırın:

```sql
DECLARE n PLS_INTEGER;
BEGIN
  n := dbms_spm.drop_sql_plan_baseline(sql_handle => 'SQL_8a8013d4c7fc6d76');
END;
/
```

### 4.4 Tek bir cursor'ı plan cache'ten atmak

Sorgunun yeniden parse edilmesini sağlar: bütün shared pool'u boşaltmadan, sadece o SQL için.

```sql
DECLARE
  v_name VARCHAR2(100);
BEGIN
  SELECT address || ',' || hash_value INTO v_name FROM v$sqlarea WHERE sql_id = '076hvb7fbns5z';
  dbms_shared_pool.purge(v_name, 'C');
END;
/
```

Lab'da cursor tamamen silindi (`V$SQL`'de 0 satır). Ancak sorgu yeniden parse edildiğinde **aynı planı** seçti; çünkü planı belirleyen şey (istatistikler, peek edilen bind değeri) değişmemişti. Purge, kötü plan yanlış bir bind değeriyle parse edilmekten kaynaklanıyorsa işe yarar. İstatistik sorununu çözmez.

---

## 5. Takılmış veritabanı: hanganalyze

Her şey duruyorsa, Oracle Support'a gidecek en değerli kanıt bir hang analizidir: kimin kimi beklediğini zincirler halinde yazar.

**Normal SYSDBA bağlantısı açılabiliyorsa:**

```
sqlplus / as sysdba
SQL> oradebug setmypid
SQL> oradebug hanganalyze 3
SQL> oradebug tracefile_name
```

**Sadece `sqlplus -prelim` ile bağlanılabiliyorsa:** `-prelim` oturum açmadan doğrudan SGA'ya bağlanır, SQL çalıştıramaz. Bu bağlantıdan `setmypid` + `hanganalyze` **çalışmaz**; ekranda `Statement processed.` yazar, ama trace'e yalnızca şu düşer:

```
ERROR: Can not perform hang analysis dump without a process
       state object and a session state object.
```

Komutu Oracle'ın DIAG arka plan sürecine yaptırın:

```
sqlplus -prelim / as sysdba
SQL> oradebug setorapname diag
SQL> oradebug dump hanganalyze 3
SQL> oradebug tracefile_name
```

Trace, DIAG sürecinin dosyasına yazılır (`<SID>_diag_<pid>.trc`).

**Çıktı:** Lab'da, iki oturumlu bir kilit zinciri varken iki yol da aynı zinciri yazdı:

```
Chain 1 Signature: 'SQL*Net message from client'<='enq: TX - row lock contention'
```

Bekleyen oturum `enq: TX - row lock contention` bekliyor; onu bekleten oturum boşta (`SQL*Net message from client`). Trace'te zincirdeki her oturumun SID'i, SQL'i ve programı ayrıntılı yazar.

---

## 6. Sonrası için kayıt

Olay bitince, sonradan inceleyebilmek ve tekrarını önlemek için şunları not edin:

- olayın başlangıç ve bitiş zamanı,
- etkilenen `sql_id`'ler ve `plan_hash_value`'lar (önce/sonra),
- kök engelleyici oturumun programı, makinesi ve OS kullanıcısı,
- yapılan müdahaleler (kill edilen oturumlar, geri yüklenen istatistikler, eklenen baseline'lar) ve zamanları,
- üretilen trace dosyalarının yolları.

Diagnostics Pack varsa olayın zaman aralığı için AWR ve ASH raporu alın (`@?/rdbms/admin/awrrpt.sql`, `@?/rdbms/admin/ashrpt.sql`).
