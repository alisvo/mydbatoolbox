# MongoDB 7.0'dan 8.0'a yükseltme

Üç üyeli bir replica set'i, uygulamayı durdurmadan 7.0'dan 8.0'a geçirmeyi anlatır. Sonunda şunları yapabiliyor olacaksınız:

- Yükseltmeye **hazır olup olmadığınızı** kontrol etmek
- Üyeleri **sırayla** yükseltmek
- Geri dönülebilen ve dönülemeyen adımları **ayırt etmek**
- Bir şey ters giderse doğru yoldan **geri dönmek**

> Bütün adımlar 7.0.50'den 8.0.40'a, Rocky Linux 9 üzerinde, resmi `mongodb-org` paketleriyle denendi. Yükseltme sürekli yazan ve okuyan bir uygulama çalışırken yapıldı. Süreler tek bilgisayardaki küçük bir veritabanındandır.

### Nereden başlamalı?

| Durumunuz | Okuyun |
|---|---|
| Yükseltmeyi planlıyorum | [Büyük resim](#büyük-resim), sonra [1](#1-hazırlık) |
| Üyeleri yükselteceğim | [2](#2-üyeleri-sırayla-yükseltmek) |
| Paketler 8.0 oldu, sırada ne var? | [3](#3-bekleme-dönemi) ve [4](#4-kalıcı-adım-özellikleri-açmak) |
| Geri dönmem gerekiyor | [5](#5-geri-dönmek) |
| Bir üye açılmıyor ya da hata aldım | [6](#6-sık-karşılaşılan-sorunlar) |

### İşaretler

| İşaret | Anlamı |
|---|---|
| 📍 | Komutun hangi sunucuda çalışacağı |
| 🟢 | Yalnızca okur, güvenle çalıştırabilirsiniz |
| 🟡 | Bir şeyi değiştirir ya da kısa bir kesinti yaratır |
| 🔴 | Geri dönüşü zordur. Önce bölümün tamamını okuyun |

---

## Büyük resim

Yükseltme **iki ayrı adımdır** ve aralarında bilerek zaman bırakılır.

Yeni bir eve taşındığınızı düşünün. Önce eşyaları taşırsınız ama eski evin anahtarı hâlâ cebinizdedir. Yeni evde bir süre yaşayıp sorun görmeyince eski anahtarı teslim edersiniz. Ondan sonra geri dönmek kolay değildir.

```mermaid
flowchart LR
    A["Hazırlık<br/>1"] --> B["Üyeleri sırayla<br/>8.0 yap<br/>2"]
    B --> C["Birkaç hafta<br/>izle<br/>3"]
    C --> D["FCV'yi 8.0 yap<br/>4"]
```

| Adım | Ne değişir? | Geri dönüş |
|---|---|---|
| Paketleri yükseltmek | Programın sürümü | Hâlâ mümkün |
| **FCV**'yi yükseltmek | Verinin 8.0 özelliklerini kullanabilmesi | Zor. 7.0 bu veriyle **açılmaz** |

### Bilmeniz gereken kelimeler

| Kelime | Anlamı |
|---|---|
| **FCV** | Özellik uyumluluk sürümü (feature compatibility version). Verinin hangi sürümün özelliklerini kullanabileceğini söyler. Paketten ayrıdır |
| **Sıralı yükseltme (rolling upgrade)** | Üyeleri tek tek yükseltmek. Diğer ikisi çalıştığı için uygulama durmaz |
| **Çatı paketi** | `mongodb-org`. İçinde program yoktur, diğer paketleri bir arada tutar |
| **`rs.stepDown()`** | Birincilin görevi başka bir üyeye bırakması |

### Uygulama ne kadar etkilendi?

| Ölçüm | Sonuç |
|---|---|
| Bir üyenin kapalı kaldığı süre | Yaklaşık 19 saniye. Bunun 16'sı `systemctl stop` |
| En uzun yazma beklemesi (`w: "majority"`) | 1 saniye |
| En uzun okuma beklemesi | 0,15 saniyenin altında |
| Hata alan işlem | Yaklaşık 13.600 işlemde 0 |

Test uygulaması replica set adresiyle ve varsayılan `retryWrites=true` ile bağlıydı ([uygulama ayarları](../replication/replica_set_runbook.md#9-uygulama-tarafı)).

### Örnek ortam

`mongo1` birincil, `mongo2` ve `mongo3` ikincildir. `js` blokları `mongosh` içinde, `bash` blokları sunucuda `root` ile çalıştırılır.

---

## 1. Hazırlık

Bu bölümü yükseltmeden **günler önce** yapın. Bulduğunuz sorunları düzeltmek zaman alabilir.

### 1.1 Sürüm ve FCV

🟢 📍 **Her üye, ayrı ayrı:**

```js
db.version()
db.adminCommand({ getParameter: 1, featureCompatibilityVersion: 1 }).featureCompatibilityVersion
```

İkisi de 7.0 olmalıdır. Sürüm atlanamaz: 6.0'daysanız önce 7.0'a geçin.

> ⚠️ **FCV `6.0` ise durun.** Önceki yükseltmede son adım unutulmuştur ve 8.0 bu veriyle **açılmaz**. 🟡 📍 **Birincil** üzerinde önce onu tamamlayın:
>
> ```js
> db.adminCommand({ setFeatureCompatibilityVersion: "7.0", confirm: true })
> ```
>
> Uygulamanızı bununla bir süre izledikten sonra 8.0'a geçin.

### 1.2 Replica set'in sağlığı

🟢 [health_check.js](../README.md#health_checkjs) her üyede temiz çıkmalıdır. En az üç veri tutan üye olsun, hepsi ayakta ve gecikme 0'a yakın olsun.

### 1.3 Uygulamanın sürücüleri

MongoDB'ye bağlanan kütüphanenin (sürücü) 8.0'ı desteklemesi gerekir. 🟢 📍 **Birincil.** Kimin hangi sürücüyle bağlı olduğunu görün:

```js
db.getSiblingDB("admin").aggregate([
  { $currentOp: { allUsers: true, idleConnections: true } },
  { $match: { "clientMetadata.driver.name": { $exists: true, $not: /^(NetworkInterfaceTL|MongoDB Internal)/ } } },
  { $group: { _id: { uygulama: "$clientMetadata.application.name", surucu: "$clientMetadata.driver.name", surum: "$clientMetadata.driver.version" }, baglanti: { $sum: 1 } } }
])
```

Listedeki her sürücü için kendi dokümanındaki uyumluluk tablosuna bakın. Yalnızca o an bağlı olanlar görünür; gece çalışan işleri de düşünün.

### 1.4 Uygulamayı etkileyebilecek değişiklikler

| Değişiklik | Kimi etkiler? | Nasıl kontrol edilir? |
|---|---|---|
| `{ alan: null }` araması artık `undefined` değerleri **getirmez** | Çok eski uygulamaların yazdığı veriler | Aşağıya bakın |
| `serverStatus` içinde `wiredTiger.concurrentTransactions`, `queues.execution` oldu | İzleme araçları | İzleme aracınızın 8.0 desteğine bakın |
| `storeFindAndModifyImagesInSideCollection` ayarı kaldırıldı | `/etc/mongod.conf` içinde bu satır olanlar | Satır kalırsa `mongod` **açılmaz**, silin |
| `$where`, `$function`, `$accumulator` kullanımdan kalkıyor | Bunları kullanan sorgular | Hâlâ çalışır; `$where` log'a uyarı yazdı |
| LDAP ile giriş kullanımdan kalkıyor | LDAP kullananlar | Hâlâ desteklenir, geleceği planlayın |

Tam liste: [8.0 uyumluluk değişiklikleri](https://www.mongodb.com/docs/v8.0/release-notes/8.0-compatibility/).

**`undefined` değerler.** Aynı dört belgeyle denedik. 7.0'da `{ a: null }` üç belge getirdi, 8.0'da iki: `a` değeri `undefined` olan belge artık gelmiyor. Hata da çıkmaz, sonuç sessizce eksilir. 🟢 `null` ile arama yaptığınız alanlara bakın:

```js
db.getSiblingDB("shop").orders.countDocuments({ note: { $type: "undefined" } })
```

`0` ise sorun yok. Bu sayım koleksiyonun tamamını okuyabilir, sakin bir saatte çalıştırın.

### 1.5 Yedek ve deneme

- [ ] 🟢 Yükseltmeden hemen önce tam yedek alındı ve **geri yüklenerek denendi** ([yedekleme runbook'u](../backup/backup_restore_runbook.md))
- [ ] Uygulama, 8.0'lı bir test ortamında çalıştırıldı
- [ ] `/etc/mongod.conf` dosyalarının kopyası alındı

---

## 2. Üyeleri sırayla yükseltmek

Kural, [planlı bakımdakiyle](../replication/replica_set_runbook.md#3-planlı-bakım) aynıdır: **önce ikinciller, en son birincil, her seferinde yalnızca bir sunucu.**

| Sıra | Üye | Ne yapılır? |
|---|---|---|
| 1 | Hepsi | [2.1](#21-paketleri-önceden-indirmek) Paketler indirilir, hiçbir şey durmaz |
| 2 | `mongo2` | [2.2](#22-bir-ikincili-yükseltmek) |
| 3 | `mongo3` | [2.2](#22-bir-ikincili-yükseltmek) |
| 4 | `mongo1` | [2.3](#23-birincili-yükseltmek) |

Başladıktan sonra bütün üyeleri aynı gün bitirmeye çalışın. Karışık sürüm çalışır ama kalıcı bir durum değildir.

### 2.1 Paketleri önceden indirmek

🟡 📍 **Her üye.** Paket deposunu 8.0'a çevirin ve paketleri yalnızca **indirin**. MongoDB çalışmaya devam eder.

```bash
sed 's/7\.0/8.0/g' /etc/yum.repos.d/mongodb-org-7.0.repo > /etc/yum.repos.d/mongodb-org-8.0.repo
mv /etc/yum.repos.d/mongodb-org-7.0.repo /root/
dnf upgrade -y --downloadonly 'mongodb-org*'
```

> ⚠️ Bundan sonra o sunucuda genel bir `dnf upgrade` çalıştırmayın. MongoDB'yi de sırasız yükseltir.

### 2.2 Bir ikincili yükseltmek

🟡 📍 **İkincil:**

```bash
systemctl stop mongod
dnf upgrade -y 'mongodb-org*'
mongod --version
```

`db version v8.0...` görmelisiniz.

> ⚠️ **`dnf install mongodb-org` kullanmayın.** Testte `Upgraded: mongodb-org-8.0.40` yazdı ama yalnızca çatı paketini yükseltti; `mongod` **7.0 kaldı**. Hata da vermedi. Tırnak içindeki `'mongodb-org*'` bütün paketleri kapsar.

Sürüm doğruysa başlatın:

```bash
systemctl start mongod
```

`/etc/mongod.conf` dosyanız olduğu gibi kalır. Veri dönüştürülmez, bu yüzden açılış kısa sürer.

🟢 📍 **Birincil.** Üye geri dönene ve gecikmesi 0'a inene kadar bekleyin. Sıradaki üyeye ondan sonra geçin:

```js
rs.status().members.map(m => `${m.name} ${m.stateStr}`)
rs.printSecondaryReplicationInfo()
```

### 2.3 Birincili yükseltmek

🟡 📍 **Birincil.** Önce görevi bırakın:

```js
rs.stepDown()
```

🟢 Yeni birincilin seçildiğini görün, testte 2 saniyeden kısa sürdü:

```js
db.hello().primary
```

Eski birincil artık ikincildir. Onu [2.2](#22-bir-ikincili-yükseltmek)'deki gibi yükseltin.

### 2.4 Kontrol

🟢 📍 **Her üye, ayrı ayrı:**

```bash
mongosh "mongodb://monitor@mongo1/?authSource=admin" --quiet --file health_check.js
```

Sürüm 8.0 olmalı ve şu uyarı görünmelidir. Bu aşamada **beklenen** bir uyarıdır, [4](#4-kalıcı-adım-özellikleri-açmak)'e kadar kalır:

```
WARNING: feature compatibility version is 7.0 but the server is 8.0.40
```

### 2.5 Açılış uyarıları: büyük bellek sayfaları

8.0'ın bellek yönetimi değişti ve işletim sisteminden istediği ayar **tersine döndü**. 7.0 için kapatılması önerilen "transparent huge pages" (THP) 8.0'da **açık** olmalıdır. Kapalıysa `health_check.js` 9. bölümde bir uyarı gösterir.

🟢 📍 **Her üye.** Köşeli parantez içindeki geçerli değerdir:

```bash
cat /sys/kernel/mm/transparent_hugepage/enabled
```

🟡 `[always]` değilse:

```bash
echo always > /sys/kernel/mm/transparent_hugepage/enabled
```

Testte bir sonraki `mongod` açılışında uyarı kalktı. Bu komut sunucu yeniden başlayınca unutulur. Zamanında 7.0 için THP'yi kapatan bir servis ya da `tuned` profili eklediyseniz onu da değiştirin. Bunu bütün üyeler 8.0 olduktan sonra yapın.

---

## 3. Bekleme dönemi

Şu an 8.0 çalışıyor, FCV hâlâ 7.0. En az bir tam iş döngüsü (örneğin ay sonu dahil iki-dört hafta) böyle bekleyin. MongoDB de bu adımdan önce beklemeyi önerir.

| İzleyin | Nasıl? |
|---|---|
| Uygulama hataları | Uygulamanın kendi log'u |
| Yavaşlayan sorgular | [Log'dan bakmak](../performance/slow_or_hung_runbook.md#10-sorun-geçtiyse-logdan-bakmak), öncesiyle karşılaştırın |
| Sessizce eksilen sonuçlar | Raporlardaki satır sayıları ([1.4](#14-uygulamayı-etkileyebilecek-değişiklikler)) |
| İzleme araçları | Boş kalan grafikler |
| Yedekler | İlk yedeği geri yükleyerek deneyin |

---

## 4. Kalıcı adım: özellikleri açmak

> 🔴 Bundan sonra `mongod` 7.0 bu veriyle **açılmaz**. Emin değilseniz bekleyin; FCV 7.0 ile çalışmanın acil bir zararı yoktur.

Önce:

- [ ] 🟢 **Bütün** üyeler 8.0 ve sağlıklı. Bir üye 7.0 kaldıysa bu adımdan sonra çalışamaz
- [ ] 🟢 İlk eşitlemesi (`STARTUP2`) süren üye yok; bu komut eşitlemeyi baştan başlatır
- [ ] Yeni bir tam yedek alındı

🔴 📍 **Birincil:**

```js
db.adminCommand({ setFeatureCompatibilityVersion: "8.0", confirm: true })
```

Testte bir saniyeden kısa sürdü ve kesinti olmadı. Yarıda kalırsa aynı komutu yeniden çalıştırabilirsiniz.

🟢 📍 **Her üye.** Artık `8.0` görmelisiniz:

```js
db.adminCommand({ getParameter: 1, featureCompatibilityVersion: 1 }).featureCompatibilityVersion
```

`health_check.js` uyarısı da kalkar. Yükseltme bitmiştir.

---

## 5. Geri dönmek

> ⚠️ MongoDB, Community sürümünde paketi eski sürüme düşürmeyi **desteklemez**; Enterprise'da destek ekibiyle yapılmasını ister. Aşağıdaki yollar testte çalıştı, ama bu bir garanti değildir. Karar vermeden önce yedeğinizin hazır olduğundan emin olun.

| Durum | Yol |
|---|---|
| Bir üye 8.0 oldu, diğerleri 7.0 | [5.1](#51-tek-üyeyi-geri-almak) En temizi |
| Hepsi 8.0, FCV hâlâ 7.0 | [5.2](#52-bütün-üyeleri-geri-almak) |
| FCV 8.0 yapıldı | [5.3](#53-fcv-değiştikten-sonra) |

### 5.1 Tek üyeyi geri almak

Üyenin 8.0'ın dokunduğu verisini kullanmaz, 7.0'lı diğer üyelerden baştan kopyalarız. Diğer iki üye sağlıklı olmalı ve diskte ikinci bir kopya için yer bulunmalıdır.

🟡 📍 **8.0 olan üye:**

```bash
hostname
systemctl stop mongod
mkdir /var/lib/mongo.old
mv /var/lib/mongo/* /var/lib/mongo.old/
mv /etc/yum.repos.d/mongodb-org-8.0.repo /root/
mv /root/mongodb-org-7.0.repo /etc/yum.repos.d/
dnf downgrade -y 'mongodb-org*'
mongod --version
systemctl start mongod
```

`mongod --version` 7.0 göstermelidir. Üye önce `STARTUP2`, bitince `SECONDARY` olur ([ayrıntısı](../replication/replica_set_runbook.md#çözüm-yeniden-eşitlemek)).

### 5.2 Bütün üyeleri geri almak

🔴 Yalnızca **FCV hâlâ 7.0** ise. [2](#2-üyeleri-sırayla-yükseltmek)'deki sırayla, her üyede:

```bash
systemctl stop mongod
mv /etc/yum.repos.d/mongodb-org-8.0.repo /root/
mv /root/mongodb-org-7.0.repo /etc/yum.repos.d/
dnf downgrade -y 'mongodb-org*'
mongod --version
systemctl start mongod
```

Testte üç üye de aynı veriyle 7.0'da açıldı. 8.0'dayken oluşturulan koleksiyon ve index yerindeydi, `validate` hata bulmadı.

### 5.3 FCV değiştikten sonra

7.0 paketini kurmak işe yaramaz, `mongod` açılmaz ([6](#6-sık-karşılaşılan-sorunlar)). Yeni verileri de koruyan yol, **ayrı bir 7.0 replica set** kurup veriyi oraya taşımaktır:

1. 🟡 7.0 replica set'i kurun ([kurulum](../replication/replica_set_runbook.md#1-kurulum)).
2. Uygulamayı durdurun. Dump sırasında yazılanlar taşınmaz.
3. 🟢 8.0'dan veritabanını alın:

   ```bash
   mongodump --uri "mongodb://admin@mongo1,mongo2,mongo3/?replicaSet=rs0&authSource=admin" --db shop --gzip --archive=/backup/shop_8.gz
   ```

4. 🟡 7.0'a yükleyin:

   ```bash
   mongorestore --uri "mongodb://admin@eski1,eski2,eski3/?replicaSet=rs0&authSource=admin" --gzip --archive=/backup/shop_8.gz
   ```

5. 🟢 Koleksiyonların belge sayılarını iki tarafta karşılaştırın, sonra uygulamayı yeni adrese yönlendirin.

Testte 300.000 belgelik veritabanı eksiksiz geçti. Kullanıcıları ayrıca oluşturmanız gerekir; bu dump yalnızca `shop` veritabanını taşır.

Yeni veriler önemli değilse yükseltmeden önce aldığınız yedeği yüklemek daha kısadır.

---

## 6. Sık karşılaşılan sorunlar

`mongod` açılmıyorsa nedeni burada görün. 🟢 📍 **Sorunlu üye:**

```bash
grep -E '"s":"[EF]"' /var/log/mongodb/mongod.log | tail -3
journalctl -u mongod --no-pager | tail -5
```

| Belirti | Neden | Çözüm |
|---|---|---|
| `mongod --version` hâlâ 7.0 | Yalnızca çatı paketi yükseldi | `dnf upgrade -y 'mongodb-org*'` ([2.2](#22-bir-ikincili-yükseltmek)) |
| `UPGRADE PROBLEM ... Invalid feature compatibility version value '6.0'` | 8.0 kuruldu ama FCV 6.0'da kalmış | [6.1](#61-fcv-60da-kalmışken-80-kurulduysa) |
| `UPGRADE PROBLEM ... Invalid feature compatibility version value '8.0'` | FCV 8.0 olduktan sonra 7.0 kurulmuş | O üyeye yeniden 8.0 kurun |
| `Unknown --setParameter '...'` | `/etc/mongod.conf` içinde 8.0'da olmayan bir ayar var | O satırı silin |
| `Please re-run this command with 'confirm: true'` | FCV komutunda onay eksik | [4](#4-kalıcı-adım-özellikleri-açmak)'ü okuyup `confirm: true` ekleyin |
| `Invalid feature compatibility version value '8.0'; expected '6.0' or ...` (`mongosh`'ta) | Bağlandığınız birincil hâlâ 7.0 | Önce onu yükseltin ([2.3](#23-birincili-yükseltmek)) |
| `not primary` | Komut ikincilde çalıştırıldı | `db.hello().primary` ile birincili bulun |

`systemctl status` `failed` gösteriyorsa düzelttikten sonra `systemctl reset-failed mongod` ve `systemctl start mongod` çalıştırın.

### 6.1 FCV 6.0'da kalmışken 8.0 kurulduysa

Birincilde FCV'yi yükseltmek tek başına yetmez: açılamayan üye bu değişikliği alamaz, çünkü kendi diskinde hâlâ `6.0` yazar.

1. 🟡 📍 **Birincil (7.0):** FCV'yi 7.0 yapın.

   ```js
   db.adminCommand({ setFeatureCompatibilityVersion: "7.0", confirm: true })
   ```

2. 🟡 📍 **Açılmayan üye:** geçici olarak 7.0'a dönün. Testte 7.0 aynı veriyle sorunsuz açıldı ve üye kendiliğinden yetişti.

   ```bash
   mv /etc/yum.repos.d/mongodb-org-8.0.repo /root/
   mv /root/mongodb-org-7.0.repo /etc/yum.repos.d/
   dnf downgrade -y 'mongodb-org*'
   systemctl reset-failed mongod
   systemctl start mongod
   ```

3. 🟢 📍 **Aynı üye:** `SECONDARY` olup FCV'si `7.0` görünene kadar bekleyin ([1.1](#11-sürüm-ve-fcv)'deki komut).

4. 🟡 Üyeyi yeniden [2.1](#21-paketleri-önceden-indirmek) ve [2.2](#22-bir-ikincili-yükseltmek) ile yükseltin.

---

## 7. Yükseltmeden sonra kullanabilecekleriniz

8.0 ile gelen ve bu depodaki dokümanlarda denenmiş iki özellik:

- Bütün okumalara sunucudan süre sınırı: [`defaultMaxTimeMS`](../performance/slow_or_hung_runbook.md#11-önlem)
- Uygulamaya dokunmadan index seçtirmek: [`setQuerySettings`](../performance/index_guide.md#5-mongodb-yanlış-indexi-seçiyorsa)

---

## 8. Kontrol listesi

**Başlamadan önce**

- [ ] Her üyede sürüm 7.0 ve FCV `7.0`
- [ ] Bütün üyeler sağlıklı, gecikme 0'a yakın
- [ ] Sürücüler 8.0'ı destekliyor
- [ ] `undefined` değerler, izleme araçları ve `mongod.conf` kontrol edildi
- [ ] Yedek alındı ve geri yüklenerek denendi
- [ ] Paketler indirildi

**Her üyeden sonra**

- [ ] `mongod --version` 8.0 gösteriyor
- [ ] Üye `SECONDARY`, gecikme 0

**FCV'den önce**

- [ ] En az bir iş döngüsü 8.0 ile sorunsuz geçti
- [ ] Bütün üyeler 8.0
- [ ] Yeni bir yedek var
- [ ] Geri dönüşün zor olacağı biliniyor ve kabul edildi

**Sonunda**

- [ ] Her üyede FCV `8.0`, `health_check.js` temiz
- [ ] THP ayarı sunucu yeniden başlayınca da kalıcı
- [ ] Kullanılmayan `/var/lib/mongo.old` ve `/root/mongodb-org-7.0.repo` temizlendi
