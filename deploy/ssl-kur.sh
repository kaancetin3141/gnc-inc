#!/usr/bin/env bash
# ============================================================
# deploy/ssl-kur.sh — 9 alan adı için HTTPS'i tek komutta kurar
# ------------------------------------------------------------
# Neden var: `certbot --nginx` (installer modu) mevcut sertifikayı
# "değişmedi" sayıp 443 bloklarını eklemeyi atlayabiliyor. Sonuç:
# 9 alan adından yalnızca 4'ü HTTPS'te tanımlı kalıyor, kalanı
# `*.gncinc.online` wildcard'ına düşüp randevu'ya yönleniyor (404).
#
# Bu script iki işi ayırır:
#   1) certbot SADECE sertifikayı alır/genişletir (certonly)
#   2) nginx blokları repodaki gncinc.online.ssl.conf'tan yazılır
#
# Kullanım:
#   sudo bash deploy/ssl-kur.sh            # kur
#   sudo bash deploy/ssl-kur.sh --kontrol  # sadece mevcut durumu yazdır
# ============================================================
set -uo pipefail

DOMAIN="${DOMAIN:-gncinc.online}"
EMAIL="${EMAIL:-admin@$DOMAIN}"
DEPLOY_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SSL_CONF_SRC="$DEPLOY_DIR/nginx/gncinc.online.ssl.conf"
NGINX_CONF=/etc/nginx/sites-available/000-gncinc.online.conf
NGINX_LINK=/etc/nginx/sites-enabled/000-gncinc.online.conf
LE=/etc/letsencrypt
KONTROL=0
[[ "${1:-}" == "--kontrol" ]] && KONTROL=1

info() { printf '\033[36m[+] %s\033[0m\n' "$*"; }
ok()   { printf '\033[32m[+] %s\033[0m\n' "$*"; }
warn() { printf '\033[33m[!] %s\033[0m\n' "$*"; }
err()  { printf '\033[31m[x] %s\033[0m\n' "$*" >&2; }

SUB=(www crm randevu kaloriai fruitstorm cubiq petguardian gridpop)
DOMAINS=("$DOMAIN")
for s in "${SUB[@]}"; do DOMAINS+=("$s.$DOMAIN"); done

resolve() {
  if command -v dig >/dev/null 2>&1; then
    dig +short "$1" A | grep -E '^[0-9.]+$' | tail -1
  else
    getent ahostsv4 "$1" 2>/dev/null | awk 'NR==1{print $1}'
  fi
}

