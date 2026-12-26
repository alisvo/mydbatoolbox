# MongoDB scriptleri ve dokümanları

Scriptlerin içinde açıklama satırı yoktur. Ne yaptıkları, nasıl çalıştırıldıkları ve neden böyle yazıldıkları bu dosyada anlatılır.

### Ne yapmak istiyorsunuz?

| İhtiyacınız | Dosya |
|---|---|
| Sunucunun ve replica set'in sağlığına bakmak | [monitoring/health_check.js](monitoring/health_check.js) |
| Replica set kurmak, bakım yapmak, çöken üyeyi toparlamak | [replication/replica_set_runbook.md](replication/replica_set_runbook.md) |
| 🔴 MongoDB şu an yavaş ya da takıldı | [performance/slow_or_hung_runbook.md](performance/slow_or_hung_runbook.md) |
| O anda ne çalıştığını ve neyi beklediğini görmek | [performance/what_is_running.js](performance/what_is_running.js) |
| Yavaş sorguyu bulmak, doğru index'i seçmek | [performance/index_guide.md](performance/index_guide.md) |
| Eksik ve gereksiz index'leri listelemek | [performance/index_review.js](performance/index_review.js) |
| Disk neden doldu, yer nasıl geri alınır | [storage/disk_space_guide.md](storage/disk_space_guide.md) |
| Yeri kaplayanları ve geri alınabilecek alanı listelemek | [storage/space_review.js](storage/space_review.js) |
| Kullanıcı, rol, TLS, unutulan parola | [security/security_runbook.md](security/security_runbook.md) |
| Sunucunun ne kadar açıkta olduğunu görmek | [security/security_review.js](security/security_review.js) |
| Bir hata mesajının anlamını bulmak | [errors/error_guide.md](errors/error_guide.md) |
| Yedek almak, geri yüklemek, silinen veriyi geri getirmek | [backup/backup_restore_runbook.md](backup/backup_restore_runbook.md) |
| 7.0'dan 8.0'a yükseltmek ve gerekirse geri dönmek | [upgrade/upgrade_7_to_8_runbook.md](upgrade/upgrade_7_to_8_runbook.md) |

Yedekleme üç scriptten oluşur:

| Script | Görevi |
|---|---|
| [backup/mongodump_backup.sh](backup/mongodump_backup.sh) | `mongodump` ile tam yedek alır, arşivi kontrol eder, eski yedekleri yalnızca başarılı bir çalışmadan sonra siler |
| [backup/oplog_backup.sh](backup/oplog_backup.sh) | Son çalışmasından beri yazılan oplog kayıtlarını saklar. Belirli bir ana dönmek için gerekir |
| [backup/oplog_collect.sh](backup/oplog_collect.sh) | Tam yedekten sonra gereken oplog dosyalarını seçip birleştirir, arada boşluk varsa durur |

---

## İzleme kullanıcısı

`.js` scriptleri yalnızca okur ve aynı kullanıcıyla çalışır. Birincilde bir kez oluşturun:

```js
db.getSiblingDB("admin").createUser({ user: "monitor", pwd: passwordPrompt(), roles: ["clusterMonitor", "readAnyDatabase"] })
```

Scriptleri `mongosh` ile çalıştırırsınız, parolayı o sorar. Adrese bütün replica set'i değil **tek bir sunucuyu** yazın; sonuçların çoğu bağlandığınız sunucuya aittir.

---

## health_check.js

Bir sunucunun ve replica set'inin genel sağlığını gösterir. Bulduğu sorunları en üste yazar. Birincilde, ikincilde ve replica set olmayan tek sunucuda çalışır.

```bash
mongosh "mongodb://monitor@mongo1/?authSource=admin" --quiet --file health_check.js
```

Bölüm 2 bütün üyeleri gösterir. Bölüm 1 ve 3-9 yalnızca bağlandığınız sunucuyu anlatır; bu yüzden her üyede ayrı çalıştırın.

Kullanıcıda yalnızca `clusterMonitor` rolü varsa 8. bölüm dışında her şey çalışır; o bölüm "okunamadı" diye bildirilir.

### Bölümler

