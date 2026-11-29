#!/bin/bash
# ============================================================================
# GNC ECOSYSTEM — Tek Komutla Sunucu Kurulumu (v4.0 — PostgreSQL edisyonu)
# ----------------------------------------------------------------------------
# Tüm GNC sistemlerini bir Ubuntu/Debian VPS'e kurar:
#   PostgreSQL 17 · Node 20 · Bun · pm2 · nginx · certbot
#   8 servis: gnc-inc(3000) gnc-erp(3001) randevu(3002) kaloriai(3003)
#            fruitstorm(3004) cubiq(3005) petguardian(3006) gridpop(3007)
#
# Kullanım:
#   sudo bash deploy/kurulum.sh              → TÜM EKOSİSTEM (8 servis, port 3000-3007)
#   sudo bash deploy/kurulum.sh ana-site     → SADECE ANA SİTE (gnc-inc, port 3000)
#        ↑ AWS t3.micro (1GB RAM) gibi düşük RAM'li sunucular için ÖNERİLEN mod:
#          ~450MB RAM ile rahat çalışır. Sonradan "tum" ile tüm ekosisteme geçilir.
#   AWS EC2 (t3.micro dâhil): ssh -i key.pem ubuntu@<ip> sonrası aynı komut.
#   t3.micro (1GB RAM) otomatik algılanır: 4GB swap + PostgreSQL düşük bellek
#   profili + 1024MB Node derleme limiti + pm2 max_memory_restart uygulanır.
#   AWS Security Group'ta 22/80/443 DIŞINDA port AÇMAYIN (nginx 3000-3007'yi
#   proksiler). Ayrıntı: deploy/AWS-T3-KURULUM.md
# Yeniden çalıştırılabilir (idempotent).
# ============================================================================
set -euo pipefail

DOMAIN="gncinc.online"
BASE_DIR="/opt/gnc"
LOG_FILE="/var/log/gnc-kurulum.log"
DB_PASS_PREFIX="gnc"
# Betiğin kendi bulunduğu klasör — göreli path kırılganlığına karşı
DEPLOY_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Kurulum modu: "tum" (varsayılan, 8 servis) | "ana-site" (sadece gnc-inc —
# ana kurumsal site; düşük RAM'li sunucular. Sonradan "tum" ile genişletilir)
MODE="${1:-tum}"

info()  { echo -e "\033[0;32m[+]\033[0m $*"; }
warn()  { echo -e "\033[0;33m[!]\033[0m $*"; }
err()   { echo -e "\033[0;31m[x]\033[0m $*" >&2; }
case "$MODE" in tum|ana-site) ;; *) err "Bilinmeyen mod: $MODE (geçerli: tum | ana-site)"; exit 1;; esac

[[ $EUID -eq 0 ]] || { err "Root olarak çalıştırın: sudo bash $0"; exit 1; }

mkdir -p "$(dirname "$LOG_FILE")"
exec > >(tee -a "$LOG_FILE") 2>&1

info "GNC ekosistemi kurulumu başlıyor — $(date)"

# ----------------------------------------------------------------------------
# 1) Sistem paketleri
# ----------------------------------------------------------------------------
info "Sistem paketleri güncelleniyor…"
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y curl git nginx postgresql postgresql-contrib \
  ca-certificates gnupg build-essential pkg-config ufw fail2ban

# Envanter: RAM ve disk (AWS t3.micro = 1GB RAM / 8-30GB EBS)
TOTAL_MB=$(awk '/MemTotal/ {printf "%d", $2/1024}' /proc/meminfo)
DISK_FREE_GB=$(df -BG --output=avail / | tail -1 | tr -dc '0-9')
info "Sistem envanteri: ${TOTAL_MB}MB RAM, ${DISK_FREE_GB}GB boş disk"

if [[ $DISK_FREE_GB -lt 8 ]]; then
  err "Boş disk ${DISK_FREE_GB}GB — en az 12GB gerekir."
  err "AWS: EC2 > Volume > Modify Volume ile 24GB'a büyütüp yeniden deneyin."
  exit 1
