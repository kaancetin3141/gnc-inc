# Yayınlama Rehberi — GNC Ekosistemi

> **Özet: Yayınlamak için sunucuda hiçbir şey yapmayın.** Bilgisayarınızda sadece:
> ```bash
> git push origin main
> ```
> Sunucu en geç **10 dakika** içinde yeni sürümü derleyip yayına alır.

---

## İlk kurulum (bir kez)

AWS EC2 (Ubuntu LTS) sunucunuzu açtıktan sonra:

```bash
ssh -i gnc-key.pem ubuntu@<SUNUCU-IP>
curl -fsSL https://raw.githubusercontent.com/kaancetin3141/gnc-inc/main/deploy/hazirlik.sh | sudo bash
```

Kurulum biter bitmez aşağıdaki otomasyonların TÜMÜ çalışır durumda olur.
Ayrıntılı adımlar (Security Group, Elastic IP, DNS): [`AWS-T3-KURULUM.md`](AWS-T3-KURULUM.md)

---

## Sunucumda ZATEN eski site/uygulamalar çalışıyor (mevcut sunucuya kurulum)

Sunucunuzda önceden kurulmuş bir site veya uygulamalar varsa **ana-site modu**
kullanın — mevcut alt alan adı uygulamalarınıza DOKUNMAZ:

```bash
curl -fsSL https://raw.githubusercontent.com/kaancetin3141/gnc-inc/main/deploy/hazirlik.sh | sudo bash -s -- ana-site
```

Ne olur, ne olmaz:

| | Durum |
|---|---|
| **gncinc.online (ana sayfa)** | Eski site durdurulur, YENİ kurumsal portföy sitesi devreye girer (port 3000 devralınır) |
| **petguardian. / gridpop.** | Yeni mobil ürün vitrinleri canlanır (:3006 / :3007) |
| **crm. / randevu. / kaloriai. / fruitstorm. / cubiq.** | **Hiçbir şey değişmez** — kendi kurulumunuz aynen çalışır |
| nginx | Eski conf'unuzdaki kök alan adı blokları otomatik temizlenir (yedek: `*.gnc-yedek`), alt alan adı blokları korunur |

- Kurulum yeniden çalıştırılabilir (idempotent): veritabanı parolaları `.env`'den
  okunur, sıfırlanmaz.
- Eski süreç ister root pm2'de, isterseniz `ubuntu` kullanıcısının pm2'sinde,
  ister systemd'de olsun — doğru şekilde durdurulup silinir (log'a yazılır).
- Sonradan tüm ekosistemi GNC'den yönetmek isterseniz: `sudo bash /opt/gnc/gnc-inc/deploy/kurulum.sh tum`

---

## Yayın akışı

```
Bilgisayarınız                        AWS Sunucusu
─────────────                         ────────────────────────────────────
git push origin main   ──────────►    oto-guncelle (10 dk'da bir tur)
                                        ├─ git fetch: yeni commit var mı?
                                        ├─ varsa: pull + derle (sırayla)
                                        ├─ derleme patlarsa: ESKİ sürümde
                                        │  kal (otomatik rollback)
                                        └─ sadece etkilenen servisler
                                           yeniden başlar + sağlık kontrolü
```

- **Kesinti yok:** derleme başarısız olursa eski sürüm yayında kalır.
- **Sadece etkilenen servis:** gnc-inc push'larsanız sadece gnc-inc (+3006/3007
  mini-landing'leri) yeniden başlar; ERP push'larsanız sadece ERP.
- **Düşük RAM koruması:** boş RAM <600MB ise derleme sonraki tura ertelenir
  (t3.micro dostu).

---

## Otomatikleşen her şey

