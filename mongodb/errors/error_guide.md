# MongoDB hata rehberi

Bir hata mesajı aldığınızda ne anlama geldiğini ve ne yapacağınızı buradan bulun. Mesajın bir parçasını sayfada aratmak (`Ctrl+F`) en hızlı yoldur.

> Buradaki hataların tamamı MongoDB 7.0.50 ve 8.0.40'ta **gerçekten oluşturuldu**, mesajlar oradan alındı. Mesajların ilk kısmı sunucudan gelir ve bütün programlama dillerinde aynıdır. Bağlantı hatalarının metni ise kullanılan sürücüye göre biraz değişir; buradakiler `mongosh`'tandır.

### Nereden başlamalı?

| Ne oluyor? | Okuyun |
|---|---|
| Bağlanamıyorum | [1](#1-bağlantı-hataları) |
| Giriş yapamıyorum ya da yetkim yok | [2](#2-giriş-ve-yetki-hataları) |
| 🔴 `mongod` açılmıyor | [3](#3-mongod-açılmıyor) |
| Kayıt eklerken ya da değiştirirken hata alıyorum | [4](#4-yazma-hataları) |
| Sorgu hata veriyor | [5](#5-sorgu-hataları) |
| Süre aşımı, kilit ya da transaction hatası | [6](#6-süre-aşımı-ve-transaction-hataları) |
| Birincil değişirken hata alıyorum | [7](#7-replica-set-hataları) |

---

## Bir hatayı okumak

Hataların çoğunda üç parça vardır:

```
MongoServerError: E11000 duplicate key error collection: shop.orders index: _id_ dup key: { _id: 1 }
```

| Parça | Örnekte | Ne işe yarar? |
|---|---|---|
| Kimden geldiği | `MongoServerError` | **Sunucu** reddetti. `MongoNetworkError` ve `MongoServerSelectionError` ise sunucuya **ulaşılamadığını** söyler |
| Kod | `11000` | Her dilde aynıdır, aratmak için en iyisidir |
| Ayrıntı | Koleksiyon, index, değer | Sorunun yeri |

`mongosh`'ta kodu görmek için, hatadan hemen sonra:

```js
try { db.orders.insertOne({ _id: 1 }) } catch (e) { print(e.codeName, e.code, e.message) }
```

---

## 1. Bağlantı hataları

| Mesaj | Anlamı | Ne yapmalı? |
|---|---|---|
| `connect ECONNREFUSED 10.0.0.5:27017` | Sunucuya ulaşıldı, o portta kimse dinlemiyor | `mongod` kapalı, port yanlış ya da `bindIp` bu adresi içermiyor |
| `getaddrinfo ENOTFOUND mongo9` | Sunucu adı çözülemedi | Adı kontrol edin; DNS ya da `/etc/hosts` |
| `Socket 'connect' timed out` | Hiç cevap gelmedi | Genellikle arada güvenlik duvarı vardır ya da sunucu kapalıdır |
| `Server selection timed out` | Uygun üye bulunamadı | `replicaSet` adı yanlış ya da birincil yok |
| `Password contains unescaped characters` | Paroladaki özel karakter adresi bozuyor | Aşağıya bakın |
| `Client network socket disconnected before secure TLS connection was established` | Siz şifreli bağlanıyorsunuz, sunucu TLS kullanmıyor | Adresten `tls=true` çıkarın ya da sunucuda TLS'i açın ([güvenlik](../security/security_runbook.md)) |
| `connection <monitor> to ... closed` | Sunucu TLS istiyor, siz şifresiz bağlanıyorsunuz | Adrese `tls=true` ve `tlsCAFile` ekleyin ([TLS](../security/security_runbook.md#bağlanamıyorsanız)) |
| Bağlantı hemen kopuyor, log'da `too many open connections` | Bağlantı sınırı dolu | [Bağlantı sınırı](../performance/slow_or_hung_runbook.md#22-bağlantı-sınırı-doldu) |

**Paroladaki özel karakterler** adres içinde kodlanmalıdır: `/` yerine `%2F`, `@` yerine `%40`, `:` yerine `%3A`. Örneğin `a/b` parolası `a%2Fb` yazılır. `mongosh`'ta parolayı adrese hiç yazmazsanız sorar ve bu sorun olmaz.

### Sırayla kontrol

1. 🟢 📍 **Sunucu.** Servis çalışıyor mu, hangi adresi dinliyor?

   ```bash
   systemctl is-active mongod
   ss -lntp | grep 27017
   ```

   Yalnızca `127.0.0.1:27017` görüyorsanız dışarıdan bağlanılamaz; `/etc/mongod.conf` içindeki `bindIp`'e sunucunun adını ekleyin.

2. 🟢 📍 **Bağlanan makine.** Port açık mı?

   ```bash
   timeout 3 bash -c '</dev/tcp/mongo1/27017' && echo acik || echo kapali
   ```

---

## 2. Giriş ve yetki hataları

| Mesaj | Kod | Anlamı | Ne yapmalı? |
|---|---|---|---|
| `Authentication failed` | 18 | Kullanıcı, parola **ya da** `authSource` yanlış | Hangisi olduğunu bilerek söylemez. Adreste `authSource=admin` var mı bakın |
| `Command find requires authentication` | 13 | Hiç giriş yapmadınız | Kullanıcıyla bağlanın |
| `not authorized on shop to execute command { insert...` | 13 | Giriş tamam, rol yetmiyor | Mesajdaki veritabanı ve komut için rol verin ([güvenlik](../security/security_runbook.md)) |

> `Authentication failed` hatasının en sık nedeni parola değil `authSource`'tur. Adres `mongodb://admin@mongo1/shop` ise MongoDB kullanıcıyı `shop` içinde arar. Kullanıcı `admin` veritabanındaysa doğrusu `.../shop?authSource=admin` olur.

🟢 📍 **Sunucu.** Gerçek nedeni log yazar:

```bash
grep '"Failed to authenticate"' /var/log/mongodb/mongod.log | tail -3
```

`UserNotFound` kullanıcının o veritabanında olmadığını, `AuthenticationFailed` parolanın yanlış olduğunu gösterir.

---

## 3. `mongod` açılmıyor

### Önce nedeni görün

🟢 📍 **Sorunlu sunucu.** Üçünü sırayla çalıştırın:

```bash
systemctl status mongod --no-pager | head -5
journalctl -u mongod -n 20 --no-pager
grep -E '"s":"[EF]"' /var/log/mongodb/mongod.log | tail -5
```

Yapılandırma hatası log dosyasına **yazılmaz**, yalnızca `journalctl`'de görünür. Bu yüzden ikisine de bakın.

`status` çıktısındaki `status=` sayısı yön gösterir:

| `status=` | Genellikle |
|---|---|
| `2` | `/etc/mongod.conf` hatalı |
| `48` | Adres ya da port kullanılamıyor |
| `62` | Verinin uyumluluk sürümü bu `mongod`'a uymuyor |
| `100` | Veri dizini yok ya da başka bir `mongod` kullanıyor |
| `14` | Dosya izni ya da veri dosyası sorunu |
| `1` | Diğerleri. Mesaja bakın |

### Mesajlar

| Mesaj | Neden | Çözüm |
|---|---|---|
| `Error parsing YAML config file: ... error at line 40` | Yazım hatası, çoğunlukla **Tab** karakteri | O satırda boşluk kullanın. `grep -nP '\t' /etc/mongod.conf` bulur |
| `Unrecognized option: storag.x` | Ayar adı yanlış ya da yanlış girinti | Yazımı ve hangi bölümün altında olduğunu kontrol edin |
| `duplicate key: net.port` | Aynı bölüm iki kez yazılmış | İki `net:` bölümünü birleştirin |
| `permissions on /etc/mongod.keyfile are too open` | Keyfile'ı herkes okuyabiliyor | `chmod 400 /etc/mongod.keyfile` |
| `error opening file: /etc/mongod.keyfile: bad file` | Keyfile'ı `mongod` okuyamıyor | `chown mongod:mongod /etc/mongod.keyfile` |
| `Data directory /data/yok not found` | `dbPath` yok ya da disk bağlanmamış | `df -h` ile diske bakın. Disk bağlı değilse dizini **oluşturmayın**, önce diski bağlayın |
| `Cannot assign requested address` | `bindIp`'teki adres bu sunucuda yok | Doğru adresi yazın |
| `Address already in use` | Port dolu | `ss -lntp \| grep 27017` ile kimin kullandığını görün |
| `DBPathInUse: Unable to lock the lock file` | Aynı veriyi kullanan başka bir `mongod` çalışıyor | `ps -ef \| grep mongod`. `mongod.lock` dosyasını **silmeyin** |
| `Failed to unlink socket file ... Operation not permitted` | `/tmp/mongodb-27017.sock` başka kullanıcıya ait | `mongod` kapalıyken o dosyayı silin |
| `Failed to open /var/log/mongodb/mongod.log` | Log dizininin sahibi yanlış | `chown -R mongod:mongod /var/log/mongodb` |
| WiredTiger mesajında `"error":13` | Veri dosyalarının sahibi yanlış | Aşağıya bakın |
| WiredTiger mesajında `"error":28` | Disk dolu | [Disk dolduysa](../storage/disk_space_guide.md#7-disk-dolduysa) |
| `The provided SSL certificate is expired or not yet valid` | Sertifikanın süresi dolmuş | [Sertifikayı yenilemek](../security/security_runbook.md#6-sertifikayı-yenilemek) |
| `UPGRADE PROBLEM ... featureCompatibilityVersion` | Sürüm ile veri uyuşmuyor | [Yükseltme sorunları](../upgrade/upgrade_7_to_8_runbook.md#6-sık-karşılaşılan-sorunlar) |
| `Unknown --setParameter` | Bu sürümde olmayan bir ayar | O satırı silin |

**Dosya sahipliği.** Biri `mongod`'u `root` ile elle başlattıysa dosyaların bir kısmı `root`'un olur ve servis açılmaz. 🟢 Önce bakın, 🟡 sonra düzeltin:

```bash
find /var/lib/mongo ! -user mongod | head
chown -R mongod:mongod /var/lib/mongo
```

Bu yüzden `mongod`'u her zaman `systemctl` ile başlatın.

Düzelttikten sonra:

```bash
systemctl reset-failed mongod
systemctl start mongod
```

---

## 4. Yazma hataları

| Mesaj | Kod | Anlamı | Ne yapmalı? |
|---|---|---|---|
| `E11000 duplicate key error` | 11000 | Bu değer zaten var | Mesaj hangi index ve değer olduğunu yazar. [Unique index](../performance/index_guide.md#7-tekrar-eden-değer-varken-unique-index) |
| `Document failed validation` | 121 | Belge, koleksiyonun kurallarına uymuyor | Aşağıya bakın |
| `BSONObj size: ... is invalid` | 10334 | Belge 16 MB sınırını aştı | Genellikle sürekli büyüyen bir dizi vardır. Diziyi ayrı koleksiyona taşıyın |
| `Update document requires atomic operators` | - | `$set` unutuldu | `updateOne({ _id: 1 }, { $set: { a: 2 } })` |
| `would modify the immutable field '_id'` | 66 | `_id` değiştirilemez | Yeni belge ekleyip eskisini silin |
| `Cannot apply $inc to a value of non-numeric type` | 14 | Alan sayı değil | Mesaj hangi belge olduğunu yazar; veriyi düzeltin |
| `The field 'a' must be an array` | 2 | `$push` dizi olmayan alana yapıldı | Alanın tipini kontrol edin |
| `Updating the path 'z' would create a conflict` | 40 | Aynı komutta hem `z` hem `z.a` değişiyor | İkisini ayırın |
| `Cannot create field 'b' in element {a: 1}` | 28 | `a` bir nesne değil, altına alan eklenemez | Önce `a`'yı nesneye çevirin |
| `db already exists with different case` | 13297 | `Shop` ile `shop` birlikte olamaz | Var olan adı aynen yazın |
| `Invalid collection name` | 73 | Adda izin verilmeyen karakter var, örneğin `$` | Başka ad seçin |

**`Document failed validation`** nedenini mesajda söylemez, ayrıntı içindedir:

```js
try { db.orders.insertOne({ tc: 7 }) } catch (e) { print(JSON.stringify(e.errInfo, null, 2)) }
```

Çıktıda `propertyName` alanı, `specifiedAs` beklenen kuralı, `consideredValue` gönderdiğiniz değeri gösterir.

---

## 5. Sorgu hataları

| Mesaj | Kod | Anlamı | Ne yapmalı? |
|---|---|---|---|
| `unknown operator: $gtt` | 2 | Operatör adı yanlış | Yazımı düzeltin |
| `Unrecognized pipeline stage name: '$macth'` | 40324 | Aggregate adımının adı yanlış | Yazımı düzeltin |
| `Cannot do exclusion on field n in inclusion projection` | 31254 | Aynı projeksiyonda hem `1` hem `0` var | Birini seçin. Yalnızca `_id: 0` diğerleriyle karışabilir |
| `no such command` | 59 | Komut adı yanlış ya da bu sürümde yok | Sürüme bakın: `db.version()` |
| `can't $divide by zero` | 2 | Bölen sıfır | `$cond` ile sıfırı ayırın |
| `Failed to parse number 'x' in $convert with no onError value` | 241 | Metin sayıya çevrilemedi | Aşağıya bakın |
| `Exceeded memory limit for $group` | 292 | Gruplama belleğe sığmadı, diske yazma kapalı | `{ allowDiskUse: true }` ekleyin |
| `Sort exceeded memory limit` | 292 | Sıralama belleğe sığmadı | [Büyük sıralamalar](../performance/index_guide.md#45-büyük-sıralamalar) |
| `BSONObjectTooLarge` | 10334 | Sonuçtaki **tek bir belge** 16 MB'ı aştı | Genellikle bütün belgeleri tek dizide toplayan `$push`. `allowDiskUse` bunu çözmez |
| `text index required for $text query` | 27 | Metin araması için index yok | `text` index oluşturun |
| `unable to find index for $geoNear query` | 291 | Konum araması için index yok | `2dsphere` index oluşturun |
| `cursor id ... not found` | 43 | Sonucu okumaya çok ara verildi ya da cursor kapandı | Sonucu daha hızlı okuyun, daha küçük parçalar isteyin |

**Bozuk bir değer bütün sorguyu durdurmasın** istiyorsanız `$toInt` yerine `$convert` kullanın. Testte çevrilemeyen değer `null` oldu ve sorgu tamamlandı:

```js
db.orders.aggregate([{ $project: { adet: { $convert: { input: "$adet", to: "int", onError: null, onNull: null } } } }])
```

---

## 6. Süre aşımı ve transaction hataları

| Mesaj | Kod | Anlamı | Ne yapmalı? |
|---|---|---|---|
| `operation exceeded time limit` | 50 | `maxTimeMS` doldu | Ya sorgu yavaş ya da kilit bekliyor. [Yavaş ya da takıldı](../performance/slow_or_hung_runbook.md) |
| `Write conflict during plan execution` | 112 | Aynı belgeyi iki transaction değiştirdi | Beklenen bir durumdur. Uygulama transaction'ı **baştan** denemelidir |
| `Transaction with { txnNumber: 1 } has been aborted` | 251 | Transaction iptal edilmiş | 60 saniyeyi aşmış ya da oturumu kapatılmış olabilir. Baştan deneyin, transaction'ı kısaltın |
| `Not enough data-bearing nodes` | 100 | İstenen `w` değeri üye sayısından büyük | `w: "majority"` kullanın |
| `waiting for replication timed out` | 64 | Yazma yapıldı, onayı zamanında gelmedi | Yazma **kalmış olabilir**. [Ayrıntısı](../replication/replica_set_runbook.md#yazma-kaybı-olur-mu) |

---

## 7. Replica set hataları

Birincili değiştirirken `retryWrites` kapalı bir uygulamanın aldıkları:

| Mesaj | Kod | Anlamı | Ne yapmalı? |
|---|---|---|---|
| `operation was interrupted` | 11602 | Birincil değişti, işlem yarıda kesildi | Yeniden deneyin |
| `not primary` | 10107 | Yazma ikincile gitti | Adrese bütün üyeleri ve `replicaSet` yazın |

`retryWrites` varsayılan olarak açıktır ve bu ikisini çoğu zaman uygulamaya hiç göstermez. Kapatmayın.

Diğerleri: [replica set hataları](../replication/replica_set_runbook.md#10-sık-görülen-hatalar).

---

## 8. Başka rehberlerdeki hatalar

| Konu | Nerede? |
|---|---|
| Index oluşturma ve silme | [Index hataları](../performance/index_guide.md#9-sık-karşılaşılan-hatalar) |
| 7.0'dan 8.0'a yükseltme | [Yükseltme sorunları](../upgrade/upgrade_7_to_8_runbook.md#6-sık-karşılaşılan-sorunlar) |
| `compact` ve disk | [Disk hataları](../storage/disk_space_guide.md#9-sık-karşılaşılan-hatalar) |
| Yedek ve geri yükleme | [Yedekleme runbook'u](../backup/backup_restore_runbook.md) |
| Kullanıcı ve TLS | [Güvenlik runbook'u](../security/security_runbook.md) |

---

## 9. Yardım isterken

Sorunu birine aktaracaksanız şunları hazırlayın. Çoğu zaman bunları toplarken cevabı kendiniz bulursunuz.

- [ ] Hatanın **tamamı**, kod numarasıyla
- [ ] Saat ve hangi sunucu
- [ ] `db.version()` ve uygulamanın sürücü sürümü
- [ ] O dakikaya ait log satırları
- [ ] Son değişen ne: ayar, sürüm, uygulama, ağ
- [ ] [health_check.js](../README.md#health_checkjs) çıktısı

> Log ve hata mesajlarında **gerçek müşteri verisi** olabilir (örneğin `dup key` içinde). Dışarıya göndermeden önce temizleyin.
