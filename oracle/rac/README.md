# Oracle RAC

Oracle 19c RAC kurulumu ve dayanıklılık testleri. Oracle Linux 9 üzerinde, VMware Workstation'da iki node'la çalıştırıldı.

| Dosya | Ne işe yarar |
|---|---|
| [rac_install_runbook.md](rac_install_runbook.md) | Sıfırdan kurulum: sanal makineler, ortak diskler, DNS/SCAN, Grid Infrastructure ve ASM, 19.31 yamaları, RAC veritabanı, servis. Ardından instance, node, interconnect ve disk kaybı testleri; açma kapatma; karşılaşılan sorunlar |

Test ortamı içindir. Tek bir fiziksel makinede çalıştığı için performans rakamı ya da gerçek SAN ve multipath davranışı göstermez.
