# GNC Sunucu Komutları — v5.0 (PostgreSQL Edisyonu + Otomatik Komutlar)

> Bu dosya, **gnc-inc** deposunda tutulan deploy dosyalarının referans rehberidir.
> Tüm ekosistemin kaynak doğruluğu bu depodur (`deploy/`).

## Port Haritası (KESİN)

| Servis | Port | Alan Adı | Veritabanı (PostgreSQL 17) |
|---|---|---|---|
| **gnc-inc** (bu site) | **3000** | www.gncinc.online | `gnc_inc` |
| **GNC ERP & CRM** | **3001** | crm.gncinc.online | SQLite (`db/gnc-erp.db`) |
| **Randevu** | **3002** | randevu.gncinc.online + `*.{slug}` | ERP API üzerinden |
| **KaloriAI** | **3003** | kaloriai.gncinc.online | `kaloriai` |
| **Fruit Storm** | **3004** | fruitstorm.gncinc.online | `fruitstorm` |
| **Cubiq** | **3005** | cubiq.gncinc.online | `cubiq` |
| **PetGuardian** | **3006** | petguardian.gncinc.online | Firebase (client) |
| **GridPop** | **3007** | gridpop.gncinc.online | localStorage (client) |
| chat-service (ERP yardımcı) | 3012 | — | `gnc_erp` (paylaşımlı) |
| appointment-reminders | 3011 | — | `gnc_erp` |
| cron-automation | 3010 | — | `gnc_erp` |

### Veri Mimarisi Prensibi
Her sistem **kendi PostgreSQL veritabanına** sahiptir ve yalnızca kendi kullanıcısı
(`*_user`) erişebilir. Randevu, verisini ERP'nin public API'sinden okur (kendi DB'si
tasarımsal olarak yoktur). PetGuardian ve GridPop istemci taraflı depolamalıdır.

## İlk Kurulum — TAM OTOMATİK

### Sıfır bir sunucuda (tek komut — tüm ekosistem)
```bash
curl -fsSL https://raw.githubusercontent.com/kaancetin3141/gnc-inc/main/deploy/hazirlik.sh | sudo bash
```
Bu komut: git'i kurar → gnc-inc'i klonlar → `kurulum.sh`'ı çalıştırır → PostgreSQL 17,
8 servis, nginx, SSL ve yedekleme cron'u dahil HER ŞEY hazır olur.

### AWS t3.micro / düşük RAM'li sunucu — SADECE ANA SİTE
```bash
curl -fsSL https://raw.githubusercontent.com/kaancetin3141/gnc-inc/main/deploy/hazirlik.sh | sudo bash -s -- ana-site
```
Yalnızca gnc-inc (port 3000) + gnc_inc veritabanı + www SSL kurulur (~450MB RAM).
Ayrıntı: [`AWS-T3-KURULUM.md`](./AWS-T3-KURULUM.md)

### Depo elde mevcutsa
```bash
sudo bash deploy/kurulum.sh              # her şey: PG, 8 servis, nginx, SSL, yedek cron
sudo bash deploy/kurulum.sh ana-site     # sadece ana site (gnc-inc, port 3000)
```

### ana-site → tüm ekosisteme geçiş (sunucu RAM'i büyütülünce)
```bash
sudo bash deploy/kurulum.sh tum          # eksik repo/DB/nginx/SSL'i tamamlar, veriler korunur
```

## Otomatik Operasyon Komutları (v5.0)

```bash
sudo bash deploy/servis.sh durum          # renkli durum tablosu (8 servis, port, uptime)
sudo bash deploy/servis.sh baslat         # tümünü başlat
sudo bash deploy/servis.sh durdur         # tümünü durdur
sudo bash deploy/servis.sh yeniden         # tümünü yeniden başlat
sudo bash deploy/servis.sh loglar          # tümünün son logları
sudo bash deploy/servis.sh loglar gnc-erp  # tek servisin canlı logu
sudo bash deploy/servis.sh saglik         # HTTP testi + yanıt süresi (ms)

sudo bash deploy/guncelle.sh              # tüm ekosistem: git pull + build + restart
sudo bash deploy/guncelle.sh gnc-erp      # tek servisi güncelle
```

## Sürekli Otomasyon (kurulumla birlikte gelir)

**Yayınlamak için sunucuda hiçbir şey yapmayın** — bilgisayarınızda
`git push origin main` yazın; sunucu en geç 10 dakika içinde yeni sürümü
derleyip yayına alır. Ayrıntılar: [`YAYINLA.md`](./YAYINLA.md)

| Komut | Cron | Ne yapar | Günlük |
|---|---|---|---|
| `sudo /usr/local/bin/gnc-oto-guncelle` | */10 dk | git push'ları çeker, sırayla derler, güvenli yayına alır (derleme patlarsa ESKİ sürümde kalır — otomatik rollback) | `/var/log/gnc/oto-guncelle.log` |
| `sudo /usr/local/bin/gnc-bekci` | */5 dk | Düşen servisi kurtarır, PostgreSQL'i izler, disk/RAM kontrol eder (dağıtım sırasında karışmaz) | `/var/log/gnc/bekci.log` |
| `/usr/local/bin/gnc-backup` | Gün 03:30 | Veritabanı yedekleri (14 gün) | `/var/log/gnc-backup.log` |

