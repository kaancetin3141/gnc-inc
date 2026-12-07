#!/usr/bin/env bash
# ============================================================
# deploy/adminer-kur.sh — tarayıcıdan veritabanı yönetim paneli
# ------------------------------------------------------------
# Adminer tek dosyalık DB yönetim aracı: PostgreSQL + SQLite + MySQL...
#
# Adres    : https://db.gncinc.online
# Güvenlik : HTTPS + HTTP Basic Auth; servis sadece 127.0.0.1:8081 dinler.
#
# ÖNEMLİ — bu sürüm iki hatayı düzeltir:
#  1) `certbot --nginx` wildcard sunucu bloğu varken sertifikayı YANLIŞ bloğa
#     yazıyordu (db sertifikası randevu/*.gncinc.online bloğuna gitti ve
#     randevu'nun TLS'ini bozdu). Artık sertifika `certonly` ile alınır,
#     nginx blokları bu script tarafından yazılır.
#  2) db.gncinc.online için 443 bloğu hiç oluşmuyordu → istek wildcard'a
#     düşüp randevu'nun 404 sayfası dönüyordu.
#
# Kullanım:
#   cd /opt/gnc/gnc-inc
#   sudo bash deploy/adminer-kur.sh
#   sudo GNC_DB_PASS=mevcut-parola bash deploy/adminer-kur.sh   # parolayı koru
#   sudo GNC_DB_IP=92.44.147.49 bash deploy/adminer-kur.sh       # IP kısıtı
#
# Kaldırma:
#   sudo systemctl disable --now adminer
#   sudo rm -f /etc/nginx/sites-enabled/000-db.conf /etc/nginx/sites-available/000-db.conf
#   sudo nginx -t && sudo systemctl reload nginx
# ============================================================
set -uo pipefail

DOMAIN="db.gncinc.online"
PORT=8081
DIR=/opt/adminer
USER_NAME="gnc"
PASS="${GNC_DB_PASS:-$(openssl rand -hex 8)}"
ALLOW_IP="${GNC_DB_IP:-}"
NGINX_CONF=/etc/nginx/sites-available/000-db.conf
MAIN_CONF=/etc/nginx/sites-available/000-gncinc.online.conf
HTPASSWD=/etc/nginx/.htpasswd-gnc-db
LE=/etc/letsencrypt
DB_CERT="$LE/live/$DOMAIN"

info() { printf '\033[36m[+] %s\033[0m\n' "$*"; }
ok()   { printf '\033[32m[+] %s\033[0m\n' "$*"; }
warn() { printf '\033[33m[!] %s\033[0m\n' "$*"; }
err()  { printf '\033[31m[x] %s\033[0m\n' "$*" >&2; }

[[ $EUID -eq 0 ]] || { err "root gerekli: sudo bash $0"; exit 1; }

