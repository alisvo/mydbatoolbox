# VMware Workstation üzerinde Oracle 19c RAC kurulumu

İki node'lu bir RAC'i tek bilgisayarda sıfırdan kurmak: sanal makineler, ortak diskler, Grid Infrastructure, ASM, veritabanı ve sonunda dayanıklılık testleri.

Buradaki adımlar Oracle Linux 9.9 üzerinde Grid Infrastructure ve Database 19.31 ile çalıştırılarak yazıldı. **Test ve öğrenme ortamı içindir.** Firewall kapalı, SELinux `permissive` ve bütün diskler tek bir fiziksel SSD üzerindedir. Production'da bunlar farklı olmalıdır.

**Nereden başlamalı?**

| İhtiyacınız | Bölüm |
|---|---|
| Baştan kuracağım | [1](#1-hazırlık)'den sırayla |
| Sanal makinelerim hazır | [3](#3-işletim-sistemini-hazırlamak) |
| Grid kurulu, veritabanı kuracağım | [6](#6-veritabanı-yazılımı) |
| Kurdum, çalıştığını doğrulayacağım | [8](#8-kontrol), [9](#9-dayanıklılık-testleri) |
| Lab'ı açıp kapatacağım | [10](#10-açma-ve-kapatma) |
| Hata aldım | [11](#11-karşılaşılan-sorunlar) |

---

## 1. Hazırlık

### Kavramlar

| Terim | Ne işe yarar |
|---|---|
| **Grid Infrastructure** | Cluster yazılımı (Clusterware) ve ASM. Veritabanından önce, ayrı bir home'a kurulur |
| **Public ağ** | Uygulamaların bağlandığı ağ |
| **Interconnect (private ağ)** | Node'ların kendi arasında konuştuğu ağ. Kesilirse bir node cluster'dan çıkar |
| **VIP** | Her node'un taşınabilir adresi. Node düşünce diğerine geçer |
| **SCAN** | Uygulamanın kullandığı tek isim. DNS'te üç adrese çözülür |
| **OCR ve voting disk** | Cluster'ın ayarları ve "hangi node hayatta" kaydı. Ortak diskte durur |

### Neden üç disk grubu var?

DATA ve FRA veritabanının, OCR ise cluster'ın kendi dosyalarını tutar.

| Disk grubu | İçindekiler | Kim kullanır | Bu kurulumda |
|---|---|---|---|
| **OCR** | OCR ve voting disk | Clusterware | 3 × 2 GB, `NORMAL` |
| **DATA** | Datafile, redo log, control file | Veritabanı | 3 × 15 GB, `NORMAL` |
| **FRA** | Archive log, flashback log, yedekler | Veritabanı | 1 × 20 GB, `EXTERNAL` |

- **OCR (Oracle Cluster Registry)** cluster'ın ayar defteridir: hangi node'lar, veritabanları, servisler ve VIP'ler var, nerede çalışmalılar. `srvctl` ile eklenen her servis buraya yazılır.
- **Voting disk**, node'ların "hayattayım" işareti bıraktığı yerdir. Interconnect koparsa iki node da diğerinin öldüğünü sanıp aynı veriye kontrolsüz yazabilir (split brain). Voting disk kimin kalacağını belirler, diğer node cluster'dan çıkarılır.

**Ayrı grup şart mı?** Değil; bu dosyalar DATA'da da durabilir. Ayırmanın üç faydası var:

1. **Kurulum sırası:** Grid, veritabanından önce kurulur ve hemen bir disk grubu ister. DATA ve FRA sonra oluşturulur ([5.6](#56-data-ve-fra-disk-grupları)).
2. **Bağımsızlık:** DATA'da bakım yapılırken veya DATA yeniden oluşturulurken cluster'ın dosyaları etkilenmez.
3. **Farklı disk ihtiyacı:** Node, voting disk'lerin yarıdan fazlasını görmek zorundadır. Bu yüzden `NORMAL` yedeklilikte en az üç disk gerekir: biri kaybolunca ikisi kalır. Veri için `NORMAL`'de iki disk yeter.

OCR grubu küçüktür, çünkü içinde uygulama verisi yoktur. Ama voting disk'lerin çoğu kaybolursa DATA sağlam olsa bile cluster ve veritabanı durur. Başka ortamlarda aynı grubu `CRS`, `GRID` veya `OCRVOTE` adıyla görebilirsiniz.

### Kaynak

Bilgisayarda 62 GB RAM, 8 çekirdek ve NVMe disk vardı.

| | Kullanılan |
|---|---|
| Node başına | 12 GB RAM, 4 vCPU, 100 GB disk (büyüdükçe yer kaplar) |
| Ortak diskler | 71 GB (baştan ayrılır) |

Kurulumdan sonra `rac1` 46 GB, `rac2` 28 GB dolmuştu; fark, kurulum dosyalarının `rac1`'de durmasından geliyor.

### Adresler

| | rac1 | rac2 |
|---|---|---|
| Public (VMware NAT) | 192.168.177.111 | 192.168.177.112 |
| VIP | 192.168.177.113 | 192.168.177.114 |
| Interconnect (VMware host-only) | 192.168.169.111 | 192.168.169.112 |
| SCAN (`rac-scan.lab.local`) | 192.168.177.115, .116, .117 | |

Kendi VMware ağlarınızın adreslerini **Edit > Virtual Network Editor**'de görürsünüz. VIP ve SCAN adresleri boş olmalı ve VMware'in DHCP aralığında bulunmamalıdır.

### Dosyalar

| Dosya | Nereden |
|---|---|
| `LINUX.X64_193000_grid_home.zip` | [Oracle 19c indirme sayfası](https://www.oracle.com/database/technologies/oracle19c-linux-downloads.html) |
| `LINUX.X64_193000_db_home.zip` | Aynı sayfa |
| `p39062956_190000_Linux-x86-64.zip` (GI RU + OJVM 19.31) | My Oracle Support, patch `39062956` |
| `p6880880_190000_Linux-x86-64.zip` (OPatch) | My Oracle Support, patch `6880880` |
| Oracle Linux 9 ISO | [yum.oracle.com](https://yum.oracle.com/oracle-linux-isos.html) |

**`Database RU` değil `GI RU` indirin.** GI RU hem Grid'i hem veritabanını yamalar, Database RU Grid'i yamalamaz.

---

## 2. Sanal makineler

1. Ağ kartı 1 **NAT**, ağ kartı 2 **Host-only** olan iki VM oluşturun ve Oracle Linux 9'u *minimal* kurun. Public adresi birinci, interconnect adresini ikinci karta sabit IP olarak verin. Interconnect'e gateway yazmayın.
2. Swap 12 GB olsun. SELinux'u `permissive` yapın, `firewalld`'yi kapatın. `chronyd` açık kalsın; node'ların saati aynı olmalıdır.
3. İki VM'i de kapatın.

### Ortak diskler

Yedi disk oluşturun (Windows'ta PowerShell):

```powershell
$vdm = "C:\Program Files\VMware\VMware Workstation\vmware-vdiskmanager.exe"
$dir = "D:\Virtual Machines\OracleRAC\shared"
New-Item -ItemType Directory -Force $dir | Out-Null
$disks = [ordered]@{ ocr1 = 2; ocr2 = 2; ocr3 = 2; data1 = 15; data2 = 15; data3 = 15; fra1 = 20 }
foreach ($d in $disks.GetEnumerator()) {
  & $vdm -c -s "$($d.Value)GB" -a pvscsi -t 2 "$dir\$($d.Key).vmdk"
}
```

`-t 2` alanı baştan ayırır.

**İki VM'in de** `.vmx` dosyasına aynı satırları ekleyin:

```
bios.hddOrder = "scsi0:0"
disk.EnableUUID = "TRUE"
disk.locking = "FALSE"
diskLib.dataCacheMaxSize = "0"
diskLib.maxUnsyncedWrites = "0"
scsi1.present = "TRUE"
scsi1.virtualDev = "pvscsi"
scsi1.sharedBus = "virtual"
scsi1:0.present = "TRUE"
scsi1:0.fileName = "D:\Virtual Machines\OracleRAC\shared\ocr1.vmdk"
scsi1:0.mode = "independent-persistent"
scsi1:0.deviceType = "disk"
```

Son dört satırı her disk için `scsi1:1`, `scsi1:2` ... `scsi1:6` olarak tekrarlayın.

| Ayar | Neden |
|---|---|
| `disk.locking = "FALSE"` | İki VM'in aynı diski açabilmesi için |
| `diskLib.dataCacheMaxSize = "0"` | Bir node'un yazdığını diğeri hemen görsün diye |
| `disk.EnableUUID = "TRUE"` | Linux'un diski kimliğiyle tanıyabilmesi için |
| `bios.hddOrder` | Bu satır yokken VM'ler ortak disk eklenince **açılmadı** |

**Bu ayarlarla ortak diskleri RAC dışında bir VM'e bağlamayın.** VMware artık aynı anda yazmayı engellemez, veri bozulur.

VM'leri açın. Diskler eklendikten sonra **ağ kartlarının adı değişebilir**; testte `ens161/ens162`, `ens162/ens163` oldu ve ağ gitti. VMware konsolundan bakın ve bağlantıları doğru karta bağlayın:

```bash
ip -br a
nmcli -f NAME,DEVICE con
nmcli con mod ens162 connection.id private connection.interface-name ens163
nmcli con mod ens161 connection.id public  connection.interface-name ens162
nmcli con up private
nmcli con up public
```

---

## 3. İşletim sistemini hazırlamak

Bu bölümdeki her şeyi **iki node'da da `root`** olarak yapın.

### Paketler, kullanıcılar ve dizinler

```bash
dnf -y install oracle-database-preinstall-19c compat-openssl11 libnsl libnsl2 nfs-utils \
  smartmontools net-tools bind-utils dnsmasq psmisc sysstat sg3_utils lsof

groupadd -g 54327 asmdba
groupadd -g 54328 asmoper
groupadd -g 54329 asmadmin
useradd -u 54331 -g oinstall -G dba,asmdba,asmoper,asmadmin,racdba grid
usermod -aG asmdba,racdba oracle

mkdir -p /u01/app/19.0.0/grid /u01/app/grid /u01/app/oracle/product/19.0.0/dbhome_1 /u01/app/oraInventory /u01/stage
chown -R grid:oinstall /u01
chown -R oracle:oinstall /u01/app/oracle
chmod -R 775 /u01

sed 's/^oracle/grid/' /etc/security/limits.d/oracle-database-preinstall-19c.conf > /etc/security/limits.d/grid-19c.conf
echo "net.ipv4.conf.ens163.rp_filter = 2" > /etc/sysctl.d/98-oracle-rac.conf
sysctl --system
echo NOZEROCONF=yes >> /etc/sysconfig/network
```

- `oracle-database-preinstall-19c`, `oracle` kullanıcısını, grupları ve kernel ayarlarını hazırlar.
- Grid ayrı bir kullanıcıya (`grid`) kurulur. Kullanıcı ve grup numaraları iki node'da aynı olmalıdır.
- `ens163` interconnect kartıdır.

### İsimler ve DNS

SCAN üç adrese çözülmelidir; `/etc/hosts` bunu yapamaz. Ayrı bir DNS sunucunuz yoksa node'larda `dnsmasq` yeterlidir.

```bash
cat > /etc/hosts <<'EOF'
127.0.0.1       localhost localhost.localdomain
192.168.177.111 rac1.lab.local rac1
192.168.177.112 rac2.lab.local rac2
192.168.177.113 rac1-vip.lab.local rac1-vip
192.168.177.114 rac2-vip.lab.local rac2-vip
192.168.169.111 rac1-priv.lab.local rac1-priv
192.168.169.112 rac2-priv.lab.local rac2-priv
EOF

cat > /etc/dnsmasq.d/rac.conf <<'EOF'
domain=lab.local
local=/lab.local/
expand-hosts
no-resolv
server=192.168.177.2
server=8.8.8.8
host-record=rac-scan.lab.local,192.168.177.115
host-record=rac-scan.lab.local,192.168.177.116
host-record=rac-scan.lab.local,192.168.177.117
EOF

sed -i 's/^interface=lo/#&/;s/^bind-interfaces/#&/' /etc/dnsmasq.conf
systemctl enable --now dnsmasq
systemctl restart dnsmasq

nmcli con mod public ipv4.dns "192.168.177.111 192.168.177.112" ipv4.dns-search lab.local
nmcli con up public
```

`server=192.168.177.2` VMware NAT'ın kendi DNS adresidir.

### ASM diskleri

Linux disk adları (`sdb`, `sdc`) her açılışta değişebilir. udev kuralı, diski kimliğinden tanıyıp sabit bir ad ve doğru yetki verir. Diskler henüz `sdb`–`sdh` sırasındayken bir kez çalıştırın:

```bash
i=0
for name in ocr1 ocr2 ocr3 data1 data2 data3 fra1; do
  i=$((i+1))
  id=$(/usr/lib/udev/scsi_id -g -u -d /dev/sd$(echo bcdefgh | cut -c$i))
  echo "KERNEL==\"sd?\", SUBSYSTEM==\"block\", PROGRAM==\"/usr/lib/udev/scsi_id -g -u -d /dev/\$name\", RESULT==\"$id\", SYMLINK+=\"oracleasm/$name\", OWNER=\"grid\", GROUP=\"asmadmin\", MODE=\"0660\""
done > /etc/udev/rules.d/99-oracle-asm.rules

udevadm control --reload-rules
udevadm trigger --type=devices --action=change
udevadm settle
ls -lL /dev/oracleasm/
```

- Önce `lsblk` ile boyutların beklediğiniz sırada olduğunu kontrol edin: 2, 2, 2, 15, 15, 15, 20 GB.
- Yedi disk de `grid asmadmin` sahipli görünmelidir.
- `/etc/udev/rules.d/99-oracle-asm.rules` dosyası iki node'da **aynı** olmalıdır. Farklıysa node'lar farklı diskler görüyordur, devam etmeyin.

---

## 4. Kullanıcı ortamı ve SSH

`grid` kullanıcısının `~/.bash_profile` dosyası (`rac2`'de `+ASM2`):

```bash
[ -f ~/.bashrc ] && . ~/.bashrc
export ORACLE_BASE=/u01/app/grid
export ORACLE_HOME=/u01/app/19.0.0/grid
export ORACLE_SID=+ASM1
export PATH=$ORACLE_HOME/bin:$ORACLE_HOME/OPatch:$PATH
export CV_ASSUME_DISTID=OL8
umask 022
```

`oracle` kullanıcısının dosyası (`rac2`'de `RACDB2`):

```bash
[ -f ~/.bashrc ] && . ~/.bashrc
export ORACLE_BASE=/u01/app/oracle
export ORACLE_HOME=$ORACLE_BASE/product/19.0.0/dbhome_1
export ORACLE_SID=RACDB1
export PATH=$ORACLE_HOME/bin:$ORACLE_HOME/OPatch:$PATH
export CV_ASSUME_DISTID=OL8
umask 022
```

**Şifresiz SSH.** Kurulum programı dosyaları diğer node'a SSH ile kopyalar. `grid` ve `oracle` için, iki node'da da:

```bash
ssh-keygen -q -t rsa -b 4096 -N '' -f ~/.ssh/id_rsa
ssh-keyscan -t rsa,ecdsa,ed25519 rac1 rac2 rac1.lab.local rac2.lab.local > ~/.ssh/known_hosts
```

İki node'daki `id_rsa.pub` içeriklerini iki node'un da `~/.ssh/authorized_keys` dosyasına ekleyin (`chmod 600`). Dört yön de şifre sormadan ad döndürmelidir; kendi kendine bağlantı dahil:

```bash
for h in rac1 rac2 rac1.lab.local rac2.lab.local; do ssh -o BatchMode=yes $h hostname; done
```

**`scp` uyumu.** Oracle Linux 9'daki `scp` varsayılan olarak farklı bir protokol kullanır. 19c kurulum programı için eski protokole zorlandı (iki node, `root`):

```bash
mv /usr/bin/scp /usr/bin/scp.bin
printf '#!/bin/bash\nexec /usr/bin/scp.bin -T -O "$@"\n' > /usr/bin/scp
chmod 755 /usr/bin/scp
```

Kurulum bu ayarla yapıldı, onsuz denenmedi.

---

## 5. Grid Infrastructure

Aksi yazmadıkça `rac1`'de `grid` kullanıcısıyla çalışın. Kurulum dosyalarını `/u01/stage`'e koyun.

### 5.1 Dosyaları açmak

Grid zip'i doğrudan Grid home'un içine açılır:

```bash
cd $ORACLE_HOME
unzip -q /u01/stage/LINUX.X64_193000_grid_home.zip
mv OPatch OPatch.193
unzip -q /u01/stage/p6880880_190000_Linux-x86-64.zip -d $ORACLE_HOME

mkdir -p /u01/stage/patch
unzip -q /u01/stage/p39062956_190000_Linux-x86-64.zip -d /u01/stage/patch
chmod -R go+rX /u01/stage/patch

scp cv/rpm/cvuqdisk-1.0.10-1.rpm rac2:/tmp/
cp cv/rpm/cvuqdisk-1.0.10-1.rpm /tmp/
```

İki node'da `root` ile:

```bash
CVUQDISK_GRP=oinstall rpm -i /tmp/cvuqdisk-1.0.10-1.rpm
```

### 5.2 Ön kontrol

```bash
./runcluvfy.sh stage -pre crsinst -n rac1,rac2 -orainv oinstall
```

Testte tek hata `compat-libcap1` paketiydi (`PRVF-7532`). Bu paket Oracle Linux 9'da yoktur, atlanabilir. Başka bir `FAILED` varsa önce onu çözün.

### 5.3 Cevap dosyası

`/u01/stage/grid.rsp`:

```
oracle.install.responseFileVersion=/oracle/install/rspfmt_crsinstall_response_schema_v19.0.0
INVENTORY_LOCATION=/u01/app/oraInventory
oracle.install.option=CRS_CONFIG
ORACLE_BASE=/u01/app/grid
oracle.install.asm.OSDBA=asmdba
oracle.install.asm.OSOPER=asmoper
oracle.install.asm.OSASM=asmadmin
oracle.install.crs.config.scanType=LOCAL_SCAN
oracle.install.crs.config.gpnp.scanName=rac-scan.lab.local
oracle.install.crs.config.gpnp.scanPort=1521
oracle.install.crs.config.ClusterConfiguration=STANDALONE
oracle.install.crs.config.configureAsExtendedCluster=false
oracle.install.crs.config.clusterName=rac-cluster
oracle.install.crs.config.gpnp.configureGNS=false
oracle.install.crs.config.autoConfigureClusterNodeVIP=false
oracle.install.crs.config.clusterNodes=rac1.lab.local:rac1-vip.lab.local,rac2.lab.local:rac2-vip.lab.local
oracle.install.crs.config.networkInterfaceList=ens162:192.168.177.0:1,ens163:192.168.169.0:5
oracle.install.crs.configureGIMR=false
oracle.install.crs.config.storageOption=FLEX_ASM_STORAGE
oracle.install.crs.config.useIPMI=false
oracle.install.asm.diskGroup.name=OCR
oracle.install.asm.diskGroup.redundancy=NORMAL
oracle.install.asm.diskGroup.AUSize=4
oracle.install.asm.diskGroup.disks=/dev/oracleasm/ocr1,/dev/oracleasm/ocr2,/dev/oracleasm/ocr3
oracle.install.asm.diskGroup.diskDiscoveryString=/dev/oracleasm/*
oracle.install.asm.configureAFD=false
oracle.install.crs.configureRHPS=false
oracle.install.crs.config.ignoreDownNodes=false
oracle.install.config.managementOption=NONE
oracle.install.crs.rootconfig.executeRootScript=false
```

`networkInterfaceList`'teki son rakam ağın görevidir: `1` public, `5` ASM ve interconnect.

ASM şifrelerini yalnızca `grid`'in okuyabildiği ayrı bir kopyaya ekleyin:

```bash
umask 077
cp /u01/stage/grid.rsp ~/grid_private.rsp
chmod 600 ~/grid_private.rsp
vi ~/grid_private.rsp
umask 022
```

Eklenecek iki satır:

```
oracle.install.asm.SYSASMPassword=<ASM_SYS_SIFRESI>
oracle.install.asm.monitorPassword=<ASMSNMP_SIFRESI>
```

### 5.4 Yamalamak ve kurmak

`-applyRU`, kurulumdan **önce** home'u 19.31'e çıkarır:

```bash
cd $ORACLE_HOME
./gridSetup.sh -silent -ignorePrereqFailure -waitforcompletion \
  -applyRU /u01/stage/patch/39062956/39036936 \
  -responseFile ~/grid_private.rsp
```

- `-ignorePrereqFailure`, 5.2'deki `compat-libcap1` yüzünden gerekir.
- **Şifreleri komut satırında vermeyin.** Testte yamadan sonra kaybolup `INS-30001 The SYS password is empty` hatası verdi. Yama uygulanmıştı; komut `-applyRU` olmadan, şifreler cevap dosyasındayken yeniden çalıştırıldı.
- Çıkış kodu `6` "uyarıyla tamamlandı" demektir.

### 5.5 root scriptleri

`root` ile, **önce `rac1`, bitince `rac2`**. Cluster'ı asıl kuran adım budur:

```bash
/u01/app/oraInventory/orainstRoot.sh
/u01/app/19.0.0/grid/root.sh
```

Son satırda `CLSRSC-325: Configure Oracle Grid Infrastructure for a Cluster ... succeeded` görmelisiniz.

Ardından `rac1`'de `grid` ile yapılandırmayı bitirin ve şifreli dosyayı silin:

```bash
$ORACLE_HOME/gridSetup.sh -executeConfigTools -responseFile ~/grid_private.rsp -silent
rm ~/grid_private.rsp
crsctl check cluster -all
```

### 5.6 DATA ve FRA disk grupları

`sqlplus / as sysasm`:

```sql
CREATE DISKGROUP DATA NORMAL REDUNDANCY
  DISK '/dev/oracleasm/data1' NAME DATA1,
       '/dev/oracleasm/data2' NAME DATA2,
       '/dev/oracleasm/data3' NAME DATA3
  ATTRIBUTE 'compatible.asm' = '19.0', 'compatible.rdbms' = '19.0', 'au_size' = '4M';
CREATE DISKGROUP FRA EXTERNAL REDUNDANCY
  DISK '/dev/oracleasm/fra1' NAME FRA1
  ATTRIBUTE 'compatible.asm' = '19.0', 'compatible.rdbms' = '19.0', 'au_size' = '4M';
```

Disk grupları oluşturulduğu node'da açılır; diğerinde siz açın:

```bash
srvctl start diskgroup -diskgroup DATA -node rac2
srvctl start diskgroup -diskgroup FRA -node rac2
asmcmd lsdg
```

`NORMAL`, her verinin iki kopyasını farklı disklerde tutar; bir disk kaybedilince veri durur. `EXTERNAL`'da kopya yoktur.

---

## 6. Veritabanı yazılımı

`rac1`'de `oracle` ile:

```bash
cd $ORACLE_HOME
unzip -q /u01/stage/LINUX.X64_193000_db_home.zip
mv OPatch OPatch.193
unzip -q /u01/stage/p6880880_190000_Linux-x86-64.zip -d $ORACLE_HOME

./runInstaller -silent -ignorePrereqFailure -waitforcompletion \
  -applyRU /u01/stage/patch/39062956/39036936 \
  -applyOneOffs /u01/stage/patch/39062956/38906621 \
  oracle.install.option=INSTALL_DB_SWONLY \
  UNIX_GROUP_NAME=oinstall \
  INVENTORY_LOCATION=/u01/app/oraInventory \
  ORACLE_HOME=$ORACLE_HOME ORACLE_BASE=$ORACLE_BASE \
  oracle.install.db.InstallEdition=EE \
  oracle.install.db.OSDBA_GROUP=dba \
  oracle.install.db.OSOPER_GROUP=oper \
  oracle.install.db.OSBACKUPDBA_GROUP=backupdba \
  oracle.install.db.OSDGDBA_GROUP=dgdba \
  oracle.install.db.OSKMDBA_GROUP=kmdba \
  oracle.install.db.OSRACDBA_GROUP=racdba \
  oracle.install.db.CLUSTER_NODES=rac1,rac2 \
  oracle.install.db.rootconfig.executeRootScript=false
```

`39036936` GI RU, `38906621` OJVM yamasıdır. Bitince iki node'da `root` ile:

```bash
/u01/app/oracle/product/19.0.0/dbhome_1/root.sh
```

`opatch lspatches` iki node'da aynı listeyi vermelidir.

---

## 7. Veritabanını oluşturmak

`rac1`'de `oracle` ile. Şifreleri komuta yazmayın; `dbca` sırayla `SYS`, `SYSTEM` ve `PDBADMIN` için sorar:

```bash
dbca -silent -createDatabase \
  -templateName General_Purpose.dbc \
  -gdbName RACDB -sid RACDB \
  -databaseConfigType RAC -nodelist rac1,rac2 \
  -createAsContainerDatabase true -numberOfPDBs 1 -pdbName PDB1 \
  -storageType ASM -diskGroupName DATA -recoveryGroupName FRA -recoveryAreaSize 15000 \
  -enableArchive true -redoLogFileSize 256 \
  -characterSet AL32UTF8 -nationalCharacterSet AL16UTF16 \
  -memoryMgmtType AUTO_SGA -totalMemory 4096 \
  -emConfiguration NONE -ignorePreReqs
```

**Uygulama servisi.** Uygulamalar instance'a değil, servise bağlanmalıdır. Servis, sağlam olan instance'larda çalışır:

```bash
srvctl add service -db RACDB -service pdb1_app -pdb PDB1 -preferred RACDB1,RACDB2 \
  -failovertype SELECT -failovermethod BASIC -failoverretry 30 -failoverdelay 2 \
  -clbgoal SHORT -rlbgoal SERVICE_TIME
srvctl start service -db RACDB -service pdb1_app
```

---

## 8. Kontrol

```bash
crsctl check cluster -all
crsctl stat res -t
crsctl query css votedisk
srvctl status database -db RACDB
srvctl status service -db RACDB -service pdb1_app
asmcmd lsdg
cluvfy stage -post crsinst -n all
```

`cluvfy` testte başarılı bitti. Tek uyarısı `PRVG-6017`: OCR yedeği, OCR ile aynı disk grubunda duruyor.

```sql
SELECT inst_id, instance_name, host_name, status, version_full FROM gv$instance ORDER BY 1;
SELECT patch_id, action, status, description FROM dba_registry_sqlpatch;
```

- İki instance da `OPEN`, sürüm `19.31.0.0.0` olmalı.
- RAC'te görünümlerin `gv$` hali bütün instance'ları, `v$` hali yalnızca bağlı olduğunuzu gösterir.

---

## 9. Dayanıklılık testleri

İki istemci, `pdb1_app` servisine SCAN üzerinden bağlanıp saniyede yaklaşık 10 satır yazdı ve hata alınca yeniden bağlandı.

| Test | Ne oldu | En uzun duraklama |
|---|---|---|
| Instance'ın `pmon` sürecini öldürmek | Cluster instance'ı kendisi yeniden açtı | 5,2 sn |
| `rac2`'nin gücünü kesmek | VIP ve bütün SCAN adresleri `rac1`'e geçti | **31,9 sn** |
| Interconnect'i kesmek | `rac2` kendini cluster'dan çıkardı, `rac1` devam etti | 2,6 sn |
| DATA'daki bir diski iki node'dan da sökmek | Disk grubu açık kaldı, uygulama hata almadı | 0,3 sn |

- **Güç kesintisi neden 32 saniye?** Cluster, ses vermeyen node'u 30 saniye bekler (`misscount`). O sırada iki node'daki yazmalar da durur.
- **Interconnect kesilince neden bir node çıkıyor?** İki taraf birbirini görmeden aynı veriye yazmaya devam ederse veri bozulur (split-brain). Cluster bunu önlemek için bir tarafı kapatır. Uygulama kesildikten yaklaşık 30 saniye sonraya kadar iki node'da da çalıştı.
- **`pmon` ölünce instance hemen düşmedi;** cluster'ın fark etmesi yaklaşık 30 saniye sürdü. Duraklama, instance düştükten sonraki süredir.
- `rac2` geri açılınca hiçbir komut vermeden cluster'a döndü; servis 1 dakika 40 saniyede iki node'daydı.

Uygulama açısından kural: her kesintide bağlantı kopar, **uygulama yeniden bağlanıp işlemi tekrar denemelidir**. RAC bunu onun yerine yapmaz.

**Diski geri almak.** ASM, geri gelmeyen diski 12 saat sonra (`disk_repair_time`) gruptan atar. O süre dolmadan diski geri takıp:

```sql
SELECT name, path, mode_status, repair_timer FROM v$asm_disk ORDER BY name;
ALTER DISKGROUP DATA ONLINE DISK DATA3 WAIT;
```

ASM yalnızca disk yokken değişen veriyi kopyalar; testte 9 saniye sürdü.

---

## 10. Açma ve kapatma

**Kapatmak.** `rac1`'de `root` ile bütün cluster'ı durdurun, sonra VM'leri kapatın:

```bash
/u01/app/19.0.0/grid/bin/crsctl stop cluster -all
```

Ardından iki node'da:

```bash
/u01/app/19.0.0/grid/bin/crsctl stop crs
```

**Açmak.** İki VM'i açmanız yeterli. Cluster, ASM, veritabanı ve servis kendiliğinden gelir.

Testte kapatma 40 saniye, VM'leri açtıktan sonra servisin iki node'da da hazır olması 2 dakika 10 saniye sürdü.

---

## 11. Karşılaşılan sorunlar

| Belirti | Sebep ve çözüm |
|---|---|
| Ortak diskler eklenince VM açılmıyor | BIOS boş diskten açılmayı deniyor: `bios.hddOrder = "scsi0:0"`. [2](#2-sanal-makineler) |
| VM açılıyor ama ağ yok | Ağ kartlarının adı kaymış. [2](#2-sanal-makineler) |
| `INS-30001` The SYS password is empty | Şifreler cevap dosyasında olmalı, komut satırında değil. [5.4](#54-yamalamak-ve-kurmak) |
| `PRVF-7532` Package "compat-libcap1" is missing | Oracle Linux 9'da yok, atlanabilir. [5.2](#52-ön-kontrol) |
| `INS-13014` Target environment does not meet some optional requirements | Uyarıdır; `cluvfy`'de başka hata yoksa devam edin |
| `CRS-1610` / `CRS-1632` Node is being removed from the cluster | Node'lar interconnect üzerinden görüşemiyor. Private ağı kontrol edin |
| `CRS-42216` No interfaces are configured on the local node, node cluster'a dönmüyor | Interconnect kartı kendi IP'sini almamış. `nmcli dev connect` yanlış profili seçebiliyor; `nmcli con up private` ile açın. Testte node 1 dakikada döndü |
| `CRS-1609` This node is unable to communicate with other nodes | Aynı sorunun, cluster'dan çıkan node'daki kaydı |

Cluster günlüğü: `$ORACLE_BASE/diag/crs/<node>/crs/trace/alert.log` (`grid` kullanıcısı).

---

## Süreler

| Adım | Süre |
|---|---|
| İşletim sistemi kurulumu (iki VM birlikte, internetten) | 17 dk |
| Grid home'u yamalamak | 5 dk |
| Grid kurulumu ve `rac2`'ye kopyalama | 4 dk |
| `root.sh` (iki node) | 6 dk |
| Veritabanı yazılımı, yamalarla | 17 dk |
| Veritabanını oluşturmak | 25 dk |

---

## Kontrol listesi

- [ ] İki node'da `/dev/oracleasm/` altında aynı yedi disk var mı?
- [ ] `dig +short rac-scan.lab.local` üç adres döndürüyor mu?
- [ ] `crsctl check cluster -all` iki node'da da `online` mı?
- [ ] `opatch lspatches` iki node'da aynı mı? (Grid ve veritabanı home'ları ayrı ayrı)
- [ ] Servis iki instance'ta da çalışıyor mu?
- [ ] Şifre içeren `~/grid_private.rsp` silindi mi?
- [ ] Bir node'u kapatıp uygulamanın devam ettiğini denediniz mi?
