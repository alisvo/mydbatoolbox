# MongoDB güvenliği: kullanıcılar, roller ve şifreli bağlantı

MongoDB'yi kimin, nereden ve hangi yetkiyle kullanabileceğini düzenlemeyi anlatır. Sonunda şunları yapabiliyor olacaksınız:

- Sunucunun ne kadar **açıkta** olduğunu görmek
- Giriş zorunluluğunu ve TLS'i, uygulamayı **durdurmadan** açmak
- Her uygulamaya **yalnızca gereken** yetkiyi vermek
- Parola, anahtar ve sertifika yenilemek
- Unutulan yönetici parolasını **sıfırlamak**

> Buradaki her adım MongoDB 7.0.50 ve 8.0.40 Community sürümünde, üç üyeli bir replica set üzerinde, sürekli yazan bir uygulama çalışırken denendi.

### Nereden başlamalı?

| Durumunuz | Okuyun |
|---|---|
| Ne kadar güvendeyim? | [1](#1-durumu-görmek) |
| 🔴 MongoDB parolasız çalışıyor | [2](#2-giriş-zorunluluğunu-açmak) |
| Yeni bir uygulama ya da kişi için kullanıcı açacağım | [3](#3-kullanıcılar-ve-roller) |
| Bir parolayı değiştireceğim | [4](#4-parola-değiştirmek) |
| Bağlantılar şifreli olsun istiyorum | [5](#5-bağlantıları-şifrelemek-tls) |
| Sertifikanın süresi doluyor | [6](#6-sertifikayı-yenilemek) |
| Yönetici parolası unutuldu | [8](#8-yönetici-parolası-unutulduysa) |
| Kim giriş yapmaya çalışıyor? | [9](#9-girişleri-izlemek) |

### İşaretler

| İşaret | Anlamı |
|---|---|
| 📍 | Komutun hangi sunucuda çalışacağı |
| 🟢 | Yalnızca okur, güvenle çalıştırabilirsiniz |
| 🟡 | Bir şeyi değiştirir |
| 🔴 | Yanlış yapılırsa uygulamayı keser ya da sunucuyu açıkta bırakır. Önce bölümün tamamını okuyun |

---

## Büyük resim

Bir iş hanı düşünün. Güvenlik dört kattan oluşur ve biri diğerinin yerini tutmaz:

```mermaid
flowchart LR
    A["Sokak kapısı<br/>ağ: kim ulaşabilir?"] --> B["Kimlik kontrolü<br/>giriş: kimsiniz?"]
    B --> C["Oda anahtarları<br/>rol: nereye girebilirsiniz?"]
    C --> D["Kapalı zarf<br/>TLS: yolda okunamaz"]
```

### Bilmeniz gereken kelimeler

| Kelime | Anlamı |
|---|---|
| **Rol** | Yetkilerin toplandığı paket. Kullanıcıya yetki değil rol verilir |
| **`authSource`** | Kullanıcının tanımlı olduğu veritabanı. Bu dokümanda hep `admin` |
| **Keyfile** | Üyelerin birbirini tanıdığı ortak anahtar dosyası. Varsa kullanıcı girişi de zorunlu olur |
| **TLS** | Ağdaki verinin şifrelenmesi |
| **Sertifika** | Sunucunun "ben gerçekten `mongo1`'im" belgesi |
| **CA** | Sertifikaları imzalayan kurum. İstemciler CA'ya güvenir, o da sunucuya kefil olur |

### Örnek ortam

`mongo1`, `mongo2`, `mongo3`; yapılandırma `/etc/mongod.conf`. `js` blokları `mongosh` içinde, `bash` blokları sunucuda `root` ile çalıştırılır. "Üyeleri sırayla" denilen yerlerde [planlı bakım](../replication/replica_set_runbook.md#3-planlı-bakım) sırası izlenir: **önce ikinciller, en son birincil, her seferinde bir üye.**

---

## 1. Durumu görmek

🟢 📍 **Her üye, ayrı ayrı:**

```bash
mongosh "mongodb://monitor@mongo1/?authSource=admin" --quiet --file security_review.js
```

```
=== Findings ===
  CRITICAL: access control is off: anyone who reaches the port can read and delete everything
  WARNING: TLS is off: data travels over the network unencrypted
```

| Bulgu | Git |
|---|---|
| `access control is off` | [2](#2-giriş-zorunluluğunu-açmak), **bugün** |
| `transitionToAuth is on` | [2.4](#24-kapıyı-kapatmak) yarım kalmış |
| `TLS is off`, `TLS mode is allowTLS` | [5](#5-bağlantıları-şifrelemek-tls) |
| `listens on all network addresses` | [7](#7-ağ) |
| `the server certificate expires in ... days` | [6](#6-sertifikayı-yenilemek) |
| `users have the role root` | [3](#3-kullanıcılar-ve-roller) |

Kullanıcı listesini görebilmesi için izleme kullanıcısına küçük bir rol ekleyin. 🟡 📍 **Birincil:**

```js
db.getSiblingDB("admin").createRole({
  role: "securityReviewer",
  privileges: [
    { resource: { cluster: true }, actions: ["viewUser"] },
    { resource: { db: "", collection: "" }, actions: ["viewUser", "viewRole"] }
  ],
  roles: []
})
db.getSiblingDB("admin").grantRolesToUser("monitor", ["securityReviewer"])
```

---

## 2. Giriş zorunluluğunu açmak

Yeni kurulumda bunu [baştan yapın](../replication/replica_set_runbook.md#1-kurulum). Bu bölüm, parolasız çalışan ve **durdurulamayan** bir sistem içindir.

Fikir şudur: önce herkese anahtar dağıtılır, kapı ondan sonra kilitlenir. Testte girişli uygulama bütün işlem boyunca hiç hata almadı, en uzun beklemesi 1 saniyeydi.

### 2.1 Kullanıcıları oluşturun

🟡 📍 **Birincil.** Yönetici, izleme ve **her uygulama** için birer kullanıcı:

```js
const a = db.getSiblingDB("admin")
a.createUser({ user: "admin", pwd: passwordPrompt(), roles: ["root"] })
a.createUser({ user: "monitor", pwd: passwordPrompt(), roles: ["clusterMonitor", "readAnyDatabase"] })
a.createUser({ user: "app1", pwd: passwordPrompt(), roles: [{ role: "readWrite", db: "shop" }] })
```

### 2.2 Uygulamaları geçirin

Uygulamaların adresine kullanıcı, parola ve `authSource=admin` ekleyin. Sunucu henüz zorunlu tutmasa da girişi kabul eder.

🟢 Kimlerin hâlâ girişsiz bağlandığını `security_review.js` 4. bölümde `(no login)` olarak gösterir. Her sürücü, sunucunun durumunu izlemek için birkaç girişsiz bağlantı da açar. Bu yüzden bir uygulama **yalnızca** `(no login)` satırında görünüyorsa geçmemiştir.

### 2.3 Üyelere anahtarı verin

1. 🟡 📍 **`mongo1`.** Anahtarı üretin ve güvenli bir yolla diğer üyelere, aynı yere kopyalayın:

   ```bash
   openssl rand -base64 756 > /etc/mongod.keyfile
   ```

2. 🟡 📍 **Her üye:**

   ```bash
   chown mongod:mongod /etc/mongod.keyfile
   chmod 400 /etc/mongod.keyfile
   ```

3. 🟡 📍 **Her üye, sırayla.** `/etc/mongod.conf` dosyasına ekleyip `mongod`'u yeniden başlatın:

   ```yaml
   security:
     keyFile: /etc/mongod.keyfile
     transitionToAuth: true
   ```

`transitionToAuth` "girişliyi de girişsizi de kabul et" demektir. Bu aşamada sistem **hâlâ açıktır**.

### 2.4 Kapıyı kapatmak

🔴 Bu adımdan sonra girişsiz uygulamalar `Command insert requires authentication` hatası alır. [2.2](#22-uygulamaları-geçirin)'deki listeye son kez bakın.

📍 **Her üye, sırayla.** `transitionToAuth` satırını silip yeniden başlatın.

🟢 Kontrol, girişsiz bağlanarak:

```bash
mongosh "mongodb://mongo1/shop" --quiet --eval 'db.orders.findOne()'
```

`requires authentication` görmelisiniz.

---

## 3. Kullanıcılar ve roller

### Hangi rol kime?

| Kim? | Rol |
|---|---|
| Uygulama | Yalnızca kendi veritabanında `readWrite` |
| Raporlama | O veritabanında `read` |
| Tabloları ve index'leri yöneten geliştirici | O veritabanında `dbAdmin` |
| İzleme | `clusterMonitor`, `readAnyDatabase` |
| Yedek | `backup` |
| DBA | `root`, ama **kişiye özel** kullanıcıyla |

- Her uygulamanın ve her kişinin **ayrı** kullanıcısı olsun. Yoksa kimin ne yaptığı anlaşılmaz ve bir parolayı değiştirmek herkesi etkiler.
- Uygulamaya `root`, `dbOwner` ya da `readWriteAnyDatabase` vermeyin.

🟡 📍 **Birincil.** Var olan bir kullanıcının rolünü değiştirmek:

```js
db.getSiblingDB("admin").grantRolesToUser("app1", [{ role: "read", db: "stok" }])
db.getSiblingDB("admin").revokeRolesFromUser("app1", [{ role: "read", db: "stok" }])
```

### Tek koleksiyona yetki

Hazır roller veritabanının tamamına verilir. Daha dar yetki için kendi rolünüzü yazın:

```js
db.getSiblingDB("admin").createRole({
  role: "siparisOkur",
  privileges: [{ resource: { db: "shop", collection: "orders" }, actions: ["find"] }],
  roles: []
})
db.getSiblingDB("admin").createUser({ user: "rapor", pwd: passwordPrompt(), roles: ["siparisOkur"] })
```

Testte bu kullanıcı `orders`'ı okudu, aynı veritabanındaki başka bir koleksiyonda `not authorized` hatası aldı.

### Yalnızca belirli adreslerden giriş

```js
db.getSiblingDB("admin").updateUser("app1", { authenticationRestrictions: [{ clientSource: ["10.0.5.0/24"] }] })
```

Başka adresten gelen, parolası doğru olsa da `Authentication failed` alır.

### Kullanıcı silmek

🔴 📍 **Birincil.** Açık bağlantıları da **anında** çalışmaz olur:

```js
db.getSiblingDB("admin").dropUser("rapor")
```

---

## 4. Parola değiştirmek

🟡 📍 **Birincil:**

```js
db.getSiblingDB("admin").changeUserPassword("app1", passwordPrompt())
```

Testte gördüğümüz iki davranış önemlidir:

- Açık bağlantılar **çalışmaya devam eder**. Eski parola yalnızca yeni bağlantıda reddedilir. Bu yüzden sorun hemen değil, uygulama yeniden bağlanınca ortaya çıkar.
- Parolanın **çalındığından** şüpheleniyorsanız değiştirmek yetmez; açık bağlantı kalır. Kullanıcıyı silip yenisini oluşturun.

### Uygulamayı kesmeden

Aynı anda iki kullanıcı kullanın:

1. 🟡 Aynı rollerle ikinci bir kullanıcı açın: `app1_b`.
2. Uygulamanın bütün sunucularını yeni kullanıcıya geçirin.
3. 🟢 `security_review.js` 4. bölümde `app1` artık görünmüyor mu bakın.
4. 🔴 `app1`'i silin.

---

## 5. Bağlantıları şifrelemek: TLS

TLS yoksa sorgular ve sonuçlar ağda okunabilir halde gider. Parola açık gitmez ama veri gider.

### 5.1 Sertifikalar

Kurumunuzun bir sertifika birimi varsa **onlardan isteyin**. Her üye için şunları söyleyin:

- Adlar (SAN): üyenin bağlantı adresinde kullanılan adı ve `localhost`
- Kullanım: hem `serverAuth` hem `clientAuth`, çünkü üyeler birbirine de bağlanır

Test ortamında kendiniz üretebilirsiniz. 🟡 Bir kez, güvenli bir makinede:

```bash
openssl genrsa -out ca.key 4096
openssl req -x509 -new -key ca.key -sha256 -days 3650 -subj "/O=Ornek/CN=Ornek MongoDB CA" -out ca.pem
```

Her üye için (`mongo1` yerine üyenin adı):

```bash
h=mongo1
openssl genrsa -out $h.key 2048
openssl req -new -key $h.key -subj "/O=Ornek/CN=$h" -out $h.csr
printf "subjectAltName=DNS:$h,DNS:localhost\nextendedKeyUsage=serverAuth,clientAuth\n" > $h.ext
openssl x509 -req -in $h.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 365 -sha256 -extfile $h.ext -out $h.crt
cat $h.crt $h.key > $h.pem
```

> 🔴 `ca.key` dosyasını eline geçiren herkes sahte sertifika üretebilir. Onu MongoDB sunucularına **kopyalamayın**.

🟡 📍 **Her üye.** Kendi `.pem` dosyasını `/etc/mongod.pem`, `ca.pem`'i `/etc/mongo-ca.pem` olarak koyun:

```bash
chown mongod:mongod /etc/mongod.pem
chmod 400 /etc/mongod.pem
chmod 644 /etc/mongo-ca.pem
```

### 5.2 Kesintisiz geçiş

TLS üç basamakta açılır. Her basamakta herkesin geçtiğinden emin olup ilerlersiniz.

| Basamak | Şifresiz bağlantı | Üyeler kendi aralarında |
|---|---|---|
| `allowTLS` | Kabul | Şifresiz |
| `preferTLS` | Kabul | Şifreli |
| `requireTLS` | **Ret** | Şifreli |

**Basamak 1.** 🟡 📍 **Her üye, sırayla.** `/etc/mongod.conf` içindeki **var olan** `net:` bölümüne ekleyip yeniden başlatın:

```yaml
net:
  tls:
    mode: allowTLS
    certificateKeyFile: /etc/mongod.pem
    CAFile: /etc/mongo-ca.pem
    allowConnectionsWithoutCertificates: true
```

Son satır, istemcilerden ayrıca sertifika istenmemesini sağlar. Onlar kullanıcı ve parolayla girer.

**Uygulamaları geçirin.** `ca.pem` dosyasını uygulama sunucularına koyun ve adrese ekleyin (parametre adları sürücüye göre değişebilir):

```
...&tls=true&tlsCAFile=/etc/mongo-ca.pem
```

Uygulamalar sunuculara sertifikadaki **adla** bağlanmalıdır, IP ile değil.

**Basamak 2.** 🟡 📍 **Her üye.** Yeniden başlatma gerekmez:

```js
db.adminCommand({ setParameter: 1, tlsMode: "preferTLS" })
```

**Basamak 3.** 🔴 📍 **Her üye.** Bütün uygulamalar geçtikten sonra:

```js
db.adminCommand({ setParameter: 1, tlsMode: "requireTLS" })
```

> ⚠️ O an açık olan şifresiz bağlantılar **kesilmez**. Testte şifresiz uygulama, bağlandığı üye yeniden başlayana kadar çalıştı, sonra bir daha bağlanamadı. Geçmemiş bir uygulamayı ancak o zaman fark edebilirsiniz.

🟡 📍 **Her üye.** Son olarak `/etc/mongod.conf` içinde `allowTLS` yerine `requireTLS` yazın. Unutursanız ilk yeniden başlatmada ayar geri döner.

Artık `mongosh` da şifreli bağlanır:

```bash
mongosh "mongodb://admin@mongo1/?authSource=admin&tls=true&tlsCAFile=/etc/mongo-ca.pem"
```

Yedek ve izleme scriptlerinizin adresini de değiştirmeyi unutmayın.

### Bağlanamıyorsanız

| Mesaj | Neden |
|---|---|
| `connection <monitor> to ... closed` | Sunucu TLS istiyor, siz şifresiz bağlanıyorsunuz |
| `self-signed certificate in certificate chain` | `tlsCAFile` verilmemiş |
| `Hostname/IP does not match certificate's altnames` | IP ile ya da sertifikada olmayan bir adla bağlanıyorsunuz |

`tlsAllowInvalidCertificates` ile "çözmeyin"; sunucunun kimliği denetlenmez olur.

---

## 6. Sertifikayı yenilemek

Süresi dolmuş sertifikayla **`mongod` yeniden başlamaz**. Sorun aylar sonra, sıradan bir yeniden başlatmada ortaya çıkabilir. `security_review.js` 30 gün kala uyarır.

1. 🟡 📍 **Her üye.** Yeni dosyayı **aynı ada** yazın, sahibini ve iznini [5.1](#51-sertifikalar)'deki gibi ayarlayın.
2. 🟡 📍 **Her üye.** Yeniden başlatmadan yükleyin (`hostManager` rolü gerekir):

   ```js
   db.rotateCertificates("yıllık yenileme")
   ```

3. 🟢 Yeni tarihi görün:

   ```js
   db.serverStatus().security.SSLServerCertificateExpirationDate
   ```

Açık bağlantılar kesilmez. Yeni dosya bozuksa ya da süresi geçmişse komut hata verir ve eski sertifika çalışmaya devam eder. O durumda dosyayı hemen düzeltin, yoksa bir sonraki yeniden başlatmada `mongod` açılmaz.

---

## 7. Ağ

- `bindIp`'e yalnızca gereken adları yazın: `localhost,mongo1`. `0.0.0.0` "bütün ağlardan gel" demektir.
- 27017 portuna yalnızca uygulama sunucuları, diğer üyeler, yedek ve izleme sunucuları ulaşabilsin. Bunu ağ ekibiyle, güvenlik duvarında yapın.
- MongoDB'yi hiçbir zaman internete açmayın.

🟢 📍 **Sunucu.** Hangi adresleri dinliyor?

```bash
ss -lntp | grep 27017
```

---

## 8. Yönetici parolası unutulduysa

Çözüm, giriş zorunluluğunu **kısa süre** kaldırıp parolayı değiştirmektir. Testte uygulama çalışırken yapıldı.

> 🔴 Bu sırada porta ulaşan **herkes yöneticidir**. Önce ağ ekibinden 27017'yi yalnızca üyelere ve uygulamaya açık bırakmasını isteyin, işi yarıda bırakmayın.

1. 📍 **İki ikincil, sırayla.** `/etc/mongod.conf` içindeki `security:` bölümüne ekleyip yeniden başlatın:

   ```yaml
   transitionToAuth: true
   ```

2. 📍 **Birincil.** Ayarına dokunmadan yalnızca yeniden başlatın. Görev, girişsiz bağlantı kabul eden iki üyeden birine geçer.

   ```bash
   systemctl restart mongod
   ```

3. 📍 **Yeni birincil.** Sunucunun kendisinden, girişsiz bağlanın (TLS açıksa `tls` parametreleriyle) ve parolayı değiştirin:

   ```js
   db.hello().isWritablePrimary
   db.getSiblingDB("admin").changeUserPassword("admin", passwordPrompt())
   ```

4. 📍 **Aynı iki üye, sırayla.** `transitionToAuth` satırını silip yeniden başlatın.
5. 🟢 Üç üyede de `security_review.js` çalıştırın. `transitionToAuth is on` bulgusu **kalmamalıdır**.

Bu işlemi bilen herkes sunucuda `root` ise MongoDB'ye de girebilir. Sunucu erişimini de sınırlayın.

---

## 9. Girişleri izlemek

🟢 📍 **Her üye.** Başarısız girişler:

```bash
grep '"Failed to authenticate"' /var/log/mongodb/mongod.log |
  sed -nE 's/.*"client":"([^:"]+).*"user":"([^"]*)","db":"([^"]*)","error":"([^:"]+).*/\1  \2@\3  \4/p' |
  sort | uniq -c | sort -rn | head
```

| `error` | Anlamı |
|---|---|
| `UserNotFound` | Bu adla kullanıcı yok ya da `authSource` yanlış. `admin@shop` görüyorsanız ikincisidir |
| `AuthenticationFailed` | Kullanıcı var, parola yanlış |

Tek adresten çok sayıda farklı kullanıcı adı deneniyorsa bu bir saldırı işaretidir.

Başarılı girişler `Successfully authenticated` diye yazılır. Community sürümünde "kim hangi veriyi okudu?" sorusunu cevaplayan denetim (auditing) özelliği **yoktur**; Enterprise ve Atlas'ta vardır.

---

## 10. Üyelerin ortak anahtarını değiştirmek

Keyfile'ı bilen birinin ayrılması gibi durumlarda gerekir. Kesintisiz olması için bir süre **iki anahtar birden** geçerli olur.

1. 🟡 📍 **`mongo1`.** Yeni anahtarı üretip iki anahtarlı ve tek anahtarlı dosyaları hazırlayın:

   ```bash
   eski=$(tr -d '\n' < /etc/mongod.keyfile)
   yeni=$(openssl rand -base64 756 | tr -d '\n')
   umask 077
   printf -- '- %s\n- %s\n' "$eski" "$yeni" > /root/keyfile.iki
   printf '%s\n' "$yeni" > /root/keyfile.yeni
   ```

2. İki dosyayı da güvenli bir yolla diğer üyelere kopyalayın.
3. 🟡 📍 **Her üye, sırayla.** `keyfile.iki`'nin içeriğini yazıp yeniden başlatın. `cat ... >` kullanmak sahibi ve izni korur:

   ```bash
   cat /root/keyfile.iki > /etc/mongod.keyfile
   systemctl restart mongod
   ```

4. **Bütün** üyeler bittikten sonra aynısını `keyfile.yeni` ile tekrarlayın.
5. 🟡 `/root` altındaki kopyaları silin.

> ⚠️ Adım 3'ü atlayıp doğrudan yeni anahtarı koymayın. Anahtarı farklı üyeler birbirini tanımaz.

---

## 11. Kontrol listesi

- [ ] `security_review.js` her üyede bulgu vermiyor
- [ ] Giriş zorunlu, `transitionToAuth` hiçbir üyede yok
- [ ] Her uygulamanın ve kişinin kendi kullanıcısı var
- [ ] Uygulamalarda `root` ya da `...AnyDatabase` rolü yok
- [ ] TLS `requireTLS`, aynısı `/etc/mongod.conf`'ta da yazıyor
- [ ] Sertifikanın bitiş tarihi takvimde
- [ ] 27017 yalnızca gereken sunuculara açık
- [ ] Yönetici parolası bir parola kasasında, birden fazla kişi ulaşabiliyor
- [ ] Yedek dosyaları da korunuyor; içlerinde bütün veri var
- [ ] Ayrılan kişilerin kullanıcıları siliniyor
