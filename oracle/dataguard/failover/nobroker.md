# Oracle 19c Database Failover Adımları (Broker Yok / Manual)

Failover işlemi, Primary veritabanının kurtarılamadığı (Disaster) senaryolarda Standby veritabanının Production olarak (Primary rolünde) hizmete alınması için kullanılır.

---

## 1. Eski Primary'nin Kapalı Olduğundan Emin Olma

Failover'dan sonra eski primary kendi başına açılırsa iki ayrı primary oluşur (split brain) ve uygulamanın bir kısmı yanlış veritabanına yazabilir. Sunucuya erişilebiliyorsa instance kapatılır ve otomatik başlatma (systemd, Oracle Restart, `/etc/oratab`) devre dışı bırakılır. Erişilemiyorsa sunucunun kapalı olduğu sanallaştırma/donanım tarafından doğrulanır.

---

## 2. (Mümkünse) Kalan Redo'yu Göndermek (Primary Üzerinde)

Primary açılamıyor ama en azından `MOUNT` moda alınabiliyorsa, henüz gönderilmemiş redo standby'a aktarılabilir. Standby'da redo apply bu sırada çalışıyor olmalıdır.

> **DİKKAT:** Primary'ye hiçbir şekilde ulaşılamıyorsa bu adımı atlayıp Adım 3'e geçin.

```sql
STARTUP MOUNT;
ALTER SYSTEM FLUSH REDO TO '<standby_db_unique_name>';
SHUTDOWN IMMEDIATE;
```

`FLUSH REDO` hatasız biterse veri kaybı olmaz. Sonrasında primary tekrar **açılmaz**.

---

## 3. Eksik Log Kontrolü (Standby Üzerinde)

Buradan sonraki bütün adımlar **standby sunucusunda** yapılır.

```sql
SELECT thread#, low_sequence#, high_sequence# FROM v$archive_gap;
```

Satır dönerse eksik archive log'lar primary'den, yedekten veya başka bir standby'dan kopyalanıp kaydedilir ve sorgu tekrarlanır:

```sql
ALTER DATABASE REGISTER PHYSICAL LOGFILE '<archive_log_yolu>';
```

Eksik log bulunamıyorsa failover yine yapılabilir, ama veri kaybı olur.

---

## 4. Recovery'yi Durdurma ve Failover

```sql
ALTER DATABASE RECOVER MANAGED STANDBY DATABASE CANCEL;
ALTER DATABASE FAILOVER TO <standby_db_unique_name>;
```

Normal yol budur. Standby'a ulaşmış bütün redo uygulanır ve rol `PRIMARY` olur. Komut hata verirse alert log'a bakılır, sebep giderilir ve **aynı komut tekrar çalıştırılır**.

### Son çare: ACTIVATE

Hata giderilemiyorsa ve **veri kaybı kabul ediliyorsa**:

```sql
ALTER DATABASE ACTIVATE PHYSICAL STANDBY DATABASE;
```

> `ACTIVATE`, standby'a ulaşmış ama henüz uygulanmamış redo'yu beklemez. `FAILOVER TO` denenmeden kullanılmaz.

---

## 5. Yeni Primary Veritabanını Açma

```sql
ALTER DATABASE OPEN;
SELECT name, db_unique_name, open_mode, database_role FROM v$database;
```

*Beklenen:* `OPEN_MODE = READ WRITE`, `DATABASE_ROLE = PRIMARY`

---

## 6. Failover Sonrası

1. **Tam yedek:** Vakit kaybetmeden tam yedek alınır. Failover yeni bir incarnation açmış olabilir: `SELECT incarnation#, resetlogs_time, status FROM v$database_incarnation;`
2. **Uygulama bağlantıları:** Servislerin yeni primary'de açık olduğu ve uygulamanın bağlandığı kontrol edilir.
3. **Diğer standby'lar:** Varsa redo apply'ları yeniden başlatılır: `ALTER DATABASE RECOVER MANAGED STANDBY DATABASE DISCONNECT;`

---

## 7. Eski Primary'yi Standby Olarak Geri Kazanma

**Ön şart:** Eski primary'de `Flashback Database` failover'dan **önce** açık olmalı ve flashback log'ları failover anına kadar uzanmalıdır. Aksi halde standby yeniden kurulur (RMAN duplicate).

**Yeni primary'de** rol değişim SCN'i alınır:

```sql
SELECT TO_CHAR(standby_became_primary_scn) AS scn FROM v$database;
```

**Eski primary'de** (sadece `MOUNT`, kesinlikle `OPEN` değil):

```sql
STARTUP MOUNT;
FLASHBACK DATABASE TO SCN <scn>;
ALTER DATABASE CONVERT TO PHYSICAL STANDBY;
SHUTDOWN IMMEDIATE;
STARTUP MOUNT;
```

**Yeni primary'de** redo gönderimi kontrol edilir. Hedef `DEFER` ise veya hata durumundaysa açılır:

```sql
ALTER SYSTEM SET log_archive_dest_state_2 = ENABLE;
ALTER SYSTEM SWITCH LOGFILE;
SELECT dest_id, status, error FROM v$archive_dest_status WHERE dest_id = 2;
```

**Yeni standby'da** redo apply başlatılır:

```sql
ALTER DATABASE RECOVER MANAGED STANDBY DATABASE DISCONNECT;
SELECT name, action FROM v$dataguard_process WHERE name = 'MRP0';
SELECT name, value FROM v$dataguard_stats WHERE name IN ('transport lag', 'apply lag');
```

*Beklenen:* `MRP0` satırı görünür, iki gecikme de sıfıra yakındır.
