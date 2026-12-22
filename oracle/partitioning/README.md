# Oracle partitioning

Büyük tabloları bölmek ve partition'lı tabloların bakımı. Oracle 19c CDB + PDB üzerinde test edildi. Partitioning, Enterprise Edition'a ek ücretli bir seçenektir.

| Dosya | Ne işe yarar |
|---|---|
| [partitioning_runbook.md](partitioning_runbook.md) | Partitioning nedir, ne zaman işe yarar, pruning neden çalışmaz, büyük bir tablo offline ve online nasıl dönüştürülür, günlük bakım; ölçülen süre, redo, yer ve kilitlerle |
| [partition_candidates.sql](partition_candidates.sql) | Verilen boyuttan büyük, bölünmemiş tablolar: tarih kolonları, primary key, gelen foreign key'ler, `INSERT` ve `DELETE` sayıları |
| [partition_overview.sql](partition_overview.sql) | Partition'lı tablolar: tür, partition kolonu, interval, partition sayısı, boyut, global index sayısı. Tek tablo verilirse her partition'ın sınırı, satır sayısı ve boyutu |
| [partition_problems.sql](partition_problems.sql) | Müdahale isteyen durumlar ve düzeltme komutu |
| [create_future_partitions.sql](create_future_partitions.sql) | Interval olmayan, tarihe göre `RANGE` partition'lı tabloya gelecek partition'ları ekleyen komutlar |

Scriptler CDB root'tan çalışır, ilk argüman PDB adıdır:

```bash
sqlplus -s / as sysdba @partition_candidates.sql <PDB> <EN_AZ_MB>
sqlplus -s / as sysdba @partition_overview.sql <PDB> <OWNER veya %> <TABLE veya %>
sqlplus -s / as sysdba @partition_problems.sql <PDB> <GÜN>
sqlplus -s / as sysdba @create_future_partitions.sql <PDB> <OWNER> <TABLE> <DAY|MONTH|YEAR> <KAÇ ADIM İLERİ>
```

Örnek: önümüzdeki 45 günü karşılamayan tabloları bulup 3 ay ilerisine kadar partition komutu üretmek:

```bash
sqlplus -s / as sysdba @partition_problems.sql PDB1 45
sqlplus -s / as sysdba @create_future_partitions.sql PDB1 SALES ORDERS MONTH 3
```

`partition_problems.sql` şunları bildirir:

| Sorun | Anlamı |
|---|---|
| `unusable index` | Index ya da index partition'ı kullanılamıyor. Verilen `REBUILD` komutunu çalıştırın |
| `orphaned index entries` | Silinen partition'ın kayıtları global index'te duruyor. Gece işi temizler |
| `partitions run out` | Son tarihli partition verilen gün içinde bitiyor |
| `MAXVALUE partition holds rows` | Satırlar son partition'da birikmeye başlamış. `SPLIT` gerekir |
| `partition far in the future` | Interval tabloda 24 aydan ileri bir partition var; büyük olasılıkla hatalı bir tarih |

Notlar:
- Scriptler yalnızca okur. `create_future_partitions.sql` ve `partition_problems.sql` komutları ekrana yazar, çalıştırmaz.
- Read only açılmış Data Guard standby'ında da çalışır.
- Oracle'ın kendi şemaları listelenmez.
- `partition_overview.sql` ve `create_future_partitions.sql` adları büyük harfe çevirir. Küçük harfle, tırnak içinde oluşturulmuş tek bir tablo adı veremezsiniz; `%` ile listede görünürler.
- `INSERT` ve `DELETE` sayıları son istatistik toplamadan beri olanlardır.
