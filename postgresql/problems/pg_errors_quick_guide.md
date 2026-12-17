# Sık görülen PostgreSQL hataları: hızlı rehber

Her hata için: tam mesaj, sunucu logunda ne göründüğü, sebebi bulmak için bakılacak yer ve çözüm. Buradaki her mesaj Docker'da PostgreSQL 17.12 üzerinde gerçekten üretildi; çözümler de aynı ortamda denendi.

| Mesaj (başı) | Bölüm |
|---|---|
| `remaining connection slots are reserved for roles with the SUPERUSER attribute`, `sorry, too many clients already`, `too many connections for role` | [2](#2-bağlantı-sayısı) |
| `password authentication failed`, `no pg_hba.conf entry`, `role ... does not exist`, `database ... does not exist`, `is not permitted to log in`, `permission denied for database` | [3](#3-giriş-hataları) |
| `relation ... does not exist`, `permission denied for schema / table / sequence` | [4](#4-nesne-bulunamadı-ve-yetki) |
| `duplicate key value violates unique constraint` (yüklemeden sonra), `invalid byte sequence for encoding "UTF8"` | [5](#5-veri-yükleme) |
| `could not extend file ... No space left on device`, `PANIC: could not write to file "pg_wal/..."` | [6](#6-disk-dolu) |
| `pg_wal` büyüyor, `invalidating obsolete replication slot` | [7](#7-pg_wal-büyüyor) |
| `out of shared memory` / `max_locks_per_transaction` | [8](#8-out-of-shared-memory) |
| `temporary file size exceeds temp_file_limit` | [9](#9-temp_file_limit) |
| `canceling statement due to statement timeout / lock timeout`, `terminating connection due to idle-in-transaction / idle-session timeout` | [10](#10-timeout-mesajları) |
| `deadlock detected` | [11](#11-deadlock) |
| `could not serialize access due to concurrent update` | [12](#12-serialization-hatası) |
| `canceling statement due to conflict with recovery` (standby) | [13](#13-standbyda-conflict-with-recovery) |
| `server closed the connection unexpectedly`, `terminated by signal 9`, `the database system is not yet accepting connections` | [14](#14-bir-sunucu-süreci-öldü) |

---

## 1. Hata nerede görünür?

İstemcinin gördüğü mesaj çoğu zaman eksiktir; asıl sebep sunucu logundadır.

| Durum | İstemci | Sunucu logu |
|---|---|---|
| Yanlış parola, süresi dolmuş parola, parolası olmayan kullanıcı | Üçünde de aynı: `password authentication failed for user "app"` | `DETAIL` satırında gerçek sebep ([3](#3-giriş-hataları)) |
| Deadlock | Yalnızca kendi tarafı ve `HINT: See server log for query details.` | İki sürecin de sorgu metni |
| Bozuk `pg_hba.conf` satırıyla reload | Hiçbir şey: `pg_reload_conf()` `t` döndü | `invalid authentication method "scram-sha256"` |

Logda kim, hangi veritabanı ve hangi süreç olduğunu görmek için:

```
log_line_prefix = '%m [%p] %q%u@%d '
```

Bu rehberdeki log satırları bu ayarla alındı: `2026-12-17 15:04:15.639 UTC [144] app@appdb FATAL: ...`

---

## 2. Bağlantı sayısı

`max_connections = 20`, `superuser_reserved_connections = 3` ile:

| Kim, ne zaman | Mesaj |
|---|---|
| Normal kullanıcı, 17 bağlantı doluyken | `FATAL: remaining connection slots are reserved for roles with the SUPERUSER attribute` |
| Superuser, ayrılmış 3 yer de doluyken | `FATAL: sorry, too many clients already` |
| `ALTER ROLE app CONNECTION LIMIT 1` olan kullanıcının ikinci bağlantısı | `FATAL: too many connections for role "app"` |

Normal kullanıcılar dolduğunda superuser yine de bağlanabildi: müdahale için o yer ayrılmıştır, uygulama kullanıcısına superuser vermeyin.

Kim tutuyor:

```sql
SELECT usename, datname, state, count(*)
FROM pg_stat_activity
WHERE backend_type = 'client backend'
GROUP BY 1, 2, 3
ORDER BY 4 DESC;

SELECT current_setting('max_connections')::int                AS max_connections,
       current_setting('superuser_reserved_connections')::int AS reserved_for_superuser,
       count(*) FILTER (WHERE backend_type = 'client backend') AS client_connections
FROM pg_stat_activity;

SELECT rolname, rolconnlimit FROM pg_roles WHERE rolconnlimit <> -1;
```

`idle` bağlantılar çoğunluktaysa sorun uygulamanın bağlantı havuzudur; `max_connections`'ı büyütmek yerine havuz boyutunu küçültün. Çok sayıda `idle in transaction` varsa [10](#10-timeout-mesajları)'daki timeout'lara bakın. `max_connections` değişikliği restart ister.

---

## 3. Giriş hataları

| İstemcinin gördüğü | Logdaki `DETAIL` | Sebep ve çözüm |
|---|---|---|
| `password authentication failed for user "app"` | `Connection matched file ".../pg_hba.conf" line 128: "host all all all scram-sha-256"` | Parola yanlış |
| `password authentication failed for user "app"` | `User "app" has an expired password.` | `VALID UNTIL` geçmiş: `ALTER ROLE app VALID UNTIL 'infinity';` |
| `password authentication failed for user "nopw"` | `User "nopw" has no password assigned.` | Parola hiç verilmemiş |
| `password authentication failed for user "nopw"` | `User "nopw" does not have a valid SCRAM secret.` | Parola `md5` ile saklanmış, `pg_hba.conf` satırı `scram-sha-256` istiyor. Parolayı `password_encryption = 'scram-sha-256'` iken yeniden vermek düzeltti |
| `no pg_hba.conf entry for host "172.17.0.2", user "app", database "appdb", no encryption` | | Bu adres / kullanıcı / veritabanı için `pg_hba.conf`'ta satır yok |
| `role "nosuchuser" does not exist` | | Kullanıcı adı yanlış |
| `database "nosuchdb" does not exist` | | Veritabanı adı yanlış |
| `role "app" is not permitted to log in` | | `NOLOGIN`: `ALTER ROLE app LOGIN;` |
| `permission denied for database "appdb"` | `User does not have CONNECT privilege.` | `GRANT CONNECT ON DATABASE appdb TO other;` |
| `connection to server at "127.0.0.1", port 5999 failed: Connection refused` | (log yok) | Sunucu o portta dinlemiyor ya da kapalı |

Bir kullanıcının parola durumu:

```sql
SELECT rolname, rolcanlogin, rolvaliduntil,
       rolpassword IS NULL      AS no_password,
       left(rolpassword, 14)    AS method
FROM pg_authid
WHERE rolname = 'app';
```

**`pg_hba.conf` değiştirdikten sonra:** reload hatalı satır içeren dosyayı **hiç yüklemedi**, eski kurallarla çalışmaya devam etti. `pg_reload_conf()` yine de `t` döndü. Her reload'dan sonra:

```sql
SELECT line_number, error FROM pg_hba_file_rules WHERE error IS NOT NULL;
```

Docker'daki `postgres` imajında `127.0.0.1` için `trust` satırı vardır: aynı makineden `-h 127.0.0.1` ile yanlış parolayla bile bağlanıldı. Parola testlerini makinenin gerçek IP'sinden yapın.

---

## 4. Nesne bulunamadı ve yetki

**`relation "orders" does not exist`:**
- Tablo `public` dışında bir şemadaysa ve `search_path` onu içermiyorsa. `SHOW search_path;` → `"$user", public`. Ya `sales.orders` yazın ya da `SET search_path = sales, public;`.
- Tablo tırnaklı ve büyük harfle oluşturulmuşsa (`CREATE TABLE "Customers"`): `SELECT * FROM Customers` → `relation "customers" does not exist`. Tırnaksız adlar küçük harfe çevrilir; `"Customers"` diye yazmak gerekir.

**Yetki zinciri.** Yeni bir kullanıcının `sales.orders`'a satır ekleyebilmesi için sırayla şu hatalar alındı:

| Hata | Gereken |
|---|---|
| `permission denied for schema sales` | `GRANT USAGE ON SCHEMA sales TO other;` |
| `permission denied for table orders` | `GRANT SELECT, INSERT ON sales.orders TO other;` |
| `permission denied for sequence orders_id_seq` | `GRANT USAGE ON SEQUENCE sales.orders_id_seq TO other;` (`serial` / `bigserial` kolonu için) |

**`permission denied for schema public`:** PostgreSQL 15'ten beri `public` şemasında herkes tablo oluşturamaz; PG17'de veritabanı sahibi olmayan kullanıcı `CREATE TABLE` yapınca bu hatayı aldı. Gerekiyorsa `GRANT CREATE ON SCHEMA public TO kullanıcı;`, daha iyisi uygulamaya kendi şemasını verin.

Bir kullanıcının bütün yetkileri için [misc/check_all_privs_of_user.sql](../misc/check_all_privs_of_user.sql).

---

## 5. Veri yükleme

**Yüklemeden sonra `duplicate key value violates unique constraint "orders_pkey"`.** `id`'leri açıkça verilerek 99 satır yüklendi (`INSERT ... (id, cust)`); sequence bundan habersiz 2'de kaldı. Sonraki normal `INSERT`:

```
ERROR:  duplicate key value violates unique constraint "orders_pkey"
DETAIL:  Key (id)=(2) already exists.
```

Sequence'i tablodaki en büyük değere getirin:

```sql
SELECT setval(pg_get_serial_sequence('sales.orders', 'id'), (SELECT max(id) FROM sales.orders));
```

Sonraki `INSERT` 101'i aldı. `pg_restore` sequence'leri kendisi ayarlar; bu sorun elle ya da başka araçla yapılan yüklemelerde çıkar.

**`invalid byte sequence for encoding "UTF8": 0xe9`.** UTF8 veritabanına Latin-1 (ISO-8859-1) dosya yüklenince:

```
ERROR:  invalid byte sequence for encoding "UTF8": 0xe9
CONTEXT:  COPY imp, line 1: "caf\xe9"
```

Dosyanın kodlamasını söyleyin, PostgreSQL çevirir. İkisi de çalıştı, `café` doğru yüklendi:

```bash
psql -d appdb -c "\copy imp from '/tmp/l1.csv' with (encoding 'LATIN1')"
PGCLIENTENCODING=LATIN1 psql -d appdb -c "\copy imp from '/tmp/l1.csv'"
```

---

## 6. Disk dolu

### 6.1 Veri dosyalarının diski

40 MB'lık bir diskteki tablespace'e 1 milyon satır yüklenirken:

```
ERROR:  could not extend file "pg_tblspc/16411/PG_17_202406281/16385/16412": No space left on device
HINT:  Check free disk space.
```

- Hata yalnızca o işlemi geri aldı; başka tablolar ve sunucu çalışmaya devam etti.
- **Geri alınan `INSERT`'in yazdığı sayfalar diskte kaldı:** tabloda 0 satır vardı ama disk hâlâ %100 doluydu.
- **Disk doluyken `VACUUM` da çalışmadı:** `could not extend file ".../16412_vm": No space left on device`. Visibility map dosyasını büyütemedi.
- **Çözüm:** tabloyu yeri olan bir tablespace'e taşımak diski anında boşalttı:

```sql
ALTER TABLE big SET TABLESPACE pg_default;
```

Bu komut tabloyu hedefe kopyalar; hedefte tablo kadar yer olmalı. Diğer seçenekler: diski büyütmek ya da aynı diskteki PostgreSQL'e ait olmayan dosyaları silmek.

### 6.2 `pg_wal`'ın diski

`pg_wal` 150 MB'lık ayrı bir diskte, arşivleme bozukken (`archive_command = 'false'`) veri yüklendi:

```
PANIC:  could not write to file "pg_wal/xlogtemp.120": No space left on device
LOG:  server process (PID 120) was terminated by signal 6: Aborted
LOG:  terminating any other active server processes
...
FATAL:  could not write to file "pg_wal/xlogtemp.123": No space left on device
LOG:  shutting down due to startup process failure
LOG:  database system is shut down
```

- **Sunucu tamamen kapandı** ve yer açılmadan tekrar başlamadı: açılıştaki kurtarma da WAL yazmak zorunda.
- Aynı diskteki 20 MB'lık başka bir dosya silinince sunucu açıldı. Commit edilmiş 1,2 milyon satırın hepsi yerindeydi; PANIC anında çalışan `INSERT` geri alındı.
- Açıldıktan sonra 8 WAL dosyası arşivlenmeyi bekliyordu. `archive_command` düzeltilip `CHECKPOINT` çalıştırılınca disk %96'dan %43'e indi.

**`pg_wal` içindeki dosyaları elle silmeyin.** Yer açmak için o diskteki başka dosyaları silin ya da diski büyütün; sonra WAL'ı neyin tuttuğunu bulun ([7](#7-pg_wal-büyüyor)).

---

## 7. pg_wal büyüyor

WAL dosyaları ancak arşivlendikten ve hiçbir replication slot'un ihtiyacı kalmadıktan sonra silinir ya da yeniden kullanılır.

**Arşivleme başarısız:** [backup/archive_status.sql](../backup/archive_status.sql) `FAILING` gösterir; logda `archive command failed with exit code 1`. Ayrıntı: [backup_restore_runbook.md](../backup/backup_restore_runbook.md#43-arşivleme-bozulursa).

**Kullanılmayan slot.** Bağlanmayan bir standby'ın fiziksel slot'u varken yaklaşık 160 MB veri yüklendi:

| | `pg_wal` |
|---|---|
| Önce | 112 MB |
| Slot dururken, checkpoint sonrası | 272 MB; slot 257 MB WAL tutuyor (`wal_status = reserved`) |

```sql
SELECT slot_name, slot_type, active, wal_status,
       pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), restart_lsn)) AS wal_held
FROM pg_replication_slots
ORDER BY restart_lsn;
```

Slot'un ne kadar WAL tutabileceğine sınır koymak için `max_slot_wal_keep_size` (reload yeter). `64MB` ayarlanıp biraz daha veri yüklenince:

```
LOG:  invalidating obsolete replication slot "old_standby"
DETAIL:  The slot's restart_lsn 0/15017A0 exceeds the limit by 246409312 bytes.
HINT:  You might need to increase "max_slot_wal_keep_size".
```

Slot `wal_status = lost`, `invalidation_reason = wal_removed` oldu. Bu slot'u kullanan, o sırada kapalı olan bir standby açılınca sürekli şunu yazdı:

```
FATAL:  could not receive data from WAL stream: ERROR:  requested WAL segment 000000010000000000000027 has already been removed
```

Standby'ın ihtiyaç duyduğu WAL artık yok; yeniden kurulması gerekir. Sınır, primary'nin diskini korumak için standby'ı feda etmektir.

**`pg_wal` hemen küçülmez.** Slot silinip checkpoint alındıktan sonra da `pg_wal` 320 MB'ta kaldı: `max_wal_size`'ın (varsayılan 1 GB) altındaki dosyalar silinmek yerine yeniden kullanılmak üzere saklanır.

```sql
SELECT pg_size_pretty(sum(size)) AS pg_wal_size, count(*) AS files FROM pg_ls_waldir();
```

---

## 8. out of shared memory

2.500 partition'lı bir tablonun bütün partition'larını tek transaction'da oluştururken 2.365.'de:

```
ERROR:  out of shared memory
HINT:  You might need to increase "max_locks_per_transaction".
```

Kilit tablosu bütün sunucu için ortaktır; boyutu yaklaşık `max_locks_per_transaction × (max_connections + max_prepared_transactions)` kadar nesnedir:

```sql
SELECT current_setting('max_locks_per_transaction')::int
       * (current_setting('max_connections')::int
          + current_setting('max_prepared_transactions')::int) AS lock_slots;
```

`max_locks_per_transaction` 64'ten 128'e çıkarılıp **restart** edildikten sonra aynı 2.500 partition tek transaction'da oluştu. Aynı transaction'da çok sayıda tabloya ya da partition'a dokunan işler bu sınıra takılabilir.

---

## 9. temp_file_limit

`work_mem`'e sığmayan sıralama ve hash'ler diske geçici dosya yazar. `temp_file_limit = '10MB'` ile büyük bir sıralama:

```
ERROR:  temporary file size exceeds temp_file_limit (10240kB)
```

Sınır tek bir sürecin geçici dosyalarının toplamı içindir. Sorgu gerçekten bu kadar veri sıralıyorsa sorguyu ya da index'i düzeltin; sınırı kaldırmak diski doldurma riskini geri getirir.

---

## 10. Timeout mesajları

| Ayar | Mesaj | Ne olur |
|---|---|---|
| `statement_timeout` | `ERROR: canceling statement due to statement timeout` | Sorgu iptal, bağlantı açık kalır |
| `lock_timeout` | `ERROR: canceling statement due to lock timeout` | Kilidi bekleyen sorgu iptal |
| `idle_in_transaction_session_timeout` | `FATAL: terminating connection due to idle-in-transaction timeout` | Bağlantı kapanır, transaction geri alınır |
| `idle_session_timeout` | `FATAL: terminating connection due to idle-session timeout` | Transaction dışında boşta bekleyen bağlantı kapanır |

İlk ikisi `ERROR`'dır, bağlantı kullanılabilir kalır. Son ikisi `FATAL`'dır: istemci sonraki komutta `server closed the connection unexpectedly` görür. Bu mesajı alan uygulama bağlantı havuzunda öldürülmüş bir bağlantıyı kullanıyor olabilir.

Hepsi kullanıcı ya da veritabanı bazında ayarlanabilir, ör. `ALTER ROLE app SET statement_timeout = '30s';`. Uzun açık transaction'ların VACUUM'a etkisi: [space/bloat_reclaim_runbook.md](../space/bloat_reclaim_runbook.md#2-vacuum-ölü-satırları-neden-silemiyor).

---

## 11. Deadlock

İki oturum iki satırı ters sırada güncelledi. PostgreSQL `deadlock_timeout` (varsayılan 1 sn) sonra birini seçip iptal etti, diğeri commit etti. İstemci:

```
ERROR:  deadlock detected
DETAIL:  Process 49 waits for ShareLock on transaction 804; blocked by process 50.
HINT:  See server log for query details.
```

Sunucu logu iki tarafı da gösterir:

```
DETAIL:  Process 49 waits for ShareLock on transaction 804; blocked by process 50.
        Process 50 waits for ShareLock on transaction 805; blocked by process 49.
        Process 49: update acc set bal = bal + 1 where id = 1;
        Process 50: update acc set bal = bal + 1 where id = 2;
CONTEXT:  while updating tuple (0,1) in relation "acc"
```

Çözüm uygulamada: aynı satırları her yerde aynı sırada güncellemek (ör. `ORDER BY id` ile `SELECT ... FOR UPDATE`) ve iptal edilen transaction'ı yeniden denemek.

---

## 12. Serialization hatası

`REPEATABLE READ` transaction bir satırı okudu; başka bir oturum aynı satırı güncelleyip commit etti; ilk transaction satırı güncellemeye çalışınca:

```
ERROR:  could not serialize access due to concurrent update
```

`REPEATABLE READ` kullanan uygulama bu hatayı beklemeli ve transaction'ı baştan tekrarlamalıdır. Aynı senaryo varsayılan `READ COMMITTED` ile tekrarlandı: hata çıkmadı, ikinci güncelleme güncel satır üzerinden devam etti ve iki artış da uygulandı (100 → 115).

---

## 13. Standby'da conflict with recovery

Standby `max_standby_streaming_delay = '2s'`, `hot_standby_feedback = off`:

| Primary'de olan | Standby'daki sorgu |
|---|---|
| Sorgunun okuduğu tabloda `DELETE` + `VACUUM` | ~4 sn sonra `ERROR: canceling statement due to conflict with recovery`, `DETAIL: User query might have needed to see row versions that must be removed.` |
| Sorgunun okuduğu tabloda `TRUNCATE` | ~4 sn sonra aynı hata, `DETAIL: User was holding a relation lock for too long.` |

Standby, primary'den gelen değişikliği uygulamak için sorguyu en fazla `max_standby_streaming_delay` kadar bekler, sonra iptal eder.

- **`hot_standby_feedback = on`** (standby'da, reload yeter) ile ilk senaryo tekrarlandı: sorgu 8 saniyesini tamamladı. Bedeli: standby'daki uzun sorgular primary'de VACUUM'u bekletir ([space/bloat_reclaim_runbook.md](../space/bloat_reclaim_runbook.md#2-vacuum-ölü-satırları-neden-silemiyor)).
- `max_standby_streaming_delay`'i büyütmek sorgulara zaman tanır ama standby o süre kadar geride kalabilir.
- `hot_standby_feedback = on` iken de primary'deki `TRUNCATE` standby'daki sorguyu aynı şekilde iptal ettirdi (`User was holding a relation lock for too long.`): kilit çakışmalarını bu ayar çözmez.

---

## 14. Bir sunucu süreci öldü

Bir bağlantının süreci `kill -9` ile öldürüldü (işletim sisteminin bellek yetmeyince süreç öldürmesi de aynı sinyaldir):

```
LOG:  server process (PID 64) was terminated by signal 9: Killed
LOG:  terminating any other active server processes
LOG:  all server processes terminated; reinitializing
LOG:  database system was not properly shut down; automatic recovery in progress
LOG:  redo starts at 0/171FDFA8
...
LOG:  database system is ready to accept connections
```

- **Yalnızca o bağlantı değil, bütün bağlantılar düştü.** Öldürülen süreçle ilgisi olmayan başka bir oturum da `server closed the connection unexpectedly` aldı; bazıları önce `WARNING: terminating connection because of crash of another server process` gördü.
- Kurtarma sürerken yeni bağlantılar: `FATAL: the database system is not yet accepting connections`, `DETAIL: Consistent recovery state has not been yet reached.`
- Birkaç saniye sonra sunucu kendiliğinden açıldı; commit edilmemiş işler geri alındı.

Logda `terminated by signal 9` görürseniz önce işletim sisteminin loguna bakın; `signal 6: Aborted` ile birlikte bir `PANIC` satırı varsa sebep odur ([6.2](#62-pg_walın-diski)).

Transaction ID wraparound uyarıları için: [tuning/xid_wraparound_check.sql](../tuning/xid_wraparound_check.sql).
