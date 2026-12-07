#!/usr/bin/env bash
# ============================================================
# deploy/adminer-kur.sh — tarayıcıdan veritabanı yönetim paneli
# ------------------------------------------------------------
# Adminer tek dosyalık bir DB yönetim aracıdır:
#   - PostgreSQL  (gnc_inc, kaloriai, fruitstorm, cubiq)
#   - SQLite      (gnc-erp.db — CRM müşterileri)
#   - MySQL/MariaDB, MSSQL, Oracle...
# Kurulum gerektirmez, tarayıcıdan çalışır.
#
# Adres : https://db.gncinc.online
# Güvenlik: HTTPS + HTTP Basic Auth (kullanıcı/parola)
#           Servis sadece 127.0.0.1:8081'i dinler (dışarıya kapalı).
#
# Kullanım:
#   sudo bash deploy/adminer-kur.sh
#   sudo GNC_DB_PASS=istedigin-parola bash deploy/adminer-kur.sh
#   sudo GNC_DB_IP=92.44.147.49 bash deploy/adminer-kur.sh   # sadece bu IP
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
HTPASSWD=/etc/nginx/.htpasswd-gnc-db

info() { printf '\033[36m[+] %s\033[0m\n' "$*"; }
ok()   { printf '\033[32m[+] %s\033[0m\n' "$*"; }
warn() { printf '\033[33m[!] %s\033[0m\n' "$*"; }
err()  { printf '\033[31m[x] %s\033[0m\n' "$*" >&2; }

[[ $EUID -eq 0 ]] || { err "root gerekli: sudo bash $0"; exit 1; }

# ---------- 1) PHP ----------
info "PHP kuruluyor (php-cli, pgsql, sqlite3)"
if ! dpkg -s php-cli >/dev/null 2>&1; then
  apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
    php-cli php-pgsql php-sqlite3 php-mbstring curl >/dev/null \
    || { err "PHP kurulamadı"; exit 1; }
fi
ok "PHP: $(php -r 'echo PHP_VERSION;' 2>/dev/null)"
php -m | grep -qi pgsql  || warn "php-pgsql modülü yok — PostgreSQL bağlantısı çalışmaz"
php -m | grep -qi sqlite || warn "php-sqlite3 modülü yok — CRM dosyası açılmaz"

# ---------- 2) Adminer ----------
info "Adminer indiriliyor"
mkdir -p "$DIR"
curl -fsSL "https://www.adminer.org/latest.php" -o "$DIR/index.php" \
  || { err "Adminer indirilemedi (internet?)"; exit 1; }
SIZE=$(stat -c %s "$DIR/index.php" 2>/dev/null || echo 0)
[[ "$SIZE" -gt 200000 ]] || { err "Adminer dosyası bozuk ($SIZE bayt)"; exit 1; }
ok "Adminer: $((SIZE/1024)) KB"

# ---------- 3) systemd servisi ----------
info "systemd servisi yazılıyor"
cat >/etc/systemd/system/adminer.service <<EOF
[Unit]
Description=Adminer - GNC veritabani paneli
After=network.target postgresql.service

[Service]
Type=simple
# Yerel olarak root calisir: /opt/gnc/gnc-erp/db/gnc-erp.db (root:root 600)
# dosyasini okuyabilmesi icin. Servis SADECE 127.0.0.1:${PORT} dinler,
# disariya kapalidir; erisim nginx + Basic Auth uzerinden.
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
systemctl restart adminer || { err "adminer servisi başlamadı: journalctl -u adminer -n 30"; exit 1; }
sleep 2
if systemctl is-active --quiet adminer; then
  ok "adminer servisi çalışıyor (127.0.0.1:${PORT})"
else
  err "adminer servisi çalışmıyor: journalctl -u adminer -n 30"; exit 1
fi

# ---------- 4) Basic auth ----------
info "panel parolası ayarlanıyor"
HASH=$(openssl passwd -apr1 "$PASS")
echo "${USER_NAME}:${HASH}" >"$HTPASSWD"
chmod 640 "$HTPASSWD"
chown root:www-data "$HTPASSWD"
ok "kullanıcı: ${USER_NAME}"

