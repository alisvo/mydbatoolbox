# SYSAUX şişmesi: `AUTO_STATS_ADVISOR_TASK` temizliği

Bu doküman [sm_advisor_cleanup.sql](sm_advisor_cleanup.sql) scriptini anlatır.

Script önce **bakar**: SYSAUX'u gerçekten `AUTO_STATS_ADVISOR_TASK` mı dolduruyor? Cevap evetse temizler. Hayırsa hiçbir şeyi değiştirmeden biter.

---

## Sorun ne?

Oracle, istatistik toplama ayarlarınızı kendiliğinden inceleyen bir görev çalıştırır. Adı `AUTO_STATS_ADVISOR_TASK`'tır. Bulduklarını `WRI$_ADV_OBJECTS` tablosuna yazar. Bu tablo **SYSAUX** tablespace'inde durur.

Bazı sürümlerde (bu script 19.28'deki bir hata için yazıldı) kayıtlar aşırı birikir ve SYSAUX büyür. Oracle Support doküman numarası: 3104754.1

---

## Çalıştırma

`sysdba` olarak bağlanın. CDB kullanıyorsanız önce sorunlu container'a geçin, çünkü her container'ın kendi tablosu vardır:

```sql
sqlplus / as sysdba

ALTER SESSION SET CONTAINER = PDB1;

SPOOL sm_advisor_cleanup.log
@sm_advisor_cleanup.sql
SPOOL OFF
```

> **Dikkat:** Bütün kontroller geçerse script **onay sormadan** temizliğe başlar. İşi, istatistik toplama saatinin dışında yapın.

---

## Rapor ne gösterir?

| Bölüm | Ne anlatır? |
|---|---|
| `Database` | Hangi veritabanı ve container'dasınız |
| `SYSAUX` | SYSAUX'un dosya boyutu ve dolu kısmı |
| `Ten largest segments in SYSAUX` | En çok yer kaplayan 10 nesne |
| `Who owns the rows in WRI$_ADV_OBJECTS` | Tablodaki satırlar hangi göreve ait |
| `AUTO_STATS_ADVISOR_TASK history` | Görev kaç kez çalışmış, kayıtlar kaç gün saklanıyor |
| `Decision` | Kontroller ve karar |

---

## Karar nasıl verilir?

Temizlik için **hepsinin** `[OK]` olması gerekir:

| Kontrol | Neden? |
|---|---|
| `SYS` ile bağlısınız | Tablo `SYS`'e aittir |
| Veritabanı yazmaya açık | Salt okunur veritabanında temizlik yapılamaz |
| Görev var | Görev yoksa silinecek kayıt da yoktur |
| Tablo ve index'leri en az **1024 MB** | Küçükse sorun bu değildir |
| SYSAUX'un dolu kısmının en az **%20**'si bu tablo | SYSAUX'u başka bir şey dolduruyor olabilir |
| Satırların en az **%80**'i bu göreve ait | Tabloyu başka bir advisor dolduruyor olabilir |
| Otomatik istatistik işi çalışmıyor | O sırada tabloya yeni kayıt yazılabilir |
| Eski `WRI$_ADV_OBJECTS_NEW` tablosu yok | Yarım kalmış bir temizliğin tek kopyası olabilir |

Örnek: tablo büyük, ama satırlar başka bir göreve ait. Script dokunmaz:

```text
  [NO] At least 80% of its rows belong to AUTO_STATS_ADVISOR_TASK (now: 0.0%)

RESULT: NO. 1 check(s) failed. Nothing was changed.
```

Sınırları scriptin başındaki `DEFINE` satırlarından değiştirebilirsiniz:

| Ayar | Varsayılan | Açıklama |
|---|---|---|
| `min_size_mb` | `1024` | Tablo ve index'lerinin en az boyutu |
| `min_sysaux_pct` | `20` | SYSAUX'un dolu kısmındaki en az payı |
| `min_task_pct` | `80` | Görevin satırlardaki en az payı |
| `copy_ts` | `SYSAUX` | Geçici kopyanın duracağı tablespace. SYSAUX'ta hiç yer yoksa başka birini yazın |

---

## Temizlik nasıl yapılır?

1. Diğer görevlerin satırlarını `WRI$_ADV_OBJECTS_NEW` tablosuna kopyalar.
2. Kopyayı asıl tabloyla karşılaştırır, sonra asıl tabloyu boşaltır (`TRUNCATE`).
3. Kopyadaki satırları geri koyar.
4. Index'leri yeniden oluşturur.
5. Eksik satır olmadığını kontrol eder, sonra kopyayı siler.

Sonunda önceki ve sonraki boyutu yazar:

```text
DONE. WRI$_ADV_OBJECTS with its indexes: 1720 MB before, 5 MB now.
```

SYSAUX'un **dosya boyutu küçülmez**. Boşalan yer dosyanın içinde kalır ve yeniden kullanılır.

---

## Yarıda durursa

Bir adım hata verirse sonraki adımlar çalışmaz. Ekranda `STOPPED at step ...` yazar.

| Nerede durdu | Veriniz ne durumda? | Ne yapmalı? |
|---|---|---|
| Adım 1 | Asıl tablo olduğu gibi duruyor | Hatayı giderin, yeniden çalıştırın |
| Adım 2 | Asıl tablo olduğu gibi duruyor. Genelde tabloyu o an başka bir oturum kullanıyordur | Biraz sonra yeniden çalıştırın |
| Adım 3 | Diğer görevlerin satırları **yalnızca** `WRI$_ADV_OBJECTS_NEW` tablosunda. **Onu silmeyin** | Hatayı giderin, scriptin ekrana yazdığı komutları çalıştırın |