| Otomasyon | Sıklık | Ne yapar | Günlük |
|---|---|---|---|
| **Otomatik dağıtım** (`gnc-oto-guncelle`) | 10 dk | git push'ları çeker, derler, yayına alır | `/var/log/gnc/oto-guncelle.log` |
| **Sürekli bekçi** (`gnc-bekci`) | 5 dk | Düşen servisi yeniden başlatır, PostgreSQL'i kurtarır, disk/RAM izler | `/var/log/gnc/bekci.log` |
| **Yedekleme** (`gnc-backup`) | Gün 03:30 | `gnc_inc` veritabanı yedeği (14 gün saklanır) | `/var/log/gnc-backup.log` |
| **SSL yenileme** (certbot timer) | Otomatik | Let's Encrypt sertifikaları yenilenir | `certbot renew --dry-run` |
| **Sunucu açılışı** (pm2 systemd) | Her boot | Tüm servisler kendiliğinden ayağa kalkar (`pm2 resurrect`) | `pm2 status` |
| **Bellek koruması** (pm2) | Her an | Süreç şişerse otomatik yeniden başlatılır | `pm2 status` |

## Bekçi ne yapar?

1. **Servis sağlığı:** her servisin sağlık ucunu yoklar (5 dk'da bir).
   Düşmüşse `pm2 restart` → doğrular → hâlâ düşükse **CRITICAL** yazar.
   Döngü koruması: 1 saatte 3 başarısız denemeden sonra sadece loglar
   (restart döngüsüne girmez).
2. **PostgreSQL:** yanıt vermezse `systemctl restart postgresql`.
3. **Disk:** %85'te uyarır; %95'te logları budar (journalctl + büyük .log'lar).
4. **RAM:** boş bellek <100MB ise rapor yazar.
5. **Dağıtım sırasında karışmaz:** `oto-guncelle` çalışırken bekçi turu atlar.

---

## Günlük komutlar

```bash
# Otomatik dağıtımı BEKLEMEDEN hemen çalıştır
sudo /usr/local/bin/gnc-oto-guncelle

# Bekçiyi elle çalıştır
sudo /usr/local/bin/gnc-bekci

# Otomasyon günlüklerini izle
tail -f /var/log/gnc/oto-guncelle.log
tail -f /var/log/gnc/bekci.log

# Genel durum tablosu (portlar + pm2 + bellek)
sudo bash /opt/gnc/gnc-inc/deploy/servis.sh durum

# Tüm otomasyon cron'larını gör
sudo crontab -l
```

Tüm komut referansı: [`SUNUCU-KOMUTLARI.md`](SUNUCU-KOMUTLARI.md)

---

## Önemli kurallar

1. **Sunucuda elle dosya düzenlemeyin.** Otomatik dağıtım Git'ten gelir;
   elle değişiklikler `git reset --hard` ile kaybolur.
   (`.env` dosyaları hariç — onlar her zaman korunur.)
2. **Yayın her zaman `main` dalından olur.** Yarım işi `main`'e push etmeyin;
   önce dal açıp (`git checkout -b ozellik-x`), bitince birleştirin.
3. **Otomatik rollback garantisi:** derleme patlarsa eski sürüm yayında kalır,
   hata `/var/log/gnc/build.log` içindedir.
4. **Kalıcı sorun:** bekçi 3 denemeden sonra `CRITICAL` yazarsa elle bakın:
   `pm2 logs <servis> --lines 100`.

## Sorun giderme

| Belirti | Bakılacak yer | Çözüm |
|---|---|---|
| Push'tan 12+ dk sonra hâlâ eski sürüm | `tail -50 /var/log/gnc/oto-guncelle.log` | `sudo /usr/local/bin/gnc-oto-guncelle` |
| Derleme hatası | `tail -80 /var/log/gnc/build.log` | Hatayı düzeltüp push'layın (eski sürüm yayında) |
| Servis sürekli düşüyor | `tail -50 /var/log/gnc/bekci.log` | `pm2 logs <servis> --lines 100` |
| Disk doldu uyarısı | `df -h /` | `/opt/gnc` ve `/var/backups/gnc` boyutuna bakın |
| Bekci hiç çalışmıyor | `sudo crontab -l` | İki `gnc-*` satırı yoksa kurulumu yeniden çalıştırın |