1. Sunucu: sürüm, özellik uyumluluk sürümü, rolü, ne kadar süredir açık olduğu
2. Replica set üyeleri: durum, gecikme, öncelik, oy, gizli ve gecikmeli üyeler, kimden kopyaladıkları. Kaç üyenin daha kaybedilebileceği
3. Oplog ve write concern: boyut, doluluk, kapsadığı süre, varsayılan write concern
4. Bağlantılar: sınırın ne kadarının dolduğu, en çok bağlantı açan beş istemci ve uygulama
5. Bellek ve kuyruklar: WiredTiger önbelleği, bekleyen işlemler, boştaki okuma ve yazma biletleri
6. Uzun süren işlemler ve transaction'lar, açık kalmış ama boşta duranlar dahil. `opid` değeri `db.killOp()` ile kullanılabilir; boşta duran transaction'ın `opid`'si yoktur
7. Veri diskinin doluluğu ve boyutlarına göre veritabanları
8. En büyük koleksiyonlar: belge sayısı, veri, diskteki boyut, yeniden kullanılabilir boş yer, index'ler
9. Sunucunun açılış uyarıları

### Eşikler

Dosyanın başındaki sabitlerdir, kendinize göre değiştirebilirsiniz:

| Sabit | Varsayılan | Ne zaman uyarır? |
|---|---|---|
| `LAG_WARN_SEC` | `30` | İkincil bundan fazla gerideyse. Bilerek geciktirilen üyede ayarlı gecikme önce düşülür |
| `OPLOG_MIN_HOURS` | `24` | Oplog daha kısa bir süreyi kapsıyorsa. Oplog'un %5'i bile dolmamışsa bakılmaz, çünkü tahmin anlamsız olur |
| `CONNECTIONS_WARN_PCT` | `80` | Bağlantı sınırının bu yüzdesi dolduysa |
| `CACHE_USED_WARN_PCT` / `CACHE_DIRTY_WARN_PCT` | `95` / `20` | Bu düzeylerde bellek boşaltma işini işlemlerin kendisi yapar ve yavaşlarlar |
| `DISK_WARN_PCT` | `85` | Veri diski. %95'ten sonra kritik sayılır |
| `LONG_OP_SEC` | `60` | İstemcilerin çalışan işlemleri |
| `LONG_TRANSACTION_SEC` | `30` | Açık transaction'lar. Sunucu bunları 60 saniyede kendisi iptal ettiği için eşik daha düşüktür |
| `TOP_N` / `MAX_COLLECTIONS` | `10` / `2000` | Listelerdeki satır sayısı ve 8. bölüm için okunan koleksiyon sayısı |

Şunları da bildirir: birincilin olmaması, ulaşılamayan ya da beklenmeyen durumdaki üyeler, yedek oy veren üye kalmaması, çift oy sayısı, varsayılan write concern'ün `w: 1` olması, özellik uyumluluk sürümünün sunucu sürümünden geride kalması ve kuyrukta bekleyen işlemler.

### Çıkış kodları

| Kod | Anlamı |
|---|---|
| `0` | Sorun yok |
| `1` | En az bir uyarı var. `mongosh` bağlanamadığında ya da giriş yapamadığında da 1 döndürür |
| `2` | En az bir kritik sorun var ya da kullanıcının yetkisi yok |

---

## what_is_running.js

Bir şeyler ters gittiği an içindir. Sorunlu sunucuda, genellikle birincilde çalıştırın:

```bash
mongosh "mongodb://monitor@mongo1/?authSource=admin" --quiet --file what_is_running.js
```

`clusterMonitor` rolü yeter. Bir işlemi sonlandırmak daha fazla yetki ister, örneğin `hostManager`. Script sonlandırma komutunu yazar ama **hiçbir zaman çalıştırmaz**.

`SAMPLE_SEC` saniye (varsayılan `10`) boyunca yarım saniyede bir çalışan işlemlere bakar, sunucu sayaçlarını da önce ve sonra karşılaştırır. Çıktısı:

- **Verdict** (teşhis): neyin takıldığı ve hangi bölüme bakılacağı
1. O süredeki yük: saniyedeki işlem sayısı ve ortalama süre, bağlantılar, kilit kuyruğu, biletler, önbellek, yazma çakışmaları, ikincillerin gecikmesi
2. Çalışan işlemlerin ne yaptığı; işlem, koleksiyon, plan, bekleme ve sorgu şekline göre gruplanır. `average_active` aynı anda ortalama kaç tane çalıştığıdır, yani en üstteki satır en çok zamanı alır. Değerlerin yerinde `?` görünür
3. Kimin kimi beklettiği: aradaki bekleyenler değil, zincirin **başındaki** işlem ya da transaction
4. En uzun süredir çalışan işlemler ve `opid` değerleri
5. Açık transaction'lar ve her biri için hazır `killSessions` komutu