elif [[ $DISK_FREE_GB -lt 14 ]]; then
  warn "Boş disk ${DISK_FREE_GB}GB — 5 uygulama + node_modules + derlemeler için 24GB önerilir."
fi

# Swap — RAM'e göre otomatik boyut (≤2GB RAM → 4GB; t3.micro için hayati)
SWAP_SIZE="2G"; [[ $TOTAL_MB -le 2048 ]] && SWAP_SIZE="4G"
if ! swapon --show | grep -q .; then
  info "${SWAP_SIZE} swap oluşturuluyor (RAM: ${TOTAL_MB}MB)…"
  fallocate -l "$SWAP_SIZE" /swapfile 2>/dev/null \
    || dd if=/dev/zero of=/swapfile bs=1M count=$(( ${SWAP_SIZE%G} * 1024 )) status=progress
  chmod 600 /swapfile && mkswap /swapfile && swapon /swapfile
  echo '/swapfile none swap sw 0 0' >> /etc/fstab
  echo 'vm.swappiness=20' > /etc/sysctl.d/99-gnc.conf
  echo 'vm.vfs_cache_pressure=50' >> /etc/sysctl.d/99-gnc.conf
  sysctl -p /etc/sysctl.d/99-gnc.conf
fi

# ----------------------------------------------------------------------------
# 2) Node 20 + Bun
# ----------------------------------------------------------------------------
if ! command -v node >/dev/null || [[ "$(node -v | cut -c2-3)" -lt 20 ]]; then
  info "Node.js 20 kuruluyor…"
  curl -fsSL https://deb.nodesource.com/setup_20.x | bash -
  apt-get install -y nodejs
fi

if ! command -v bun >/dev/null; then
  info "Bun kuruluyor…"
  curl -fsSL https://bun.sh/install | bash || npm i -g bun
fi
export BUN_INSTALL="$HOME/.bun"
export PATH="$BUN_INSTALL/bin:$PATH"

if ! command -v pm2 >/dev/null; then
  info "pm2 kuruluyor…"
  npm i -g pm2
  pm2 startup systemd -u root --hp /root >/dev/null
fi

# ----------------------------------------------------------------------------
# 3) PostgreSQL 17 + veritabanları
# ----------------------------------------------------------------------------
info "PostgreSQL servisleri…"
systemctl enable --now postgresql

