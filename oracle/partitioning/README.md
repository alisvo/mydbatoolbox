# Oracle partitioning

Büyük tabloları parçalara bölmek (partitioning) ve bölünmüş tabloların bakımını yapmak için bir rehber ve dört script.

**İlk kez mi bakıyorsunuz?** [partitioning_runbook.md](partitioning_runbook.md) ile başlayın. Kavramları sıfırdan anlatır.

> ⚠️ Partitioning, Enterprise Edition'a **ek ücretli** bir seçenektir. Buradaki her şey Oracle 19c CDB + PDB üzerinde test edildi.

## Hangi dosya ne işe yarar?

| Sorunuz | Dosya |
|---|---|
| Partitioning nedir, tablomu nasıl bölerim? | [partitioning_runbook.md](partitioning_runbook.md) |
| Hangi tablolarımı bölmeyi düşünmeliyim? | [partition_candidates.sql](partition_candidates.sql) |
| Bölünmüş tablolarım hangileri, ne durumdalar? | [partition_overview.sql](partition_overview.sql) |
| Müdahale etmem gereken bir sorun var mı? | [partition_problems.sql](partition_problems.sql) |
| Gelecek ayların partition'larını nasıl eklerim? | [create_future_partitions.sql](create_future_partitions.sql) |

Scriptler **yalnızca okur**. Düzeltme komutu üretenler onu ekrana yazar, çalıştırmaz.

## Nasıl çalıştırılır?

Scriptler CDB root'tan çalışır. İlk değer her zaman PDB adıdır:

```bash
sqlplus -s / as sysdba @partition_candidates.sql <PDB> <EN_AZ_MB>
sqlplus -s / as sysdba @partition_overview.sql <PDB> <OWNER veya %> <TABLE veya %>
sqlplus -s / as sysdba @partition_problems.sql <PDB> <GÜN>
sqlplus -s / as sysdba @create_future_partitions.sql <PDB> <OWNER> <TABLE> <DAY|MONTH|YEAR> <KAÇ ADIM İLERİ>
```

**Örnek.** Önce önümüzdeki 45 günü karşılamayan tabloları bulun. Sonra 3 ay ilerisine kadar partition komutu üretin:

```bash
sqlplus -s / as sysdba @partition_problems.sql PDB1 45
sqlplus -s / as sysdba @create_future_partitions.sql PDB1 SALES ORDERS MONTH 3
```

## Scriptler ne gösterir?

- **`partition_candidates.sql`**: verdiğiniz boyuttan büyük, bölünmemiş tablolar. Tarih kolonları, primary key, gelen foreign key'ler, `INSERT` ve `DELETE` sayıları. Bu sayılar son istatistik toplamadan beri olanlardır.
- **`partition_overview.sql`**: bölünmüş tablolar. Tür, partition kolonu, interval, partition sayısı, boyut ve global index sayısı. Tek bir tablo verirseniz her partition'ın sınırını, satır sayısını ve boyutunu da gösterir.
- **`create_future_partitions.sql`**: tarihe göre `RANGE` ile bölünmüş ama interval **olmayan** tablolar için partition ekleme komutları.
- **`partition_problems.sql`**: müdahale isteyen durumlar:

| Sorun | Ne demek, ne yapmalı |
|---|---|
| `unusable index` | Index ya da bir parçası kullanılamıyor. Verilen `REBUILD` komutunu çalıştırın |
| `orphaned index entries` | Silinen partition'ın kayıtları global index'te duruyor. Gece işi temizler |
| `partitions run out` | Son tarihli partition, verdiğiniz gün içinde bitiyor. Yeni partition ekleyin |
| `MAXVALUE partition holds rows` | Satırlar son partition'da birikmeye başlamış. `SPLIT` gerekir |
| `partition far in the future` | Interval tabloda 24 aydan ileri bir partition var. Büyük olasılıkla hatalı bir tarih |

## Bilmeniz gerekenler

- Scriptler, read only açılmış Data Guard standby'ında da çalışır.
- Oracle'ın kendi şemaları listelenmez.
- `partition_overview.sql` ve `create_future_partitions.sql` yazdığınız adları büyük harfe çevirir. Tırnak içinde, küçük harfle oluşturulmuş bir tabloyu adıyla seçemezsiniz; `%` yazarsanız listede görünür.