Eşikler dosyanın başındaki sabitlerdir. Yarım saniyeden kısa işlemler 2. bölümde görünmeyebilir; 1. bölüm hepsini sayar.

---

## index_review.js

Eksik ve gereksiz index'leri gösterir. **Her üyede** ayrı çalıştırın: kullanım sayaçları üyeye özeldir, ikincile giden okumalar yalnızca orada sayılır.

```bash
mongosh "mongodb://monitor@mongo1/?authSource=admin" --quiet --file index_review.js
```

`clusterMonitor` ve `readAnyDatabase` rolleri gerekir. Yoksa durur ve `2` koduyla çıkar.

1. Baştan sona okunan koleksiyonlar; okuma sayısı ile belge sayısının çarpımına göre sıralıdır
2. Bu üyede kullanılmayan index'ler. `days_counted` sayacın yaşıdır; sunucu yeniden başlayınca ve index gizlenip açılınca sıfırlanır
3. Daha uzun bir index'in yerini tutabileceği index'ler, örneğin `{ a: 1, b: 1 }` varken `{ a: 1 }`. Unique, partial, sparse, TTL, collation, text ve gizli index'ler karşılaştırılmaz
4. Çok sayıda index'i olan koleksiyonlar
5. En büyük index'ler
6. Adaylar için hazır `hideIndex` komutları. Script bunları çalıştırmaz. Unique ve TTL index'ler listeye girmez, çünkü hiçbir sorgu okumasa da görevleri vardır. 3. bölümde "yerini tutan" olarak gösterilen index de girmez; böylece bütün komutları çalıştırsanız bile ikisini birden kaybetmezsiniz

| Sabit | Varsayılan | Açıklama |
|---|---|---|
| `DATABASES` | `[]` | Yalnızca bu veritabanlarına bakar. Boşsa hepsi |
| `MIN_DAYS_OF_STATISTICS` | `7` | Sayaç bundan yeniyse uyarır |
| `MANY_INDEXES` | `10` | 4. bölümün sınırı |
| `MIN_DOCUMENTS_FOR_SCANS` | `1000` | Daha küçük koleksiyonlar 1. bölüme girmez; onları baştan sona okumak normaldir |
| `TOP_N` / `MAX_COLLECTIONS` | `20` / `2000` | Listelerdeki satır sayısı ve okunan koleksiyon sayısı |

---

## space_review.js

Diskteki yeri neyin kapladığını ve ne kadarının geri alınabileceğini gösterir. **Her üyede** ayrı çalıştırın; dosya boyutları üyeden üyeye değişir.

```bash
mongosh "mongodb://monitor@mongo1/?authSource=admin" --quiet --file space_review.js
```

`clusterMonitor` ve `readAnyDatabase` rolleri gerekir. Yoksa durur ve `2` koduyla çıkar.

1. Veri diski: dolu ve boş yer, veritabanlarının toplamı, aynı diskteki diğer her şey, koleksiyonların içindeki boş yer
2. Boyutlarına göre veritabanları
3. Oplog: sınırı ve şu anki boyutu
4. En büyük koleksiyonlar. `data` sıkıştırılmamış veridir, `file` diskteki dosyadır
5. İçinde çok boş yer olan koleksiyonlar. `reusable` hem verinin hem index'lerin boş yeridir
6. Eski belgeleri kendiliğinden silen koleksiyonlar (TTL)
7. 5. bölüm için hazır `compact` komutları. Script bunları çalıştırmaz

Büyük bir silmeden hemen sonra `reusable` düşük görünebilir. Yer birkaç dakika içinde ortaya çıkar.

| Sabit | Varsayılan | Açıklama |
|---|---|---|
| `DISK_WARN_PCT` | `80` | Disk bu yüzdeyi geçince uyarır |
| `MIN_REUSABLE_MB` / `MIN_REUSABLE_PCT` | `100` / `20` | 5. bölüme girmek için ikisi de aşılmalıdır |
| `TOP_N` / `MAX_COLLECTIONS` | `20` / `5000` | Listelerdeki satır sayısı ve okunan koleksiyon sayısı |

