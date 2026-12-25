# Oracle yama scripti (`oracle_patch.sh`)

Bu script, bir Oracle sunucusuna **Release Update (RU)**, **OJVM** ve **one-off** yamalarını baştan sona kurar. Elle yapıldığında on beş yirmi adım tutan işi tek komuta indirir:

1. Neyin kurulu olduğuna ve neyin eksik olduğuna bakar
2. Her şeyi veritabanı **çalışırken** kontrol eder ve hazırlar
3. Veritabanını durdurur, yamaları kurar, yeniden açar
4. Veritabanının içindeki değişiklikleri yapar (`datapatch`) ve sonucu doğrular

Yapılacak bir şey yoksa hiçbir şeyi durdurmaz. Bu yüzden art arda çalıştırmak zararsızdır.

```bash
/root/oracle_patch.sh --analyze   # sadece bak, hiçbir şeyi değiştirme
/root/oracle_patch.sh             # yamala
```

Kesintiyi kısaltmak isterseniz yamayı home'un bir kopyasına kurup veritabanını oraya taşıyabilir: [Out-of-place](#out-of-place-yeni-bir-homea-yama-kurmak).

> Oracle Linux 9 üzerinde, bir Data Guard (broker) çiftinde denendi: 19.31'den 19.33'e geçiş ve 19.33 üzerine Aralık 2026 MRP'si. Out-of-place yöntemi aynı geçişle Oracle Linux 8 üzerinde denendi.

---

## Bilmeniz gereken kelimeler

| Kelime | Anlamı |
|---|---|
| **ORACLE_HOME** (home) | Oracle yazılımının kurulu olduğu klasör |
| **RU** (Release Update) | Oracle'ın üç ayda bir çıkardığı ana yama paketi. `19.31` gibi numaralar bunu gösterir |
| **OJVM** | Veritabanının içindeki Java için ayrı bir yama. RU ile aynı dönemlerde çıkar |
| **Combo** | RU ile OJVM'in tek zip'te gelen hâli |
| **One-off** | Tek bir hatayı düzelten küçük yama. Belirli bir RU'nun **üstüne** kurulur |
| **MRP** | Oracle'ın her ay çıkardığı, içinde birkaç one-off olan paket (Monthly Recommended Patch) |
| **OPatch** | Yamaları kuran Oracle aracı. Kendi yaması vardır: `p6880880` |
| **datapatch** | Yazılım yamalandıktan sonra, değişikliklerin veritabanı içindeki kısmını yapan araç |
| **oratab** | `/etc/oratab`. Sunucudaki veritabanlarının ve home'larının listesi |
| **CDB / PDB** | Ana kapsayıcı veritabanı ve içindeki veritabanları |

**Neden iki aşama var?** Yama önce dosyaları değiştirir (`opatch`). Bunun için veritabanı kapalı olmalıdır. Sonra veritabanının içindeki paketleri ve tabloları günceller (`datapatch`). Bunun için de veritabanı açık olmalıdır. İkinci aşama unutulursa yama yarım kalır.

---

## Başlamadan önce

### 1. Zip dosyalarını koyun

My Oracle Support'tan şunları indirin:

| Dosya | Nedir |
|---|---|
| `p<numara>_190000_Linux-x86-64.zip` | RU + OJVM combo paketi (ya da ikisi ayrı ayrı) |
| `p6880880_190000_Linux-x86-64.zip` | OPatch'in güncel sürümü |
| `p<numara>_<RU sürümü>DBRU_Linux-x86-64.zip` | İsteğe bağlı: one-off yamalar ya da MRP |

Dosyaları **setup klasörüne** koyun. Bu klasör, home'un bulunduğu diskin altındaki `setup` klasörüdür. Örneğin home `/u01/app/oracle/...` ise klasör `/u01/setup` olur.

```bash
mkdir -p /u01/setup
chown oracle:oinstall /u01/setup /u01/setup/*.zip
```

Zip'leri açmanız gerekmez. Script içlerine bakar, gerekeni kendisi seçer ve açar. Klasörde eski yamalar da durabilir: RU ve OJVM için her zaman en yenisi seçilir, kurulu olandan eskisine asla dönülmez.

### 2. oratab'ı kontrol edin

Script yalnızca satırı `:Y` ile biten veritabanlarını yönetir:

```text
PRIDB:/u01/app/oracle/product/19.0.0/dbhome_1:Y
```

Satır hiç yoksa script o veritabanını yamalamaz, yalnızca uyarır. Bu duruma en çok **Data Guard standby** sunucularında rastlanır: `RMAN DUPLICATE` ile kurulan standby oratab'a kendiliğinden yazılmaz. Satırı siz ekleyin.

Satır `:N` ile bitiyorsa ama o veritabanı aynı home'dan çalışıyorsa, script home'u yamalamayı reddeder. Çünkü açık bir veritabanının altından yazılımı değiştirmek onu bozar.

### 3. Gerekli paketler

OPatch bazı programları yeniden derleyip bağlar (relink). Bunun için `make`, `ar`, `ld` ve `perl` gerekir.

📍 `root`

```bash
dnf install -y make binutils perl-interpreter perl-File-Copy unzip
```

> **Oracle Linux 9'a dikkat:** `perl`, Oracle'ın ön hazırlık paketiyle birlikte **gelmez**. Eksik olursa OJVM yaması yarıda kalır ve home bozulur. Script bunu veritabanını durdurmadan önce kontrol eder.

### 4. Yedek alın

Script yedek **almaz**. Üretimde yamalamadan önce hem veritabanının hem de ORACLE_HOME'un yedeği olsun.

---

## Kullanım

### Adım 1 — Scripti kopyalayın

📍 `root`

```bash
cp oracle_patch.sh /root/
chmod 700 /root/oracle_patch.sh
```

`root` ile çalıştırmanız önerilir (out-of-place yöntemi için zorunludur). Script, Oracle komutlarını kendisi `oracle` kullanıcısıyla çalıştırır. `oracle` kullanıcısıyla da başlatabilirsiniz, ama o zaman systemd servisini yönetemez.

### Adım 2 — Önce analiz edin

```bash
/root/oracle_patch.sh --analyze
```

Bu komut **hiçbir şeyi durdurmaz ve kurmaz**. Yalnızca gereken yamaları setup klasöründe açıp hazırlar. Bakım saatinden bir gün önce çalıştırmanız en iyisidir: eksik paket, yetersiz disk ya da çakışan bir yama varsa sorun çıkmadan öğrenirsiniz.

Örnek çıktı (kısaltılmış):

```text
STEP 1: Analysing /u01/app/oracle/product/19.0.0/dbhome_1 (databases: PRIDBSTBY)
Installed: RU 29517242 - Database Release Update : 19.3.0.0.190416 (29517242)
Oracle version: 19, setup directory: /u01/setup
RU 39034528 (19.31.0.0.260421): needed. Installed: 19.3.0.0.190416.
OJVM 38906621 (19.31.0.0.260421): needed. Installed: none.
Extracting patch 39034528 from p39062956_190000_Linux-x86-64.zip...
opatch prereq CheckConflictAgainstOHWithDetail for 39034528: passed.
opatch prereq CheckSystemSpace for 39034528: passed.
==> Binary patching IS needed for this home.
```

En sondaki `RESULT` satırına bakın. Hata yazıyorsa listelenen sorunları giderip analizi tekrarlayın.

> **"The conflict check needs the newer OPatch" uyarısı** görürseniz endişelenmeyin. Yeni yama, home'daki OPatch'ten daha yenisini istiyor demektir. Analiz hiçbir şeyi değiştirmediği için OPatch'i güncellemez. Asıl çalıştırmada önce OPatch güncellenir, sonra çakışma kontrolü yapılır, veritabanı ancak ondan sonra durdurulur.

### Adım 3 — Yamalayın

Oturum koparsa ekranı kaybetmemek için `tmux` ya da `screen` içinde çalıştırın:

```bash
/root/oracle_patch.sh
```

**Ne kadar sürer?** Denediğimiz küçük sanal makinede 19.31'den 19.33'e geçiş şöyleydi. Kendi sunucunuzda farklı olacaktır, ama oranlar fikir verir:

| Aşama | Süre | Veritabanı |
|---|---|---|
| Analiz ve hazırlık | 1-2 dakika | Açık |
| Durdurma, yama, açma | 8 dakika | **Kapalı** |
| `datapatch` ve derleme | 6-7 dakika | Açık |

### Adım 4 — Sonuca bakın

Çıktının sonunda bir özet vardır:

```text
Summary
Patched homes     : /u01/app/oracle/product/19.0.0/dbhome_1
Log file          : /var/log/oracle_patch/oracle_patch_20261223_232543.log
RESULT: SUCCESS - no errors recorded.
```

| `RESULT` satırı | Ne yapmalısınız |
|---|---|
| `SUCCESS - no errors recorded.` | Hiçbir şey, işlem tamam |
| `SUCCESS, but read the warnings above.` | Yama kuruldu ama bakmanız gereken bir şey var. Örneğin kapalı bir PDB `datapatch` almamıştır |
| `COMPLETED WITH n ERROR(S)` | Altındaki listeyi okuyun. Bkz. [Bir şey ters giderse](#bir-şey-ters-giderse) |

Ekranda gördüğünüz her şey log dosyasında da vardır.

---

## Script sırasıyla ne yapar?

```mermaid
flowchart TD
    A["1. Analiz<br/>(veritabanı açık)"] --> B{Yama gerekli mi?}
    B -- Hayır --> F
    B -- Evet --> C["2a. Listener ve veritabanını durdur"]
    C --> D["2b. opatch: RU, OJVM, one-off'lar"]
    D --> E["2c. Yeniden aç<br/>PDB'leri eski hâline getir"]
    E --> F["3. datapatch + utlrp<br/>(yalnızca primary)"]
    F --> G["Doğrula ve özetle"]
```

**1. Analiz.** Sorun çıkarabilecek her şey burada, veritabanı daha çalışırken kontrol edilir:

- Kurulu yamalar, setup klasöründeki en yeni RU ile OJVM ve home'a uyan one-off'lar
- `make`, `perl` gibi gerekli programlar
- Diskte yeterli yer
- OPatch sürümü (eskiyse güncellenir, eski hâli `OPatch_bak_<tarih>` adıyla saklanır)
- Yeni yama kurulu olanlarla çakışıyor mu

Biri bile olumsuzsa o home'a **dokunulmaz** ve veritabanı durdurulmaz.

**2. Yama kurulumu.** Script durdurmadan önce veritabanının durumunu, hangi PDB'lerin açık olduğunu ve hangi listener'ların çalıştığını not eder. Yamadan sonra hepsini aynı hâle getirir.

**3. Veritabanı içindeki değişiklikler.** `datapatch` çalışır, ardından bozulan nesneler `utlrp` ile her açık PDB'de yeniden derlenir. Son olarak yamanın her PDB'de gerçekten `SUCCESS` olarak kaydedildiği kontrol edilir. Bozuk nesne sayısı yama öncesiyle karşılaştırılır.

---

## One-off yamalar ve MRP

One-off, tek bir hatayı düzelten küçük bir yamadır ve **tek bir RU için** hazırlanır. 19.33 için çıkan bir one-off 19.31'e kurulamaz. MRP ise birkaç one-off'un tek zip'teki hâlidir.

Kullanmak için zip'i setup klasörüne koymanız yeterlidir. Script her birine bakıp kararı kendisi verir ve nedenini yazar:

| Durum | Script ne yapar |
|---|---|
| Home'un RU'suna uyuyor ve kurulu değil | Kurar |
| Zaten kurulu | Atlar |
| RU bu düzeltmeyi zaten içeriyor | Atlar |
| Daha eski bir RU için hazırlanmış | Atlar |
| Daha yeni bir RU istiyor | Kurmaz, uyarır |

Örnek (19.33 home, klasörde Aralık 2026 MRP'si):

```text
One-off 33566299: needed.
One-off 40087469: needed.
One-off 40096495: needed.
One-off 40127726: needed.
One-off 40180925: needed.
opatch prereq CheckConflictAgainstOHWithDetail for the one-off patches: passed.
==> Binary patching IS needed for this home.
```

Hepsi tek kesintide, tek seferde kurulur. Denediğimiz küçük sanal makinede bu MRP için veritabanı 3-4 dakika kapalı kaldı.

> Çakışma kontrolleri one-off'larda birkaç dakika sürebilir. Bu sırada veritabanı açıktır.

### Hangilerinin kurulacağını seçmek

```bash
/root/oracle_patch.sh --oneoff 40087469,33566299   # yalnızca bunlar
/root/oracle_patch.sh --oneoff 40384939            # yalnızca bu MRP'nin içindekiler
/root/oracle_patch.sh --oneoff none                # hiçbiri
```

### Kurulu bir one-off'u geri almak

```bash
/root/oracle_patch.sh --rollback 33566299
```

Geri aldığınız yamanın zip'ini setup klasöründen de kaldırın. Yoksa script bir sonraki çalıştırmada onu eksik görüp yeniden kurar.

**MRP'nin README'sine bakın.** Bazı MRP'ler, eski bir one-off'un önce geri alınmasını ister. Örneğin Aralık 2026 MRP'si `40130806` için bunu yazar. O numarayı `--rollback` ile verin; geri alma ve kurulum aynı kesintide yapılır.

### One-off kurulu bir home'a yeni RU kurmak

Yeni RU gelince eski RU için hazırlanmış one-off'ların kaldırılması gerekir. Script bunu kendisi yapar ama **hiçbir düzeltmeyi sessizce kaybettirmez**:

| Kurulu one-off | Script ne yapar |
|---|---|
| Düzeltmesi yeni RU'nun içinde | Geri alır, yerine bir şey kurmaz |
| Yeni RU için olan sürümü setup klasöründe | Eskisini geri alır, RU'dan sonra yenisini kurar |
| İkisi de değil | **Hiçbir şeyi durdurmadan** hata verir |

Son durumda iki yolunuz var: Oracle Support'tan one-off'un yeni RU için olan sürümünü indirmek ya da o düzeltmeden bilerek vazgeçmek:

```bash
/root/oracle_patch.sh --rollback <numara>
```

---

## Out-of-place: yeni bir home'a yama kurmak

Buraya kadar anlatılan yöntemde yama, kullandığınız home'un **üstüne** kurulur ve veritabanı bu sürede kapalı kalır. Buna **in-place** denir.

**Out-of-place** yöntemde ise home'un bir kopyası çıkarılır ve yamalar bu kopyaya kurulur. Veritabanı bu sırada eski home'dan çalışmaya devam eder. Kesintide yalnızca kapatılıp yeni home'dan açılır.

| | In-place | Out-of-place |
|---|---|---|
| Veritabanı ne kadar kapalı? | Yama kurulurken (denememizde 8 dakika) | Yalnızca kapanıp açılırken (denememizde 1 dakika) |
| Yama kurulumu hata verirse | Home bozulabilir | Veritabanı etkilenmez, eski home'dan çalışmaya devam eder |
| Eskiye dönmek | Home'u yedekten geri dönmek gerekir | Tek komut |
| Disk | Az | Home'un yaklaşık iki katı kadar boş yer gerekir |

> `datapatch` iki yöntemde de veritabanı **açıkken** çalışır ve aynı süreyi alır.

### Adım 1 — Analiz edin

📍 `root`

```bash
/root/oracle_patch.sh --new-home /u01/app/oracle/product/19.0.0/dbhome_2 --analyze
```

`--new-home` ile yazdığınız klasör ya hiç olmamalı ya da boş olmalıdır. Sunucuda birden fazla home varsa hangisini taşıyacağınızı `--home` ile söyleyin.

Analiz, eski home'un yolunun geçtiği dosyaları da listeler (`.bash_profile`, yedek scriptlerinin ayarları, crontab gibi). Script bunları **değiştirmez**, taşımadan sonra siz düzeltirsiniz.

### Adım 2 — Yeni home'u önceden hazırlayın

```bash
/root/oracle_patch.sh --new-home /u01/app/oracle/product/19.0.0/dbhome_2 --prepare
```

Bu adım hiçbir şeyi durdurmaz. Denediğimiz küçük sanal makinede yaklaşık 20 dakika sürdü. Bakım saatinden önce, örneğin bir gün önce yapabilirsiniz:

1. Çalışan home'dan bir kopya çıkarır (Oracle'ın **gold image** yöntemi)
2. Kopyayı yeni klasöre kurar
3. OPatch'i günceller; RU, OJVM ve one-off yamaları yeni home'a kurar

### Adım 3 — Bakım saatinde taşıyın

Aynı komutu `--prepare` olmadan çalıştırın:

```bash
/root/oracle_patch.sh --new-home /u01/app/oracle/product/19.0.0/dbhome_2
```

1. Listener'ı ve veritabanını durdurur
2. Ayar dosyalarını yeni home'a kopyalar: spfile, parola dosyası, broker dosyaları ve `network/admin` klasörü. İçlerinde eski home'un yolu geçiyorsa düzeltir
3. `/etc/oratab` satırını yeni home'a çevirir
4. Listener'ı ve veritabanını yeni home'dan açar
5. `datapatch` ve `utlrp` çalıştırır
6. Veritabanındaki **directory** nesnelerinden eski home'un içini gösterenleri yeni home'a çevirir (Oracle'ın `utlfixdirs.sql` scripti)

> 6. adım, sizin oluşturduğunuz directory nesnelerini de kapsar. Eski home'un içindeki bir klasörü gösteren bir directory'niz varsa, o klasördeki dosyaları yeni home'a siz kopyalayın.

`--prepare` adımını atlarsanız bu komut hazırlığı da kendisi yapar.

**Yeni home'dan açılamazsa** script kendiliğinden eski home'a döner ve veritabanını oradan açar. Bu noktada veritabanının içinde henüz hiçbir şey değişmemiştir.

### Adım 4 — Sonrasında

- Uyarılarda adı geçen dosyaları düzeltin. En önemlisi `oracle` kullanıcısının `.bash_profile` dosyasıdır: içindeki `ORACLE_HOME` eski home'u göstermeye devam eder.

### Eski home'a dönmek

Taşımadan sonra bir sorun çıkarsa:

📍 `root`

```bash
/root/oracle_patch.sh --switch-back /u01/app/oracle/product/19.0.0/dbhome_1
```

Veritabanı eski home'dan açılır. `datapatch`, yeni yamaların veritabanı içindeki kısmını geri alır. Komuta `--analyze` eklerseniz yalnızca kontrol eder.

### Eski home'u kaldırmak

Script eski home'u silmez, çünkü geri dönmek için ona ihtiyacınız olabilir. Birkaç gün bekleyin. Her şey yolundaysa Oracle'ın kendi aracıyla kaldırın.

**1.** Eski home'u artık kimsenin kullanmadığından emin olun. Bu komutlar hiçbir satır yazmamalıdır:

📍 `root`

```bash
grep '/dbhome_1:' /etc/oratab
ls -l /proc/[0-9]*/exe 2>/dev/null | grep '/dbhome_1/'
```

**2.** Aracı çalıştırın:

📍 `oracle`

```bash
cd /tmp
unset ORACLE_HOME ORACLE_SID
export CV_ASSUME_DISTID=OEL7.8
/u01/app/oracle/product/19.0.0/dbhome_1/deinstall/deinstall
```

**3.** Sorulara şöyle cevap verin:

| Soru | Cevap |
|---|---|
| `Specify all Single Instance listeners that are to be de-configured` | `.` (nokta) |
| `Do you want to continue? (y\|n)` | `y` |
| `Specify the list of database names that are configured in this Oracle home` | Boş bırakıp Enter'a basın |
| `Do you want to continue (y - yes, n - no)?` | Özette doğru home yazıyorsa `y` |

> **İlk soruda doğrudan Enter'a basmayın.** Araç, yeni home'dan çalışan `LISTENER`'ı da kaldırılacaklar listesine koyar. Nokta yazmak listeyi boşaltır.

### Ne zaman kullanamazsınız?

Script şu durumlarda başlamaz:

- Sunucuda Grid Infrastructure varsa (RAC, ASM, Oracle Restart)
- Home "read-only home" olarak kurulmuşsa
- Veritabanı kapalıysa
- spfile'daki bir parametre eski home'un içini gösteriyorsa. Hangisi olduğunu yazar

### Data Guard ile

- **Taşırken** önce standby, sonra primary.
- **Geri dönerken** önce primary, sonra standby.

`--prepare` adımını iki sunucuda da önceden yapabilirsiniz. Ayrıntılar için: [Data Guard ortamında kullanım](#data-guard-ortamında-kullanım).

---

## Durdurma ve başlatma: systemd mi, sqlplus mı?

Script veritabanını iki yoldan biriyle durdurup başlatır:

| Yöntem | Nasıl çalışır |
|---|---|
| `systemd` | Sizin hazırladığınız servisi kullanır: `systemctl stop` / `start` |
| `sqlplus` | Listener'ı ve veritabanını kendisi durdurup başlatır |

Varsayılan ayar `auto`'dur: servis (`oracle-db.service`) o anda çalışıyorsa `systemd`, yoksa `sqlplus` seçilir. Hangisinin seçildiği çıktının başında yazar:

```text
Stop/start method : sqlplus
```

Servisinizin adı farklıysa `--service` ile verin:

```bash
/root/oracle_patch.sh --service dbora.service
```

---

## Data Guard ortamında kullanım

Sıra önemlidir: **önce standby, sonra primary**.

1. **Standby** sunucusunda scripti çalıştırın. `datapatch` bilerek atlanır, çünkü standby'a SQL değişikliği yapılamaz.
2. **Primary** sunucusunda çalıştırın. `datapatch` burada çalışır, yaptığı değişiklikler redo ile standby'a da ulaşır. Script standby'ların yamalanıp yamalanmadığını göremez, yalnızca hatırlatır:

```text
[PRIDB] This primary has standby databases: PRIDBSTBY. Patch their servers first: ...
```


Broker kullanıyorsanız `sqlplus` yönteminde script şunları da yapar:

| Sunucu | Durdurmadan önce | Açtıktan sonra |
|---|---|---|
| Primary | Redo gönderimini kapatır (`TRANSPORT-OFF`) | Geri açar (`TRANSPORT-ON`) |
| Standby | Redo uygulamayı kapatır (`APPLY-OFF`) | Geri açar (`APPLY-ON`) |

Bitince broker'dan kontrol edin:

📍 `oracle`

```bash
dgmgrl /
```

```text
DGMGRL> show configuration
DGMGRL> show database pridb
DGMGRL> show database pridbstby
```

`Intended State` satırında primary için `TRANSPORT-ON`, standby için `APPLY-ON` görmelisiniz.

> `systemd` yönteminde bu Data Guard adımları yapılmaz; durdurma ve başlatma tamamen servisinize aittir.

---

## Bir şey ters giderse

| Ne oldu | Script ne yapar | Siz ne yapmalısınız |
|---|---|---|
| Analizde sorun çıktı | Hiçbir şeyi durdurmaz | Yazan sorunu giderip tekrar çalıştırın |
| `opatch` başarısız oldu, home sağlam | Veritabanını yeniden açar. O ana kadar kurulan yamalar kalır ve `datapatch` onlar için çalışır | Log'daki nedeni giderip tekrar çalıştırın |
| `opatch` başarısız oldu, home bozulmuş olabilir | Veritabanını **açmaz** | Aşağıya bakın |
| `datapatch` başarısız oldu | Veritabanı açık kalır, hata raporlanır | `$ORACLE_BASE/cfgtoollogs/sqlpatch` altındaki log'a bakın, sonra scripti tekrar çalıştırın |

**Home bozulmuş olabilir ne demek?** `opatch` hata verince yaptıklarını geri almaya çalışır. Bunu da başaramazsa yazılımın bir kısmı eski, bir kısmı yeni kalır. Böyle bir yazılımla veritabanını açmak veriye zarar verebileceği için script açmaz ve şunu yazar:

```text
The home is NOT in a known good state after the failed opatch.
NOT started: opatch failed and the home may be half patched.
```

1. Çıktıda `Log file location` ile gösterilen opatch log'unu açın ve ilk hatayı bulun. En sık neden eksik bir pakettir.
2. Nedeni giderin.
3. Scripti tekrar çalıştırın. Servis kapalı kaldığı için `systemd` kullanıyorsanız yöntemi açıkça yazın:

```bash
/root/oracle_patch.sh --control systemd
```

4. Yine olmazsa ORACLE_HOME'u yedekten geri dönün ya da Oracle Support'a başvurun.

**`opatch` çalışırken Ctrl+C'ye basarsam?** Bir şey olmaz. Script yarım yama bırakmamak için o sırada kesmeyi yok sayar. Diğer adımlarda keserseniz, durdurduğu veritabanlarını yeniden açıp öyle çıkar.

---

## Seçenekler

| Seçenek | Ne yapar |
|---|---|
| `--analyze` | Kontrol eder ve hazırlar, hiçbir şeyi değiştirmez |
| `--home <klasör>` | Yalnızca bu home'u yamalar |
| `--ru <numara>` | En yeni RU yerine bu numaralı olanı kullanır |
| `--ojvm <numara>` | En yeni OJVM yerine bu numaralı olanı kullanır |
| `--ojvm none` | OJVM'i dışarıda bırakır |
| `--oneoff <numaralar>` | Yalnızca bu one-off'ları kurar (virgülle ayrılır, MRP numarası da olur) |
| `--oneoff none` | One-off kurmaz |
| `--rollback <numaralar>` | Kurulu one-off'ları geri alır (virgülle ayrılır) |
| `--new-home <klasör>` | Out-of-place: home'u bu klasöre kopyalar, kopyayı yamalar, veritabanını oraya taşır |
| `--prepare` | `--new-home` ile: yalnızca yeni home'u hazırlar, hiçbir şeyi durdurmaz |
| `--switch-back <klasör>` | Veritabanını eski home'a geri taşır |
| `--control <yöntem>` | `auto`, `systemd` ya da `sqlplus` |
| `--service <ad>` | systemd servisinin adı |
| `--config <dosya>` | Ayarları bir dosyadan okur |
| `--help` | Kısa yardım |

**Çıkış kodları** (bir zamanlayıcıdan çalıştırıyorsanız işinize yarar): `0` hatasız, `1` hatalarla bitti, `2` hiç başlayamadı.

---

## Ayarlar

Ayarlar scriptin en başındadır. Scripti değiştirmek istemezseniz aynı isimlerle bir dosya hazırlayıp `--config` ile verin:

```bash
ORACLE_SERVICE="dbora.service"
SETUP_DIR="/yama"
```

| Ayar | Varsayılan | Anlamı |
|---|---|---|
| `ORACLE_USER` | `oracle` | Oracle yazılımının sahibi |
| `ORATAB` | `/etc/oratab` | oratab dosyasının yeri |
| `SETUP_DIR` | boş | Zip'lerin klasörü. Boşsa home'un diskindeki `setup` |
| `LOG_DIR` | boş | Boşsa `root` için `/var/log/oracle_patch`, `oracle` için `~/oracle_patch_logs` |
| `CONTROL_METHOD` | `auto` | `auto`, `systemd` ya da `sqlplus` |
| `ORACLE_SERVICE` | `oracle-db.service` | systemd servisinin adı |
| `DB_START_TIMEOUT` | `300` | Servisten sonra veritabanının açılması için beklenecek süre (saniye) |
| `RU_PATCH_ID` | boş | Belirli bir RU'nun numarası. Boşsa en yenisi |
| `OJVM_PATCH_ID` | boş | Belirli bir OJVM'in numarası ya da `none`. Boşsa en yenisi |
| `ONEOFF_PATCH_IDS` | boş | Kurulacak one-off'lar ya da `none`. Boşsa home'a uyan hepsi |
| `ROLLBACK_PATCH_IDS` | boş | Geri alınacak one-off'lar |
| `LISTENER_NAMES` | boş | Yönetilecek listener'lar. Boşsa çalışanlar bulunur |
| `DG_PREPARE` | `yes` | Data Guard hazırlığı yapılsın mı |
| `STANDBY_OPEN_MODE` | `previous` | Standby nasıl açılsın: `previous` (önceki gibi), `read_only`, `mount` |
| `STANDBY_START_APPLY` | `yes` | Önceki durum bilinmiyorsa redo uygulama başlatılsın mı |
| `DGMGRL_TIMEOUT` | `180` | Bir broker komutunun en uzun süresi (saniye) |
| `BROKER_READY_TIMEOUT` | `120` | Veritabanı açıldıktan sonra broker'ın hazır olması için beklenecek süre (saniye) |
| `START_AFTER_FAILED_PATCH` | `if_intact` | `if_intact`: home sağlamsa aç. `always`: her durumda aç (önerilmez) |
| `UTLRP_WHEN_NOTHING_TO_PATCH` | `yes` | Yama gerekmese de bozuk nesneler derlensin mi |

---

## Scriptin yapmadıkları

- **One-off'ları online kurmaz.** Bazı one-off'lar veritabanı açıkken de kurulabilir; script hepsini kesinti içinde kurar. MRP için Oracle'ın önerdiği yol da budur.
- **RAC ve Grid Infrastructure için değildir.** Yalnızca tek sunuculu veritabanı home'larını yamalar. Zip'in içindeki Grid parçalarını (OCW, ACFS gibi) görür ama kurmaz.
- **Yedek almaz.** In-place kurulan RU ve OJVM yamasını da geri almaz. Out-of-place yöntemde ise `--switch-back` ile eski home'a dönebilirsiniz.
