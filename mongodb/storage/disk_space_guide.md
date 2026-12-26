# MongoDB disk alanı: nereye gitti, nasıl geri alınır?

Veri sildiğiniz halde diskin neden boşalmadığını ve yeri nasıl geri kazanacağınızı anlatır. Sonunda şunları yapabiliyor olacaksınız:

- Diskteki yeri **neyin kapladığını** görmek
- Boş yeri işletim sistemine **geri vermek**
- Eski verinin **kendiliğinden** silinmesini sağlamak
- Disk dolup MongoDB durduğunda sistemi **ayağa kaldırmak**

> Buradaki her adım MongoDB 7.0.50 ve 8.0.40'ta, üç üyeli bir replica set üzerinde **çalıştırılarak** denendi. Disk dolması 8.0'da, küçük diskli üç sunucuda gerçekten oluşturuldu. Boyutlar 300.000 belgelik küçük bir koleksiyondandır.

### Nereden başlamalı?

| Durumunuz | Okuyun |
|---|---|
| 🔴 Disk doldu, MongoDB durdu | [7](#7-disk-dolduysa) |
| Disk hızla doluyor, neyin doldurduğunu bilmiyorum | [1](#1-yeri-ne-kaplıyor) |
| Veri sildim, disk boşalmadı | [Büyük resim](#büyük-resim), sonra [2](#2-boş-yeri-geri-vermek-compact) |
| Eski veriyi düzenli silmek istiyorum | [4](#4-eski-veriyi-kendiliğinden-silmek-ttl) |
| Çok sayıda belgeyi bir kerede sileceğim | [5](#5-çok-sayıda-belgeyi-silmek) |

### İşaretler

| İşaret | Anlamı |
|---|---|
| 📍 | Komutun hangi sunucuda çalışacağı |
| 🟢 | Yalnızca okur, güvenle çalıştırabilirsiniz |
| 🟡 | Bir şeyi değiştirir |
| 🔴 | Veri siler ya da geri alınamaz |

---

## Büyük resim

Bir kütüphane düşünün. Kitapların çoğunu atarsanız raflar boşalır ama **bina küçülmez**. Yeni gelen kitaplar boş raflara konur.

MongoDB de böyle çalışır. Silinen belgelerin yeri dosyanın içinde boş kalır ve yeni belgeler için **yeniden kullanılır**. İşletim sistemi ise dosyayı hâlâ aynı boyda görür.

```mermaid
flowchart LR
    A["Belgeler silinir"] --> B["Dosyanın içinde<br/>boş yer kalır"]
    B -->|"yeni veri gelir"| C["Boş yer yeniden kullanılır<br/>bir şey yapmanız gerekmez"]
    B -->|"yeni veri gelmeyecek"| D["compact ile<br/>yer geri verilir"]
```

Testte 300.000 belgenin 240.000'ini sildik:

| Ne zaman? | Belge | Verinin boyutu | Dosyanın boyutu |
|---|---|---|---|
| Silmeden önce | 300.000 | 274 MB | 287 MB |
| Sildikten hemen sonra | 60.000 | 55 MB | **520 MB** |
| Birkaç dakika sonra `compact` ile (o sırada 90.000 belge) | 90.000 | 82 MB | **94 MB** |

Ortadaki satır yanlış değildir. **Büyük bir silme, dosyayı önce büyütebilir.** Silinen belgeler hemen yok edilmez, aynı anda dosyaya yeni sayfalar yazılır. Silme işlemleri oplog'a da kaydedilir, o da büyür. Disk dolmak üzereyken büyük bir silme durumu **kötüleştirebilir**.

### Bilmeniz gereken kelimeler

| Kelime | Anlamı |
|---|---|
| **Yeniden kullanılabilir yer (reusable)** | Dosyanın içindeki boş yer. Yeni veri buraya yazılır |
| **`compact`** | Boş yeri dosyadan çıkarıp işletim sistemine geri veren komut |
| **Oplog** | Değişikliklerin listesi. Boyutu sınırlıdır ama o sınıra kadar büyür |
| **Journal** | Çökmeye karşı tutulan geçici kayıtlar: `/var/lib/mongo/journal` |
| **TTL index** | Süresi dolan belgeleri kendiliğinden sildiren index |

---

## 1. Yeri ne kaplıyor?

🟢 📍 **Her üye, ayrı ayrı.** Boyutlar üyeden üyeye değişir:

```bash
mongosh "mongodb://monitor@mongo1/?authSource=admin" --quiet --file space_review.js
```

```
=== 5. Collections with at least 100 MB and 20 % reusable space ===
  collection   documents  data      file      indexes  on_disk   reusable
  -----------  ---------  --------  --------  -------  --------  ---------------
  shop.orders  120000     109.7 MB  519.7 MB  53.1 MB  572.8 MB  191.0 MB (33 %)
```

| Gördüğünüz | Anlamı | Git |
|---|---|---|
| `reusable` yüksek | Veri silinmiş, yeri duruyor | [2](#2-boş-yeri-geri-vermek-compact) |
| `indexes`, `data`'ya yakın ya da büyük | Çok fazla index var | [Gereksiz index'ler](../performance/index_guide.md#8-gereksiz-indexleri-kaldırmak) |
| Bir koleksiyon sürekli büyüyor | Eski veri hiç silinmiyor | [4](#4-eski-veriyi-kendiliğinden-silmek-ttl) |
| `Oplog` büyük | Normaldir, `limit` kadar büyür | [Oplog boyutu](../replication/replica_set_runbook.md#7-oplog-boyutu) |
| `everything else on this disk` büyük | Yer MongoDB'nin verisinde değil | Aşağıya bakın |

🟢 📍 **Sunucu.** Veritabanı dışındakiler için:

```bash
df -h /var/lib/mongo
du -xsh /var/lib/mongo /var/log/mongodb
du -xsh /var/lib/mongo/* | sort -rh | head
```

Sık unutulanlar: eski log dosyaları ([6](#6-log-dosyası)), aynı diske alınmış yedekler, yeniden eşitlemeden kalan `/var/lib/mongo.old`, `/var/lib/mongo/rollback`.

> 🔴 `/var/lib/mongo` içindeki `.wt` dosyalarını ve `journal` dizinini **elle silmeyin**. Veritabanı açılmaz hale gelir.

---

## 2. Boş yeri geri vermek: `compact`

### Önce: gerçekten gerekli mi?

Koleksiyon yeniden aynı boya gelecekse `compact` yapmayın; boş yer zaten kullanılacaktır. Veriyi **kalıcı** olarak azalttıysanız yapın.

### Bilmeniz gerekenler

| | |
|---|---|
| Hangi üyeyi etkiler? | **Yalnızca çalıştırdığınız üyeyi.** Her üyede tekrarlanır |
| Uygulama durur mu? | Hayır. Testte sürerken yazmalar en çok 0,05 saniye bekledi, hata olmadı |
| Üye `SECONDARY` kalır mı? | Evet |
| Hangi yetki gerekir? | O veritabanında `dbAdmin`. `clusterMonitor` ve `hostManager` yetmedi |
| Silmeden hemen sonra yapılır mı? | **Birkaç dakika bekleyin.** Testte hemen yapılınca 40 MB, yaklaşık 15 dakika sonra 200 MB geri geldi |

Yedek alınırken `compact` çalıştırmayın.

### Adımlar

Sıra, [planlı bakımdaki](../replication/replica_set_runbook.md#3-planlı-bakım) gibidir: önce ikinciller, en son birincil.

1. 🟢 **Yalnızca 8.0.** Ne kadar yer kazanacağınızı tahmin edin:

   ```js
   db.getSiblingDB("shop").runCommand({ compact: "orders", dryRun: true })
   ```

   > ⚠️ **`dryRun`'ı 7.0'da kullanmayın.** 7.0 bu seçeneği tanımaz, hata da vermez: `compact`'ı **gerçekten** çalıştırır.

2. 🟡 📍 **İkincil**, doğrudan ona bağlanarak:

   ```js
   db.getSiblingDB("shop").runCommand({ compact: "orders" })
   ```

   Cevaptaki `bytesFreed` geri verilen yerdir. Küçük çıkarsa daha sonra yeniden deneyin.

3. Diğer ikincilde tekrarlayın.

4. 🟡 📍 **Birincil.** `rs.stepDown()` ile görevi bırakın. Sonra aynı komutu artık ikincil olan bu üyede çalıştırın.

Birincilde çalıştırırsanız `will not run compact on an active replica set primary` hatası alırsınız. `force: true` ile zorlanabilir ama `rs.stepDown()` daha güvenlidir.

### 8.0: bütün koleksiyonlar için tek komut

🟡 📍 **Her üyede ayrı ayrı.** `hostManager` rolü yeterlidir. Arka planda bütün koleksiyonları bir kez dolaşır:

```js
db.adminCommand({ autoCompact: true, runOnce: true, freeSpaceTargetMB: 20 })
```

Durdurmak için:

```js
db.adminCommand({ autoCompact: false })
```

`runOnce` yazmazsanız sürekli çalışır. Oplog'a dokunmaz.

---

## 3. Diğer yollar

| Yol | Ne zaman? | Testte |
|---|---|---|
| **Üyeyi baştan eşitlemek** | Birçok koleksiyonda çok boş yer varsa. Bütün dosyalar yeniden, sıkı yazılır | Veri dizini 1.032 MB'tan 290 MB'a indi |
| **Koleksiyonu silmek (`drop`)** | Verinin hiçbiri gerekmiyorsa | Komut anında bitti. Diskteki yer **birkaç dakika sonra** boşaldı |
| **Index silmek** | Kullanılmayan index varsa | Bir index 12-16 MB geri verdi |
| **Daha sıkı sıkıştırma (`zstd`)** | Yeni, büyük, seyrek okunan koleksiyonlarda | Aynı veri varsayılanın yarısından az yer tuttu |

**Baştan eşitleme** adımları: [yeniden eşitlemek](../replication/replica_set_runbook.md#çözüm-yeniden-eşitlemek). Her seferinde yalnızca **bir** üye.

**`zstd`** yalnızca koleksiyon **oluşturulurken** seçilir:

```js
db.getSiblingDB("shop").createCollection("arsiv", { storageEngine: { wiredTiger: { configString: "block_compressor=zstd" } } })
```

Aynı 20.000 belge varsayılan `snappy` ile 572 KB, `zstd` ile 240 KB tuttu. Karşılığında CPU kullanımı artar.

---

## 4. Eski veriyi kendiliğinden silmek: TTL

Log, oturum ya da olay kaydı gibi eskiyen veriler için en iyi çözümdür. MongoDB dakikada bir bakar ve süresi dolanları siler.

1. 🟢 Kaç belgenin silineceğini **önce** görün. Örnek 90 gündür:

   ```js
   db.getSiblingDB("shop").events.countDocuments({ created: { $lt: new Date(Date.now() - 90 * 86400000) } })
   ```

   Sayı çok büyükse önce [5](#5-çok-sayıda-belgeyi-silmek) ile parça parça silin. TTL index oluşur oluşmaz hepsini silmeye başlar.

2. 🔴 📍 **Birincil.** Index'i oluşturun. **Silinen belgeler geri gelmez.**

   ```js
   db.getSiblingDB("shop").events.createIndex({ created: 1 }, { expireAfterSeconds: 90 * 86400 })
   ```

   Testte 17.839 belge 10 saniyeden kısa sürede silindi.

3. 🟡 Süreyi sonradan değiştirmek için index'i silmeniz gerekmez. **Süreyi kısaltmak hemen yeni belgeler sildirir:**

   ```js
   db.getSiblingDB("shop").runCommand({ collMod: "events", index: { keyPattern: { created: 1 }, expireAfterSeconds: 30 * 86400 } })
   ```

> ⚠️ Alan **gerçek bir tarih** olmalıdır. Testte `"2020-01-01"` gibi metin olarak yazılmış tarih ve tarihi olmayan belge silinmedi, hata da çıkmadı.

🟢 Var olan TTL index'leri `space_review.js` 6. bölümde gösterir.

---

## 5. Çok sayıda belgeyi silmek

Milyonlarca belgeyi tek `deleteMany` ile silmek oplog'u hızla doldurur ve ikincilleri geride bırakır. Parça parça silin.

🔴 📍 **Birincil.** Önce `find` ile koşulun doğru belgeleri getirdiğini görün:

```js
const koleksiyon = db.getSiblingDB("shop").orders
const kosul = { created: { $lt: ISODate("2025-01-01") } }
koleksiyon.countDocuments(kosul)
koleksiyon.find(kosul).limit(5)
```

Doğruysa:

```js
let toplam = 0
let silinen
do {
  const idler = koleksiyon.find(kosul, { _id: 1 }).limit(5000).toArray().map(x => x._id)
  silinen = idler.length ? koleksiyon.deleteMany({ _id: { $in: idler } }, { writeConcern: { w: "majority" } }).deletedCount : 0
  toplam += silinen
  sleep(100)
} while (silinen > 0)
toplam
```

`w: "majority"` her parçada ikincillerin yetişmesini bekletir. `sleep(100)` diğer işlere nefes aldırır. Koşuldaki alanda index olmalıdır, yoksa her parça koleksiyonu baştan okur.

Koleksiyonun **çoğunu** silecekseniz ters yolu düşünün: kalacak belgeleri yeni bir koleksiyona kopyalayıp eskisini `drop` etmek diski daha hızlı boşaltır.

---

## 6. Log dosyası

`/var/log/mongodb/mongod.log` kendiliğinden küçülmez. 🟡 📍 **Her üye:**

```js
db.adminCommand({ logRotate: 1 })
```

Yeni bir log açılır, eskisi `mongod.log.2026-12-26T06-53-23` gibi bir adla kalır. Yer ancak eskisini başka yere taşıyınca ya da silince boşalır.

🔴 30 günden eski loglar için, önce `-delete` olmadan çalıştırıp listeye bakın:

```bash
find /var/log/mongodb -name 'mongod.log.20*' -mtime +30 -delete
```

---

## 7. Disk dolduysa

### Ne oluyor?

`mongod` yazamayınca kendini **durdurur**. Bu bilerek yapılır, veriyi korur. Birincil durunca diğer üye görevi alır ve yazmalar **onun** diskini doldurmaya devam eder.

> Testte üç üyenin diski aynı boydaydı. İlk üyenin durmasından **11 saniye sonra** diğer ikisi de durdu. Üç kopyanın olması disk dolmasına karşı koruma **değildir**.

### Belirtiler

🟢 📍 **Sorunlu sunucu:**

```bash
systemctl is-active mongod
df -h /var/lib/mongo
grep -c '"error":28' /var/log/mongodb/mongod.log
```

`failed`, `%100` ve sıfırdan büyük bir sayı görüyorsanız neden disktir. 28, işletim sisteminin "yer kalmadı" kodudur.

### Hâlâ çalışan üye varsa

Önce uygulamanın yazmasını durdurun ya da azaltın. Yoksa sıradaki üye de durur.

### Çözüm: diski büyütmek

En güvenli yol budur. Diskte küçük bir yer açmak yetmeyebilir:

| Denenen | Sonuç |
|---|---|
| Hiçbir şey yapmadan yeniden başlatmak | Açılmadı |
| 1,3 GB'lık diskte 150 MB yer açmak | Açılmadı, açılırken o yer de doldu |
| Diski 1 GB büyütmek | Açıldı. Açılırken 700-900 MB **daha** kullandı |

`mongod` açılırken yarım kalan işleri tamamlar ve bunun için boş yer ister. Diski cömert büyütün.

1. Sanallaştırma ya da depolama ekibinden diski büyütmelerini isteyin.
2. 🟡 📍 **Sunucu.** Dosya sistemini yeni boyuta genişletin. `xfs` için (MongoDB'nin önerdiği dosya sistemi):

   ```bash
   xfs_growfs /var/lib/mongo
   df -h /var/lib/mongo
   ```

   Diskiniz LVM üzerindeyse önce mantıksal birimin de büyütülmesi gerekir; bunu sistem ekibiyle yapın.

3. 🟡 Servisi başlatın:

   ```bash
   systemctl reset-failed mongod
   systemctl start mongod
   ```

4. Diğer üyelerde tekrarlayın. İki üye ayağa kalkınca birincil kendiliğinden seçilir.
5. 🟢 Şimdi nedeni bulun: [1](#1-yeri-ne-kaplıyor). Gereksiz bir koleksiyon varsa `drop` edin; yerin birkaç dakika sonra boşaldığını unutmayın.

### Diski hemen büyütemiyorsanız

- [ ] Aynı diskte MongoDB'ye ait **olmayan** dosyaları taşıyın: yedekler, eski loglar, `/var/lib/mongo.old`
- [ ] 🔴 `.wt` dosyalarına ve `journal` dizinine dokunmayın

Diğer iki üye sağlıklıysa bu üyeyi daha büyük bir diskte [baştan eşitlemek](../replication/replica_set_runbook.md#çözüm-yeniden-eşitlemek) de bir çözümdür.

---

## 8. Önlem

| Önlem | Neden |
|---|---|
| Diskte %80'de uyarı kurmak | `space_review.js` bu eşikte, `health_check.js` %85'te uyarır |
| Oplog için sınırından fazlasını ayırmak | Yoğun yazmada sınırı [aşabilir](../replication/replica_set_runbook.md#bilmeniz-gerekenler) |
| Eskiyen veriye TTL koymak | Koleksiyon sonsuza kadar büyümez |
| Yedekleri ayrı diske almak | Yedek veritabanını durdurmaz |
| Haftalık boyutları saklamak | "Ne zaman dolar?" sorusuna cevap verir |

---

## 9. Sık karşılaşılan hatalar

| Mesaj | Anlamı | Çözüm |
|---|---|---|
| `will not run compact on an active replica set primary` | Birincildesiniz | [2](#adımlar)'deki sırayı izleyin |
| `not authorized on shop to execute command { compact` | Yetki eksik | O veritabanında `dbAdmin` |
| `not authorized on local to execute command { compact: "oplog.rs"` | Oplog için `root` bile yetmez | Aşağıya bakın |
| `no such command: 'autoCompact'` | Sunucu 7.0 | Koleksiyonlarda tek tek `compact` |
| `bytesFreed: 0` | Geri verilecek yer yok ya da henüz erken | Birkaç dakika sonra deneyin |

**Oplog'u küçülttükten sonra** yerini geri almak için özel bir rol gerekir. 🟡 📍 **Birincil:**

```js
db.getSiblingDB("admin").createRole({
  role: "oplogCompact",
  privileges: [{ resource: { db: "local", collection: "oplog.rs" }, actions: ["compact", "collStats"] }],
  roles: []
})
```

Rolü verdiğiniz kullanıcıyla, ikincilde `db.getSiblingDB("local").runCommand({ compact: "oplog.rs" })` çalıştırın.

---

## 10. Kontrol listesi

**`compact` öncesi**

- [ ] Koleksiyon yeniden aynı boya gelmeyecek
- [ ] Silmenin üzerinden en az birkaç dakika geçti
- [ ] O sırada yedek alınmıyor, bütün üyeler sağlıklı
- [ ] Sıra belli: ikinciller, `rs.stepDown()`, eski birincil

**Büyük silme öncesi**

- [ ] Koşul önce `find` ile denendi
- [ ] Diskte ve oplog'da pay var
- [ ] Yedek var
- [ ] Koşuldaki alanda index var