```bash
# Otomasyon günlüklerini izleme
tail -f /var/log/gnc/oto-guncelle.log    # otomatik dağıtım
tail -f /var/log/gnc/bekci.log           # otomatik kurtarma
sudo crontab -l                          # kayıtlı cron'ları gör

# Otomasyonu beklemeden hemen çalıştırma
sudo /usr/local/bin/gnc-oto-guncelle     # push'tan sonra hemen yayına al
sudo /usr/local/bin/gnc-bekci            # sağlığı hemen kontrol et
```

## Repoları Private Yapma ve Versiyon Takibi

Repolar private olursa sunucudaki `git pull`/`clone`/`fetch` (kurulum, guncelle,
oto-guncelle) **401 ile kırılır**. Çözüm: root gitconfig'e `insteadOf` URL rewrite
kuralı — depolarda ve scriptlerde hiçbir değişiklik gerekmez.

**Sıra önemli:**
1. GitHub'da Fine-grained PAT üret: *Settings → Developer settings → Fine-grained
   tokens* → Repository access: **Only select repositories** → 8 GNC deposu →
   Permissions → Contents: **Read-only** → 90 gün geçerlilik
2. Repolar hâlâ PUBLIC iken (token API ile sınanır — public'de fetch testi token'ı
   doğrulayamaz, çünkü git önce anonim dener):
   ```bash
   sudo GNC_GIT_TOKEN=github_pat_XXXX bash /opt/gnc/gnc-inc/deploy/repo-private-gecis.sh
   # Beklenen: "Token geçerli" + 8/8 "erişilebilir" + rewrite kuralı yazıldı
   ```
3. GitHub'da 8 repoyu private yap: *Settings → Danger Zone → Change visibility*
4. Private'a geçtikten sonra gerçek doğrulama (fetch bu kez token'la zorunlu):
   ```bash
   sudo GNC_GIT_TOKEN=github_pat_XXXX bash /opt/gnc/gnc-inc/deploy/repo-private-gecis.sh --dogrula
   # Beklenen: fetch 8/8 başarılı (kurulu depo sayısı kadar)
   ```

**Notlar:** Token `/root/.gitconfig` içinde yaşar (root dışı erişemez), `git remote -v`
temiz kalır. Token'ı değiştirmek için yenisiyle script'i tekrar çalıştırın (rotasyon
güvenli — eski kural otomatik silinir). Rewrite'ı kaldırmak: `--temizle` (repolar
private ise pull çalışmaz!).

**Versiyon takibi (GitHub'da ücretsiz):**
```bash
# Bilgisayarınızda: sürüm etiketi (tag) atayın
git tag -a v1.0.0 -m "GNC ERP — ilk stabil sürüm"
git push origin v1.0.0
# GitHub → repo → Releases → "Draft a new release" → tag seçin + değişiklik notu
# İki sürüm arasındaki farkı gör: repo → Compare → v1.0.0...v1.1.0
```
Alternatif platformlar: GitLab/Bitbucket/Codeberg (ücretsiz private repo) — ancak
deploy zinciri GitHub token'ıyla kurulduğu için GitHub'da kalmak en az sürtünmeli.
AWS CodeCommit yeni müşterilere kapalı; self-hosted Gitea 909MB RAM'de önerilmez.

## Günlük Operasyon

```bash
# Süreç yönetimi (pm2)
pm2 status
pm2 logs gnc-erp --lines 100
pm2 restart gnc-erp
pm2 restart all

# nginx
sudo nginx -t && sudo systemctl reload nginx

# Sertifika yenileme (otomatik: certbot timer)
sudo certbot renew --dry-run

# Yedekler
sudo gnc-backup                  # elle tetikle
ls /var/backups/gnc/$(date +%F)/
```

## Veritabanı İşlemleri

```bash
sudo -u postgres psql gnc_erp         # interaktif konsol
sudo -u postgres pg_dump gnc_erp | gzip > yedek.sql.gz

# Şema güncelleme (kod değişikliğinden sonra)
cd /opt/gnc/gnc-erp && bunx prisma db push --accept-data-loss
cd /opt/gnc/kaloriai && bunx prisma db push --accept-data-loss
cd /opt/gnc/fruitstorm && bunx prisma db push --accept-data-loss
cd /opt/gnc/cubiq && bun run db:push
cd /opt/gnc/gnc-inc && bun run db:push
```

## Bir Uygulamayı Güncelleme

**Otomatik:** `sudo bash deploy/guncelle.sh <uygulama>`

**Manuel:**
```bash
cd /opt/gnc/<uygulama>
git pull
bun install
bunx prisma db push --accept-data-loss   # şema değiştiyse
bunx next build                          # Next.js uygulamaları için
pm2 restart <uygulama-adı>
```

## Yeni Proje Şablonu

`deploy/yeni-proje.sh` artık gnc-inc deposunda yaşar. Yeni bir Next.js/statik oyun
eklemek için port ayrımını bu tabloya göre yapın ve `deploy/nginx/` altına yeni bir
server bloğu ekleyin.

## Sorun Giderme

| Belirti | Çözüm |
|---|---|
| `:300x` 502 | `pm2 logs <ad>`; süreç düştüyse `pm2 restart <ad>` |
| RAM baskısı (4GB VPS) | `pm2 restart` en büyük süreç; swap'ı kontrol et: `free -m` |
| ERP seed hatası | DB doluysa `x-seed-secret` gerekir (güvenlik) — `/api/seed` kaynak kodduna bakın |
| randevu 502 | ERP ayakta mı? `curl 127.0.0.1:3001/api/public/providers` |
| Flutter statikleri 404 | `flutter build web --release` çalıştırılmış mı? `deploy/kurulum.sh` yeniden |
