# MongoDB replica set: kurmak, yönetmek, sorun çıkınca toparlamak

Bu doküman üç sunuculu bir MongoDB replica set'i anlatır. Sonunda şunları yapabiliyor olacaksınız:

- Sıfırdan bir replica set **kurmak**
- Durumunu okumak ve **kesintisize yakın bakım** yapmak
- Üye **eklemek ve çıkarmak**
- Birincil çöktüğünde, bir üye çok geride kaldığında ya da çoğunluk kaybolduğunda **doğru adımı atmak**

Daha önce hiç replica set yönetmemiş olabilirsiniz. Önce kavramları, sonra adımları göreceksiniz.

> Bütün adımlar MongoDB 7.0.50 ve 8.0.40'ta, Rocky Linux 9 üzerinde, resmi `mongodb-org` paketleriyle denendi. Süreler küçük bir veritabanıyla, tek bilgisayardaki üç sanal sunucuda ölçüldü. Sizde farklı çıkar; aralarındaki oran yol gösterir.

### Nereden başlamalı?

| Durumunuz | Okuyun |
|---|---|
| Replica set'i hiç bilmiyorum | [Büyük resim](#büyük-resim) |
| Yeni kuracağım | [1](#1-kurulum) |
| Sağlıklı mı, bakmak istiyorum | [2](#2-durumu-okumak) |
| Sunucuya yama geçeceğim, yeniden başlatacağım | [3](#3-planlı-bakım) |
| Birincil çöktü | [4](#4-birincil-çökerse) |
| Üye ekleyeceğim ya da çıkaracağım | [5](#5-üye-eklemek-ve-çıkarmak) |
| Bir üye `RECOVERING` durumunda kaldı | [6](#6-bir-üye-çok-geride-kaldıysa) |
| Oplog'u büyüteceğim | [7](#7-oplog-boyutu) |
| 🔴 Birincil yok, yazılamıyor | [8](#8-çoğunluk-kaybolduysa) |
| Uygulama nasıl bağlanmalı | [9](#9-uygulama-tarafı) |
| Bir hata aldım | [10](#10-sık-görülen-hatalar) |

### İşaretler

| İşaret | Anlamı |
|---|---|
| 📍 | Komutun hangi sunucuda çalışacağı |
| 🟢 | Yalnızca okur, güvenle çalıştırabilirsiniz |
| 🟡 | Bir şeyi değiştirir ya da kısa bir kesinti yaratır |
| 🔴 | Veri kaybettirebilir. Önce bölümün tamamını okuyun |

---

## Büyük resim

Replica set, aynı veriyi tutan birkaç MongoDB sunucusudur. Bir toplantı düşünün: kararları **bir kişi** yazar, diğerleri onun defterinden kopyalar. Yazan kişi ayrılırsa kalanlar oylamayla yenisini seçer. Oylamanın geçerli olması için de **çoğunluğun** odada olması gerekir.

```mermaid
flowchart LR
    U([Uygulama]) -->|yazma| P[("mongo1<br/>PRIMARY")]
    P -->|oplog| S1[("mongo2<br/>SECONDARY")]
    P -->|oplog| S2[("mongo3<br/>SECONDARY")]
```

Bütün dokümanı açıklayan kural şudur:

> **Çoğunluk yoksa birincil yoktur. Birincil yoksa yazma da yoktur.**

| Oy veren üye | Gereken çoğunluk | Kaç üye kaybedilebilir |
|---|---|---|
| 2 | 2 | 0 |
| **3** | **2** | **1** |
| 4 | 3 | 1 |
| 5 | 3 | 2 |

Dördüncü üyenin fazladan koruma getirmediğine dikkat edin. Bu yüzden oy sayısı tek tutulur.

### Bilmeniz gereken kelimeler

| Kelime | Anlamı |
|---|---|
| **Primary (birincil)** | Yazmaları kabul eden tek üye |
| **Secondary (ikincil)** | Birincilin verisini kopyalayan üye. Birincil giderse onun yerine geçebilir |
| **Seçim (election)** | Üyelerin yeni birincili oylaması |
| **Oplog** | Yapılan değişikliklerin sırayla tutulduğu liste. İkinciller buradan kopyalar. Boyutu sınırlıdır, en eski kayıtlar silinir |
| **Oplog penceresi** | Oplog'daki en eski kayıtla en yeni kayıt arasındaki süre. Bir üye bundan uzun süre kapalı kalırsa yetişemez |
| **Gecikme (lag)** | İkincilin birincilin ne kadar gerisinde olduğu |
| **İlk eşitleme (initial sync)** | Boş bir üyenin bütün veriyi baştan kopyalaması |
| **Write concern** | Yazmanın kaç üyeye ulaşınca başarılı sayılacağı. `w: 1` yalnızca birincil, `w: "majority"` çoğunluk demektir |
| **Read preference** | Uygulamanın hangi üyeden okuyacağı |
| **Rollback** | Çoğunluğa ulaşmamış yazmaların, eski birincil geri dönünce geri alınması |
| **Keyfile** | Üyelerin birbirini tanımak için kullandığı ortak parola dosyası |

### Örnek ortam

| | |
|---|---|
| Üyeler | `mongo1`, `mongo2`, `mongo3`; port 27017 |
| Sonradan eklenecek üye | `mongo4` |
| Replica set adı | `rs0` |
| Yapılandırma dosyası | `/etc/mongod.conf` |
| Veri dizini | `/var/lib/mongo` |
| Log | `/var/log/mongodb/mongod.log` |
| Yönetici kullanıcı | `admin` |

`js` blokları `mongosh` içinde, `bash` blokları sunucunun komut satırında `root` ile çalıştırılır.

---

## 1. Kurulum

🟡 Yeni, boş sunucular içindir.

| Adım | Nerede | Ne yapılır |
|---|---|---|
| 1.1 | Hepsi | Paket kurulur |
| 1.2 | Hepsi | Ortak keyfile konur |
| 1.3 | Hepsi | Yapılandırma yazılır, servis açılır |
| 1.4 | Yalnızca `mongo1` | Replica set başlatılır |
| 1.5 | Birincil | İlk kullanıcı oluşturulur |
| 1.6 | Herhangi biri | Kontrol edilir |

Başlamadan önce sunucuların birbirini **adıyla** bulabildiğinden ve 27017 portuna ulaşabildiğinden emin olun. Üyeleri IP ile değil adla tanımlayın: IP değişirse replica set yapılandırmasını da değiştirmeniz gerekir.

### 1.1 Paket

📍 **Bütün sunucular.** 7.0 için `8.0` yazan üç yeri değiştirin.

```bash
cat > /etc/yum.repos.d/mongodb-org-8.0.repo <<'EOF'
[mongodb-org-8.0]
name=MongoDB Repository
baseurl=https://repo.mongodb.org/yum/redhat/9/mongodb-org/8.0/x86_64/
gpgcheck=1
enabled=1
gpgkey=https://pgp.mongodb.com/server-8.0.asc
EOF
dnf install -y mongodb-org
```

### 1.2 Keyfile

📍 **`mongo1`:** dosyayı üretin.

```bash
openssl rand -base64 756 > /etc/mongod.keyfile
```

Dosyayı güvenli bir yolla (örneğin `scp`) diğer sunuculara, **aynı yere** kopyalayın. İçeriği hepsinde birebir aynı olmalıdır.

📍 **Bütün sunucular:** sahibini ve iznini ayarlayın. İzin fazla açıksa `mongod` başlamaz.

```bash
chown mongod:mongod /etc/mongod.keyfile
chmod 400 /etc/mongod.keyfile
```

### 1.3 Yapılandırma

📍 **Bütün sunucular.** `/etc/mongod.conf` içinde şu bölümleri düzenleyin. `bindIp` satırında her sunucu **kendi** adını yazar.

```yaml
net:
  port: 27017
  bindIp: localhost,mongo1

security:
  keyFile: /etc/mongod.keyfile

replication:
  replSetName: rs0
```

```bash
systemctl enable --now mongod
systemctl is-active mongod
```

`active` görmelisiniz. `failed` görürseniz neden log'un sonundadır.

### 1.4 Replica set'i başlatmak

📍 **Yalnızca `mongo1`.** Sunucuya bağlanın:

```bash
mongosh
```

```js
rs.initiate({
  _id: "rs0",
  members: [
    { _id: 0, host: "mongo1:27017" },
    { _id: 1, host: "mongo2:27017" },
    { _id: 2, host: "mongo3:27017" }
  ]
})
```

`ok: 1` görmelisiniz. Birincilin seçilmesi testte yaklaşık 13 saniye sürdü.

> ⚠️ `rs.initiate` yalnızca **bir** sunucuda, **bir kez** çalıştırılır. Diğerleri üye listesini kendileri alır.

### 1.5 İlk kullanıcı

📍 **Birincil.** `rs.initiate` çalıştırdığınız sunucu birincil seçilmemiş olabilir. Önce kimin seçildiğine bakın:

```js
db.hello().primary
```

Başka bir sunucuyu gösteriyorsa **o sunucunun kendisinde** `mongosh` açıp devam edin; yoksa `not primary` hatası alırsınız.

Henüz hiç kullanıcı yokken MongoDB, sunucunun kendisinden bağlanan kişiye bir kullanıcı oluşturma izni verir. İlk kullanıcı oluşunca bu kapı kapanır.

```js
db.getSiblingDB("admin").createUser({ user: "admin", pwd: passwordPrompt(), roles: ["root"] })
```

`passwordPrompt()` parolayı ekranda göstermeden sorar.

### 1.6 Kontrol

Artık giriş yapmanız gerekir. Parolayı `mongosh` soracaktır:

```bash
mongosh "mongodb://admin@mongo1,mongo2,mongo3/?replicaSet=rs0&authSource=admin"
```

```js
rs.status().members.map(m => `${m.name} ${m.stateStr}`)
```

Bir `PRIMARY`, iki `SECONDARY` görmelisiniz. İzleme için ayrı, yalnızca okuyan bir kullanıcı açın:

```js
db.getSiblingDB("admin").createUser({ user: "monitor", pwd: passwordPrompt(), roles: ["clusterMonitor", "readAnyDatabase"] })
```

---

## 2. Durumu okumak

🟢 Bu bölümdeki her şey yalnızca okur.

En kolayı hazır scripttir. Sorunları en üstte listeler:

```bash
mongosh "mongodb://monitor@mongo1/?authSource=admin" --quiet --file health_check.js
```

Ayrıntısı [README](../README.md#health_checkjs) dosyasındadır. Elle bakmak isterseniz aşağıdaki komutları **ayrı ayrı** çalıştırın:

| Soru | Komut |
|---|---|
| Kim birincil, herkes ayakta mı? | ``rs.status().members.map(m => `${m.name} ${m.stateStr}`)`` |
| İkinciller ne kadar geride? | `rs.printSecondaryReplicationInfo()` |
| Oplog kaç saati kapsıyor? | `rs.printReplicationInfo()` |
| Oylar ve öncelikler ne? | `rs.conf().members` |

### Durumlar ne demek?

| Durum | Anlamı | Yapılacak |
|---|---|---|
| `PRIMARY` | Yazmaları alıyor | |
| `SECONDARY` | Kopyalıyor, sağlıklı | |
| `ARBITER` | Yalnızca oy veriyor, verisi yok | |
| `STARTUP2` | İlk eşitleme sürüyor | Bekleyin |
| `RECOVERING` | Okumaya kapalı. Kısa sürerse normaldir | Sürerse [6](#6-bir-üye-çok-geride-kaldıysa) |
| `(not reachable/healthy)` | Ulaşılamıyor | Servise ve ağa bakın |

---

## 3. Planlı bakım

🟡 Yama, yeniden başlatma ya da ayar değişikliği için. Fikir basittir: **önce ikinciller, en son birincil; her seferinde yalnızca bir sunucu.**

Sürekli yazan bir uygulamayla ölçtüğümüz kesintiler:

| Olay | Yazma ne kadar bekledi? |
|---|---|
| İkincili yeniden başlatmak | 0,5 - 0,8 saniye |
| `rs.stepDown()` | 0,4 saniyenin altında |
| Birincili `systemctl stop` ile kapatmak | 0,5 - 1 saniye |
| Birincilin çökmesi | Yaklaşık **11 saniye** |

Adımlar:

| # | 📍 Nerede | Ne yapılır |
|---|---|---|
| 1 | Herhangi biri | Bütün üyeler sağlıklı mı bakın. Biri zaten kapalıysa **başlamayın** |
| 2 | Birinci ikincil | Bakımı yapın, `systemctl restart mongod` |
| 3 | Herhangi biri | Üye yeniden `SECONDARY` olana ve gecikmesi 0'a inene kadar bekleyin |
| 4 | İkinci ikincil | 2. ve 3. adımı tekrarlayın |
| 5 | Birincil | `rs.stepDown()` ile görevi bırakın |
| 6 | Eski birincil | Artık ikincildir. 2. ve 3. adımı uygulayın |

```js
rs.stepDown()
```

> `systemctl stop` yaklaşık **15 saniye** sürer. Takılmış değildir: `mongod` açık işlerin bitmesi için bekler. `kill -9` kullanmayın.

`rs.stepDown()` şu hatayı verirse ikinciller gecikmededir. Yetişmelerini bekleyin; hatanın önerdiği `force` seçeneği yazma kaybettirebilir:

```
No electable secondaries caught up as of ...
```

### Belirli bir üyeyi birincil yapmak

📍 **Birincil.** O üyenin önceliğini yükseltin. Testte yaklaşık 11 saniye içinde birincil oldu.

```js
const c = rs.conf()
c.members.find(m => m.host == "mongo2:27017").priority = 2
rs.reconfig(c)
```

Öncelik yüksek kaldıkça `mongo2` her geri döndüğünde birincilliği yeniden alır. Bunu istemiyorsanız işiniz bitince değeri 1'e çevirin.

---

## 4. Birincil çökerse

Hiçbir şey yapmanız gerekmez: kalan iki üye yeni birincili kendisi seçer. Sizin işiniz çöken sunucuyu geri getirmektir.

1. 🟢 Yeni birincil seçildi mi bakın.

   ```js
   rs.status().members.map(m => `${m.name} ${m.stateStr}`)
   ```

2. 🟡 📍 **Çöken sunucu:** log'da nedenini bulun, sonra başlatın. `mongod` çökünce **kendiliğinden yeniden başlamaz**.

   ```bash
   tail -50 /var/log/mongodb/mongod.log
   systemctl start mongod
   ```

3. 🟢 Üye `SECONDARY` olarak dönmelidir. Bu arada bir üye daha kaybederseniz yazma durur, yani acele edin.

### Yazma kaybı olur mu?

`w: "majority"` ile **onaylanmış** yazmalar bu durumda kaybolmaz. `w: 1` ile yazılanlar kaybolabilir.

Bunu denedik: birincilin ağını kestik ve ona iki kayıt yazdık. Birincil bir süre daha kendini birincil sandı. Ağ geri gelince iki kayıt da **geri alındı (rollback)**:

| Yazma | Uygulamaya dönen cevap | Sonuç |
|---|---|---|
| `w: 1` | Başarılı | Kayboldu, uygulamanın haberi olmadı |
| `w: "majority"`, `wtimeout: 3000` | `waiting for replication timed out` | Kayboldu, ama uygulama uyarılmıştı |

Zaman aşımı hatası "yazılmadı" demek değildir; **"garanti edemiyorum"** demektir. Yazma kalabilir de, geri alınabilir de.

### Geri alınan kayıtları kurtarmak

📍 **Geri dönen eski birincil.** MongoDB geri aldığı kayıtları bir dosyaya koyar.

```bash
find /var/lib/mongo/rollback -name '*.bson'
bsondump --quiet /var/lib/mongo/rollback/<dizin>/<dosya>.bson
```

🟡 Kayıtları doğrudan asıl koleksiyona değil, ayrı bir koleksiyona yükleyin. Sonra hangilerinin gerekli olduğuna uygulama ekibiyle karar verin.

```bash
mongorestore --uri "mongodb://admin@mongo1,mongo2,mongo3/?replicaSet=rs0&authSource=admin" \
  --db shop --collection orders_recovered /var/lib/mongo/rollback/<dizin>/<dosya>.bson
```

---

## 5. Üye eklemek ve çıkarmak

### 5.1 Üye eklemek

🟡 Yeni sunucuyu [1.1](#11-paket), [1.2](#12-keyfile) ve [1.3](#13-yapılandırma) ile hazırlayın. `rs.initiate` **çalıştırmayın**; veri dizini boş olmalıdır.

📍 **Birincil.** Üyeyi önce **oysuz** ekleyin. Böylece veri kopyalanırken çoğunluk hesabını bozmaz.

```js
rs.add({ host: "mongo4:27017", priority: 0, votes: 0 })
```

🟢 `SECONDARY` olana kadar bekleyin:

```js
rs.status().members.map(m => `${m.name} ${m.stateStr}`)
```

🟡 Sonra oy ve öncelik verin:

```js
const c = rs.conf()
const m = c.members.find(m => m.host == "mongo4:27017")
m.votes = 1
m.priority = 1
rs.reconfig(c)
```

> Tek seferde yalnızca **bir** üyenin oyunu değiştirebilirsiniz. İki üye için iki ayrı `rs.reconfig` gerekir.

> ⚠️ `rs.add` yanlış yazılmış bir adı da kabul eder. Oysuz eklediyseniz zararı olmaz: `rs.remove("yanlis:27017")` ile çıkarın.

### 5.2 Üye çıkarmak

🟡 📍 **Birincil.** Birincili çıkaracaksanız önce `rs.stepDown()` yapın.

```js
rs.remove("mongo4:27017")
```

Ardından o sunucuda `mongod` servisini kapatın.

### 5.3 Gizli ve gecikmeli üye

Gizli üyeyi uygulamalar görmez; rapor ya da yedek için kullanılır. Gecikmeli üye veriyi bilerek geriden izler. Yanlışlıkla silinen bir koleksiyon orada bir süre daha durur.

🟡 📍 **Birincil.** `mongo4` bir saat geriden gelsin:

```js
const c = rs.conf()
const m = c.members.find(m => m.host == "mongo4:27017")
m.priority = 0
m.votes = 0
m.hidden = true
m.secondaryDelaySecs = 3600
rs.reconfig(c)
```

Oplog penceresi gecikmeden belirgin şekilde uzun olmalıdır ([7](#7-oplog-boyutu)). Gecikmeli üye yedeğin yerine geçmez.

### 5.4 Arbiter kullanmalı mıyım?

Arbiter yalnızca oy verir, veri tutmaz. Üçüncü sunucudan tasarruf gibi görünür ama bir tuzağı vardır.

Bir birincil, bir ikincil ve bir arbiter kurduk, sonra ikincili kapattık:

| Yazma | Sonuç |
|---|---|
| `w: 1` | Çalıştı |
| `w: "majority"` | **Zaman aşımına uğradı.** Veriyi tutan ikinci bir üye kalmadı |

Yani tek ikincil gittiğinde `majority` kullanan uygulama durur. Mümkünse üçüncü üyeyi de veri tutan bir sunucu yapın.

Yine de ekleyecekseniz MongoDB önce varsayılan write concern'ü açıkça seçmenizi ister, yoksa `rs.addArb` hata verir. `wtimeout` 5 saniyedir; olmazsa uygulama süresiz bekler.

```js
db.adminCommand({ setDefaultRWConcern: 1, defaultWriteConcern: { w: "majority", wtimeout: 5000 } })
rs.addArb("mongo4:27017")
```

---

## 6. Bir üye çok geride kaldıysa

### Belirtiler

- `rs.status()` üyeyi sürekli `RECOVERING` gösterir
- O üyeden okuyan `node is recovering` hatası alır
- 📍 O üyenin log'unda şu satır vardır:

```
Too stale to catch up. Entering maintenance mode.
```

### Neden olur?

Üye, oplog penceresinden uzun süre kapalı kalmıştır. İhtiyacı olan kayıtlar diğer üyelerin oplog'undan silinmiştir. Beklemek işe yaramaz; veriyi baştan kopyalamak gerekir.

> Diğer üyelerden **birinin** oplog'u yeterince uzunsa geride kalan üye ondan yetişebilir. Testte bunu gördük: birincilin oplog'u yetmedi, ama üye daha büyük oplog'lu ikincilden kendisi toparlandı.

### Çözüm: yeniden eşitlemek

🔴 Yalnızca **geride kalan üyede** yapın. Diğer iki üyenin sağlıklı olduğundan emin olun, çünkü veri onlardan gelecek.

📍 **Geride kalan üye.** Eski veriyi silmiyoruz, kenara alıyoruz. Aynı diskte ikinci bir kopya için yer olmalıdır.

```bash
hostname
systemctl stop mongod
mkdir /var/lib/mongo.old
mv /var/lib/mongo/* /var/lib/mongo.old/
systemctl start mongod
```

🟢 📍 **Birincil.** Üye önce `STARTUP2`, bitince `SECONDARY` olur:

```js
rs.status().members.map(m => `${m.name} ${m.stateStr}`)
```

| Bilmeniz gereken | Neden |
|---|---|
| Eşitleme sürerken o üyeye giriş yapamayabilirsiniz | Kullanıcılar da veriyle birlikte kopyalanır |
| Oplog boyutu varsayılana döner | Önceden değiştirdiyseniz [7](#7-oplog-boyutu) ile yeniden ayarlayın |

Üye birkaç gün sorunsuz çalıştıktan sonra `/var/lib/mongo.old` dizinini silebilirsiniz.

---

## 7. Oplog boyutu

Oplog penceresi, bir üyenin en fazla ne kadar kapalı kalabileceğini söyler. **En az 24 saat**, tercihen hafta sonunu da kapsayacak kadar olsun.

🟢 Her üyede ayrı bakın; boyut üyeler arasında **kopyalanmaz**.

```js
rs.printReplicationInfo()
```

`log length start to end` satırı pencereyi gösterir. Yoğun bir gecenin ardından bakın: toplu işler pencereyi çok kısaltır.

### Büyütmek

🟡 📍 **Her üyede ayrı ayrı.** `mongosh` ile doğrudan o üyeye bağlanın. Yeniden başlatma gerekmez. Boyut MB cinsindendir; örnek 50 GB yapar.

```js
db.adminCommand({ replSetResizeOplog: 1, size: Double(51200) })
```

En küçük değer 990 MB'tır. İsterseniz boyutun yanında süre de verebilirsiniz; oplog 24 saatten genç kayıtları boyut aşılsa bile silmez. Diskin dolabileceğini hesaba katın.

```js
db.adminCommand({ replSetResizeOplog: 1, minRetentionHours: 24 })
```

Üye ileride yeniden eşitlenirse aynı boyutla başlasın diye değeri `/etc/mongod.conf` dosyasına da yazın. Bu satır yalnızca oplog **ilk oluşurken** okunur.

```yaml
replication:
  replSetName: rs0
  oplogSizeMB: 51200
```

### Bilmeniz gerekenler

- Yoğun yazmada oplog, verdiğiniz sınırı bir süre **aşabilir**. Testte 990 MB'lık oplog kısa süreliğine 4 GB'a kadar çıktı. Diskte pay bırakın.
- Küçültmek diskteki dosyayı küçültmez; yer MongoDB içinde boş olarak kalır.

---

## 8. Çoğunluk kaybolduysa

### Belirtiler

- Hiçbir üye `PRIMARY` değildir, ayakta kalan `SECONDARY` görünür
- Yazmalar `not primary` hatası alır
- `readPreference` ayarı izin veriyorsa okumalar çalışmaya devam eder

### Önce bunu deneyin

🟡 Kapalı üyelerden **birini** geri getirin. Üç üyeden ikisi ayağa kalkınca birincil kendiliğinden seçilir. Testte 20 saniye sürdü ve hiçbir şey kaybolmadı.

```bash
systemctl start mongod
```

### Son çare: zorla yeniden yapılandırmak

🔴 Yalnızca diğer üyeler **kalıcı olarak** gittiyse. Hayatta kalan üyeye "artık tek başınasın" dersiniz.

> 🔴 **Diğer üyeler gerçekten kapalı olmalıdır.** Onlara ulaşamıyor olmanız kapalı oldukları anlamına gelmez; sorun yalnızca ağda olabilir.
>
> Bunu denedik: bir üyenin ağını kesip onda zorla yapılandırma yaptık. Diğer ikisi aslında çalışıyordu.
>
> 1. **İki birincil** oluştu. İkisi de `w: "majority"` yazmaları kabul etti.
> 2. Ağ dönünce yeni yapılandırma kazandı.
> 3. Diğer tarafın yazdıkları veritabanından **kayboldu**, `majority` ile onaylanmış olsalar bile.
> 4. Eski birincilin `mongod` süreci **çöktü** ve bir daha açılmadı.

Karar vermeden önce:

- [ ] Diğer iki sunucuyu konsoldan ya da sanallaştırma ekranından gördüm; kapalılar
- [ ] Yanlışlıkla açılmayacaklar
- [ ] Hayatta kalan üyede olmayan son yazmaların kaybolacağını biliyorum ve bu kabul edildi
- [ ] Birden fazla üye ayaktaysa en güncel olanını seçtim

📍 **Hayatta kalan üye** (örnekte `mongo1`), doğrudan bağlanarak:

```bash
mongosh "mongodb://admin@mongo1/?authSource=admin"
```

```js
const c = rs.conf()
c.members = c.members.filter(m => m.host == "mongo1:27017")
rs.reconfig(c, { force: true })
```

🟢 Birkaç saniye içinde `true` görmelisiniz:

```js
db.hello().isWritablePrimary
```

Yazma yeniden çalışır, ama artık **tek** kopyanız var. Hemen yeni üye ekleyin.

### Eski üyeleri geri almak

🔴 Eski üyeleri **eski verileriyle açmayın**. Üzerlerinde hayatta kalana hiç ulaşmamış yazmalar varsa yukarıdaki çökme yaşanır. Boş veri diziniyle alın.

1. 📍 **Eski üye.** Veriyi kenara alın. Kaybolan yazmaların tek kopyası burada olabilir; **silmeyin**.

   ```bash
   systemctl stop mongod
   mkdir /var/lib/mongo.old
   mv /var/lib/mongo/* /var/lib/mongo.old/
   systemctl start mongod
   ```

2. 📍 **Birincil.** Üyeyi [5.1](#51-üye-eklemek)'deki gibi oysuz ekleyin, `SECONDARY` olunca oy verin.
3. Diğer eski üye için tekrarlayın.

Bağlantı adresi değişmediği için uygulamada bir şey yapmanız gerekmez.

---

## 9. Uygulama tarafı

### Bağlantı adresi

Bütün üyeleri ve replica set adını yazın. Sürücü birincili kendisi bulur, değişince kendisi geçer.

```
mongodb://uygulama@mongo1,mongo2,mongo3/shop?replicaSet=rs0&authSource=admin
```

Tek bir sunucuya bağlanan uygulama, o sunucu ikincil olduğu anda `not primary` hatası alır.

### Ayarlar

| Ayar | Öneri | Neden |
|---|---|---|
| `w` | `majority` (zaten varsayılan) | Onaylanan yazma, birincil değişince kaybolmaz |
| `wtimeoutMS` | Örneğin `5000` | Verilmezse ikinciller yokken yazma süresiz bekler |
| `retryWrites` | `true` (zaten varsayılan) | Birincil değişirken yarıda kalan yazma bir kez yeniden denenir |
| `readPreference` | Varsayılan `primary` | `secondary` eski veri döndürebilir. Yalnızca buna dayanabilen raporlar için kullanın |

8.0'daki testte birincil düzgün kapatılırken ya da çökerken `retryWrites=true` ile hiç hata almadık. `retryWrites=false` ile bir yazma `read ECONNRESET` hatası verdi. Birincil çökünce iki durumda da yazmalar yaklaşık 11 saniye **bekledi**; uygulamanın zaman aşımı bundan uzun olmalıdır.

🟢 Sunucunun varsayılan write concern'ünü görmek için:

```js
db.adminCommand({ getDefaultRWConcern: 1 }).defaultWriteConcern
```

---

## 10. Sık görülen hatalar

| Hata | Nedeni | Çözüm |
|---|---|---|
| `Command ... requires authentication` | Giriş yapmadınız | Kullanıcıyla bağlanın ([1.6](#16-kontrol)) |
| `Authentication failed` | Parola ya da `authSource` yanlış; üye ilk eşitlemede de olabilir | Adrese `authSource=admin` ekleyin; eşitleme sürüyorsa bekleyin |
| `permissions on /etc/mongod.keyfile are too open` (log'da) | Keyfile izni fazla açık, `mongod` başlamıyor | `chmod 400`, sahibi `mongod` |
| Yeni üye ayakta ama `(not reachable/healthy)` | Keyfile içeriği farklı, ad çözülmüyor ya da port kapalı | Üçünü de kontrol edin |
| `not primary` | İkincile yazıyorsunuz ya da birincil yok | Adrese bütün üyeleri ve `replicaSet` yazın; birincil yoksa [8](#8-çoğunluk-kaybolduysa) |
| `Server selection timed out` | `replicaSet` adı yanlış ya da birincile ulaşılamıyor | Adı ve durumu kontrol edin |
| `waiting for replication timed out` | Yazma çoğunluğa zamanında ulaşmadı | Kapalı ya da geciken ikincili bulun. Yazma yine de kalmış olabilir ([4](#4-birincil-çökerse)) |
| `can only add or remove at most 1 voting member` | Tek seferde iki üyenin oyu değişti | Üyeleri ayrı `rs.reconfig` ile değiştirin |
| `would change the implicit default write concern` | Arbiter ekliyorsunuz | Önce `setDefaultRWConcern` ([5.4](#54-arbiter-kullanmalı-mıyım)) |
| `No electable secondaries caught up` | `rs.stepDown()` sırasında ikinciller gecikmede | Yetişmelerini bekleyin |
| `Quorum check failed` | `rs.reconfig` sırasında oy veren üyelere ulaşılamıyor | Önce üyeleri ayağa kaldırın |
| `New config is rejected ... should only be run on a writable PRIMARY` | Komutu ikincilde çalıştırdınız | Birincilde çalıştırın |
| `Our replica set config is invalid or we are not a member of it` | Sunucu üyelikten çıkarılmış | Beklenmiyorsa yeniden ekleyin ([5.1](#51-üye-eklemek)) |
| `Too stale to catch up` (log'da) | Üye oplog penceresinden uzun süre kapalı kaldı | [6](#6-bir-üye-çok-geride-kaldıysa) |
| `size` ... `must be >= 990` | Oplog için çok küçük değer | En az 990 verin |

---

## 11. Kontrol listesi

**Kurulumdan sonra**

- [ ] Oy veren üye sayısı tek ve en az üç
- [ ] Üyeler IP ile değil adla tanımlı
- [ ] Oplog penceresi en az 24 saat, `oplogSizeMB` yapılandırma dosyasında
- [ ] Uygulama adresinde bütün üyeler ve `replicaSet` var
- [ ] `wtimeoutMS` ayarlı
- [ ] İzleme kullanıcısı açıldı, sağlık kontrolü düzenli çalışıyor

**Bakımdan önce**

- [ ] Bütün üyeler `PRIMARY` ya da `SECONDARY`, gecikme 0
- [ ] Bakım, oplog penceresinden kısa sürecek
- [ ] Sıra belli: ikinciller, `rs.stepDown()`, eski birincil

**Zorla yapılandırmadan önce**

- [ ] Kapalı üyelerden birini geri getirmek gerçekten imkansız
- [ ] Diğer üyelerin kapalı olduğu gözle doğrulandı
- [ ] Olası veri kaybı kabul edildi
