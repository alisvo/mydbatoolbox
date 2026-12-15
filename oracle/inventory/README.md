# Veritabanı kimlik kartı

Her veritabanı için tek sayfalık bir kart: nerede çalıştığı, neyin üzerinde durduğu, nasıl yedeklendiği, kime ait olduğu. Bir olay anında aranan bilgilerin hepsi tek yerde olur. Örnek: restore için DBID ve backup'ların yeri ([../rman_backup/restore_recovery_runbook.md](../rman_backup/restore_recovery_runbook.md)), switchover için Data Guard yapısı ve servisler, uygulama ekibine ulaşmak için iletişim bilgisi.

| Dosya | Ne işe yarar |
|---|---|
| [db_inventory.sh](db_inventory.sh) | Kartı üretir: sunucu bilgilerini toplar, `db_inventory.sql`'i çalıştırır, sonuna elle doldurulacak bölümü ekler |
| [db_inventory.sql](db_inventory.sql) | Veritabanından toplanan bölümler. `.sh`'in yanında durmalı |
| [db_inventory_template.md](db_inventory_template.md) | Kartın boş hali, script'in çalıştırılamadığı yerler için |

> **Kartları bu repoya koymayın.** Host adları, IP'ler, DBID, şema ve servis adları içerirler. Ekibin kapalı wiki'sinde veya private bir repoda tutun.

---

## Çalıştırma

Veritabanı sunucusunda, `oracle` kullanıcısıyla:

```bash
./db_inventory.sh <ORACLE_SID> [çıktı_dizini]
```

```bash
./db_inventory.sh ORCL /home/oracle/inventory
# /home/oracle/inventory/ol9dg1_ORCL_DG1_20261215.md
```

Dosya adı `<host>_<db_unique_name>_<tarih>.md` biçimindedir; çıktı olarak bu yolu yazar. Lab'da 5 saniye sürdü.

Gereksinimler:

- **Oracle 19c ve üzeri.** `v$instance.version_full` ve `edition` 18c'de, `LISTAGG(DISTINCT ...)` 19c'de geldi.
- **OS authentication ile SYSDBA:** `sqlplus / as sysdba` çalışmalı.
- **`ORACLE_HOME`:** `/etc/oratab`'dan SID ile bulunur. Bulunamazsa RAC tarzı adlarda sondaki numara atılarak denenir (`ORCL1` → `ORCL`, `ORCL_1` → `ORCL`). O da olmazsa çalışan `pmon` sürecinden okunur. Ortam değişkeni gerekmez; cron'dan çalıştırılabilir.
- **Veritabanı açık olmalı** (`READ WRITE` veya `READ ONLY`). Mount durumundaki bir standby için script hata verip çıkar; o veritabanının bilgileri primary'nin kartında görünür. Active Data Guard standby'da (`READ ONLY WITH APPLY`) çalışır.

Kart, çalıştırıldığı anı gösterir: o an bağlı olmayan bir observer veya kapalı bir PDB kartta öyle görünür. Patch, switchover ve büyük değişikliklerden sonra, bir de belirli aralıklarla (ör. ayda bir) yeniden üretin ve "Elle doldurulacak" bölümünü eski karttan taşıyın.

---

## Kartın bölümleri

### Sunucu (shell)

| Alan | Neden önemli |
|---|---|
| Host, IP, işletim sistemi, kernel, CPU, RAM | Sunucunun kendisi; yeni bir sunucuya taşırken veya kapasite planlarken |
| `ORACLE_HOME`, `ORACLE_BASE`, oratab satırı | Hangi home'dan çalıştığı; birden fazla home olan sunucularda özellikle |
| OPatch sürümü ve `opatch lspatches` | Home'a kurulu patch'ler. Veritabanı tarafındaki "Son datapatch" ile birlikte okunur: ikisi farklıysa datapatch çalıştırılmamış olabilir |
| Listener'lar | Çalışan her listener, hangi home'dan çalıştığı ve dinlediği portlar |
| Dosya sistemleri | `df -hP` (tmpfs hariç) |
| Cron işleri | Oracle kullanıcısının cron'unda `rman`, `backup`, `expdp`, `monitor` geçen satırlar; backup'ın ne zaman ve hangi script'le alındığını gösterir |

### Veritabanı ve container'lar

