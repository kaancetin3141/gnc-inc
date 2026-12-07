# AWS EC2 t3.micro Ubuntu — GNC ANA SİTE Kurulum Rehberi

> Bu rehber, Amazon AWS'den aldığın **t3.micro** (2 vCPU · **1GB RAM** · Ubuntu)
> instance'ına **ana kurumsal siteyi (gnc-inc)** sıfırdan kurman için adım adım yazıldı.
> Sunucu ANA SİTE sunucusu olarak kullanılacak; diğer 7 proje (ERP, randevu,
> kaloriai, fruitstorm, cubiq, petguardian, gridpop) ileride sunucu büyütülünce
> **tek komutla** eklenir.
>
> ⚠️ **Önce şu üç cümleyi oku:**
> 1. Bu sunucu **ANA SİTE sunucusu** olacak → **`ana-site` modunu** kullan:
>    yalnızca gnc-inc kurulur ve **~450MB RAM** ile t3.micro'da rahat çalışır.
> 2. `kurulum.sh` **t3.micro'yu otomatik algılar** ve kendini 1GB RAM'e göre
>    ayarlar (4GB swap, PostgreSQL düşük bellek profili, 1024MB derleme limiti,
>    pm2 bellek koruması). Ekstra hiçbir şey yapmana gerek yok.
> 3. Sonradan sunucuyu büyütürsen (t3.small/2GB+) **tek komutla** tüm ekosisteme
>    geçersin: `sudo bash /opt/gnc/gnc-inc/deploy/kurulum.sh tum`

---

## Bölüm 1 — AWS Console'da Sunucuyu Hazırla (SSH'ten önce)

### 1.1 Instance başlat
1. AWS Console → **EC2 → Launch Instance**
2. **Name:** `gnc-production`
3. **AMI:** *Ubuntu Server 22.04 LTS* veya *24.04 LTS* (Free Tier eligible rozetli)
4. **Instance type:** `t2.micro`/`t3.micro` (Free Tier: 750 saat/ay, 12 ay)
5. **Key pair:** *Create new key pair* → ad: `gnc-key` → `.pem` dosyasını **indir ve güvenli yere koy**
   (Windows'ta PuTTY kullanacaksan `.ppk` seç; terminal kullanıyorsan `.pem`)
6. **Network settings → Edit:**
   - **Auto-assign public IP:** Enable
   - **Firewall (security group):** *Create security group* — adı `gnc-sg`, kurallar:

     | Type | Port | Source | Açıklama |
     |---|---|---|---|
     | SSH | 22 | **My IP** | Sadece kendi IP'n (herkese açık yapma!) |
     | HTTP | 80 | Anywhere `0.0.0.0/0` | Web sitesi |
     | HTTPS | 443 | Anywhere `0.0.0.0/0` | SSL |

     ⛔ **3000-3007 portlarını AÇMA.** Nginx bu portları sunucu *içinde* proksiler;
     dışarıya sadece 80/443 açılır.
7. **Storage (EBS):** Varsayılan **8GB'dır — 24GB yap** (5 uygulama + node_modules +
   derlemeler + PostgreSQL ~12-16GB yer yer). *Advanced → Volume 1 → size: 24*.
8. **Launch Instance**

### 1.2 Elastic IP (IP sabitleme — DNS için şart)
Instance durdurulup açılsa bile IP değişmesin diye:
1. **EC2 → Elastic IPs → Allocate Elastic IP address** (region içinde ücretsiz havuz)
2. Alınan IP'yi seç → **Actions → Associate** → `gnc-production` instance'ını seç
3. Bu IP'i not et: `ÖRN: 3.122.45.67`

> 💰 Not: Şubat 2024'ten beri tüm public IPv4 adresleri ücretli (~**$0.005/saat ≈ $3.6/ay**).
> Free Tier bunu kapsamaz; faturanda bu kalemi göreceksin.

### 1.3 DNS kayıtları (domain sağlayıcında — gncinc.online)
`gncinc.online` domain'inin DNS panelinde **A kayıtları** olarak Elastic IP'yi gir:

