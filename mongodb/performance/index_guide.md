# MongoDB: yavaş sorguyu bulmak ve doğru index'i seçmek

Bir sorgunun neden yavaş olduğunu nasıl anlayacağınızı ve ona uygun index'i nasıl oluşturacağınızı anlatır. Sonunda şunları yapabiliyor olacaksınız:

- Hangi sorgunun index'e ihtiyacı olduğunu **bulmak**
- Bir sorgunun planını (`explain`) **okumak**
- Alanları **doğru sırayla** yazarak index oluşturmak
- Gereksiz index'leri **risk almadan** kaldırmak

Sistem şu an donmuş durumdaysa önce [yavaş ya da takıldı runbook'una](slow_or_hung_runbook.md) gidin. Bu rehber sakin zaman içindir.

> Buradaki her örnek MongoDB 7.0.50 ve 8.0.40'ta, üç üyeli bir replica set üzerinde **çalıştırılarak** denendi. Süreler 300.000 siparişlik (109 MB) küçük bir koleksiyondan ve 8.0'dandır; 7.0'ın sonuçları benzerdir. Sizin süreleriniz farklı olur, aradaki **oran** önemlidir.

### Nereden başlamalı?

| Durumunuz | Okuyun |
|---|---|
| Hangi sorgunun yavaş olduğunu bilmiyorum | [1](#1-yavaş-sorguyu-bulmak) |
| Sorguyu biliyorum, nedenini arıyorum | [2](#2-sorgunun-planını-okumak) |
| Index oluşturacağım | [3](#3-doğru-indexi-seçmek), sonra [6](#6-indexi-canlı-sistemde-oluşturmak) |
| Index var ama sorgu hâlâ yavaş | [4](#4-index-var-ama-sorgu-yavaş) |
| Çok fazla index var, temizlik yapacağım | [8](#8-gereksiz-indexleri-kaldırmak) |

### İşaretler

| İşaret | Anlamı |
|---|---|
| 📍 | Komutun hangi sunucuda çalışacağı |
| 🟢 | Yalnızca okur, güvenle çalıştırabilirsiniz |
| 🟡 | Bir şeyi değiştirir, geri alınabilir |
| 🔴 | Geri almak zordur ya da uzun sürer |

---

## Büyük resim

Kalın bir yemek kitabı düşünün. "Mercimek" geçen tarifleri bulmak için ya bütün sayfaları çevirirsiniz ya da arkadaki dizine bakarsınız. Index, kitabın arkasındaki o dizindir.

Dizinin bir bedeli vardır: kitaba her tarif eklendiğinde dizin de güncellenir. Bu yüzden amaç çok index değil, **doğru** index'tir.

```mermaid
flowchart LR
    A["Yavaş sorguyu bul<br/>1"] --> B["Planını oku<br/>2"]
    B --> C["Index'i tasarla<br/>3"]
    C --> D["Güvenle oluştur<br/>6"]
    D --> E["Planı yeniden oku<br/>2"]
```

### Bilmeniz gereken kelimeler

| Kelime | Anlamı |
|---|---|
| **`COLLSCAN`** | Koleksiyonun baştan sona okunması. Kitabın bütün sayfalarını çevirmek |
| **`IXSCAN`** | Index'in okunması. Dizine bakmak |
| **`FETCH`** | Index'te bulunan kaydın belgesini açmak. Dizindeki sayfaya gitmek |
| **`SORT`** | Sonucun bellekte sıralanması. Index sırayı zaten veriyorsa gerekmez |
| **Bileşik index** | Birden çok alanı olan index: `{ status: 1, created: 1 }` |
| **Plan** | MongoDB'nin sorguyu çalıştırmak için seçtiği yol |
| **Sorgu şekli (shape)** | Sorgunun değerleri çıkarılmış hali. `customer_id: 42` ile `customer_id: 7` aynı şekildedir |

### Örnek koleksiyon

Bütün örnekler `shop` veritabanındaki `orders` koleksiyonunu kullanır:

```js
{ _id: 123, order_no: 100123, customer_id: 42, email: "user42@example.com",
  status: "open", created: ISODate("2026-06-01"), amount: 250,
  items: [ { sku: "s77", qty: 1 } ] }
```

Siparişlerin %90'ı `done`, %5'i `open`, %5'i `cancelled` durumundadır.

---

## 1. Yavaş sorguyu bulmak

Üç kaynak vardır. Hepsi 🟢.

| Kaynak | Ne söyler? |
|---|---|
| **Log** | 100 ms'den uzun süren sorgular. En çok zaman alanları toplayan komut: [log'dan bakmak](slow_or_hung_runbook.md#10-sorun-geçtiyse-logdan-bakmak) |
| **`what_is_running.js`** | Şu an çalışan sorgular ve şekilleri: [index'siz sorgular](slow_or_hung_runbook.md#6-indexsiz-sorgular) |
| **`index_review.js`** | Hangi koleksiyonların baştan sona okunduğu, hangi index'lerin kullanılmadığı |

🟢 📍 **Her üye, ayrı ayrı.** İkincillerden okuyan uygulamalar yalnızca ikincilin sayaçlarında görünür:

```bash
mongosh "mongodb://monitor@mongo1/?authSource=admin" --quiet --file index_review.js
```

```
=== 1. Collections read from start to end ===
  collection   documents  data      collection_scans
  -----------  ---------  --------  ----------------
  shop.orders  300000     108.7 MB  68
```

`collection_scans` sunucu açıldığından beri kaç kez baştan sona okunduğudur. Büyük bir koleksiyonda sürekli artıyorsa eksik bir index vardır. Hangi sorgu olduğunu log söyler.

> Yalnızca en yavaş sorguya değil, **en çok toplam zaman alana** bakın. Günde bir kez 10 saniye süren rapor, saniyede yüz kez gelen 200 ms'lik sorgudan daha az zararlıdır.

---

## 2. Sorgunun planını okumak

`explain("executionStats")` sorguyu gerçekten çalıştırır ama sonucu yerine nasıl çalıştığını döndürür. Çıktısı uzundur. 🟢 Şu yardımcıyı `mongosh`'a yapıştırın; önemli kısmı gösterir:

```js
function ozet(sorgu) {
  const e = sorgu.explain("executionStats");
  const s = e.executionStats;
  const plan = JSON.stringify(e.queryPlanner.winningPlan).match(/"(stage|indexName)":"[^"]+"/g);
  return { donen: s.nReturned, okunan_index: s.totalKeysExamined, okunan_belge: s.totalDocsExamined, ms: s.executionTimeMillis, plan: plan.join(" ") };
}
```

🟢 📍 **Birincil** (ya da sorgunun gittiği üye):

```js
use shop
ozet(db.orders.find({ customer_id: 42 }))
```

| | Index'siz | `{ customer_id: 1 }` ile |
|---|---|---|
| `donen` | 58 | 58 |
| `okunan_index` | 0 | 58 |
| `okunan_belge` | **300.000** | **58** |
| `plan` | `COLLSCAN` | `FETCH`, `IXSCAN` |
| Süre | 94 ms | 2 ms |

### Neye bakmalı?

| Gördüğünüz | Anlamı |
|---|---|
| `okunan_belge`, `donen`'e yakın | İyi. Boşuna okuma yok |
| `okunan_belge`, `donen`'den çok büyük | Index yok ya da yetersiz |
| `COLLSCAN` | Uygun index yok |
| `SORT` | Sıralama bellekte yapılıyor. Index sırayı da verebilir ([3](#3-doğru-indexi-seçmek)) |
| `EXPRESS_IXSCAN` | 8.0'da tek belgelik aramaların kısa yolu. İyidir |

Süreye değil önce **okunan belge sayısına** bakın. Süre o anki yüke ve belleğe göre değişir, okunan sayı değişmez.

**Aggregate için** `ozet` yerine şunu kullanın ve aynı alanları arayın:

```js
db.orders.explain("executionStats").aggregate([{ $match: { customer_id: 42 } }, { $group: { _id: "$status", adet: { $sum: 1 } } }])
```

**`updateMany` ya da `deleteMany` için** aynı filtreyle yazılmış bir `find`'ın planına bakın.

---

## 3. Doğru index'i seçmek

### 3.1 Sıra kuralı: eşitlik, sıralama, aralık

Bileşik index'te alanların **sırası** sonucu belirler. Şu sıra çoğu sorguda doğrudur (İngilizce kısaltması ESR):

1. **Eşitlik:** `status: "open"` gibi tek değer aranan alanlar
2. **Sıralama:** `sort` içindeki alanlar
3. **Aralık:** `$gt`, `$lt` gibi aralık aranan alanlar

Örnek: 500'den büyük açık siparişlerin en yeni 20 tanesi.

```js
db.orders.find({ status: "open", amount: { $gt: 500 } }).sort({ created: -1 }).limit(20)
```

| Index | Okunan index | Okunan belge | `SORT` | Süre |
|---|---|---|---|---|
| Yok | 0 | 300.000 | Var | 79 ms |
| `{ status: 1 }` | 15.247 | 15.247 | Var | 20 ms |
| `{ status: 1, amount: 1, created: 1 }` | 7.262 | 20 | Var | 6 ms |
| **`{ status: 1, created: 1, amount: 1 }`** | **21** | **20** | **Yok** | **2 ms** |

Son iki index aynı alanlardan oluşur, yalnızca sıraları farklıdır. Doğru sırada MongoDB en yeniden başlar ve 20 kaydı bulunca **durur**.

### 3.2 Baştan başlama kuralı

Bir telefon rehberi soyada, sonra ada göre sıralıdır. Soyadı bilmeden yalnızca adla arama yapamazsınız. Bileşik index de böyledir.

`{ customer_id: 1, created: 1 }` index'i için:

| Sorgu | Index kullanılır mı? |
|---|---|
| `customer_id` ve `created` | Evet, 1 ms |
| Yalnızca `customer_id` | Evet, 2 ms |
| Yalnızca `created` | **Hayır**, `COLLSCAN`, 80 ms |

Bu yüzden `{ customer_id: 1, created: 1 }` varsa ayrıca `{ customer_id: 1 }` gerekmez.

### 3.3 Sıralamanın yönü

Tek alanda yön önemsizdir; index iki yönden de okunur. Birden çok alanda yönler **hep aynı ya da hep ters** olmalıdır. `{ status: 1, created: 1 }` için:

| `sort` | Sonuç |
|---|---|
| `{ status: -1, created: -1 }` | Index kullanılır, 20 kayıt okunur |
| `{ status: 1, created: -1 }` | `COLLSCAN` ve `SORT`, 300.000 belge okunur |

İkincisine ihtiyacınız varsa index'i de öyle oluşturun: `{ status: 1, created: -1 }`.

### 3.4 Yalnızca index'ten cevap almak

Sorgunun istediği bütün alanlar index'teyse belge hiç açılmaz. 13.234 kayıt dönen bir sorguda süre 52 ms'den 18 ms'ye indi.

```js
db.orders.find({ customer_id: { $lt: 200 } }, { _id: 0, customer_id: 1, created: 1 })
```

`_id: 0` yazmazsanız `_id` de istenir ve belgeler yine açılır.

### 3.5 Koleksiyonun bir kısmına index

Hep açık siparişleri arıyorsanız, yalnızca onları içeren **kısmi (partial) index** yeter:

```js
db.orders.createIndex({ created: 1 }, { name: "open_created", partialFilterExpression: { status: "open" } })
```

Aynı alanda tam index 3,4 MB, kısmi index 192 KB yer tuttu.

> ⚠️ Sorguda `status: "open"` koşulu **yazılı olmalıdır**. Yoksa index kullanılmaz (test: `COLLSCAN`, 93 ms), çünkü eksik sonuç dönebilirdi.

### 3.6 Diziler

`items.sku` gibi dizi içindeki bir alana normal index oluşturulur; MongoDB her eleman için ayrı kayıt tutar. Bu yüzden index büyür. Tek bir index'te iki ayrı dizi olamaz, `CannotIndexParallelArrays` hatası alırsınız.

---

## 4. Index var ama sorgu yavaş

| Durum | Ne oldu? | Çözüm |
|---|---|---|
| Metnin **içinde** arama: `/user42@/` | Index'in tamamı okundu: 300.000 kayıt, 146 ms | Baştan arayın: `/^user42@/` → 30 kayıt, 1 ms |
| Büyük/küçük harfe bakmayan regex: `/^user42@/i` | Index'in tamamı okundu, 154 ms | [4.1](#41-büyükküçük-harfe-bakmadan-aramak) |
| `$expr` içinde `$toLower` | `COLLSCAN`, 218 ms | [4.1](#41-büyükküçük-harfe-bakmadan-aramak) |
| Yanlış veri tipi: sayı yerine `"100123"` | Hızlı ama **0 sonuç**, hata da yok | [4.2](#42-veri-tipi-tutmuyor) |
| Kayıtların çoğunu isteyen koşul: `status: "done"` (%90) | Index'le 1.152 ms, index'siz 1.073 ms | Index yardım etmez. Koşulu daraltın |
| `$or`'un bir tarafında index yok | `COLLSCAN`, 121 ms | Her tarafa index: 1 ms |
| Uzak sayfalar: `skip(250000)` | Atlanan 250.000 kayıt da okundu, 51 ms | [4.3](#43-sayfalama) |
| `$lookup` yavaş | Her satır için diğer koleksiyon baştan okundu | [4.4](#44-lookup) |

### 4.1 Büyük/küçük harfe bakmadan aramak

🟡 📍 **Birincil.** Harf farkını yok sayan bir **collation** ile index oluşturun:

```js
db.orders.createIndex({ email: 1 }, { name: "email_ci", collation: { locale: "en", strength: 2 } })
```

Sorguda da **aynı** collation'ı yazın:

```js
db.orders.find({ email: "user42@example.com" }).collation({ locale: "en", strength: 2 })
```

Süre 2 ms oldu ve `User42@...` kayıtları da geldi. Collation'ı sorguda unutursanız index kullanılmaz (92 ms) ve yalnızca birebir eşleşenler döner.

### 4.2 Veri tipi tutmuyor

MongoDB'de `100123` ile `"100123"` farklı değerlerdir. 🟢 Alanda hangi tiplerin olduğunu görün:

```js
db.orders.aggregate([{ $group: { _id: { $type: "$order_no" }, adet: { $sum: 1 } } }])
```

Birden çok tip çıkıyorsa veriyi düzeltmek gerekir; index bunu çözmez. Bu komut koleksiyonun tamamını okur, sakin bir saatte çalıştırın.

### 4.3 Sayfalama

`skip` atladığı kayıtları da okur, bu yüzden ileri sayfalar gittikçe yavaşlar. Bunun yerine son görülen değerden devam edin:

```js
db.orders.find({ _id: { $gt: 249999 } }).sort({ _id: 1 }).limit(20)
```

51 ms yerine 1 ms sürdü. "137. sayfaya git" yapılamaz, "sonraki sayfa" yapılır.

### 4.4 `$lookup`

Index, **birleştirilen** koleksiyonda (`from`) ve `foreignField` alanında olmalıdır:

```js
db.customers.aggregate([
  { $match: { _id: { $lt: 20 } } },
  { $lookup: { from: "orders", localField: "_id", foreignField: "customer_id", as: "siparisler" } }
])
```

Yalnızca 20 müşteri için `orders.customer_id` index'i olmadan 1,3 saniye, index'le 10 ms sürdü.

### 4.5 Büyük sıralamalar

Bellekte sıralama 100 MB ile sınırlıdır. Aşınca MongoDB diske yazar ve yavaşlar. Diske yazma kapalıysa sorgu `Sort exceeded memory limit` hatasıyla durur. Kalıcı çözüm, sıralamayı index'e yaptırmaktır ([3.1](#31-sıra-kuralı-eşitlik-sıralama-aralık)).

---

## 5. MongoDB yanlış index'i seçiyorsa

Bu nadirdir. Önce doğru index'in gerçekten var olduğundan emin olun.

**Denemek için `hint`.** 🟢 Belirli bir index'i zorlayıp planları karşılaştırın:

```js
ozet(db.orders.find({ customer_id: 42, created: { $gte: ISODate("2026-12-01") } }).hint("created_1"))
```

Uygulama koduna `hint` yazmaktan kaçının. O index silinirse ya da gizlenirse sorgu **hata alır**: `hint provided does not correspond to an existing index`.

**Uygulamaya dokunmadan: `setQuerySettings` (yalnızca 8.0).** 🟡 📍 **Birincil.** `clusterManager` rolü gerekir:

```js
db.adminCommand({
  setQuerySettings: { find: "orders", filter: { customer_id: 42, created: { $gte: new Date() } }, $db: "shop" },
  settings: { indexHints: { ns: { db: "shop", coll: "orders" }, allowedIndexes: ["customer_id_1"] }, comment: "neden ve tarih" }
})
```

> ⚠️ Ayar yalnızca 42 numaralı müşteriye değil, **aynı şekildeki bütün sorgulara** uygulanır. Testte bilerek yanlış index'i verdik: başka değerlerle gelen bir sorgu 300.000 kayıt okudu ve 599 ms sürdü.

`hint`'ten güvenlidir: izin verilen index gizlenince sorgu hata almadı, başka bir index'le çalıştı.

🟢 Ayarları listelemek ve 🟡 kaldırmak için:

```js
db.getSiblingDB("admin").aggregate([{ $querySettings: {} }])
db.adminCommand({ removeQuerySettings: "<listedeki queryShapeHash>" })
```

---

## 6. Index'i canlı sistemde oluşturmak

### 6.1 Önce kontrol

- [ ] 🟢 Aynı index ya da onu kapsayan bir index zaten var mı? `db.orders.getIndexes()`
- [ ] 🟢 Bütün üyeler ayakta mı? Biri kapalıysa index oluşturma **bitmez** ([neden](slow_or_hung_runbook.md#7-bitmeyen-index-oluşturma))
- [ ] 🟢 Açık kalmış transaction var mı? Varsa bütün yazmalar kuyruğa girer ([neden](slow_or_hung_runbook.md#3-herkes-bir-kilidi-bekliyor)). `what_is_running.js` 5. bölümde gösterir
- [ ] Diskte yer var mı? `index_review.js` 5. bölümü mevcut index boyutlarını gösterir, benzer bir index'ten tahmin edin
- [ ] Sakin bir saat mi? Index oluşturmak bütün koleksiyonu okur

### 6.2 Oluşturma

🟡 📍 **Birincil.** Koleksiyon bu sırada okunup yazılabilir:

```js
db.orders.createIndex({ status: 1, created: 1, amount: 1 })
```

Index bütün üyelerde oluşur. Hâlâ sürüp sürmediğini `what_is_running.js` 4. bölümde gösterir.

### 6.3 Doğrulama

🟢 [2](#2-sorgunun-planını-okumak)'deki `ozet` ile sorguya yeniden bakın. `plan` yeni index'in adını göstermeli, `okunan_belge` düşmüş olmalıdır.

---

## 7. Tekrar eden değer varken unique index

Unique index, aynı değerin ikinci kez girilmesini engeller. Veride zaten tekrar varsa oluşmaz: `E11000 duplicate key error`.

1. 🟢 Tekrarları bulun:

   ```js
   db.orders.aggregate([
     { $group: { _id: "$order_no", adet: { $sum: 1 }, idler: { $push: "$_id" } } },
     { $match: { adet: { $gt: 1 } } },
     { $sort: { adet: -1 } },
     { $limit: 20 }
   ], { allowDiskUse: true })
   ```

2. Hangisinin kalacağına **uygulama ekibi** karar versin. Fazlaları onların onayıyla düzeltin ya da silin.

3. 🟡 📍 **Birincil.** Index'i oluşturun:

   ```js
   db.orders.createIndex({ order_no: 1 }, { unique: true })
   ```

> ⚠️ Alanı **olmayan** belge `null` sayılır. İkinci alansız belge `dup key: { order_no: null }` hatası alır. Alan zorunlu değilse yalnızca alanı olan belgeleri kapsayın:
>
> ```js
> db.orders.createIndex({ order_no: 1 }, { unique: true, partialFilterExpression: { order_no: { $exists: true } } })
> ```

---

## 8. Gereksiz index'leri kaldırmak

### 8.1 Neden?

Her yazma bütün index'leri de günceller. 10.000 belge eklemek:

| Ek index sayısı | 8.0 | 7.0 |
|---|---|---|
| 0 | 70 ms | 95 ms |
| 5 | 188 ms | 287 ms |
| 10 | 303 ms | 485 ms |

Index'ler ayrıca disk ve bellek kullanır.

### 8.2 Adayları bulmak

🟢 📍 **Her üye, ayrı ayrı:** `index_review.js`.

| Bölüm | Ne gösterir? |
|---|---|
| 2. `Indexes not used on this member` | O üyede hiç kullanılmamış index'ler |
| 3. `Indexes that a longer index can replace` | Daha uzun bir index'in işini görebileceği index'ler ([3.2](#32-baştan-başlama-kuralı)) |
| 6. `Next step` | Adaylar için hazır `hideIndex` komutları |

Bir index'e "kullanılmıyor" demeden önce:

- **Bütün üyelerde** kullanılmıyor olmalı. Sayaç her üyede ayrıdır.
- Sayaçlar yeterince **eski** olmalı (`days_counted`). Sunucu yeniden başlayınca sıfırlanır. Ay sonu raporunun index'i ayda bir kullanılır.
- `careful` kolonuna bakın: `unique` index hiç okunmasa da tekrarları engeller, `TTL` index eski belgeleri siler. Script bu ikisi için komut vermez.

### 8.3 Gizle, bekle, sil

Doğrudan silmeyin. Büyük bir index'i yeniden oluşturmak uzun sürebilir. **Gizli index** sorgularda kullanılmaz ama güncel tutulmaya devam eder, bu yüzden istediğiniz an geri gelir.

1. 🟡 📍 **Birincil.** Gizleyin (ikincilde `not primary` hatası alırsınız):

   ```js
   db.orders.hideIndex("customer_id_1")
   ```

2. En az bir iş döngüsü (bir hafta, gerekirse ay sonu) bekleyin. Log'da yeni `COLLSCAN` satırları çıkıyor mu bakın ([1](#1-yavaş-sorguyu-bulmak)).

3. 🟡 Sorun çıkarsa geri açın. Testte sorgu hemen yeniden index'i kullandı:

   ```js
   db.orders.unhideIndex("customer_id_1")
   ```

4. 🔴 Sorun yoksa tanımını saklayıp silin:

   ```js
   db.orders.getIndexes()
   db.orders.dropIndex("customer_id_1")
   ```

> Gizleyip açmak index'in kullanım sayacını sıfırlar. Sayaca bakacaksanız gizlemeden **önce** bakın.

---

## 9. Sık karşılaşılan hatalar

| Mesaj | Anlamı | Çözüm |
|---|---|---|
| `Index already exists with a different name` | Aynı index başka adla var | Yenisi gerekmez |
| `An existing index has the same name as the requested index` | Aynı alanlarda farklı seçenekli index var (örneğin unique değil) | Farkı `getIndexes()` ile görün; eskisi gerekmiyorsa [8.3](#83-gizle-bekle-sil) |
| `E11000 duplicate key error` (index oluştururken) | Veride tekrar var | [7](#7-tekrar-eden-değer-varken-unique-index) |
| `CannotIndexParallelArrays` | Tek index'te iki dizi | İki ayrı index oluşturun |
| `hint provided does not correspond to an existing index` | `hint`'teki index yok ya da gizli | [5](#5-mongodb-yanlış-indexi-seçiyorsa) |
| `Sort exceeded memory limit` | Sıralama belleğe sığmadı | [4.5](#45-büyük-sıralamalar) |
| `can't hide _id index` | `_id` index'i gizlenemez | Dokunmayın |
| `no such command: 'setQuerySettings'` | Sunucu 7.0 | Komut yalnızca 8.0'da var |

---

## 10. Kontrol listesi

**Yeni index için**

- [ ] Sorgunun planını önce ve sonra kaydettim
- [ ] Alan sırası eşitlik, sıralama, aralık
- [ ] Onu kapsayan başka bir index yok
- [ ] Oluştururken bütün üyeler ayaktaydı, açık transaction yoktu
- [ ] Yeni index'in kapsadığı eski index'leri [8](#8-gereksiz-indexleri-kaldırmak)'e göre değerlendirdim

**Silinen index için**

- [ ] Bütün üyelerin sayaçlarına baktım
- [ ] `unique` ya da `TTL` değil
- [ ] Önce gizledim ve bekledim
- [ ] Tanımını sakladım