DB adları ve **DBID**, sürüm ve edition, son başarılı datapatch, karakter seti, blok boyutu, archivelog / force logging / flashback, RAC olup olmadığı, TDE wallet durumu (`NOT_AVAILABLE`: wallet yok). Container tablosu her PDB'nin açılış durumunu ve boyutunu gösterir.

DBID, controlfile ve spfile'ın birlikte kaybolduğu durumda autobackup'ı bulmak için gerekir; kartın en önemli satırlarından biridir.

### Depolama

- **Boyutlar:** datafile ve tempfile toplamları, datafile'ların durduğu dizinler.
- **Redo:** online ve standby redo log sayısı ve boyutu, grup başına üye sayısı. Tek üyeli bir grup, bir disk kaybında veri kaybı demektir.
- **Controlfile kopyaları:** yolları, bir arada listelenir.
- **FRA:** doluluk ve geri kazanılabilir alan yüzdeleri.
- **Block change tracking ve flashback retention.**
- **ASM disk grupları** (varsa).
- **Son 7 günün günlük archivelog hacmi:** FRA'nın ve Data Guard ağının boyutlandırılması için gerçek veri.

### Yedekleme

Bu veritabanında çalışan son başarılı RMAN işleri (tür başına: full, incremental, archivelog...), son başarısız iş ve varsayılandan farklı RMAN ayarları.

- **Kaynak:** Bilgiler controlfile'dan gelir; `control_file_record_keep_time`'dan eski işler görünmez.
- **Standby'da alınan backup'lar:** Primary'nin kartında "kayıt yok" görünür, standby'ın kartına bakın. Lab'da durum tam olarak böyleydi.

### Data Guard

Rol, koruma modu, broker, yapılandırmadaki veritabanları, Fast-Start Failover durumu (hedef, threshold, observer'ın host'u veya bağlı olmadığı) ve redo gönderilen hedefler.

### Servisler

Her container'daki servisler ve o an çalışıp çalışmadıkları. Uygulamaların bağlandığı servis adları buradadır; switchover sonrası hangi servisin hangi rolde açılacağını kontrol etmek için de kullanılır.

### Uygulama şemaları ve DB link'ler

Oracle'ın kendi kullanıcıları hariç bütün kullanıcılar (`oracle_maintained = 'N'`): durum, default tablespace, kapladığı alan. Common kullanıcılar (`C##...`) her container'da ayrı satırdır.

- **Kapalı (`MOUNTED`) PDB'ler:** Kullanıcıları listede görünmez.
- **DB link'ler:** Bu veritabanının dışarıya olan bağımlılıklarıdır; şifreler gösterilmez.

### Varsayılandan farklı parametreler

`v$parameter`'da `isdefault = 'FALSE'` olanlar, instance (CDB root) düzeyinde. PDB içinde ayrıca değiştirilmiş parametreler bu listede yoktur.

### Elle doldurulacak

Script'in bilemeyeceği her şey:

- uygulama ve iş sahibi,
- iletişim,
- kritiklik, RPO / RTO,
- bakım penceresi,
- backup'ın ikinci kopyasının yeri,
- son restore testi,
- bağımlılıklar, bilinen sorunlar,
- değişiklik geçmişi.

Boş bırakılan bir kart yarım bir karttır; özellikle "son başarılı restore testi" satırı boşsa, backup'ın işe yarayıp yaramadığı bilinmiyor demektir.

---

## Test

Lab'da, 19.31 RU'lu bir CDB'nin primary'sinde ve Active Data Guard standby'ında, boş bir ortamla (`env -i`, cron'daki gibi) çalıştırıldı. Test edilen durumlar:

- **Doğru çıkan değerler:**
  - Türkçe karakterler: ilk denemede bozuktu; script artık `NLS_LANG`'i kendisi ayarlıyor.
  - Standby'da alınan backup'lar ve standby'a özel RMAN ayarları.
  - Primary'de "kayıt yok" mesajı.
  - Geçici bir DB link.
  - Standby'daki archivelog hacmi: yerel hedef standby'da `LOCAL` olarak görünür, `PRIMARY` değil.
- **Hata ile çıkan durumlar:** Mount'taki standby, olmayan bir SID ve parametresiz çalıştırma beklendiği gibi açıklayıcı bir hata ile çıktı.
- **Test edilmeyen ortamlar:** ASM'li, RAC ve non-CDB veritabanları. Lab'da bu ortamlar olmadığı için denenmedi.