| Kayıt | Tür | Değer |
|---|---|---|
| `@` | A | `3.122.45.67` (Elastic IP) |
| `www` | A | `3.122.45.67` |
| `crm` | A | `3.122.45.67` |
| `randevu` | A | `3.122.45.67` |
| `kaloriai` | A | `3.122.45.67` |
| `fruitstorm` | A | `3.122.45.67` |
| `cubiq` | A | `3.122.45.67` |
| `petguardian` | A | `3.122.45.67` |
| `gridpop` | A | `3.122.45.67` |
| `*` (wildcard) | A | `3.122.45.67` — randevu alt şirketleri (`firma.gncinc.online`) için |

> **ana-site modunda asgari gereken: `@` + `www`.** Diğer kayıtları şimdiden
> yönlendirmen zarar vermez; tüm ekosisteme geçtiğinde hazır olur.

> SSL sertifikaları ancak DNS yayıldıktan sonra alınabilir. Kurulumu DNS'ten
> önce yaptıysan sertifika adımı atlanır; sonra `sudo certbot --nginx` ile tamamlayabilirsin.

---

## Bölüm 2 — Sunucuya Bağlan ve Kur (tek komut)

### 2.1 SSH ile bağlan
Kendi bilgisayarında (`.pem` dosyasının olduğu klasörde):

```bash
chmod 400 gnc-key.pem          # sadece ilk sefer
ssh -i gnc-key.pem ubuntu@3.122.45.67
```
> AWS Ubuntu'da kullanıcı adı **`ubuntu`**'dur (root ile girilmez; `sudo` her yerde çalışır).

### 2.2 Sistemi güncelle (1-2 dakika)
```bash
sudo apt update && sudo apt upgrade -y
```

### 2.3 TEK KOMUTLA KURULUM — ANA SİTE MODU (önerilen)
```bash
curl -fsSL https://raw.githubusercontent.com/kaancetin3141/gnc-inc/main/deploy/hazirlik.sh | sudo bash -s -- ana-site
```

Bu komut şunları **otomatik** yapar:

| Adım | Ne yapar | t3.micro'ya özel |
|---|---|---|
| Sistem paketleri | nginx, PostgreSQL, git, ufw, fail2ban | — |
| **Swap** | Disk üzerinde takas alanı | **4GB** (1GB RAM'de hayati; swap'siz derleme %99 OOM olur) |
| **PostgreSQL ayarı** | — | **Düşük bellek profili** (shared_buffers 128MB, max_conn 40) |
| Veritabanı | Sadece `gnc_inc` + kullanıcı/şifre | RAM dostu |
| Repo | `gnc-inc` klonlanır `/opt/gnc/` altına | — |
| `.env` + `bun install` + `prisma db push` | Bağımlılıklar + şema | Sırayla (paralel değil) |
| `next build` | Tek üretim derlemesi | Node heap limiti **1024MB** |
| pm2 | Tek süreç: gnc-inc (:3000) | `max_memory_restart: 300M` — şişerse otomatik reset |
| nginx | `gncinc.online` + `www` vhost'u | — |
| Let's Encrypt SSL | 2 alan adına ücretsiz sertifika | DNS hazır değilse atlanır |
| ufw + fail2ban | Güvenlik duvarı (22/80/443) + SSH koruması | — |
| Yedekleme cron'u | Her gün 03:30 `gnc_inc` yedeği (14 gün) | — |

⏱️ **Süre:** t3.micro'da toplam **10-20 dakika** (tek derleme — CPU paylaşımlı
olduğu için yavaştır; normaldir, kesme). Kurulum canlı log akıtır ve
`/var/log/gnc-kurulum.log` dosyasına da yazılır.

