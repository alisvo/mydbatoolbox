# MongoDB yedekleme ve geri yükleme

Bu doküman bir MongoDB replica set'in nasıl yedekleneceğini ve gerektiğinde nasıl geri döneceğinizi anlatır. Sonunda şunları yapabiliyor olacaksınız:

- Düzenli ve kontrol edilen bir yedek **kurmak**
- Yanlışlıkla silinen bir koleksiyonu, **silinmeden hemen önceki** haliyle geri getirmek
- Bütün sunucular gittiğinde replica set'i **yeniden kurmak**

Daha önce hiç MongoDB yedeği almamış olabilirsiniz. Önce kavramları, sonra adımları göreceksiniz.

> Bütün adımlar MongoDB 7.0.50 ve 8.0.40'ta, Rocky Linux 9 üzerinde, MongoDB Database Tools 100.20.1 ile denendi. Test verisi 300.000 belge, yaklaşık 250 MB'tır. Süreler sizde farklı çıkar.

### Nereden başlamalı?

| Durumunuz | Okuyun |
|---|---|
| Yedek hiç kurulmadı | [Büyük resim](#büyük-resim), sonra [1](#1-yedeği-kurmak) |
| 🔴 Bir koleksiyon ya da veritabanı **silindi** | [3](#3-silinen-veriyi-geri-getirmek) |
| Tek bir koleksiyonun dünkü hali yeterli | [2](#2-tek-koleksiyonu-geri-yüklemek) |
| 🔴 Bütün sunucular gitti | [4](#4-bütün-replica-seti-yeniden-kurmak) |
| Dosya kopyasıyla yedek almak istiyorum | [5](#5-dosya-kopyası) |
| Yedeğim gerçekten çalışıyor mu? | [6](#6-geri-yükleme-provası) |
| Bir hata aldım | [7](#7-sık-görülen-hatalar) |

### İşaretler

| İşaret | Anlamı |
|---|---|
| 📍 | Komutun hangi sunucuda çalışacağı |
| 🟢 | Yalnızca okur, güvenle çalıştırabilirsiniz |
| 🟡 | Bir şeyi değiştirir |
| 🔴 | Veri kaybettirebilir. Önce bölümün tamamını okuyun |

---

## Büyük resim

> **Replica set yedek değildir.** Yanlışlıkla silinen bir koleksiyon, diğer üyelerden de hemen silinir.

Replica set sunucu arızasına karşı korur. İnsan hatasına, hatalı bir uygulamaya ya da bütün sunucuların kaybına karşı yedek gerekir.

Yedeği iki parça olarak düşünün. **Tam yedek**, defterin bir gece çekilmiş fotoğrafıdır. **Oplog arşivi** ise o geceden sonra deftere yazılan her satırın listesidir. Fotoğrafı alıp satırları sırayla üzerine yazarsanız istediğiniz ana ulaşırsınız.

```mermaid
flowchart LR
    F["Tam yedek<br/>gece 02:00"] --> O1["Oplog<br/>02:00 - 02:10"] --> O2["Oplog<br/>02:10 - 02:20"] --> O3["Oplog<br/>..."] --> X["Silme anı<br/>14:37"]
    F -.->|"tam yedek + oplog"| G(["14:37'den hemen<br/>öncesine dönüş"])
```

| | Yalnızca tam yedek | Tam yedek + oplog arşivi |
|---|---|---|
| Dönebileceğiniz an | Yalnızca yedeğin alındığı an | Aradaki herhangi bir an |
| En fazla veri kaybı | Son yedekten beri yazılan her şey | Son oplog dosyasından beri yazılanlar, örneğin 10 dakika |

### Bilmeniz gereken kelimeler

| Kelime | Anlamı |
|---|---|
| **`mongodump` / `mongorestore`** | MongoDB'nin yedek alma ve geri yükleme araçları |
| **Oplog** | MongoDB'nin her değişikliği sırayla yazdığı liste. Boyutu sınırlıdır, eski kayıtlar silinir |
| **Oplog arşivi** | Oplog kayıtlarının silinmeden önce başka yere kopyalanmış hali |
| **`--oplog`** | `mongodump` çalışırken yapılan değişiklikleri de yedeğe ekler. Böylece bütün koleksiyonlar aynı ana ait olur |
| **`--oplogReplay`** | Geri yüklerken oplog kayıtlarını yeniden uygular |
| **Zaman damgası** | Oplog'daki her kaydın sırası. `1798226075:19`, "o saniyedeki 19. işlem" demektir |
| **Yan sunucu** | Geri yüklemenin yapıldığı geçici, ayrı `mongod`. Üretime dokunmadan çalışmanızı sağlar |

### Örnek ortam

| | |
|---|---|
| Replica set | `rs0`: `mongo1`, `mongo2`, `mongo3` |
| Yedek sunucusu | `backup1`; `mongodb-org` paketi kurulu, `mongod` servisi kapalı |
| Tam yedekler | `/backup/mongodump` |
| Oplog arşivi | `/backup/oplog` |
| Örnek veri | `shop` veritabanı, `orders` koleksiyonu |

---

## 1. Yedeği kurmak

🟡 Yedekleri veritabanı sunucusunda **tutmayın**. O sunucunun diski giderse yedek de gider.

### 1.1 Yedek kullanıcısı

📍 **Birincil**, `mongosh` içinde:

```js
db.getSiblingDB("admin").createUser({ user: "backup", pwd: passwordPrompt(), roles: ["backup"] })
```

### 1.2 Bağlantı dosyası

📍 **`backup1`.** Parola komut satırında görünmesin diye bir dosyada durur. `/etc/mongodump.yaml` dosyasını oluşturun:

```yaml
uri: mongodb://backup:PAROLA@mongo1,mongo2,mongo3/?replicaSet=rs0&authSource=admin&readPreference=secondaryPreferred&readConcernLevel=majority
```

```bash
chmod 600 /etc/mongodump.yaml
```

- `secondaryPreferred` yedeği ikincilden alır, birincili yormaz. **Tek üyeli** replica set'te de çalışır; `secondary` yazarsanız orada hata alırsınız.
- Parolada `@ : / ? #` gibi karakterler varsa URL biçiminde yazın; örneğin `@` yerine `%40`.

### 1.3 Scriptler

📍 **`backup1`.** Üç scripti `/usr/local/bin` altına kopyalayın ve çalıştırılabilir yapın:

```bash
chmod +x /usr/local/bin/mongodump_backup.sh /usr/local/bin/oplog_backup.sh /usr/local/bin/oplog_collect.sh
```

| Script | Görevi |
|---|---|
| `mongodump_backup.sh` | Tam yedek alır, dosyayı kontrol eder, eskileri siler |
| `oplog_backup.sh` | Son çalışmasından beri oluşan oplog kayıtlarını arşivler |
| `oplog_collect.sh` | Geri dönüşte gereken oplog dosyalarını seçip birleştirir |

Ayarları [README](../README.md#yedekleme-scriptleri) dosyasındadır.

### 1.4 İlk çalıştırma

📍 **`backup1`.** Sıra önemlidir: **önce oplog, sonra tam yedek**. Böylece oplog arşivi tam yedekten önce başlar ve arada boşluk kalmaz.

```bash
oplog_backup.sh
mongodump_backup.sh
```

İkisi de `OK` yazmalıdır.

### 1.5 Zamanlama

📍 **`backup1`.** `/etc/cron.d/mongodb_backup` dosyasını oluşturun. Oplog her 10 dakikada, tam yedek her gece 02:00'de alınır:

```
SHELL=/bin/bash
PATH=/usr/local/bin:/usr/bin:/bin
*/10 * * * * root oplog_backup.sh >/dev/null 2>&1
0 2 * * * root mongodump_backup.sh >/dev/null 2>&1
```

En fazla ne kadar veri kaybedebileceğinizi oplog aralığı belirler: 10 dakikada bir alıyorsanız en fazla son 10 dakika.

### 1.6 Takip

🟢 📍 **`backup1`.** Yedek bozulduğunda bunu ihtiyaç anında değil, ertesi sabah öğrenmelisiniz.

```bash
ls -d /backup/mongodump/*/BACKUP_OK | tail -1
tail -3 /backup/oplog/oplog_backup.log
```

İlk satır bu geceye ait olmalıdır. İkincide `ERROR` görmemelisiniz. `ERROR gap` görürseniz arşivde bir **boşluk** oluşmuştur: hemen yeni bir tam yedek alın.

---

## 2. Tek koleksiyonu geri yüklemek

Son tam yedekteki hali yeterliyse bu bölüm yeter. Silinmeden önceki **son** hali gerekiyorsa [3](#3-silinen-veriyi-geri-getirmek)'e geçin.

### 2.1 Geri yükleme kullanıcısı

🟡 📍 **Birincil:**

```js
db.getSiblingDB("admin").createUser({ user: "restorer", pwd: passwordPrompt(), roles: ["restore"] })
```

📍 **`backup1`.** `/etc/mongorestore.yaml` dosyasını oluşturun ve iznini `600` yapın:

```yaml
uri: mongodb://restorer:PAROLA@mongo1,mongo2,mongo3/?replicaSet=rs0&authSource=admin
```

### 2.2 Farklı adla yüklemek

🟡 📍 **`backup1`.** En güvenli yol budur: asıl koleksiyona dokunmazsınız. İki veriyi karşılaştırır, sonra karar verirsiniz.

```bash
full=$(dirname "$(ls /backup/mongodump/*/BACKUP_OK | tail -1)")
mongorestore --config=/etc/mongorestore.yaml --gzip --archive="$full/dump.archive.gz" \
  --nsInclude='shop.customers' --nsFrom='shop.customers' --nsTo='shop.customers_restored'
```

### 2.3 Aynı adla yüklemek

`mongorestore` var olan belgeleri **güncellemez**. Bunu denedik: bir belgeyi değiştirip birini sildik, sonra yedeği yükledik.

| Komut | Silinen belge | Değiştirilen belge |
|---|---|---|
| `--drop` olmadan | Geri geldi | Değişmiş haliyle kaldı |
| `--drop` ile | Geri geldi | Yedekteki haline döndü |

> 🔴 `--drop` koleksiyonu önce siler. Yedekten sonra eklenen her şey kaybolur.

---

## 3. Silinen veriyi geri getirmek

Senaryo: saat 14:37'de biri `shop.orders` koleksiyonunu sildi. Uygulama diğer koleksiyonlara yazmaya devam ediyor.

Fikir şudur: üretimi geri almıyoruz. **Yan sunucuda** silinmeden hemen önceki hali oluşturup yalnızca kaybolan koleksiyonu üretime kopyalıyoruz.

| Adım | 📍 Nerede | Ne yapılır |
|---|---|---|
| 3.1 | `backup1` | Oplog'un son hali arşivlenir |
| 3.2 | Birincil | Silme anı bulunur |
| 3.3 | `backup1` | Yan sunucu açılır, tam yedek yüklenir |
| 3.4 | `backup1` | Oplog silme anına kadar uygulanır |
| 3.5 | `backup1` | Veri kontrol edilir |
| 3.6 | `backup1` | Koleksiyon üretime kopyalanır |

### 3.1 Oplog'u hemen arşivleyin

🟢 📍 **`backup1`.** İlk iş budur. Silme anı arşive girmiş olur, oplog'dan düşse bile kaybolmaz.

```bash
oplog_backup.sh
```

### 3.2 Silme anını bulun

🟢 📍 **Birincil**, `mongosh` içinde:

```js
db.getSiblingDB("local").oplog.rs.find(
  { op: "c", ns: "shop.$cmd", "o.drop": { $exists: true } },
  { ts: 1, wall: 1, o: 1 }
).sort({ ts: 1 })
```

Çıktıda şuna benzer bir satır görürsünüz:

```
{ ts: Timestamp({ t: 1798226075, i: 19 }), o: { drop: 'orders' }, wall: ISODate('2026-12-25T19:14:35.246Z') }
```

Zaman damgasını `t:i` biçiminde not edin: **`1798226075:19`**. Geri yükleme bu işlemden **hemen önce** duracaktır.

- **Bütün veritabanı silindiyse** her koleksiyon için ayrı bir `drop` satırı görürsünüz. O anki satırların **ilkini** alın.
- **Koleksiyon değil belgeler silindiyse** aşağıdaki sorguyu kullanın.
- **Kayıt oplog'dan düşmüşse** arşivde arayın. 📍 `backup1`:

```bash
cd /backup/oplog
for f in *.bson.gz; do zcat "$f" | bsondump --quiet | grep '"drop":"orders"'; done
```

**Silinen belgeleri aramak.** MongoDB toplu silmeleri tek bir oplog kaydında (`applyOps`) gruplar, bu yüzden iki biçime birden bakılır. Sorguya silmeden biraz önceki saati yazın, `wall` değerinden hatalı silmeyi bulun ve onun **ilk** satırını alın. Uygulamanın normal silmeleri de listede olabilir.

```js
db.getSiblingDB("local").oplog.rs.find(
  {
    wall: { $gte: ISODate("2026-12-25T14:30:00+03:00") },
    $or: [
      { op: "d", ns: "shop.orders" },
      { "o.applyOps": { $elemMatch: { op: "d", ns: "shop.orders" } } }
    ]
  },
  { ts: 1, wall: 1 }
).sort({ ts: 1 })
```

### 3.3 Yan sunucuyu açın

🟡 📍 **`backup1`.** Sürümü üretimle aynı olmalıdır. Diskte verinin açılmış hali için yer olduğunu kontrol edin. Yalnızca `localhost` dinler, bu yüzden parola gerekmez.

```bash
mkdir -p /restore/data
mongod --dbpath /restore/data --port 27018 --bind_ip localhost --fork --logpath /restore/mongod.log
```

Silme anından **önceki** son tam yedeği seçin ve yükleyin:

```bash
ls -d /backup/mongodump/*/BACKUP_OK
full=/backup/mongodump/20261225_020000
mongorestore --port 27018 --gzip --archive="$full/dump.archive.gz" --oplogReplay
```

Son satırda `0 document(s) failed to restore` görmelisiniz.

### 3.4 Oplog'u silme anına kadar uygulayın

🟢 📍 **`backup1`.** Gereken dosyaları birleştirin. Script, zincirde kopukluk varsa durur ve söyler.

```bash
oplog_collect.sh "$full" /restore/oplog
```

Son satırdaki `usable up to` zamanı silme anından sonra olmalıdır.

🟡 Şimdi uygulayın. `--oplogLimit` değerine 3.2'de bulduğunuz damgayı yazın:

```bash
mongorestore --port 27018 --oplogReplay --oplogFile=/restore/oplog/oplog.bson \
  --oplogLimit=1798226075:19 /restore/oplog/empty
```

Sondaki boş dizin gereklidir: `mongorestore` bir yedek dizini bekler, biz yalnızca oplog uyguluyoruz.

> Testte saniyede yaklaşık 4.000 işlem uygulandı. Yoğun bir sistemde bir günlük oplog saatler sürebilir. Tam yedeği sık almak bu süreyi kısaltır.

### 3.5 Kontrol edin

🟢 📍 **`backup1`:**

```bash
mongosh --quiet --port 27018 --eval 'db.getSiblingDB("shop").orders.countDocuments()'
mongosh --quiet --port 27018 --eval 'db.getSiblingDB("shop").orders.getIndexes()'
```

Sayı beklediğiniz gibi mi? Son kayıtlar orada mı? Mümkünse uygulama ekibine baktırın.

> ⚠️ Tam yedekten sonra bir koleksiyonda hem index oluşturulup hem de koleksiyonun **adı değiştirildiyse**, `mongorestore` index'i eski ada kurar. Eski adla boş bir koleksiyon görürsünüz, yeni adda index eksik olur. Eksik index'i elle oluşturun.

### 3.6 Üretime kopyalayın

🟡 📍 **`backup1`.** Üretimde `orders` hâlâ yoksa doğrudan kopyalayın. Index'ler de birlikte gelir. Kullanıcı ve dosya [2.1](#21-geri-yükleme-kullanıcısı)'dedir.

```bash
mongodump --quiet --port 27018 --db=shop --collection=orders --archive |
  mongorestore --config=/etc/mongorestore.yaml --nsInclude='shop.orders' --archive
```

Uygulama silmeden sonra `orders` koleksiyonunu yeniden oluşturup yazmaya başladıysa sağdaki komuta `--nsFrom='shop.orders' --nsTo='shop.orders_restored'` ekleyin. Ayrı adla yükleyip iki veriyi uygulama ekibiyle birleştirin.

İşiniz bitince yan sunucuyu kapatın. Emin olduktan sonra `/restore` dizinini silebilirsiniz.

```bash
mongosh --quiet --port 27018 --eval 'db.getSiblingDB("admin").shutdownServer()'
```

Bağlantının koptuğunu söyleyen bir hata görmeniz normaldir.

---

## 4. Bütün replica set'i yeniden kurmak

Bütün sunucular gitti, elinizde yalnızca yedek var.

1. 🟡 Yeni sunucuları [replica set runbook'undaki](../replication/replica_set_runbook.md#1-kurulum) 1.1, 1.2 ve 1.3 adımlarıyla hazırlayın.

2. 🟡 📍 **Birinci sunucu.** Şimdilik **tek üyeyle** başlatın ve ilk kullanıcıyı oluşturun:

   ```js
   rs.initiate({ _id: "rs0", members: [{ _id: 0, host: "mongo1:27017" }] })
   db.getSiblingDB("admin").createUser({ user: "admin", pwd: passwordPrompt(), roles: ["root"] })
   ```

   İkinci komut birincil seçilmeden hata verirse birkaç saniye bekleyip yeniden çalıştırın.

3. 🟡 📍 **Birinci sunucu.** Yedeği yükleyin. `--drop` **yazmayın**: kullanıcıları da siler, giriş yapan kullanıcı yetkisini kaybeder ve işlem yarıda kalır.

   ```bash
   mongorestore "mongodb://admin@localhost/?authSource=admin" \
     --gzip --archive=/backup/mongodump/20261225_020000/dump.archive.gz --oplogReplay
   ```

   Uygulama kullanıcıları ve parolaları da yedekle birlikte gelir.

4. 🟡 Oplog arşiviniz sağlamsa tam yedekten sonrasını da uygulayabilirsiniz. Bunu önce bir **yan sunucuda** ([3.3](#33-yan-sunucuyu-açın), [3.4](#34-oplogu-silme-anına-kadar-uygulayın)) yapın; `--oplogLimit` yazmazsanız arşivin sonuna kadar gider. Sonra o sunucudan alınan yedeği buraya yükleyin.

5. 🟡 Diğer sunucuları [boş olarak ekleyin](../replication/replica_set_runbook.md#51-üye-eklemek). Veriyi birinciden kendileri kopyalarlar.

6. 🟡 `backup1` üzerindeki `/backup/oplog/last_timestamp` dosyasını silin ve [1.4](#14-ilk-çalıştırma)'ü yeniden yapın. Yeni replica set'in oplog'u baştan başlar, eski arşivin devamı değildir. Eski arşivi de ayrı bir dizine taşıyın.

---

## 5. Dosya kopyası

`mongodump` her belgeyi tek tek okur ve geri yüklerken index'leri yeniden kurar. Veri büyüdükçe bu uzun sürer. Alternatif, kapalı bir ikincilin dosyalarını olduğu gibi kopyalamaktır.

| | `mongodump` | Dosya kopyası |
|---|---|---|
| Üye kapanır mı? | Hayır | Evet, kopya süresince |
| Yedek boyutu (test verisi) | 8 MB | 72 MB, index'ler ve oplog dahil |
| Geri dönüş | Belgeler yüklenir, index'ler yeniden kurulur | Dosyalar yerine konur |
| Tek koleksiyon seçilebilir mi? | Evet | Hayır, önce tamamı açılır |

### 5.1 Almak

🟡 📍 **Bir ikincil.** Bu sırada başka bir üye kaybederseniz yazma durur. Kopya, oplog penceresinden kısa sürmelidir. Tek üyeli replica set'te bu yöntem **kesinti** demektir.

```bash
mkdir -p /backup/files
systemctl stop mongod
tar -C /var/lib/mongo -czf /backup/files/mongo.tar.gz .
systemctl start mongod
```

Dosyayı yedek sunucusuna taşıyın.

> 🔴 `mongod` **çalışırken** `tar` ya da `cp` ile alınan kopya güvenilir değildir.

### 5.2 Geri dönmek

🔴 📍 **Yeni sunucu.** `/var/lib/mongo` boş, `mongod` kapalı olmalıdır. Dosyaları yerine koyun:

```bash
systemctl stop mongod
ls -A /var/lib/mongo
tar -C /var/lib/mongo -xzf /backup/files/mongo.tar.gz
chown -R mongod:mongod /var/lib/mongo
```

Kopya, eski replica set'in üye listesini de taşır. Onu temizlemek için sunucuyu geçici olarak tek başına, başka bir portta açın:

```bash
runuser -u mongod -- mongod --dbpath /var/lib/mongo --port 27018 --bind_ip localhost --fork --logpath /var/log/mongodb/restore.log
mongosh --quiet --port 27018 --eval 'db.getSiblingDB("local").dropDatabase()'
mongosh --quiet --port 27018 --eval 'db.getSiblingDB("admin").shutdownServer()'
```

`local` veritabanında yalnızca replica set bilgisi ve oplog vardır; sizin veriniz başka veritabanlarındadır.

Servisi normal açın, eski `admin` kullanıcınızla bağlanıp yeni replica set'i tek üyeyle başlatın:

```bash
systemctl start mongod
mongosh "mongodb://admin@localhost/?authSource=admin"
```

```js
rs.initiate({ _id: "rs0", members: [{ _id: 0, host: "mongo1:27017" }] })
```

Diğer üyeleri [boş olarak ekleyin](../replication/replica_set_runbook.md#51-üye-eklemek).

---

## 6. Geri yükleme provası

> **Hiç geri yüklenmemiş yedek, yedek sayılmaz.**

Ayda bir, üretime dokunmadan yapın:

1. Son tam yedeği yan sunucuya yükleyin ([3.3](#33-yan-sunucuyu-açın))
2. `oplog_collect.sh` ile oplog'u birleştirip `--oplogLimit` olmadan uygulayın ([3.4](#34-oplogu-silme-anına-kadar-uygulayın))
3. En önemli koleksiyonların belge sayısını ve index'lerini üretimle karşılaştırın
4. Toplam süreyi **not edin**. "Ne kadar sürede döneriz?" sorusunun tek dürüst cevabı budur

---

## 7. Sık görülen hatalar

| Hata | Nedeni | Çözüm |
|---|---|---|
| `auth error: unable to authenticate` | Parola ya da `authSource` yanlış | Bağlantı dosyasını kontrol edin |
| `server selection error` | Sunuculara ulaşılamıyor ya da tek üyede `readPreference=secondary` | `secondaryPreferred` kullanın |
| `error getting oplog start ... not authorized on config` | Kullanıcının `backup` rolü yok | Rolü verin ([1.1](#11-yedek-kullanıcısı)) |
| `no space left on device` | Yedek diski dolu | Yer açın. Script başarısız yedekten sonra eskileri silmez |
| `ERROR gap: the oplog no longer contains ...` | Oplog arşivi uzun süre çalışmamış, aradaki kayıtlar silinmiş | Hemen tam yedek alın. O boşluğun içine dönülemez |
| `ERROR no oplog entries from ...` | Okunan üye geride | Bir sonraki çalışmada düzelir. Sürerse ikincilin gecikmesine bakın |
| `ERROR gap between ...` (`oplog_collect.sh`) | Arşivde bir dosya eksik | Boşluktan sonraki bir tam yedekle başlayın ya da boşluğa kadar dönün |
| `cannot use --oplogReplay with includes specified` | Oplog tek koleksiyona uygulanamaz | Yan sunucuya tamamını yükleyin ([3](#3-silinen-veriyi-geri-getirmek)) |
| `4999 document(s) failed to restore` | Belgeler zaten var, `mongorestore` üzerine yazmaz | Farklı adla yükleyin ([2.2](#22-farklı-adla-yüklemek)) |
| `don't know what to do with subdirectory ..., skipping` | Arşivin seçmediğiniz bölümleri atlanıyor | Sorun değildir |

---

## 8. Kontrol listesi

- [ ] Yedekler veritabanı sunucularından **ayrı** bir yerde
- [ ] Oplog arşivi her 10 dakikada, tam yedek her gece çalışıyor
- [ ] `BACKUP_OK` ve oplog log'u her gün kontrol ediliyor
- [ ] Oplog arşivi, en eski tam yedekten daha uzun süre saklanıyor
- [ ] Yedek dosyalarını yalnızca yetkili kişiler okuyabiliyor; içlerinde bütün veri ve parola özetleri var
- [ ] Son geri yükleme provasının tarihi ve süresi yazılı
