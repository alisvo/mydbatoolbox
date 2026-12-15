# <DB_UNIQUE_NAME> — veritabanı kimlik kartı

Son güncelleme: <tarih>, <kim>. Mümkünse bu şablonu elle doldurmak yerine `db_inventory.sh` ile üretin.

## Sunucu

| Alan | Değer |
|---|---|
| Host | |
| IP | |
| İşletim sistemi | |
| CPU / RAM | |
| ORACLE_HOME | |
| ORACLE_BASE | |
| Kurulu RU / patch'ler | |
| Listener'lar ve portlar | |
| Backup ve izleme cron işleri | |

## Veritabanı

| Alan | Değer |
|---|---|
| DB_NAME | |
| DB_UNIQUE_NAME | |
| DBID | |
| Rol / açılış | |
| CDB / PDB'ler | |
| Sürüm / edition | |
| Son datapatch | |
| Karakter seti / NCHAR | |
| Log mode / force logging / flashback | |
| RAC | |
| TDE | |

## Depolama

| Alan | Değer |
|---|---|
| Datafile toplamı ve dizinleri | |
| Online redo (grup, boyut, üye) | |
| Standby redo | |
| Controlfile kopyaları | |
| FRA (yer, limit, doluluk) | |
| ASM disk grupları | |
| Günlük archivelog hacmi | |

## Yedekleme

| Alan | Değer |
|---|---|
| Strateji (L0 / L1 / archivelog sıklığı) | |
| Backup nerede alınıyor (primary / standby) | |
| Backup'ların yeri | |
| Saklama (retention) | |
| Son başarılı full / incremental / archivelog | |
| Varsayılandan farklı RMAN ayarları | |

## Data Guard

| Alan | Değer |
|---|---|
| Yapılandırmadaki veritabanları ve rolleri | |
| Koruma modu | |
| Broker / Fast-Start Failover / observer | |
| Redo gönderilen hedefler | |

## Servisler

| Container | Servis | Ne için kullanılıyor |
|---|---|---|
| | | |

## Uygulama şemaları ve DB link'ler

| Container | Şema / DB link | Not |
|---|---|---|
| | | |

## Elle doldurulacak

| Alan | Değer |
|---|---|
| Uygulama(lar) ve ne işe yaradığı | |
| İş sahibi / uygulama ekibi | |
| İletişim (ekip kanalı, nöbet) | |
| Kritiklik | |
| RPO / RTO hedefi | |
| Bakım penceresi | |
| Backup'ın ikinci kopyası (offsite, teyp, bulut) | |
| Son başarılı restore testi (tarih, nerede, süre) | |
| Bağımlılıklar (ETL, entegrasyonlar, bu DB'ye bağlanan sistemler) | |
| Bilinen sorunlar, özel durumlar | |

### Değişiklik geçmişi

| Tarih | Değişiklik | Yapan |
|---|---|---|
| | | |