# ---------- mevcut durum ----------
durum() {
  echo
  info "nginx durumu"
  printf '    servis     : %s\n' "$(systemctl is-active nginx 2>/dev/null || true)"
  printf '    conf       : %s\n' "$([[ -f $NGINX_CONF ]] && echo var || echo YOK)"
  printf '    443 blok   : %s adet\n' "$(nginx -T 2>/dev/null | grep -c 'listen 443')"
  echo
  info "sertifikalar"
  certbot certificates 2>/dev/null | grep -E 'Certificate Name|Domains|Expiry' | sed 's/^/    /' || warn "certbot yok"
  echo
  info "DNS (sunucudan görünen)"
  local ip
  ip=$(curl -s -m 5 https://checkip.amazonaws.com 2>/dev/null | tr -d '\r\n')
  printf '    bu sunucu  : %s\n' "${ip:-bilinmiyor}"
  for h in "${DOMAINS[@]}"; do
    printf '    %-32s -> %s\n' "$h" "$(resolve "$h" || echo '-')"
  done
  echo
  info "HTTPS yanıtları (localhost, DNS'i atlayarak)"
  for h in "${DOMAINS[@]}"; do
    printf '    %-32s -> %s\n' "$h" \
      "$(curl -s -o /dev/null -m 10 -w '%{http_code}' --resolve "$h:443:127.0.0.1" "https://$h/" 2>/dev/null || echo '000')"
  done
  echo
}

if [[ $KONTROL -eq 1 ]]; then
  durum
  exit 0
fi

# ---------- kurulum ----------
[[ $EUID -eq 0 ]] || { err "root gerekli:  sudo bash $0"; exit 1; }
[[ -f $SSL_CONF_SRC ]] || { err "bulunamadı: $SSL_CONF_SRC"; exit 1; }
command -v certbot >/dev/null 2>&1 || {
  info "certbot kuruluyor"
  apt-get install -y certbot python3-certbot-nginx >/dev/null || { err "certbot kurulamadı"; exit 1; }
}

# 1) nginx ayakta olmalı — certbot nginx eklentisi çalışan nginx ister
if ! systemctl is-active --quiet nginx; then
  info "nginx kapalıydı — başlatılıyor"
  systemctl enable nginx >/dev/null 2>&1 || true
  systemctl start nginx || { err "nginx başlatılamadı — 'journalctl -u nginx -n 30' ile bak"; exit 1; }
fi
nginx -t 2>/dev/null || { err "nginx config zaten hatalı — önce 'nginx -t' çıktısını düzelt"; exit 1; }

# 2) kök alan adını kapsayan mevcut sertifikayı bul (yoksa ad = kök alan adı)
CERT_NAME=""
if [[ -d $LE/live ]]; then
  for d in "$LE"/live/*/; do
    [[ -f "$d/cert.pem" ]] || continue
    if openssl x509 -in "$d/cert.pem" -noout -ext subjectAltName 2>/dev/null | grep -qE "DNS:$DOMAIN(,|[[:space:]]|$)"; then
      CERT_NAME="$(basename "$d")"
      break
    fi
  done
fi
[[ -n $CERT_NAME ]] || CERT_NAME="$DOMAIN"
info "sertifika adı: $CERT_NAME"

# 3) sertifikayı 9 alan adını kapsayacak şekilde al / genişlet
DARGS=()
for h in "${DOMAINS[@]}"; do DARGS+=(-d "$h"); done
info "certbot: ${#DOMAINS[@]} alan adı için sertifika isteniyor (DNS doğrulanıyor, 1-2 dk)"
if ! certbot certonly --nginx --cert-name "$CERT_NAME" --expand --no-eff-email \
      "${DARGS[@]}" --agree-tos -n -m "$EMAIL"; then
  err "certbot başarısız."
  err "DNS bu sunucuyu göstermiyor olabilir. Karşılaştır:"
  printf '    sunucu public IP : %s\n' "$(curl -s -m 5 https://checkip.amazonaws.com 2>/dev/null | tr -d '\r\n')"
  for h in "${DOMAINS[@]}"; do printf '    %-32s -> %s\n' "$h" "$(resolve "$h" || echo '-')"; done
  exit 1
fi
ok "sertifika hazır: $LE/live/$CERT_NAME/"

# 4) nginx bloklarını repodaki deterministik conf'tan yaz
TMP="$(mktemp)"
sed "s#/etc/letsencrypt/live/gncinc\.online/#$LE/live/$CERT_NAME/#g" "$SSL_CONF_SRC" > "$TMP"
if [[ ! -f $LE/options-ssl-nginx.conf ]]; then
  warn "options-ssl-nginx.conf yok — include satırları kaldırılıyor"
  sed -i '/include \/etc\/letsencrypt\/options-ssl-nginx\.conf;/d' "$TMP"
fi
if [[ ! -f $LE/ssl-dhparams.pem ]]; then
  warn "ssl-dhparams.pem yok — satırlar kaldırılıyor"
  sed -i '/ssl_dhparam/d' "$TMP"
fi

STAMP="$(date +%Y%m%d-%H%M%S)"
[[ -f $NGINX_CONF ]] && cp -a "$NGINX_CONF" "$NGINX_CONF.bak-$STAMP"
install -m 644 "$TMP" "$NGINX_CONF"
rm -f "$TMP"
ln -sf "$NGINX_CONF" "$NGINX_LINK"

if ! nginx -t; then
  err "nginx -t HATALI — eski config geri yükleniyor"
  [[ -f $NGINX_CONF.bak-$STAMP ]] && cp -a "$NGINX_CONF.bak-$STAMP" "$NGINX_CONF"
  exit 1
fi
systemctl reload nginx
ok "nginx yeniden yüklendi"

# 5) doğrulama
echo
info "doğrulama"
FAIL=0
for h in "${DOMAINS[@]}"; do
  code=$(curl -s -o /dev/null -m 15 -w '%{http_code}' --resolve "$h:443:127.0.0.1" "https://$h/" 2>/dev/null || echo 000)
  case "$code" in
    200|301|302|307|308) printf '    \033[32m✓\033[0m %-32s %s\n' "$h" "$code" ;;
    *)                   printf '    \033[31m✗\033[0m %-32s %s\n' "$h" "$code"; FAIL=$((FAIL+1)) ;;
  esac
done

echo
printf '    443 blok sayısı : %s (beklenen: 9)\n' "$(nginx -T 2>/dev/null | grep -c 'listen 443')"

if [[ $FAIL -eq 0 ]]; then
  ok "tamam — 9 alan adının hepsi HTTPS'te cevap veriyor"
else
  warn "$FAIL alan adı beklenen kodu vermedi — 'sudo tail -50 /var/log/nginx/error.log'"
  exit 2
fi
