# SQL Server Always On: T-SQL ile Manuel Yük Devretme (Failover)

Bu doküman, SQL Server Always On Availability Groups (AG) yapısında, veri kaybı olmadan planlı bir el ile yük devretme (**Planned Manual Failover**) işleminin T-SQL kullanılarak nasıl yapılacağını adım adım açıklamaktadır.

> T-SQL ile failover işlemi yapmak, genellikle SSMS Arayüzü (GUI) kullanmaktan daha hızlıdır.

Senaryomuzda:
- **Mevcut Primary:** `PROD03`
- **Hedef Secondary (Yeni Primary Olacak):** `PROD04`
- **AG ismi:** `[AG_ISMI_BURAYA]` (Object Explorer → **Always On High Availability → Availability Groups** altında görülebilir)

---

## ⚠️ Ön Koşullar (Prerequisites)

- AG bir Windows Server Failover Cluster üzerinde olmalıdır (`cluster_type_desc = WSFC`). `EXTERNAL` (Linux / Pacemaker) AG'lerde failover T-SQL ile değil cluster yöneticisiyle (`pcs`) yapılır. `NONE` (cluster'sız, read-scale) AG'lerde `FAILOVER` komutu yoktur; orada veri kaybı olmadan geçiş için ayrı bir prosedür gerekir.
- **Hem primary hem hedef replica** **Synchronous-Commit** modunda olmalıdır. Bir secondary ancak primary de senkron moddaysa `SYNCHRONIZED` olur; sadece hedefi senkron moda almak yetmez.
- Hedef replica'daki **tüm** veritabanları **`SYNCHRONIZED`** ve **`HEALTHY`** olmalıdır.
- Hedefteki **redo kuyruğu** küçük olmalıdır. Yeni primary, veritabanlarını açmadan önce bekleyen redo'nun tamamını uygular; kuyruk büyükse failover sırasındaki kesinti o kadar uzar.
- AG dışında kalan nesneler (SQL login'ler, Agent job'lar, linked server'lar, credential'lar) hedef sunucuda da tanımlı olmalıdır. SQL login'lerin **SID**'leri iki sunucuda aynı olmalıdır; aksi halde failover sonrası kullanıcılar "orphan" kalır.
- Uygulamalar sunucu ismine değil **Listener**'a bağlanıyor olmalıdır (multi-subnet ortamda `MultiSubnetFailover=True`).
- Failover sırasında primary'deki aktif bağlantılar kopar; uygun bir bakım penceresi seçin.

---

## 🚀 Failover Adımları

### Adım 1: Ön Kontrol

Aşağıdaki sorgularda `AG_ISMI_BURAYA` yerine AG adını yazın. Sunucuda birden fazla AG varsa filtre olmadan sonuçlar karışır.

**PROD03 (Primary)** üzerinde cluster tipini ve replica modlarını kontrol edin:

```sql
SELECT ag.name AS ag_name,
       ag.cluster_type_desc,
       ar.replica_server_name,
       ar.availability_mode_desc,
       ar.failover_mode_desc
FROM sys.availability_replicas ar
JOIN sys.availability_groups ag ON ag.group_id = ar.group_id
WHERE ag.name = N'AG_ISMI_BURAYA';
```

`cluster_type_desc` `WSFC` değilse bu runbook'u kullanmayın. (Kolon SQL Server 2017'de geldi; 2016'da AG'ler zaten yalnızca WSFC üzerinde çalışır, satırı silip sorguyu öyle çalıştırın.) **PROD03** veya **PROD04** `ASYNCHRONOUS_COMMIT` ise failover'dan önce ikisini de senkron moda alın (iki komut da **PROD03** üzerinde) ve veritabanlarının `SYNCHRONIZED` olmasını bekleyin:

```sql
ALTER AVAILABILITY GROUP [AG_ISMI_BURAYA]
MODIFY REPLICA ON N'PROD03' WITH (AVAILABILITY_MODE = SYNCHRONOUS_COMMIT);

ALTER AVAILABILITY GROUP [AG_ISMI_BURAYA]
MODIFY REPLICA ON N'PROD04' WITH (AVAILABILITY_MODE = SYNCHRONOUS_COMMIT);
```

Hangi replica'nın modunu değiştirdiğinizi not edin; Adım 4'te geri alacaksınız.

**PROD04 (Hedef)** üzerinde veritabanlarının failover'a hazır olduğunu doğrulayın:

```sql
SELECT ag.name AS ag_name,
       DB_NAME(drs.database_id) AS database_name,
       drs.synchronization_state_desc,
       drs.synchronization_health_desc,
       drcs.is_failover_ready,
       drs.log_send_queue_size AS log_send_queue_kb,
       drs.redo_queue_size     AS redo_queue_kb,
       drs.redo_rate           AS redo_rate_kb_per_sec,
       CAST(drs.redo_queue_size * 1.0 / NULLIF(drs.redo_rate, 0) AS decimal(10,1)) AS est_redo_sec
FROM sys.dm_hadr_database_replica_states drs
JOIN sys.availability_groups ag
    ON ag.group_id = drs.group_id
JOIN sys.dm_hadr_database_replica_cluster_states drcs
    ON drcs.replica_id = drs.replica_id
   AND drcs.group_database_id = drs.group_database_id
WHERE drs.is_local = 1
  AND ag.name = N'AG_ISMI_BURAYA';
```