# ------------------------------------------------------------
# 0) ONARIM: wildcard bloğuna yazılmış db sertifikasını geri al
# ------------------------------------------------------------
ana_sertifika() {
  # gncinc.online'ı kapsayan, en çok alan adı olan sertifikayı seç
  local best="" best_n=0 d n
  for d in "$LE"/live/*/; do
    [[ -f "$d/cert.pem" ]] || continue
    openssl x509 -in "$d/cert.pem" -noout -ext subjectAltName 2>/dev/null \
      | grep -q "DNS:gncinc.online" || continue
    n=$(openssl x509 -in "$d/cert.pem" -noout -ext subjectAltName 2>/dev/null | grep -o 'DNS:' | wc -l)
    if [[ $n -gt $best_n ]]; then best_n=$n; best="$(basename "$d")"; fi
  done
  printf '%s' "$best"
}

if [[ -f $MAIN_CONF ]] && grep -q "live/${DOMAIN}/" "$MAIN_CONF" 2>/dev/null; then
  warn "onarım: '$MAIN_CONF' içinde $DOMAIN sertifikası var (wildcard bloğunu bozuyor)"
  MAIN_CERT="$(ana_sertifika)"
  if [[ -n "$MAIN_CERT" ]]; then
    sed -i "s#/etc/letsencrypt/live/${DOMAIN}/#/etc/letsencrypt/live/${MAIN_CERT}/#g" "$MAIN_CONF"
    ok "onarım: wildcard/randevu bloğu '$MAIN_CERT' sertifikasına döndürüldü"
  else
    err "onarım: gncinc.online'ı kapsayan sertifika bulunamadı — elle bakın"
  fi
else
  ok "onarım gerekmedi (wildcard bloğu temiz)"
fi

# ------------------------------------------------------------
# 1) PHP
# ------------------------------------------------------------
info "PHP kontrol ediliyor"
if ! dpkg -s php-cli >/dev/null 2>&1; then
  apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
    php-cli php-pgsql php-sqlite3 php-mbstring curl >/dev/null \
    || { err "PHP kurulamadı"; exit 1; }
fi
ok "PHP: $(php -r 'echo PHP_VERSION;' 2>/dev/null)"
php -m | grep -qi pgsql  || warn "php-pgsql yok — PostgreSQL bağlantısı çalışmaz"
php -m | grep -qi sqlite || warn "php-sqlite3 yok — CRM dosyası açılmaz"

# ------------------------------------------------------------
# 2) Adminer
# ------------------------------------------------------------
info "Adminer indiriliyor"
mkdir -p "$DIR"
curl -fsSL "https://www.adminer.org/latest.php" -o "$DIR/index.php" \
  || { err "Adminer indirilemedi"; exit 1; }
SIZE=$(stat -c %s "$DIR/index.php" 2>/dev/null || echo 0)
[[ "$SIZE" -gt 200000 ]] || { err "Adminer dosyası bozuk ($SIZE bayt)"; exit 1; }
ok "Adminer: $((SIZE/1024)) KB"

# ------------------------------------------------------------
# 3) systemd
# ------------------------------------------------------------
info "systemd servisi yazılıyor"
cat >/etc/systemd/system/adminer.service <<EOF
[Unit]
Description=Adminer - GNC veritabani paneli
After=network.target postgresql.service

[Service]
Type=simple
# Yerel root: /opt/gnc/gnc-erp/db/gnc-erp.db (root:root 600) okunabilsin.
# Servis SADECE 127.0.0.1:${PORT} dinler; erişim nginx + Basic Auth.
User=root
ExecStart=/usr/bin/php -d memory_limit=256M -d upload_max_filesize=64M \\
          -d post_max_size=64M -S 127.0.0.1:${PORT} -t ${DIR}
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable adminer >/dev/null 2>&1 || true
systemctl restart adminer || { err "adminer başlamadı: journalctl -u adminer -n 30"; exit 1; }
sleep 2
systemctl is-active --quiet adminer || { err "adminer çalışmıyor"; exit 1; }
ok "adminer çalışıyor (127.0.0.1:${PORT})"

# ------------------------------------------------------------
# 4) Basic auth
# ------------------------------------------------------------
info "panel parolası ayarlanıyor"
HASH=$(openssl passwd -apr1 "$PASS")
echo "${USER_NAME}:${HASH}" >"$HTPASSWD"
chmod 640 "$HTPASSWD"; chown root:www-data "$HTPASSWD"
ok "kullanıcı: ${USER_NAME}"

# ------------------------------------------------------------
# 5) nginx yapılandırması (80 + varsa 443)
# ------------------------------------------------------------
yaz_conf() {
  local proxy="
        proxy_pass http://127.0.0.1:${PORT};
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_read_timeout 300s;"
  local auth="
        auth_basic \"GNC Veritabani\";
        auth_basic_user_file ${HTPASSWD};"
  local allow=""
  [[ -n "$ALLOW_IP" ]] && allow="
        allow ${ALLOW_IP};
        deny all;"

  cat >"$NGINX_CONF" <<EOF
server {
    listen 80;
    server_name ${DOMAIN};
    client_max_body_size 64m;
    location / {${auth}${allow}${proxy}
    }
}
EOF

  if [[ -f "$DB_CERT/fullchain.pem" ]]; then
    cat >>"$NGINX_CONF" <<EOF

server {
    listen 443 ssl http2;
    server_name ${DOMAIN};
    ssl_certificate     ${DB_CERT}/fullchain.pem;
    ssl_certificate_key ${DB_CERT}/privkey.pem;
    client_max_body_size 64m;
    location / {${auth}${allow}${proxy}
    }
}
EOF
  fi
}

info "nginx: önce HTTP bloğu (ACME doğrulaması için)"
yaz_conf
ln -sf "$NGINX_CONF" /etc/nginx/sites-enabled/000-db.conf
if ! nginx -t 2>/dev/null; then
  err "nginx -t HATALI — 000-db.conf kaldırılıyor"
  rm -f /etc/nginx/sites-enabled/000-db.conf
  nginx -t
  exit 1
fi
systemctl reload nginx
ok "HTTP bloğu yüklendi"

# ------------------------------------------------------------
# 6) Sertifika — SADECE certonly (nginx'e DOKUNMAZ)
# ------------------------------------------------------------
if [[ ! -f "$DB_CERT/fullchain.pem" ]]; then
  info "sertifika alınıyor: ${DOMAIN} (certonly — nginx'e dokunmaz)"
  command -v certbot >/dev/null 2>&1 || apt-get install -y -qq certbot >/dev/null
  if certbot certonly --nginx --cert-name "$DOMAIN" -d "$DOMAIN" \
       --agree-tos -n --no-eff-email -m "admin@gncinc.online"; then
    ok "sertifika alındı"
  else
    warn "certbot başarısız — panel HTTP üzerinden çalışır"
    warn "sonra tekrar dene: sudo bash $0"
  fi
else
  ok "sertifika zaten var: $DB_CERT"
fi

# 443 bloğunu (varsa) yaz
yaz_conf
if ! nginx -t 2>/dev/null; then
  err "nginx -t HATALI (443) — 000-db.conf kaldırılıyor"
  rm -f /etc/nginx/sites-enabled/000-db.conf
  nginx -t
  exit 1
fi
systemctl reload nginx
ok "nginx yeniden yüklendi"

# ------------------------------------------------------------
# 7) doğrulama
# ------------------------------------------------------------
echo
info "doğrulama"
printf '    iç ağ        : %s\n' "$(curl -s -o /dev/null -m 8 -w '%{http_code}' "http://127.0.0.1:${PORT}/" 2>/dev/null || echo 000)"
printf '    https + auth : %s\n' "$(curl -s -o /dev/null -m 15 -w '%{http_code}' --resolve "${DOMAIN}:443:127.0.0.1" -u "${USER_NAME}:${PASS}" "https://${DOMAIN}/" 2>/dev/null || echo 000)"
printf '    https parolasız: %s (401 beklenir)\n' "$(curl -s -o /dev/null -m 15 -w '%{http_code}' --resolve "${DOMAIN}:443:127.0.0.1" "https://${DOMAIN}/" 2>/dev/null || echo 000)"
printf '    randevu TLS  : %s\n' "$(curl -s -o /dev/null -m 15 -w '%{http_code}' --resolve "randevu.gncinc.online:443:127.0.0.1" "https://randevu.gncinc.online/" 2>/dev/null || echo 000)"

cat <<EOF

────────────────────────────────────────────────────────
  ADRES    : https://${DOMAIN}
  KULLANICI: ${USER_NAME}
  PAROLA   : ${PASS}
────────────────────────────────────────────────────────
  PostgreSQL : System=PostgreSQL  Server=127.0.0.1
               Username / Password -> /opt/gnc/<repo>/.env (DATABASE_URL)
               Database = gnc_inc | kaloriai | fruitstorm | cubiq
  CRM SQLite : System=SQLite
               Database = /opt/gnc/gnc-erp/db/gnc-erp.db
────────────────────────────────────────────────────────
EOF
