#!/bin/bash
# ============================================================================
# GNC — NGINX DÜZELTME (tek atımlık): crm.gncinc.online artık ERP'i göstersin
# ----------------------------------------------------------------------------
# SORUM NEYDİ?
#   Servisler DOĞRU portlarda (ERP :3001'de kanıtlı — /api/seed çalıştı, tüm
#   portlar 200 döndü). Ama https://crm.gncinc.online hâlâ randevu sitesini
#   gösteriyordu. Sebep: sunucuda eski, elle yapılmış bir nginx dosyası
#   (/etc/nginx/sites-enabled/gnc) duruyor; crm/randevu/... için SSL'li (443)
#   server blokları HALÂ o eski dosyada. certbot --expand SSL'i o bloklara
#   kurduğu için tarayıcının HTTPS istekleri eski dosyanın yanlış port
#   yönlendirmesine düşüyor. kurulum.sh'ın "blok temizleme" adımı o dosyanın
#   bloklarını yakalayamamış.
#
# NE YAPAR?
#   [1] Mevcut durumu listeler (hangi dosya hangi alan adını bildiriyor)
#   [2] Repo conf'unu TEK YETKİLİ olarak kurar: 000-gncinc.online.conf
#       (crm→3001 ERP · randevu→3002 · kaloriai→3003 · fruitstorm→3004 ·
#        cubiq→3005 · petguardian→3006 · gridpop→3007 · ana site→3000)
#   [3] Bizim 10 alan adımızı bildiren TÜM yabancı dosyaları yedeğe taşır —
#       nginx artık routing'i TEK dosyadan yapar, eski dosyalar karışamaz
#   [4] Mevcut (10'lu, genişletilmiş) sertifikayı yeni bloklara kurar:
#       certbot install --nginx --cert-name <en kapsamlı sertifika>
#   [5] KANIT üretir: her portun ve her alan adının sayfa başlığı (title)
#       üzerinden kimliği — crm'de "GNC CRM", randevu'da "GNC Randevu" görünür
#
# KULLANIM:
#   cd /opt/gnc && sudo git pull && sudo bash deploy/nginx-duzelt.sh
#
# GERİ ALMA (gerekirse):
#   Yedekler /etc/nginx/gnc-nginx-yedek-<zaman>/ klasöründedir:
#     sudo cp /etc/nginx/gnc-nginx-yedek-<zaman>/* /etc/nginx/sites-enabled/
#     sudo nginx -t && sudo systemctl reload nginx
# ============================================================================
set -uo pipefail

DOMAIN="gncinc.online"
DOMAINS=("$DOMAIN" "www.$DOMAIN" "crm.$DOMAIN" "randevu.$DOMAIN" "kaloriai.$DOMAIN" \
         "fruitstorm.$DOMAIN" "meyvepatlat.$DOMAIN" "cubiq.$DOMAIN" \
         "petguardian.$DOMAIN" "gridpop.$DOMAIN")

info()  { echo -e "\033[+]\033 $*"; }
warn()  { echo -e "\033[!]\033 $*"; }
err()   { echo -e "\033[x]\033 $*" >&2; }

[[ $EUID -eq 0 ]] || { err "Root olarak çalıştırın: sudo bash deploy/nginx-duzelt.sh"; exit 1; }
DEPLOY_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -f "$DEPLOY_DIR/nginx/gncinc.online.conf" ]] || { err "$DEPLOY_DIR/nginx/gncinc.online.conf bulunamadı — repo kökünden çalıştırın"; exit 1; }

TS="$(date +%Y%m%d-%H%M%S)"
BACKUP_DIR="/etc/nginx/gnc-nginx-yedek-$TS"
V="/tmp/gnc-duzelt-$$"
trap 'rm -f "$V" "$V.err" 2>/dev/null' EXIT