Tüm satırlarda `SYNCHRONIZED`, `HEALTHY` ve `is_failover_ready = 1` görülmelidir. Biri bile `0` ise failover yapmayın.

`est_redo_sec`, bekleyen redo'nun kabaca kaç saniye süreceğini gösterir; failover sırasında veritabanları en az bu kadar kapalı kalır. Değer yüksekse (ör. yoğun bir index bakımından sonra) kuyruğun erimesini bekleyin. `redo_rate` boşsa redo şu an çalışmıyordur, yalnızca `redo_queue_kb`'ye bakın.

---

### Adım 2: Failover Komutunu Çalıştırın

Failover komutu her zaman **hedef sunucu** (yeni Primary olacak sunucu) üzerinden çalıştırılır. SSMS'te **PROD04**'e bağlanıp `master` veritabanı seçiliyken (AG komutları başka veritabanında `Msg 35208` verir):

```sql
-- DİKKAT: Bu komut mutlaka hedef Secondary sunucuda (örn: PROD04) çalıştırılmalıdır!
ALTER AVAILABILITY GROUP [AG_ISMI_BURAYA] FAILOVER;
```

> ⛔ `FORCE_FAILOVER_ALLOW_DATA_LOSS` **planlı failover için kullanılmaz**; yalnızca primary'nin tamamen kaybedildiği felaket senaryolarında, veri kaybı göze alınarak kullanılır.

---

### Adım 3: İşlemi Doğrulayın

**PROD04** üzerinde replica rollerini kontrol edin:

```sql
SELECT ag.name AS ag_name,
       ar.replica_server_name,
       rs.role_desc,
       rs.connected_state_desc,
       rs.synchronization_health_desc
FROM sys.dm_hadr_availability_replica_states rs
JOIN sys.availability_replicas ar ON ar.replica_id = rs.replica_id
JOIN sys.availability_groups ag ON ag.group_id = rs.group_id
WHERE ag.name = N'AG_ISMI_BURAYA';
```

Veritabanı bazında senkronizasyonu kontrol edin (eski primary'nin secondary olarak veri almaya başladığını görmek için):

```sql
SELECT ar.replica_server_name,
       DB_NAME(drs.database_id) AS database_name,
       drs.synchronization_state_desc,
       drs.is_suspended,
       drs.log_send_queue_size,
       drs.redo_queue_size
FROM sys.dm_hadr_database_replica_states drs
JOIN sys.availability_replicas ar ON ar.replica_id = drs.replica_id
JOIN sys.availability_groups ag ON ag.group_id = drs.group_id
WHERE ag.name = N'AG_ISMI_BURAYA'
ORDER BY ar.replica_server_name, database_name;
```

Listener üzerinden bağlanarak yeni primary'ye yönlendirildiğinizi doğrulayın:

```sql
SELECT @@SERVERNAME;   -- PROD04 dönmeli
```

**Beklenen Çıktı:**

| Kontrol | Değer |
|---|---|
| PROD04 `role_desc` | `PRIMARY` |
| PROD03 `role_desc` | `SECONDARY` |
| `connected_state_desc` | `CONNECTED` |
| `synchronization_health_desc` | `HEALTHY` |
| Veritabanları | `SYNCHRONIZED`, `is_suspended = 0` |
| Listener üzerinden `@@SERVERNAME` | `PROD04` |

> Data movement `SUSPENDED` görünüyorsa ilgili veritabanı için secondary'de `ALTER DATABASE [DB_ISMI] SET HADR RESUME;` çalıştırın.

---

### Adım 4: Failover Sonrası

- Adım 1'de async → sync değişikliği yaptıysanız, değiştirdiğiniz replica'ları eski moda geri alın. Komutlar artık yeni primary **PROD04** üzerinde çalıştırılır: `ALTER AVAILABILITY GROUP [AG_ISMI_BURAYA] MODIFY REPLICA ON N'<replica>' WITH (AVAILABILITY_MODE = ASYNCHRONOUS_COMMIT);`
- Agent job'ların yeni primary'de çalıştığını, eski primary'de ise hata vermediğini kontrol edin (job'larda `sys.fn_hadr_is_primary_replica('DB_ISMI')` kontrolü önerilir).
- Uygulama bağlantılarını ve backup job'larını (`automated_backup_preference`) kontrol edin.
- **Geri dönüş (Failback):** Aynı adımlar bu kez **PROD03** üzerinden çalıştırılarak yapılır.