---

## security_review.js

Sunucunun ne kadar açıkta olduğunu, kullanıcıları ve o an kimin bağlı olduğunu gösterir. **Her üyede** ayrı çalıştırın; ayarlar üyeye özeldir.

```bash
mongosh "mongodb://monitor@mongo1/?authSource=admin" --quiet --file security_review.js
```

`clusterMonitor` rolü gerekir. Kullanıcıları listelemek için ek bir rol ister; rolün tanımı [runbook'ta](security/security_runbook.md#1-durumu-görmek). Yoksa o bölümler "okunamadı" diye bildirilir, gerisi çalışır.

1. Ayarlar: giriş zorunluluğu, üyelerin birbirini nasıl tanıdığı, TLS, sertifikanın bitiş tarihi, dinlenen adresler, giriş yöntemleri
2. Kullanıcılar ve rolleri. `powerful` geniş yetkili rolleri işaretler, `allowed_from` adres kısıtlamasını gösterir
3. Kendi tanımladığınız roller
4. O an kimin, nereden, hangi uygulamayla bağlı olduğu. Sürücüler sunucuyu izlemek için girişsiz bağlantılar da açar, bu yüzden `(no login)` satırları her zaman görünür

Bulgular: giriş zorunluluğunun ya da TLS'in kapalı olması, `transitionToAuth`'un açık kalması, bütün adreslerin dinlenmesi, süresi `CERTIFICATE_WARN_DAYS` (varsayılan `30`) günden az kalan sertifika, ikiden fazla `root` kullanıcısı, rolü olmayan kullanıcı.

Çıkış kodları `health_check.js` ile aynıdır: `0` sorun yok, `1` uyarı, `2` kritik ya da yetki yok.

---

## Yedekleme scriptleri

Replica set (tek üyeli de olabilir), MongoDB Database Tools, `gzip` ve `flock` gerekir. Ayrı bir yedek sunucusunda çalıştırın.

Bağlantı bilgisi, `mongodump`'ın `--config` seçeneğinin biçimindeki bir dosyadan okunur. Böylece parola çalışan işlemler listesinde görünmez:

```yaml
uri: mongodb://backup:PAROLA@mongo1,mongo2,mongo3/?replicaSet=rs0&authSource=admin&readPreference=secondaryPreferred&readConcernLevel=majority
```

Kullanıcıya `backup` rolü gerekir. Dosyanın iznini `600` yapın. Bütün çıktıları yalnızca scripti çalıştıran kullanıcı okuyabilir, çünkü içlerinde veri ve parola özetleri vardır.

### mongodump_backup.sh

`BACKUP_ROOT/YYYYMMDD_HHMMSS/` dizinine `dump.archive.gz` ve `backup.log` yazar. Her şey başarılıysa boş bir `BACKUP_OK` dosyası da oluşturur. Arşivi `gzip -t` ile kontrol eder. Bu, yarım kalmış ya da bozuk dosyayı bulur ama geri yükleme testinin yerini tutmaz.

| Değişken | Varsayılan | Açıklama |
|---|---|---|
| `CONFIG` | `/etc/mongodump.yaml` | Bağlantı dosyası |
| `BACKUP_ROOT` | `/backup/mongodump` | Yedek dizinlerinin yeri |
| `RETENTION_DAYS` | `7` | Daha eski yedekler, yalnızca başarılı bir çalışmadan sonra silinir. Adı `YYYYMMDD_HHMMSS` olmayan ya da içinde `backup.log` bulunmayan dizinlere dokunmaz |
| `JOBS` | `4` | Aynı anda yedeklenen koleksiyon sayısı |
| `OPLOG` | `1` | `--oplog` ekler, böylece bütün koleksiyonlar aynı ana ait olur. Oplog'u olmayan tek sunucu için `0` yapın |

### oplog_backup.sh

`OPLOG_ROOT` dizinine `<ilk>__<son>.bson.gz` adlı dosyalar yazar; adlar oplog zaman damgalarıdır. Her çalışma bir öncekinin son kaydından başlar.

Sunucuda o kayıt artık yoksa arada kayıp vardır. Script bunu bildirir, kalanları yine de saklar ve `1` döndürür. İlk çalışma son 60 saniyeyi alır; bu yüzden onu ilk tam yedekten **önce** çalıştırın.

| Değişken | Varsayılan | Açıklama |
|---|---|---|
| `CONFIG` | `/etc/mongodump.yaml` | Bağlantı dosyası |
| `OPLOG_ROOT` | `/backup/oplog` | Arşiv, `last_timestamp` durum dosyası ve log |
| `RETENTION_DAYS` | `8` | Tam yedeklerden daha uzun tutun |

### oplog_collect.sh

```bash
oplog_collect.sh <tam yedek dizini> <çıktı dizini>
```

Tam yedeğin başlangıç zamanını okur ve oradan sonraki oplog dosyalarını alır. Komşu dosyalarda tekrar eden kaydı atar, `oplog.bson` dosyasını ve `mongorestore`'un istediği `empty` dizinini oluşturur.

Tam yedek geride kalan bir ikincilden alınmış olabilir. Bu yüzden `MARGIN_SECONDS` (varsayılan `600`) kadar erken başlar. Aynı kayıtları iki kez uygulamanın zararı yoktur. İkincilleriniz daha fazla geri kalıyorsa bu süreyi artırın.

### Çıkış kodları

Üç script için de aynıdır:

| Kod | Anlamı |
|---|---|
| `0` | Başarılı |
| `1` | Yedek başarısız ya da arada boşluk var |
| `2` | Script başlayamadı |

---

## Nasıl test edildi?

MongoDB 7.0.50 ve 8.0.40 (Community, Rocky Linux 9 üzerinde `mongodb-org` paketleri, `mongosh` 2.14.4), üç üyeli ve parola korumalı replica set'ler.

| Ne | Nasıl denendi? | Denenmeyen |
|---|---|---|
| `health_check.js` | Birincil, ikincil, tek sunucu, `RECOVERING` durumundaki üye ve giriş yapmadan. Oluşturulan sorunlar: gecikme, ulaşılamayan üye, çok geride kalan üye, birincilin olmaması, yedek üye kalmaması, çift oy sayısı, kısa oplog, uzun sorgu, boşta duran transaction, geride kalan özellik uyumluluk sürümü | Bağlantı, önbellek, disk, kuyruk ve `w: 1` uyarıları |
| `what_is_running.js` | Her sorun oluşturularak: index oluşturmayı ve bütün yazmaları durduran boş transaction, `fsyncLock`, ikincilleri bekleyen yazmalar, akış denetimi, yük altında index'siz sorgular, bilet bekleme (yalnızca 8.0'da görüldü), bir üye kapalıyken index oluşturma, yazma çakışmaları | Önbellek ve bağlantı sınırı satırları |
| `index_review.js` | Her iki sürümde birincil ve ikincilde: kullanılmayan, gereksiz, ters yönlü, partial, unique, TTL, text ve collation index'leri, alışılmadık koleksiyon adı, eksik rol, giriş yapmadan | |
| `space_review.js` | Her iki sürümde birincil ve ikincilde, büyük bir silmeden sonra, diski dolmuş bir sunucuda, eksik rolle ve giriş yapmadan | |
| `security_review.js` | Her iki sürümde: girişsiz çalışan, geçiş aşamasındaki, giriş zorunlu ve TLS'li sunucuda; süresi dolmak üzere olan sertifikayla; ek rolle ve onsuz; bütün adresleri dinleyen, çok sayıda `root` ve rolsüz kullanıcısı olan sunucuda | |
| Yedekleme scriptleri | Database Tools 100.20.1 ile sürekli yazma altında; yanlış parola, eksik rol, dolu disk, yarım arşiv, aynı anda iki çalışma, oplog boşluğu, eksik oplog dosyası, tek sunucu, cron | Disk ve sanal makine snapshot'ları |
| Runbook'lar | Her senaryo, doküman tek bir sürüm belirtmedikçe iki sürümde de uygulandı. İndex rehberindeki süreler 300.000 belgelik bir koleksiyondandır | |

Yükseltme, sürekli yazan ve okuyan bir uygulama altında 7.0.50'den 8.0.40'a yapıldı; geri dönüş yolları da denendi.

Hiçbiri şu ortamlarda denenmedi: Atlas, Ops Manager, sharded cluster. SELinux ve güvenlik duvarının etkisine de bakılmadı.