# ---------- 5) nginx ----------
info "nginx vhost yazılıyor: ${DOMAIN}"
cat >"$NGINX_CONF" <<EOF
server {
    listen 80;
    server_name ${DOMAIN};

    client_max_body_size 64m;

    location / {
        # Basic auth: parola olmadan panele girilemez
        auth_basic "GNC Veritabani";
        auth_basic_user_file ${HTPASSWD};
$( [[ -n "$ALLOW_IP" ]] && printf '        allow %s;\n        deny all;\n' "$ALLOW_IP" )
        proxy_pass http://127.0.0.1:${PORT};
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_read_timeout 300s;
    }
}
EOF

ln -sf "$NGINX_CONF" /etc/nginx/sites-enabled/000-db.conf
if ! nginx -t 2>/dev/null; then
  err "nginx -t HATALI — dosya kaldırılıyor"
  rm -f /etc/nginx/sites-enabled/000-db.conf
  nginx -t
  exit 1
fi
systemctl reload nginx
ok "nginx yeniden yüklendi"

# ---------- 6) TLS ----------
if [[ ! -d /etc/letsencrypt/live/${DOMAIN} ]]; then
  info "Let's Encrypt sertifikası alınıyor (30-60 sn)"
  command -v certbot >/dev/null 2>&1 || apt-get install -y -qq certbot python3-certbot-nginx >/dev/null
  certbot --nginx -d "${DOMAIN}" --redirect -n --agree-tos --no-eff-email \
    -m "admin@gncinc.online" >/dev/null 2>&1 \
    && ok "sertifika alındı" \
    || warn "certbot başarısız — HTTP üzerinden çalışır, sonra tekrar denenebilir"
else
  ok "sertifika zaten var"
fi
nginx -t 2>/dev/null && systemctl reload nginx

# ---------- 7) doğrulama ----------
echo
info "doğrulama"
LOCAL=$(curl -s -o /dev/null -m 8 -w '%{http_code}' "http://127.0.0.1:${PORT}/" 2>/dev/null || echo 000)
printf '    iç ağ  : http://127.0.0.1:%s -> %s\n' "$PORT" "$LOCAL"

CODE=$(curl -s -o /dev/null -m 15 -w '%{http_code}' --resolve "${DOMAIN}:443:127.0.0.1" \
       -u "${USER_NAME}:${PASS}" "https://${DOMAIN}/" 2>/dev/null || echo 000)
printf '    panel  : https://%s -> %s (kimlikli)\n' "$DOMAIN" "$CODE"

NOAUTH=$(curl -s -o /dev/null -m 15 -w '%{http_code}' --resolve "${DOMAIN}:443:127.0.0.1" \
       "https://${DOMAIN}/" 2>/dev/null || echo 000)
printf '    parolasız erişim -> %s (401 beklenir)\n' "$NOAUTH"

echo
if [[ "$CODE" == "200" ]]; then
  ok "panel hazır"
else
  warn "panel 200 dönmedi ($CODE) — 'journalctl -u adminer -n 30' ve 'tail -20 /var/log/nginx/error.log'"
fi

cat <<EOF

────────────────────────────────────────────────────────
  ADRES    : https://${DOMAIN}
  KULLANICI: ${USER_NAME}
  PAROLA   : ${PASS}
────────────────────────────────────────────────────────
  Giriş bilgileri (Adminer formunda):

  PostgreSQL için:
    System   : PostgreSQL
    Server   : 127.0.0.1
    Username : gnc_inc_user
    Password : ( /opt/gnc/gnc-inc/.env içindeki DATABASE_URL'de )
    Database : gnc_inc

  CRM (SQLite) için:
    System   : SQLite
    Database : /opt/gnc/gnc-erp/db/gnc-erp.db

  Diğer DB'ler: kaloriai / fruitstorm / cubiq
    (kullanıcı ve şifreler /opt/gnc/<repo>/.env içinde)

  KALDIRMAK İSTERSEN:
    sudo systemctl disable --now adminer
    sudo rm -f /etc/nginx/sites-enabled/000-db.conf
    sudo nginx -t && sudo systemctl reload nginx
────────────────────────────────────────────────────────
EOF