<details>
<summary>Alternatif: TÜM ekosistemi kurmak (önerilmez — 1GB RAM'de sıkışık)</summary>

```bash
curl -fsSL https://raw.githubusercontent.com/kaancetin3141/gnc-inc/main/deploy/hazirlik.sh | sudo bash
```
8 servis (3000-3007) kurulur; 1GB RAM'de ~1.4-1.9GB yer gerektirir → swap'a
 taşar, yoğun anlarda yavaşlar. Önce ana-site kur, sunucuyu büyütünce `tum` modu ile genişlet.
</details>

---

## Bölüm 3 — Kurulum Sonrası Kontroller

```bash
# 8 servisin renkli durum tablosu
sudo bash /opt/gnc/gnc-inc/deploy/servis.sh durum

# HTTP sağlık testi + yanıt süreleri
sudo bash /opt/gnc/gnc-inc/deploy/servis.sh saglik

# Bellek durumu — swap kullanımına bak
free -h

# Disk durumu
df -h /
```

Tarayıcıdan test et:
- `https://www.gncinc.online` → ana kurumsal site **(ana-site modunda şu an yayında olan tek adres bu + kök alan adı)**

Tüm ekosisteme geçtiğinde (`kurulum.sh tum`):
- `https://crm.gncinc.online` → GNC ERP giriş ekranı
- `https://randevu.gncinc.online` → randevu sistemi
- `https://kaloriai.gncinc.online` → KaloriAI
- ... (hepsi aynı mantık)

---

## Bölüm 4 — Bellek Gerçeği ve Performans

### ana-site modunda (t3.micro için ÖNERİLEN)

| Bileşen | RAM (yaklaşık) |
|---|---|
| Ubuntu + sistem | ~180MB |
| PostgreSQL (düşük bellek profili) | ~100MB |
| nginx | ~10MB |
| gnc-inc (:3000) | ~120-250MB |
| **TOPLAM** | **~450-550MB → 1GB RAM içinde rahat** |

Swap neredeyse hiç kullanılmaz; site hızlı çalışır. Ana site için bu makine yeter.

### Tüm ekosistem modunda (tum)

| Bileşen | RAM (yaklaşık) |
|---|---|
| Ubuntu + sistem | ~180MB |
| PostgreSQL (düşük bellek profili) | ~130MB |
| nginx | ~15MB |
| 8 servis (gnc-inc, gnc-erp, randevu, kaloriai, fruitstorm, cubiq + 2 vitrin) | ~1.1-1.5GB |
| **TOPLAM** | **~1.4-1.9GB → 1GB RAM + 4GB swap** |

**Sonuç:** Çalışır ama swap'a taşan kısım diskten okunur → yoğun kullanımda yavaşlar.
Bu yüzden t3.micro'da **ana-site modu** önerilir.

> **ÖNEMLİ GÜNCELLEME:** Artık `tum` modu t3.micro'da GÜVENLE çalışır —
> kurulum.sh derleme öncesi 8 servisi kendisi durdurur (RAM emniyeti) ve
> derlemeye 60dk timeout koyar. TAM ekosistem kurulu bir sunucuda
> `ana-site` modunu ÇALIŞTIRMAYIN — CRM dahil tüm alt alan adlarını
> yayından düşürür (kurulum.sh guard'ı sizi uyarır; bilinçli geçiş:
> `ana-site --devam`). Bu sunucuda güncelleme her zaman:
> `sudo bash deploy/kurulum.sh tum` ya da `sudo bash deploy/guncelle.sh`

### Büyütme yolu (tüm ekosisteme geçiş)
1. EC2 → Instance → *Actions → Instance settings → Change instance type* →
   **t3.small (2GB)** veya t3.medium (4GB) (durdurup açmak gerekir).
2. Sunucuda tek komut:
   ```bash
   sudo bash /opt/gnc/gnc-inc/deploy/kurulum.sh tum
   ```
   Eksik repoları klonlar, eksik DB'leri oluşturur, tüm pm2 süreçlerini ve
   nginx alt alan adlarını + SSL'i ekler. Mevcut veriler kaybolmaz.

### CPU kredisi notu
t3 burst kredisi biterse CPU %10'a düşer (derleme sırasında görülebilir).
AWS Console → Instance → *Actions → Instance settings → Change credit
specification → Unlimited* ile küçük ek ücretle sınır kalkar.

---

## Bölüm 5 — Günlük Kullanım (kısaca)

```bash
sudo bash /opt/gnc/gnc-inc/deploy/servis.sh durum     # durum tablosu
sudo bash /opt/gnc/gnc-inc/deploy/servis.sh saglik    # HTTP testleri
sudo bash /opt/gnc/gnc-inc/deploy/servis.sh loglar gnc-erp   # tek servis canlı log
sudo bash /opt/gnc/gnc-inc/deploy/guncelle.sh         # tüm projeleri güncelle (git pull + build + restart)
sudo bash /opt/gnc/gnc-inc/deploy/guncelle.sh gnc-erp # tek projeyi güncelle
sudo gnc-backup                                       # elle yedek
pm2 status                                            # süreç listesi
```

Ayrıntılı referans: [`SUNUCU-KOMUTLARI.md`](./SUNUCU-KOMUTLARI.md)

---

## Bölüm 6 — Sorun Giderme

### Derleme sırasında `Killed` / OOM hatası
```bash
free -h                      # swap var mı? (Swap: 4.0Gi yazmalı)
swapon --show
# Swap yoksa elle oluştur ve o uygulamayı yeniden derle:
sudo fallocate -l 4G /swapfile && sudo chmod 600 /swapfile
sudo mkswap /swapfile && sudo swapon /swapfile
sudo bash /opt/gnc/gnc-inc/deploy/guncelle.sh <uygulama-adı>
```

### Disk doldu (`No space left on device`)
```bash
df -h /
# 1) AWS Console → EC2 → Volumes → volume seç → Actions → Modify volume → 30GB
# 2) Sunucuda bölümü büyüt:
lsblk                                  # kök bölümü gör (ör: nvme0n1p1)
sudo growpart /dev/nvme0n1 1           # (xvda ise: sudo growpart /dev/xvda 1)
sudo resize2fs /dev/nvme0n1p1
# 3) Temizlik:
sudo apt clean && sudo journalctl --vacuum-time=3d
```

### Sitede 502 Bad Gateway
```bash
sudo bash /opt/gnc/gnc-inc/deploy/servis.sh durum   # hangi servis kırmızı?
pm2 logs gnc-erp --lines 50                          # loga bak
pm2 restart gnc-erp
```

### SSL sertifikası alınmadı (DNS geç geldi)
```bash
sudo certbot --nginx -d gncinc.online -d www.gncinc.online -d crm.gncinc.online \
  -d randevu.gncinc.online -d kaloriai.gncinc.online -d fruitstorm.gncinc.online \
  -d cubiq.gncinc.online -d petguardian.gncinc.online -d gridpop.gncinc.online \
  --redirect -n --agree-tos -m admin@gncinc.online
```

### SSH giremiyorum
- Security Group'ta 22'nin **kendi IP'ne** açık olduğunu doğrula (IP'n değişmiş olabilir → My IP'yi güncelle)
- Yedek giriş yolu: AWS Console → Instance → **Connect → EC2 Instance Connect** (tarayıcıdan SSH)

### fail2ban kendi IP'mi banladı
```bash
sudo fail2ban-client set sshd unbanip <IP'n>
```

---

## Bölüm 7 — Maliyet Özeti (tahmini, Frankfurt eu-central-1)

| Kalem | Free Tier (ilk 12 ay) | Sonrası |
|---|---|---|
| t3.micro instance (750 saat/ay) | **$0** | ~$7.5/ay |
| Public IPv4 (Elastic IP) | ~$3.6/ay | ~$3.6/ay |
| EBS 30GB gp3 | **$0** (30GB'a kadar) | ~$2.4/ay |
| **TOPLAM** | **~$3.6/ay** | **~$14/ay** |

t3.small'e geçersen: Free Tier'de instance farkı ~$0 (kredi aşımı ile),
12 aydan sonra ~$15/ay + IPv4 + EBS.

---

## Özet — 6 Komutlık Yol

```bash
# 1. AWS: instance başlat (Ubuntu 24.04, t3.micro, 24GB EBS, SG: 22/80/443)
# 2. AWS: Elastic IP al ve ilişkilendir → DNS A kayıtlarını yönlendir (@ ve www şart)
# 3. Kendi makinenden:
ssh -i gnc-key.pem ubuntu@<ELASTIC_IP>
# 4. Sunucuda:
sudo apt update && sudo apt upgrade -y
# 5. Tek komutla ANA SİTE kurulumu (t3.micro önerilen mod):
curl -fsSL https://raw.githubusercontent.com/kaancetin3141/gnc-inc/main/deploy/hazirlik.sh | sudo bash -s -- ana-site
# 6. Kontrol et:
sudo bash /opt/gnc/gnc-inc/deploy/servis.sh saglik

# İleride sunucuyu büyütürsen tüm ekosistem:
#   sudo bash /opt/gnc/gnc-inc/deploy/kurulum.sh tum
```