# Düşük bellek profili (≤2GB RAM — AWS t3.micro / t3.small vb.)
if [[ $TOTAL_MB -le 2048 ]]; then
  PGCONF_DIR=$(ls -d /etc/postgresql/*/main 2>/dev/null | sort -V | tail -1)
  if [[ -n "$PGCONF_DIR" ]]; then
    info "PostgreSQL düşük bellek profili uygulanıyor…"
    mkdir -p "$PGCONF_DIR/conf.d"
    cat > "$PGCONF_DIR/conf.d/99-gnc-lowmem.conf" <<'EOF'
# GNC — ≤2GB RAM sunucular için PostgreSQL ayarları
shared_buffers = 128MB
effective_cache_size = 384MB
work_mem = 4MB
maintenance_work_mem = 48MB
max_connections = 40
EOF
    systemctl restart postgresql
  fi
fi

DBs=(
  "gnc_inc:gnc_inc_user"
  "gnc_erp:gnc_erp_user"
  "kaloriai:kaloriai_user"
  "fruitstorm:fruitstorm_user"
  "cubiq:cubiq_user"
)
if [[ "$MODE" == "ana-site" ]]; then
  DBs=("gnc_inc:gnc_inc_user")   # ana site tek veritabanı — RAM dostu
  info "ANA-SİTE modu: yalnızca gnc-inc (port 3000) kurulacak"
fi
declare -A PASS
for pair in "${DBs[@]}"; do
  db="${pair%%:*}"; user="${pair##*:}"
  pass="$(openssl rand -hex 12 2>/dev/null || head -c12 /dev/urandom | xxd -p)"
  PASS[$db]="$pass"
  sudo -u postgres psql -tAc "SELECT 1 FROM pg_roles WHERE rolname='$user'" | grep -q 1 \
    || sudo -u postgres psql -c "CREATE ROLE $user LOGIN PASSWORD '$pass';"
  sudo -u postgres psql -tAc "SELECT 1 FROM pg_database WHERE datname='$db'" | grep -q 1 \
    || sudo -u postgres psql -c "CREATE DATABASE $db OWNER $user ENCODING 'UTF8';"
  sudo -u postgres psql -c "ALTER DATABASE $db OWNER TO $user;" >/dev/null
  sudo -u postgres psql -c "ALTER ROLE $user WITH LOGIN PASSWORD '$pass';" >/dev/null
  info "Veritabanı hazır: $db (sahip: $user)"
done

# ----------------------------------------------------------------------------
# 4) Depoları çek
# ----------------------------------------------------------------------------
mkdir -p "$BASE_DIR"
clone() {
  local name="$1" url="$2"
  if [[ -d "$BASE_DIR/$name/.git" ]]; then
    info "$name güncelleniyor…"
    git -C "$BASE_DIR/$name" pull --ff-only || warn "$name: elle müdahale gerekli"
  else
    info "$name klonlanıyor…"
    git clone "https://github.com/kaancetin3141/$url.git" "$BASE_DIR/$name"
  fi
}
if [[ "$MODE" == "ana-site" ]]; then
  clone gnc-inc gnc-inc
else
  clone gnc-inc      gnc-inc
  clone gnc-erp      gnc-erp
  clone randevu      randevu
  clone kaloriai     KaloriAI
  clone fruitstorm   fruit-storm
  clone cubiq        cubiq
  clone petguardian  PetGuardian
  clone gridpop      gridpop
fi

# ----------------------------------------------------------------------------
# 5) Uygulamalar: .env + kurulum + build
# ----------------------------------------------------------------------------
write_env() { # $1=dizin $2=DATABASE_URL
  local f="$1/.env"
  [[ -f "$f" ]] && return 0
  cat > "$f" <<EOF
DATABASE_URL="$2"
NODE_ENV=production
EOF
  info "$1/.env yazıldı"
}
PGURL() { echo "postgresql://$1:$2@127.0.0.1:5432/$3"; }

# --- gnc-inc (3000) — ANA SİTE, her modda kurulur ---
write_env "$BASE_DIR/gnc-inc" "$(PGURL gnc_inc_user "${PASS[gnc_inc]}" gnc_inc)"

# Bu modda derlenecek Next.js uygulamaları
APPS_NEXT=(gnc-inc gnc-erp kaloriai fruitstorm)
if [[ "$MODE" == "ana-site" ]]; then
  APPS_NEXT=(gnc-inc)
else
  # --- gnc-erp (3001) ---
  write_env "$BASE_DIR/gnc-erp" "$(PGURL gnc_erp_user "${PASS[gnc_erp]}" gnc_erp)"
  # --- randevu (3002) — kendi DB'si yok, ERP API'sine bağlanır ---
  [[ -f "$BASE_DIR/randevu/.env" ]] || cat > "$BASE_DIR/randevu/.env" <<EOF
CRM_BASE_URL=http://127.0.0.1:3001
BASE_DOMAIN=$DOMAIN
EOF
  # --- kaloriai (3003) ---
  write_env "$BASE_DIR/kaloriai" "$(PGURL kaloriai_user "${PASS[kaloriai]}" kaloriai)"
  # --- fruitstorm (3004) ---
  write_env "$BASE_DIR/fruitstorm" "$(PGURL fruitstorm_user "${PASS[fruitstorm]}" fruitstorm)"
  # --- cubiq (3005) ---
  write_env "$BASE_DIR/cubiq" "$(PGURL cubiq_user "${PASS[cubiq]}" cubiq)"
fi

info "Bağımlılıklar ve derlemeler (uzun sürebilir)…"
for app in "${APPS_NEXT[@]}"; do
  ( cd "$BASE_DIR/$app" && bun install --frozen-lockfile 2>/dev/null || bun install \
      && bunx prisma generate \
      && bunx prisma db push --accept-data-loss )
done
if [[ "$MODE" != "ana-site" ]]; then
  ( cd "$BASE_DIR/cubiq" && bun install && bunx prisma db push --accept-data-loss )
  ( cd "$BASE_DIR/randevu" && bun install 2>/dev/null || true )
fi

BUILD_MEM=2048; [[ $TOTAL_MB -le 2048 ]] && BUILD_MEM=1024
info "Üretim derlemeleri (output: standalone; Node heap limiti ${BUILD_MEM}MB — RAM'e göre)…"
for app in "${APPS_NEXT[@]}"; do
  # KaloriAI: middleware.ts derlemeyi bozuyor — kaldır (repo içi dev script de aynısını yapar)
  [[ "$app" == "kaloriai" ]] && rm -f "$BASE_DIR/$app/src/middleware.ts" || true
  ( cd "$BASE_DIR/$app" && NODE_OPTIONS=--max-old-space-size=$BUILD_MEM NEXT_TELEMETRY_DISABLED=1 \
     node_modules/.bin/next build )  # node runtime — `bunx` React SSR prerender'ı kırıyor
  # standalone ağacına statik varlıkları taşı
  if [[ -d "$BASE_DIR/$app/.next/standalone" ]]; then
    cp -r "$BASE_DIR/$app/.next/static" "$BASE_DIR/$app/.next/standalone/.next/"
    if [[ -d "$BASE_DIR/$app/public" ]]; then cp -r "$BASE_DIR/$app/public" "$BASE_DIR/$app/.next/standalone/"; fi
  fi
done

# Seed'ler
info "Seed verileri…"
( cd "$BASE_DIR/gnc-inc" && bun run prisma/seed.ts || true )
if [[ "$MODE" != "ana-site" ]]; then
  ( cd "$BASE_DIR/kaloriai" && bun run prisma/seed.ts || bunx prisma db seed || true )
  ( cd "$BASE_DIR/gnc-erp" && curl -s -X POST http://127.0.0.1:3001/api/seed >/dev/null || true )
fi

# ----------------------------------------------------------------------------
# 6) pm2 ile servisler — TÜM Next uygulamaları output:standalone olduğu için
#    .next/standalone/server.js + PORT env ile çalışır (next start KULLANILMAZ).
#    petguardian/gridpop: Flutter repoları sunucu çalıştırmaz; gnc-inc içindeki
#    mini-landing vitrinleri 3006/3007'yi servisler.
# ----------------------------------------------------------------------------
info "pm2 süreçleri tanımlanıyor (mod: $MODE)…"
if [[ "$MODE" == "ana-site" ]]; then
cat > "$BASE_DIR/ecosystem.config.cjs" <<EOF
// GNC — ANA-SİTE modu: yalnızca gnc-inc (port 3000) — düşük RAM'li sunucular
// (AWS t3.micro vb.). Tüm ekosisteme geçiş: sudo bash deploy/kurulum.sh tum
// max_memory_restart: süreç şişerse pm2 otomatik yeniden başlatır.
module.exports = {
  apps: [
    { name: "gnc-inc", cwd: "$BASE_DIR/gnc-inc", script: "bun", args: ".next/standalone/server.js", max_memory_restart: "300M",
      env: { NODE_ENV: "production", PORT: "3000", HOSTNAME: "127.0.0.1", DATABASE_URL: "$(PGURL gnc_inc_user "${PASS[gnc_inc]}" gnc_inc)", NEXT_PUBLIC_SERVICES_MODE: "production" } },
  ],
};
EOF
else
cat > "$BASE_DIR/ecosystem.config.cjs" <<EOF
// GNC ekosistemi — pm2 süreç tanımları (port 3000-3007)
// Bu dosya kurulum.sh tarafından parolalarla birlikte üretilir (0600 önerilir).
// max_memory_restart: süreç şişerse pm2 otomatik yeniden başlatır — düşük RAM'li
// sunucularda (t3.micro) çekirdek OOM katilinden önce davranmış oluruz.
module.exports = {
  apps: [
    { name: "gnc-inc",     cwd: "$BASE_DIR/gnc-inc",     script: "bun", args: ".next/standalone/server.js", max_memory_restart: "300M",
      env: { NODE_ENV: "production", PORT: "3000", HOSTNAME: "127.0.0.1", DATABASE_URL: "$(PGURL gnc_inc_user "${PASS[gnc_inc]}" gnc_inc)", NEXT_PUBLIC_SERVICES_MODE: "production" } },
    { name: "gnc-erp",     cwd: "$BASE_DIR/gnc-erp",     script: "bun", args: ".next/standalone/server.js", max_memory_restart: "400M",
      env: { NODE_ENV: "production", PORT: "3001", HOSTNAME: "127.0.0.1", TZ: "Europe/Istanbul", DATABASE_URL: "$(PGURL gnc_erp_user "${PASS[gnc_erp]}" gnc_erp)" } },
    { name: "randevu",     cwd: "$BASE_DIR/randevu",     script: "bun", args: "index.ts", max_memory_restart: "150M",
      env: { NODE_ENV: "production", CRM_BASE_URL: "http://127.0.0.1:3001", BASE_DOMAIN: "$DOMAIN" } },
    { name: "kaloriai",    cwd: "$BASE_DIR/kaloriai",    script: "bun", args: ".next/standalone/server.js", max_memory_restart: "400M",
      env: { NODE_ENV: "production", PORT: "3003", HOSTNAME: "127.0.0.1", DATABASE_URL: "$(PGURL kaloriai_user "${PASS[kaloriai]}" kaloriai)" } },
    { name: "fruitstorm",  cwd: "$BASE_DIR/fruitstorm",  script: "bun", args: ".next/standalone/server.js", max_memory_restart: "350M",
      env: { NODE_ENV: "production", PORT: "3004", HOSTNAME: "127.0.0.1", DATABASE_URL: "$(PGURL fruitstorm_user "${PASS[fruitstorm]}" fruitstorm)" } },
    { name: "cubiq",       cwd: "$BASE_DIR/cubiq",       script: "bun", args: "server.ts", max_memory_restart: "150M",
      env: { NODE_ENV: "production" } },
    { name: "petguardian", cwd: "$BASE_DIR/gnc-inc",     script: "bun", args: "mini-landing/petguardian.ts", max_memory_restart: "150M",
      env: { NODE_ENV: "production" } },
    { name: "gridpop",     cwd: "$BASE_DIR/gnc-inc",     script: "bun", args: "mini-landing/gridpop.ts", max_memory_restart: "150M",
      env: { NODE_ENV: "production" } },
  ],
};
EOF
fi
chmod 600 "$BASE_DIR/ecosystem.config.cjs"
pm2 start "$BASE_DIR/ecosystem.config.cjs" --update-env
pm2 save

# ----------------------------------------------------------------------------
# 7) nginx + sertifikalar
# ----------------------------------------------------------------------------
info "nginx yapılandırması…"
HOSTS=("$DOMAIN" "www.$DOMAIN")
CERT_ARGS=(-d "$DOMAIN" -d "www.$DOMAIN")
if [[ "$MODE" == "ana-site" ]]; then
  cp "$DEPLOY_DIR/nginx/ana-site.conf" /etc/nginx/sites-available/gncinc.online.conf
else
  cp "$DEPLOY_DIR/nginx/gncinc.online.conf" /etc/nginx/sites-available/gncinc.online.conf
  HOSTS+=("crm.$DOMAIN" "randevu.$DOMAIN" "kaloriai.$DOMAIN" "fruitstorm.$DOMAIN" "cubiq.$DOMAIN" "petguardian.$DOMAIN" "gridpop.$DOMAIN")
  CERT_ARGS+=(-d "crm.$DOMAIN" -d "randevu.$DOMAIN" -d "kaloriai.$DOMAIN" -d "fruitstorm.$DOMAIN" -d "cubiq.$DOMAIN" -d "petguardian.$DOMAIN" -d "gridpop.$DOMAIN")
fi
ln -sf /etc/nginx/sites-available/gncinc.online.conf /etc/nginx/sites-enabled/
rm -f /etc/nginx/sites-enabled/default
nginx -t && systemctl reload nginx

info "Let's Encrypt sertifikaları…"
apt-get install -y certbot python3-certbot-nginx
for host in "${HOSTS[@]}"; do
  dig +short "$host" | grep -q . || warn "$host DNS kaydı yok — atlanıyor"
done
certbot --nginx "${CERT_ARGS[@]}" --redirect -n --agree-tos \
  -m "admin@$DOMAIN" || warn "certbot ilk denemede sertifika alamadı — DNS'i kontrol edip 'certbot --nginx' ile tekrar deneyin"

# ----------------------------------------------------------------------------
# 8) Güvenlik duvarı + yedekleme zamanlayıcısı
# ----------------------------------------------------------------------------
info "Güvenlik duvarı…"
ufw allow 22,80,443/tcp >/dev/null; ufw --force enable

info "Yedekleme cron'u (günlük 03:30)…"
install -m 755 "$DEPLOY_DIR/backup.sh" /usr/local/bin/gnc-backup
( crontab -l 2>/dev/null | grep -v gnc-backup; \
  echo "30 3 * * * /usr/local/bin/gnc-backup >> /var/log/gnc-backup.log 2>&1" ) | crontab -

# ----------------------------------------------------------------------------
# 8b) OTOMASYON — otomatik dağıtım + sürekli bekçi
#     git push → 10 dk içinde sunucu kendini günceller (oto-guncelle)
#     servis düşerse 5 dk içinde otomatik kurtarılır (bekci)
# ----------------------------------------------------------------------------
info "Otomasyon kuruluyor (oto-guncelle + bekci + günlükler)…"
mkdir -p /var/log/gnc /var/lib/gnc/bekci
install -m 755 "$DEPLOY_DIR/oto-guncelle.sh" /usr/local/bin/gnc-oto-guncelle
install -m 755 "$DEPLOY_DIR/bekci.sh"        /usr/local/bin/gnc-bekci
( crontab -l 2>/dev/null | grep -vE "gnc-oto-guncelle|gnc-bekci"; \
  echo "*/10 * * * * /usr/local/bin/gnc-oto-guncelle >> /var/log/gnc/oto-guncelle.log 2>&1"; \
  echo "*/5 * * * * /usr/local/bin/gnc-bekci >> /var/log/gnc/bekci.log 2>&1" ) | crontab -

# ----------------------------------------------------------------------------
# 9) Sağlık kontrolü
# ----------------------------------------------------------------------------
info "Port sağlık kontrolü…"
sleep 5
PORTS=(3000 3001 3002 3003 3004 3005 3006 3007)
[[ "$MODE" == "ana-site" ]] && PORTS=(3000)
for port in "${PORTS[@]}"; do
  code=$(curl -s -o /dev/null -w "%{http_code}" -m 5 "http://127.0.0.1:$port/" || echo 000)
  if [[ "$code" =~ ^[23] ]]; then info ":$port → HTTP $code ✓";
  else warn ":$port → HTTP $code (pm2 logs ile inceleyin)"; fi
done

echo
echo "\033[0;32m==============================================\033[0m"
info "KURULUM TAMAMLANDI (mod: $MODE) — https://www.$DOMAIN"
if [[ "$MODE" == "ana-site" ]]; then
  info "Şu an yalnızca ANA SİTE (gnc-inc) yayında — bellek dostu mod (~450MB RAM)"
  info "Tüm ekosisteme geçiş: sudo bash $DEPLOY_DIR/kurulum.sh tum"
fi
info "Tek komutla yönetim:  sudo bash $DEPLOY_DIR/servis.sh durum"
info "Tek komutla güncelleme: sudo bash $DEPLOY_DIR/guncelle.sh"
info "OTOMATİK DAĞITIM AÇIK: git push → en geç 10 dk içinde yayında"
info "  izle: tail -f /var/log/gnc/oto-guncelle.log"
info "OTOMATİK KURTARMA AÇIK: servis düşerse 5 dk içinde kendisi düzeltir"
info "  izle: tail -f /var/log/gnc/bekci.log"
info "Komut referansı: deploy/SUNUCU-KOMUTLARI.md"
echo "\033[0;32m==============================================\033[0m"
