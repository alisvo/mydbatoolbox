# MongoDB yavaş ya da takıldı: ilk müdahale

"Uygulama dondu" ya da "sistem yavaş" denildiğinde ilk dakikalarda ne yapacağınızı anlatır. Sonunda şunları yapabiliyor olacaksınız:

- Zamanın **nereye gittiğini** bir dakikadan kısa sürede görmek
- Takılmanın nedenini belirtisinden **tanımak**
- Doğru işlemi, başkalarına zarar vermeden **sonlandırmak**

Amaç ilk anda kök nedeni kanıtlamak değildir. Önce engeli kaldırır, bu arada kanıt toplarsınız.

> Buradaki her durum MongoDB 7.0.50 ve 8.0.40'ta, üç üyeli bir replica set üzerinde **gerçekten oluşturularak** denendi. Süreler 100.000 belgelik küçük bir koleksiyondandır.

### Nereden başlamalı?

| Durumunuz | Okuyun |
|---|---|
| 🔴 Şu an sorun var | [1](#1-ilk-iki-dakika) |
| MongoDB'ye hiç bağlanamıyorum | [2](#2-hiç-bağlanamıyorsanız) |
| Bir işlemi sonlandıracağım | [9](#9-bir-işlemi-güvenle-sonlandırmak) |
| Sorun geçti, nedenini arıyorum | [10](#10-sorun-geçtiyse-logdan-bakmak) |
| Bir daha olmasın istiyorum | [11](#11-önlem) |

### İşaretler

| İşaret | Anlamı |
|---|---|
| 📍 | Komutun hangi sunucuda çalışacağı |
| 🟢 | Yalnızca okur, güvenle çalıştırabilirsiniz |
| 🟡 | Bir şeyi değiştirir ya da bir işlemi keser |

> ⚠️ **İlk tepki olarak `mongod`'u yeniden başlatmayın.** Kanıt kaybolur, bellekteki veri boşalır ve sistem açıldığında daha da yavaş olabilir. Buradaki durumların hiçbirinde yeniden başlatma gerekmedi.

---

## Büyük resim

Bir banka şubesi düşünün. Kuyruk uzadıysa üç nedenden biri vardır. Gişeler gerçekten doludur, biri evrak dolabını kilitleyip gitmiştir ya da işler bitmiştir ama merkezden onay beklenir.

```mermaid
flowchart TD
    S{"İşlemler ne yapıyor?"} -->|"Çalışıyor"| A["Çok iş var<br/>index'siz sorgular"]
    S -->|"Kilit bekliyor"| B["Biri kilidi tutuyor<br/>açık transaction, fsyncLock"]
    S -->|"Onay bekliyor"| C["İkinciller yetişemiyor<br/>write concern"]
```

### Bilmeniz gereken kelimeler

| Kelime | Anlamı |
|---|---|
| **`opid`** | Çalışan her işlemin numarası. Sonlandırırken kullanılır |
| **`COLLSCAN`** | Uygun index olmadığı için koleksiyonun baştan sona okunması |
| **`IXSCAN`** | Index kullanılarak okuma. İstenen budur |
| **Transaction** | Birden çok değişikliği "ya hepsi ya hiçbiri" olarak yapan işlem grubu |
| **Kilit (lock)** | Çakışan işlerin aynı anda yapılmasını engeller. Bekleyen işlem yavaş değil, **duruyordur** |
| **Bilet (ticket)** | Aynı anda çalışabilecek işlem sayısının sınırı. Bilet kalmazsa yeni işlemler sıraya girer |
| **Write concern** | Yazmanın kaç üyeye ulaşınca başarılı sayılacağı. Varsayılanı çoğunluktur |
| **Akış denetimi (flow control)** | İkinciller geride kalınca birincilin yazmaları bilerek yavaşlatması |

---

## 1. İlk iki dakika

🟢 📍 **Birincil.** Hazır scripti çalıştırın. On saniye boyunca çalışan işlemlere bakar ve teşhisini en üste yazar.

```bash
mongosh "mongodb://monitor@mongo1/?authSource=admin" --quiet --file what_is_running.js | tee /tmp/what_is_running_$(date +%H%M%S).txt
```

`tee` çıktıyı dosyaya da kaydeder. Bu sizin kanıtınızdır; müdahaleden **önce** ve **sonra** birer kez alın.

`Verdict` bölümündeki satır sizi doğru yere götürür:

| `Verdict` satırı | Anlamı | Git |
|---|---|---|
| `wait for a lock held by an idle transaction` | Biri transaction açmış, bitirmemiş | [3](#3-herkes-bir-kilidi-bekliyor) |
| `locked with fsyncLock` | Sunucu bilerek kilitlenmiş ve unutulmuş | [4](#4-sunucu-fsynclock-ile-kilitli) |
| `done here but wait for the secondaries`, `Flow control slows down` | İkinciller yetişemiyor | [5](#5-yazmalar-ikincilleri-bekliyor) |
| `COLLSCAN`, `wait for a ticket` | Index'siz sorgular sunucuyu dolduruyor | [6](#6-indexsiz-sorgular) |
| `index build(s) are running` | Index oluşturma sürüyor ya da takıldı | [7](#7-bitmeyen-index-oluşturma) |
| `write conflicts per second` | Çok sayıda yazma aynı belgeyi değiştiriyor | [8](#8-herkes-aynı-belgeyi-değiştiriyor) |
| `connection limit` | Bağlantı sınırı dolmak üzere | [2.2](#22-bağlantı-sınırı-doldu) |
| `Nothing is stuck` | MongoDB'de takılan bir şey yok | Aşağıya bakın |

**`Nothing is stuck` diyorsa** sırayla bakın:

1. 1. bölümdeki ortalama süreler (`ms on average`) normal bir güne göre yüksek mi?
2. 📍 Sunucunun kendisi: `top` ile CPU'ya, `df -h` ile diske bakın.
3. İkisi de normalse sorun büyük olasılıkla uygulamada ya da ağdadır.

---

## 2. Hiç bağlanamıyorsanız

### 2.1 Servis ayakta mı?

🟢 📍 **Sorunlu sunucu:**

```bash
systemctl status mongod
tail -50 /var/log/mongodb/mongod.log
df -h /var/lib/mongo
```

Servis kapalıysa ya da birincil yoksa [replica set runbook'una](../replication/replica_set_runbook.md#4-birincil-çökerse) geçin.

### 2.2 Bağlantı sınırı doldu

Servis ayaktadır ama yeni bağlantılar hemen kopar. İstemcide `connection ... closed`, log'da şu satır görünür:

```
Connection refused because there are too many open connections
```

Siz de giremezsiniz. En hızlı yol, bağlantıları açan uygulamanın sunucularından **birini** durdurmaktır; kapanan bağlantılar size yer açar. Girince 1. bölümdeki script'in 2. bölümünden en çok kimin çalıştığına bakın.

Çoğu zaman neden sınırın düşük olması değildir. İşlemler yavaşlamıştır, uygulama da beklerken yeni bağlantılar açar. Asıl yavaşlığı bulun.

**Önlem:** 🟡 yöneticiye her zaman yer ayırın. `/etc/mongod.conf` dosyasına ekleyin; sonraki yeniden başlatmada geçerli olur:

```yaml
net:
  maxIncomingConnectionsOverride: ["127.0.0.1"]
```

Testte sınır doluyken dışarıdan bağlanılamadı, sunucunun kendisinden `127.0.0.1` ile girilebildi.

---

## 3. Herkes bir kilidi bekliyor

### Ne oluyor?

En sık görülen "her şey dondu" durumudur ve bir **zincirdir**:

1. Bir uygulama transaction açar, bir belgeyi değiştirir ve transaction'ı **bitirmez**.
2. Biri aynı koleksiyonda `createIndex` ya da `drop` çalıştırır. Bu iş koleksiyonu kısa süre tek başına kullanmak ister ve transaction'ı bekler.
3. Ondan sonra gelen **bütün yazmalar** da sıraya girer.

Yani suçlu, listede en uzun süredir **çalışan** işlem değildir. Boşta duran transaction'dır.

### Script ne gösterir?

```
- 4 operation(s) wait for a lock held by an idle transaction of billing (127.0.0.1:54206). Sections 3 and 5
```

3\. bölüm kilidi tutanı, 5\. bölüm onu kapatacak hazır komutu verir.

### Çözüm

1. 🟢 Mümkünse uygulama ekibine haber verin: `application` ve `client` kolonları kimin olduğunu söyler.
2. 🟡 📍 **Birincil.** Script'in yazdığı `killSessions` komutunu olduğu gibi çalıştırın:

   ```js
   db.adminCommand({ killSessions: [{ id: UUID("..."), uid: Binary.createFromBase64("...", 0) }] })
   ```

   Transaction geri alınır, yani yaptığı değişiklikler **iptal olur**. Bekleyenler hemen devam eder.

Komut için `clusterMonitor` yetmez. `root` ya da `hostManager` rolü olan bir kullanıcıyla bağlanın.

> MongoDB transaction'ları varsayılan olarak **60 saniye** sonra kendisi iptal eder. Takılma bir dakikada bir tekrarlıyorsa her seferinde yeni bir transaction açık kalıyordur; sorun uygulamadadır.

---

## 4. Sunucu `fsyncLock` ile kilitli

`db.fsyncLock()` dosya kopyası almak için yazmaları durdurur. Yedek script'i yarıda kalırsa kilit **açık unutulur**. Bütün yazmalar bekler, okumalar çalışır.

🟢 Önce o an bir yedek çalışıp çalışmadığını kontrol edin. Çalışıyorsa kilidi açmak yedeği bozar.

🟡 📍 **Kilitli sunucu:**

```js
db.fsyncUnlock()
```

`lockCount` sıfırdan büyük dönerse kilit birden çok kez alınmıştır; sıfır olana kadar tekrarlayın.

---

## 5. Yazmalar ikincilleri bekliyor

### Ne oluyor?

Birincil işini yapmıştır ama `w: "majority"` yazmalar çoğunluğun onayını bekler. İkinciller kapalı ya da gerideyse onay gelmez. Okumalar ve `w: 1` yazmalar normal görünür, bu yüzden sorun uzun süre fark edilmeyebilir.

Gecikme sürerse birincil **akış denetimini** devreye sokar ve bütün yazmaları yavaşlatır. Testte `w: 1` yazmalar bile saniyede yaklaşık 100'e düştü.

### Script ne gösterir?

```
- 2 write(s) are done here but wait for the secondaries. Look at the secondaries in section 1
```

1\. bölümdeki `secondaries` satırı hangi üyenin ne kadar geride olduğunu söyler.

### Çözüm

🟢 📍 **Geride kalan üye.** Neden geride olduğunu bulun:

| Bakın | Nasıl |
|---|---|
| Servis kapalı mı? | `systemctl status mongod` |
| Disk dolu ya da yavaş mı? | `df -h`, `iostat -x 1` |
| `fsyncLock` unutulmuş mu? | Script'i **o üyede** çalıştırın ([4](#4-sunucu-fsynclock-ile-kilitli)) |
| `RECOVERING` durumunda mı? | [Geride kalan üye](../replication/replica_set_runbook.md#6-bir-üye-çok-geride-kaldıysa) |

> ⚠️ Bekleyen yazmaları sonlandırmanız işe yaramaz: birincilde zaten yapılmışlardır. Uygulama hata alır ama veri değişmiş olur.

Uygulama yazmalarında `wtimeout` yoksa bu bekleme süresizdir ([uygulama ayarları](../replication/replica_set_runbook.md#9-uygulama-tarafı)).

---

## 6. Index'siz sorgular

### Ne oluyor?

Tek bir index'siz sorgu fark edilmeyebilir. Aynı sorgu aynı anda onlarca kez gelince CPU dolar, biletler biter ve ilgisiz sorgular da yavaşlar.

### Script ne gösterir?

```
- shop.orders is read from start to end (COLLSCAN) by 13.9 operation(s) at a time. Section 2
```

2\. bölümde `average_active` değeri en yüksek satır, zamanı en çok yiyen sorgudur. `shape` kolonu hangi alanlarla aradığını gösterir:

```
average_active  operation  namespace    plan      application  shape
13.9            find       shop.orders  COLLSCAN  web          {filter:{ref:?}}
```

### Çözüm

**Hemen:** 🟡 sunucu cevap veremeyecek haldeyse o uygulamanın çalışan sorgularını kesin ([9.2](#92-bir-uygulamanın-bütün-sorgularını-kesmek)). Uygulama yeniden göndereceği için bu yalnızca zaman kazandırır.

**Kalıcı:** 🟡 📍 **Birincil.** `shape` içindeki alana index oluşturun:

```js
db.getSiblingDB("shop").orders.createIndex({ ref: 1 })
```

16 bağlantıyla ölçtük:

| | Index'siz | Index'li |
|---|---|---|
| Sorgu süresi (8.0) | 470 ms | 3 ms |
| Sorgu süresi (7.0) | 106 ms | 4,5 ms |

Index oluşturmadan önce iki şeye bakın:

- Bütün üyeler ayakta mı? Değilse index oluşturma bitmez ([7](#7-bitmeyen-index-oluşturma)).
- O koleksiyonda açık bir transaction var mı? Varsa [3](#3-herkes-bir-kilidi-bekliyor)'teki zinciri kendiniz başlatırsınız.

---

## 7. Bitmeyen index oluşturma

### Ne oluyor?

Index bütün üyelerde birlikte oluşur. Birincil bitirmeden önce **oy veren ve veri tutan bütün üyelerin** hazır olmasını bekler. Üyelerden biri kapalıysa `createIndex` **sonsuza kadar** bekler. Bu sırada diğer yazmalar çalışmaya devam eder.

### Script ne gösterir?

```
- 1 index build(s) are running; with an unreachable member they may never finish. Section 4
- mongo3:27017 is not reachable
```

### Çözüm

Sırayla tercih edin:

1. 🟡 **Kapalı üyeyi geri getirin.** Index oluşturma kendiliğinden biter.

2. 🟡 📍 **Birincil.** Üye uzun süre gelmeyecekse çoğunluğun yetmesini söyleyin. Testte index hemen tamamlandı.

   ```js
   db.getSiblingDB("shop").runCommand({
     setIndexCommitQuorum: "orders",
     indexNames: ["amount_1"],
     commitQuorum: "majority"
   })
   ```

3. 🟡 **Vazgeçin.** Script'in 4. bölümündeki `opid` ile işlemi sonlandırın. Yarım kalan index silinir.

---

## 8. Herkes aynı belgeyi değiştiriyor

### Ne oluyor?

Tek bir belge (örneğin genel bir sayaç) aynı anda çok sayıda bağlantı tarafından değiştirilir. Bir seferde yalnızca biri başarılı olur, diğerleri baştan dener. Sunucu meşgul görünür ama az iş yapar.

### Script ne gösterir?

```
- 3365.7 write conflicts per second: many writes change the same documents. Section 2
```

2\. bölümde aynı koleksiyona giden `update` satırları vardır.

### Çözüm

Veritabanı tarafında hızlı bir düzeltme yoktur; işlemleri sonlandırmak yalnızca yeniden denemelerine yol açar. Uygulama ekibiyle konuşun: sayaç birden çok belgeye bölünebilir ya da değişiklikler uygulamada toplanıp tek seferde yazılabilir.

---

## 9. Bir işlemi güvenle sonlandırmak

### 9.1 Tek işlem

🟡 📍 **İşlemin çalıştığı sunucu.** `opid` script'in 4. bölümündedir:

```js
db.killOp(139269)
```

| İşlem | Sonlandırınca ne olur? |
|---|---|
| Okuma (`find`, `aggregate`) | Uygulama hata alır, veri etkilenmez |
| `updateMany`, `deleteMany` | O ana kadar değişen belgeler **değişmiş kalır**. Testte 957 belge değişmiş olarak kaldı |
| `createIndexes` | Index oluşturma iptal olur |
| Açık transaction | `opid`'si yoktur; `killSessions` kullanın ([3](#3-herkes-bir-kilidi-bekliyor)). Değişiklikleri geri alınır |

> ⚠️ Yalnızca **istemci** işlemlerini sonlandırın. Script yalnızca onları listeler; kendiniz ararken `client` alanı olmayan iç işlemlere dokunmayın.

### 9.2 Bir uygulamanın bütün sorgularını kesmek

🟡 Uygulama adını ve koleksiyonu kendinize göre yazın. Yazma yapan bir uygulamada kullanmadan önce yukarıdaki tabloyu okuyun.

```js
db.getSiblingDB("admin").aggregate([
  { $currentOp: { allUsers: true } },
  { $match: { active: true, appName: "web", ns: "shop.orders" } }
]).forEach(o => db.killOp(o.opid))
```

---

## 10. Sorun geçtiyse: log'dan bakmak

MongoDB 100 ms'den uzun süren işlemleri log'a yazar.

🟢 📍 **Sorunlu sunucu.** En çok zaman alanları koleksiyon ve plana göre toplayın:

```bash
grep '"Slow query"' /var/log/mongodb/mongod.log |
  sed -nE 's/.*"ns":"([^"]+)".*"planSummary":"([^"]+)".*"durationMillis":([0-9]+).*/\1\t\2\t\3/p' |
  awk -F'\t' '{ k = $1 "  " $2; n[k]++; t[k] += $3 } END { for (k in n) printf "%10.1f s %7d x  %s\n", t[k] / 1000, n[k], k }' |
  sort -rn | head
```

```
     627.2 s     478 x  shop.orders  COLLSCAN
       0.4 s       4 x  shop.hot  EXPRESS_IXSCAN { _id: 1 },EXPRESS_UPDATE
```

Belirli bir saate bakmak için başa `grep '"2026-12-26T04:2'` gibi bir filtre ekleyin. Log'daki saat sunucunun saat dilimindedir.

Listenin başındaki sorgunun tamamını görmek için:

```bash
grep '"Slow query"' /var/log/mongodb/mongod.log | grep '"shop.orders"' | grep COLLSCAN | tail -1
```

| Alan | Anlamı |
|---|---|
| `docsExamined` / `nreturned` | Okunan ve döndürülen belge. 100.000'e 1 ise index eksiktir |
| `durationMillis` | Toplam süre |
| `appName`, `remote` | Kimin çalıştırdığı |

---

## 11. Önlem

| Önlem | Neyi engeller |
|---|---|
| Uygulama adresine `appName` yazmak: `...&appName=billing` | "Bu kimin?" sorusunu. Bu dokümandaki her teşhis uygulama adıyla kolaylaşır |
| Sorgulara süre sınırı koymak: `.maxTimeMS(5000)` | Kaçak sorguların saatlerce çalışmasını |
| Yazmalarda `wtimeout` | İkinciller yokken süresiz beklemeyi |
| `maxIncomingConnectionsOverride` | Yöneticinin dışarıda kalmasını ([2.2](#22-bağlantı-sınırı-doldu)) |
| `createIndex` öncesi üyelere ve açık transaction'lara bakmak | [3](#3-herkes-bir-kilidi-bekliyor) ve [7](#7-bitmeyen-index-oluşturma)'deki takılmaları |
| Normal bir günde script çıktısını saklamak | "Bu değer yüksek mi?" sorusunu |

**Yalnızca 8.0:** bütün okumalara sunucudan varsayılan süre sınırı koyabilirsiniz. Örnek 30 saniyedir. `root` kullanıcı bu sınırdan etkilenmez. Önce uzun süren raporlarınızı düşünün: onlar da kesilir.

```js
db.adminCommand({ setClusterParameter: { defaultMaxTimeMS: { readOperations: Long("30000") } } })
```

Değeri `0` yapmak sınırı kaldırır.

---

## 12. Müdahale sonrası

- [ ] Script'i yeniden çalıştırdım, `Verdict` temiz
- [ ] Müdahaleden önceki ve sonraki çıktılar kayıtlı
- [ ] Hangi `opid` ya da oturumu sonlandırdığımı ve saatini yazdım
- [ ] Kesilen `updateMany` ya da `deleteMany` varsa uygulama ekibine yarım kaldığını söyledim
- [ ] Kök neden için yapılacak iş belli: index, uygulama düzeltmesi ya da üyenin onarımı