# ----------------------------------------------------------------------------
info "[1/6] MEVCUT DURUM — sites-enabled içeriği:"
ls -la /etc/nginx/sites-enabled/ | sed 's/^/    /'
echo "    conf.d:"; ls /etc/nginx/conf.d/*.conf 2>/dev/null | sed 's/^/      /' || echo "      (boş)"
echo "    Bizim alan adlarımızı bildiren dosyalar:"
found_old=0
for f in /etc/nginx/sites-enabled/* /etc/nginx/conf.d/*.conf; do
  [[ -f "$f" ]] || continue
  for d in "${DOMAINS[@]}"; do
    if grep -qE "server_name[^;]*[[:space:]]${d//./\\.}([ ;]|$)" "$f" 2>/dev/null; then
      echo "      * $f   ('$d' bildiriyor)"
      found_old=1
      break
    fi
  done
done
[[ $found_old -eq 0 ]] && echo "      (bizim alan adlarımızı bildiren yabancı dosya yok)"

# ----------------------------------------------------------------------------
info "[2/6] Repo conf kuruluyor — tek yetkili: 000-gncinc.online.conf"
cp "$DEPLOY_DIR/nginx/gncinc.online.conf" /etc/nginx/sites-available/000-gncinc.online.conf
ln -sfn /etc/nginx/sites-available/000-gncinc.online.conf /etc/nginx/sites-enabled/000-gncinc.online.conf
rm -f /etc/nginx/sites-enabled/default
echo "    crm→3001(ERP) randevu→3002 kaloriai→3003 fruitstorm→3004 cubiq→3005 petguardian→3006 gridpop→3007 ana→3000"

# ----------------------------------------------------------------------------
info "[3/6] Yabancı dosyalar (alan adı çakışanlar) yedeğe taşınıyor…"
SWEPT=()
for f in /etc/nginx/sites-enabled/* /etc/nginx/conf.d/*.conf; do
  [[ -f "$f" ]] || continue
  [[ "$(basename "$f")" == "000-gncinc.online.conf" ]] && continue
  hit=""
  for d in "${DOMAINS[@]}"; do
    grep -qE "server_name[^;]*[[:space:]]${d//./\\.}([ ;]|$)" "$f" 2>/dev/null && { hit="$d"; break; }
  done
  [[ -z "$hit" ]] && continue
  mkdir -p "$BACKUP_DIR"
  echo "    TAŞINIYOR: $f  →  $BACKUP_DIR/   (neden: '$hit' bildiriyor)"
  if mv "$f" "$BACKUP_DIR/"; then SWEPT+=("$f"); else warn "taşınamadı, atlanıyor: $f"; fi
done
if [[ ${#SWEPT[@]} -eq 0 ]]; then
  echo "    (taşınacak yabancı dosya yok — zaten temiz)"
else
  echo "    Yedek klasörü: $BACKUP_DIR/"
fi

if ! nginx -t 2>"$V.err"; then
  err "nginx -t HATA — yedekler geri yükleniyor:"; sed 's/^/    /' "$V.err"
  for f in "${SWEPT[@]:-}"; do
    [[ -n "$f" && -f "$BACKUP_DIR/$(basename "$f")" ]] && mv "$BACKUP_DIR/$(basename "$f")" "$f"
  done
  if nginx -t 2>/dev/null; then systemctl reload nginx; fi
  err "DÜZELTME GERİ ALINDI — bu çıktıyı paylaşın."
  exit 1
fi
systemctl reload nginx
echo "    ✓ nginx yeniden yüklendi — routing artık tek dosyadan"

# ----------------------------------------------------------------------------
info "[4/6] SSL yeni bloklara kuruluyor (certbot install)…"
# crm'i kapsayan EN KAPSAMLI sertifikayı seç (beklenen: 10 alan adlı set)
CERT_NAME="$(certbot certificates 2>/dev/null | awk -v dom="crm.$DOMAIN" '
  /Certificate Name:/ { name = $3 }
  /Domains:/ { n = NF - 1; has = 0; for (i = 2; i <= NF; i++) if ($i == dom) has = 1
               if (has && n > best) { best = n; bestname = name } }
  END { print bestname }')"
if [[ -n "$CERT_NAME" ]]; then
  echo "    Seçilen sertifika: $CERT_NAME"
  if certbot install --nginx --cert-name "$CERT_NAME" -n --redirect; then
    echo "    ✓ SSL blokları kuruldu"
  else
    warn "--cert-name denemesi başarısız — alan adı bazlı deneniyor…"
    ok=0
    for d in "${DOMAINS[@]}"; do
      certbot install --nginx -d "$d" -n --redirect >/dev/null 2>&1 && ok=1
    done
    if [[ $ok -eq 1 ]]; then echo "    ✓ SSL alan adı bazlı kuruldu"
    else warn "SSL kurulamadı (HTTP çalışıyor). Elle: sudo certbot install --nginx --cert-name $CERT_NAME"; fi
  fi
else
  warn "crm'i kapsayan sertifika bulunamadı. Elle çalıştırın:"
  echo "       sudo certbot --nginx --expand ${DOMAINS[@]/#/-d } --redirect -n"
fi
nginx -t >/dev/null 2>&1 && systemctl reload nginx

# ----------------------------------------------------------------------------
info "[5/6] KANIT — hangi uygulama hangi portta (beklenen: 3000=ana, 3001=ERP, 3002=randevu, …)"
for p in 3000 3001 3002 3003 3004 3005 3006 3007; do
  curl -sL -m 8 "http://127.0.0.1:$p/" -o "$V" 2>/dev/null
  t="$(grep -oP '<title[^>]*>\K[^<]{1,70}' "$V" 2>/dev/null | head -1)"
  printf '    :%s  %s\n' "$p" "${t:-<başlık alınamadı>}"
done

# ----------------------------------------------------------------------------
info "[6/6] KANIT — alan adları (nginx üzerinden SNI ile — tarayıcının gördüğü şey):"
for d in "${DOMAINS[@]}"; do
  code="$(curl -skL --resolve "$d:443:127.0.0.1" -o "$V" -w '%{http_code}' -m 12 "https://$d/" 2>/dev/null)"
  t="$(grep -oP '<title[^>]*>\K[^<]{1,70}' "$V" 2>/dev/null | head -1)"
  mark=""
  if [[ "$d" == "crm.$DOMAIN" ]]; then
    if [[ "$t" == *"GNC CRM"* ]]; then mark="   << ✓✓✓ ERP GÖRÜNTÜLENİYOR — SORUN ÇÖZÜLDÜ"
    elif [[ "$t" == *"GNC Randevu"* || "$t" == *Randevu* ]]; then mark="   << ✗ HÂLÂ RANDEVU — bu çıktıyı paylaşın"
    fi
  fi
  printf '    %-24s %s  %s%s\n' "$d" "$code" "${t:-(301/200 normal — başlık yok)}" "$mark"
done

echo
info "BİTTİ — özet:"
echo "    * crm.$DOMAIN → 127.0.0.1:3001 (GNC ERP)  ·  randevu.$DOMAIN → :3002"
echo "    * Eski nginx dosyalarının yedeği: $BACKUP_DIR/"
echo "    * ERP girişi: admin@gnccrm.app / 314159 — demo kullanıcılar: 1234"
echo
echo "    TARAYICI TESTİ: gizli pencerede (Ctrl+Shift+N) https://crm.$DOMAIN/ açın."
echo "    Eski sayfa tarayıcı önbelleğinden geliyor olabilir — normal pencerede Ctrl+F5."
echo "    (Öneri) Kullanılmayan eski sertifikaların yenileme uyarılarını susturmak için:"
echo "       sudo certbot certificates   # eski parça sertifikaları görün; gerekirse:"
echo "       sudo certbot delete --cert-name <eski-sertifika-adı> -n"
