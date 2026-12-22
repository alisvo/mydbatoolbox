# Oracle yer kazanma

Silinen verinin yerini geri almak, tablo/index yeniden düzenleme, sıkıştırma ve BasicFile LOB'ları SecureFile'a çevirme. Oracle 19c CDB + PDB üzerinde test edildi.

| Dosya | Ne işe yarar |
|---|---|
| [space_reclaim_runbook.md](space_reclaim_runbook.md) | Yöntemlerin karşılaştırması (shrink, move, rebuild, sıkıştırma, LOB dönüşümü, datafile resize), lisans notları, lab'da ölçülen süre, kazanç ve redo |
| [segment_sizes.sql](segment_sizes.sql) | Bir şemanın en büyük segmentleri, LOB segmentleri tablo ve kolon adıyla |
| [lob_inventory.sql](lob_inventory.sql) | LOB kolonları: BasicFile/SecureFile, sıkıştırma, deduplication, boyut |
| [table_space_usage.sql](table_space_usage.sql) | Bir tablonun, index'lerinin ve LOB'larının kapladığı yer ile gerçekte gereken yer |
| [datafile_resize_check.sql](datafile_resize_check.sql) | Datafile'ların ne kadar küçültülebileceği, `RESIZE` komutları, recycle bin'de yer tutan nesneler |

Scriptler CDB root'tan çalışır, ilk argüman PDB adıdır:

```bash
sqlplus -s / as sysdba @segment_sizes.sql <PDB> <OWNER>
sqlplus -s / as sysdba @lob_inventory.sql <PDB> <OWNER veya %>
sqlplus -s / as sysdba @table_space_usage.sql <PDB> <OWNER> <TABLE>
sqlplus -s / as sysdba @datafile_resize_check.sql <PDB> <TABLESPACE veya %>
```

Notlar:
- `table_space_usage.sql` ASSM'li tablespace ister (`DBMS_SPACE.SPACE_USAGE`). Partition'lı tablolarda denenmedi. Partition'lı tablolar için: [../partitioning/](../partitioning/README.md).
- `table_space_usage.sql`, LOB'lu tablolarda bütün satırların LOB uzunluğunu okur. Büyük tablolarda yoğun olmayan bir saatte çalıştırın.
- `datafile_resize_check.sql`, `DBA_EXTENTS`'i okur; çok extent'li veritabanlarında yavaş olabilir.
