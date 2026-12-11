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

# ANA-SİTE MODU KORUMASI: bu mod TAM EKOSİSTEMİN (gnc-erp + alt alan adları)
# ÜZERİNE koşulursa 000-gncinc.online.conf, ana-site.conf ile DEĞİŞTİRİLİR →
# crm./randevu./kaloriai./fruitstorm./mevepatlat./cubiq. nginx'ten DÜŞER.
# Yanlışlıkla çalıştırmayı engellemek için tam ekosistem kuruluysa açık onay ister.
if [[ "$MODE" == "ana-site" && "${2:-}" != "--devam" ]] \
   && [[ -d "$BASE_DIR/gnc-erp" ]] \
   && command -v pm2 >/dev/null 2>&1 \
   && pm2 jlist 2>/dev/null | grep -q '"gnc-erp"'; then
  err "UYARI: Bu sunucuda TAM EKOSİSTEM kurulu (gnc-erp/CRM çalışıyor)."
  err "ana-site modu CRM'i ve tüm alt alan adlarını YAYINDAN DÜŞÜRÜR:"
  err "  crm. randevu. kaloriai. fruitstorm. cubiq. → erişilemez olur"
  err ""
  err "  * TÜM ekosistemi kastediyorsanız:      sudo bash $0 tum"
  err "  * GERÇEKTEN yalnız ana site istiyorsanız: sudo bash $0 ana-site --devam"
  exit 1
fi
if [[ "$MODE" == "ana-site" && "${2:-}" == "--devam" ]]; then
  warn "--devam alındı: ana-site modu tam ekosistemin üzerine yazıyor —"
  warn "alt alan adları düşecek (geri dönüş: sudo bash $0 tum)"
fi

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
# DB adı → depo dizini (gnc_inc DB'si /opt/gnc/gnc-inc altında yaşar, diğerleri aynı adda)
declare -A REPO_OF=([gnc_inc]=gnc-inc [gnc_erp]=gnc-erp [kaloriai]=kaloriai [fruitstorm]=fruitstorm [cubiq]=cubiq)
for pair in "${DBs[@]}"; do
  db="${pair%%:*}"; user="${pair##*:}"
  # PAROLA İDEMPOTANTLIĞI: kurulum yeniden çalıştığında var olan .env'deki parolayı
  # koru — aksi halde ALTER ROLE yeni parola atar, .env eski parolayı tutar →
  # kimlik doğrulama kırılır. (İlk kurulumda .env yok → parola üretilir.)
  pass=""
  envf="$BASE_DIR/${REPO_OF[$db]}/.env"
  if [[ -f "$envf" ]]; then
    pass=$(grep -oP '^DATABASE_URL="?postgresql://[^:]+:\K[^@]+' "$envf" 2>/dev/null || true)
    [[ -n "$pass" ]] && info "$db: mevcut .env parolası korunuyor"
  fi
  [[ -z "$pass" ]] && pass="$(openssl rand -hex 12 2>/dev/null || head -c12 /dev/urandom | xxd -p)"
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
  # --- gnc-erp (3001) — SQLite tabanlı (repo şeması sqlite provider; PG DEĞİL) ---
  # DİKKAT: Eski kurulum denemeleri .env'e PostgreSQL URL'i yazmış olabilir →
  # P1012 (URL must start with file:) patlar. Bu yüzden ERP .env'i HER ZAMAN
  # doğru SQLite URL'i ile yeniden yazılır (ERP'de korunacak başka secret yoktur).
  cat > "$BASE_DIR/gnc-erp/.env" <<'ERPEOF'
DATABASE_URL="file:/opt/gnc/gnc-erp/db/gnc-erp.db"
NODE_ENV=production
ERPEOF
  info "gnc-erp/.env → SQLite (db/gnc-erp.db) olarak yazıldı"
  # --- randevu (3002) — kendi DB'si yok, ERP API'sine bağlanır ---
  [[ -f "$BASE_DIR/randevu/.env" ]] || cat > "$BASE_DIR/randevu/.env" <<EOF
CRM_BASE_URL=http://127.0.0.1:3100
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
BUILD_TIMEOUT=30; [[ $TOTAL_MB -le 2048 ]] && BUILD_TIMEOUT=60   # dk — düşük RAM'de derlemeler uzundur

# RAM EMNİYETİ (≤1GB sunucularda hayati): derleme sırasında kendi servislerimizi
# DURDUR — 8 servis + Turbopack derlemesi aynı anda RAM'i aşırınca derleme
# DONMUŞ GİBİ kilitlenir (swap thrash; OOM katili Turbopack işçisini öldürür ve
# next build habersiz sonsuza dek bekler). Servisler pm2 adımında taze tanımlarla
# zaten geri gelir; bu arada nginx 502 verir (kurulum = yeniden dağıtım, kabul).
if [[ "$MODE" == "ana-site" ]]; then
  STOP_SERVICES="gnc-inc petguardian gridpop"
else
  STOP_SERVICES="gnc-inc gnc-erp randevu kaloriai fruitstorm cubiq petguardian gridpop"
fi
for svc in $STOP_SERVICES; do pm2 stop "$svc" >/dev/null 2>&1 || true; done

info "Üretim derlemeleri (output: standalone; Node heap limiti ${BUILD_MEM}MB, uygulama başına en çok ${BUILD_TIMEOUT} dk)…"
for app in "${APPS_NEXT[@]}"; do
  # KaloriAI: middleware.ts derlemeyi bozuyor — kaldır (repo içi dev script de aynısını yapar)
  [[ "$app" == "kaloriai" ]] && rm -f "$BASE_DIR/$app/src/middleware.ts" || true
  # NEXT_PUBLIC_* değerleri DERLEME anında pakete gömülür (çalışma zamanı env'i yetmez):
  # üretim derlemesinde servis bağlantıları prod alan adlarına çözümlenir
  # (serviceUrl → https://crm.gncinc.online vb. — sandbox ?XTransformPort= değil).
  info "→ $app derleniyor (bu sunucuda DAKİKALAR sürebilir — donma değil; izleme: top)…"
  # node runtime — `bunx` React SSR prerender'ı kırıyor
  if ! ( cd "$BASE_DIR/$app" && timeout "${BUILD_TIMEOUT}m" env \
       NODE_OPTIONS=--max-old-space-size=$BUILD_MEM NEXT_TELEMETRY_DISABLED=1 \
       NEXT_PUBLIC_SERVICES_MODE=production node_modules/.bin/next build ); then
    err "$app derlemesi başarısız ya da ${BUILD_TIMEOUT} dk içinde bitmedi (timeout)."
    err "  Muhtemel nedenler: RAM yetersiz (free -h) · OOM (sudo dmesg | tail -20) · disk (df -h)"
    err "  Yeniden deneyin (idempotent — kaldığı yerden devam eder): sudo bash $0 $MODE"
    exit 1
  fi
  info "✓ $app derlemesi tamam"
  # standalone ağacına statik varlıkları taşı
  if [[ -d "$BASE_DIR/$app/.next/standalone" ]]; then
    cp -r "$BASE_DIR/$app/.next/static" "$BASE_DIR/$app/.next/standalone/.next/"
    if [[ -d "$BASE_DIR/$app/public" ]]; then cp -r "$BASE_DIR/$app/public" "$BASE_DIR/$app/.next/standalone/"; fi
    # Prisma sorgu motoru (.node) izleme ağacına düşmezse diye emniyet kopyası
    for pkg in .prisma @prisma; do
      if [[ -d "$BASE_DIR/$app/node_modules/$pkg" && ! -d "$BASE_DIR/$app/.next/standalone/node_modules/$pkg" ]]; then
        cp -r "$BASE_DIR/$app/node_modules/$pkg" "$BASE_DIR/$app/.next/standalone/node_modules/$pkg"
      fi
    done
  fi
done

# Seed'ler
info "Seed verileri…"
( cd "$BASE_DIR/gnc-inc" && bun run prisma/seed.ts || true )
if [[ "$MODE" != "ana-site" ]]; then
  ( cd "$BASE_DIR/kaloriai" && bun run prisma/seed.ts || bunx prisma db seed || true )
fi

# ----------------------------------------------------------------------------
# 6a) PORT DEVRALMA — bu kuruluma ait portları işgal eden YABANCI süreçleri
#     durdurur (örn. sunucuda önceden çalışan eski kişisel site / başka uygulama).
#     GNC'ye ait pm2 süreçleri hariç — onlar bu kurulumda taze tanımlarla
#     yeniden başlatılır. Mevcut ALT ALAN ADI kurulumlarına (crm., randevu.,
#     kaloriai., fruitstorm., cubiq.) asla dokunulmaz: ana-site modu yalnızca
#     3000/3006/3007'yi, tam mod ise GNC portlarının tamamını devralır.
# ----------------------------------------------------------------------------
if [[ "$MODE" == "ana-site" ]]; then
  OWN_SERVICES="gnc-inc petguardian gridpop"
  MODE_PORTS=(3000 3006 3007)
else
  OWN_SERVICES="gnc-inc gnc-erp randevu kaloriai fruitstorm cubiq petguardian gridpop"
  MODE_PORTS=(3000 3001 3002 3003 3004 3005 3006 3007)
fi

# Root pm2'sindeki süreçler: pid → name (yabancı pm2 süreci doğru şekilde silinmeli,
# yoksa pm2 ölü süreci anında geri getirir ve port yine işgalde kalır.)
declare -A PM2_NAME_OF=()
if command -v pm2 >/dev/null 2>&1; then
  while IFS=$'\t' read -r nm pid; do
    [[ "$pid" =~ ^[0-9]+$ && "$pid" != "0" ]] && PM2_NAME_OF[$pid]="$nm"
  done < <(pm2 jlist 2>/dev/null | node -e '
    let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{
      try{JSON.parse(s).forEach(p=>console.log(p.name+"\t"+(p.pid||0)))}catch{}});' 2>/dev/null || true)
fi

for port in "${MODE_PORTS[@]}"; do
  pids=$(ss -ltnpH 2>/dev/null | awk -v p=":$port" '$4 ~ p"$"' \
        | grep -oP 'pid=\K[0-9]+' | sort -u || true)
  [[ -z "$pids" ]] && continue
  for pid in $pids; do
    [[ "$pid" -le 1 ]] && continue
    nm="${PM2_NAME_OF[$pid]:-}"
    if [[ -n "$nm" ]]; then
      if printf '%s ' $OWN_SERVICES | grep -qw "$nm"; then
        info ":$port → GNC servisi '$nm' taze tanımla yeniden başlayacak"
      else
        warn ":$port → yabancı pm2 süreci '$nm' siliniyor (eski kurulum kalıntısı)"
        pm2 delete "$nm" >/dev/null 2>&1 || true
      fi
      continue
    fi
    unit=$(ps -o unit= -p "$pid" 2>/dev/null | tr -d ' ')
    case "$unit" in
      ""|system.slice|init.scope|user.slice|nginx*|postgresql*|ssh*|pm2-root.service)
        warn ":$port → sistem süreci dinliyor (pid $pid, $unit) — DOKUNULMADI, elle bakın" ;;
      pm2-*.service)
        # Başka kullanıcının pm2'si (örn. ubuntu@ ile kurulmuş eski site) — süreç
        # öldürülürse pm2 anında geri getirir; önce doğru kullanıcıda SİL.
        usr=$(systemctl show -p User --value "$unit" 2>/dev/null || true)
        [[ -z "$usr" || "$usr" == "root" ]] && usr="ubuntu"
        # bash -c (login değil): .profile çıktısı JSON parse'ı bozup adı bulamaz,
        # süreç kill'e düşer, pm2 daemon'u onu anında GERİ GETİRİR (port yine dolu).
        fnm=$(sudo -u "$usr" bash -c "pm2 jlist" 2>/dev/null | GNC_PID="$pid" node -e '
          let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{
            try{JSON.parse(s).forEach(p=>{if(String(p.pid)===process.env.GNC_PID)console.log(p.name)})}catch{}});' 2>/dev/null || true)
        if [[ -n "$fnm" ]]; then
          warn ":$port → '$usr' kullanıcısının pm2 süreci '$fnm' siliniyor"
          sudo -u "$usr" bash -c "pm2 delete $fnm" >/dev/null 2>&1 || true
          sudo -u "$usr" bash -c "pm2 save" >/dev/null 2>&1 || true
        else
          warn ":$port → '$usr' pm2'sindeki süreç (pid $pid) durduruluyor"
          kill -TERM "$pid" 2>/dev/null || true; sleep 2; kill -KILL "$pid" 2>/dev/null || true
        fi ;;
      *.service)
        warn ":$port → eski systemd servisi '$unit' durduruluyor"
        systemctl stop "$unit" 2>/dev/null || true
        systemctl disable "$unit" 2>/dev/null || true ;;
      *)
        warn ":$port → yabancı süreç (pid $pid, $unit) durduruluyor"
        kill -TERM "$pid" 2>/dev/null || true; sleep 2; kill -KILL "$pid" 2>/dev/null || true ;;
    esac
  done
done
pm2 save >/dev/null 2>&1 || true

# ----------------------------------------------------------------------------
# 6) pm2 ile servisler — TÜM Next uygulamaları output:standalone olduğu için
#    .next/standalone/server.js + PORT env ile çalışır (next start KULLANILMAZ).
#    gridpop: gnc-inc içindeki mini-landing vitrini 3007'yi servisler.
#    petguardian: Flutter web derlemesini (build/web) kendi server.mjs'i (Node) ile
#    3006'da servis eder. Derleme yoksa "web sürümü hazırlanıyor" sayfası döner.
#    Derlemeyi deploy/petguardian-web-kur.sh yayınlar (GitHub Actions → web dalı).
# ----------------------------------------------------------------------------
info "pm2 süreçleri tanımlanıyor (mod: $MODE)…"
# Kesin yorumlayıcı yolları — pm2 yoksa PATH araması sunucuda farklı olabilir.
NODE_BIN="$(command -v node || echo /usr/bin/node)"
BUN_BIN="$(command -v bun || echo /root/.bun/bin/bun)"
# Kendi servis adlarımızdaki eski/errored kayıtları temizle — çakışmasız taze başlangıç
for svc in $OWN_SERVICES; do pm2 delete "$svc" >/dev/null 2>&1 || true; done
if [[ "$MODE" == "ana-site" ]]; then
cat > "$BASE_DIR/ecosystem.config.cjs" <<EOF
// GNC — ANA-SİTE modu: gnc-inc (3000) + PetGuardian Flutter web (3006) + gridpop vitrini (3007)
// sunucular (AWS t3.micro vb.). Mevcut alt alan adı uygulamaları (crm., randevu.,
// kaloriai., fruitstorm., cubiq.) bu kurulumdan etkilenmez, oldukları gibi çalışır.
// Tüm ekosisteme geçiş: sudo bash deploy/kurulum.sh tum
// interpreter:"none" — betikleri node/bun İKİLİSİ olarak çalıştır (pm2'nin node
// yorumlayıcısına düşmesin). max_memory_restart: süreç şişerse pm2 kendini yeniden başlatır.
module.exports = {
  apps: [
    { name: "gnc-inc", cwd: "$BASE_DIR/gnc-inc", script: "$NODE_BIN", args: ".next/standalone/server.js", interpreter: "none", max_memory_restart: "300M",
      env: { NODE_ENV: "production", PORT: "3000", HOSTNAME: "127.0.0.1", DATABASE_URL: "$(PGURL gnc_inc_user "${PASS[gnc_inc]}" gnc_inc)", NEXT_PUBLIC_SERVICES_MODE: "production" } },
    { name: "petguardian", cwd: "$BASE_DIR/petguardian", script: "$NODE_BIN", args: "server.mjs", interpreter: "none", max_memory_restart: "200M",
      env: { NODE_ENV: "production", PORT: "3006", HOSTNAME: "0.0.0.0" } },
    { name: "gridpop", cwd: "$BASE_DIR/gnc-inc", script: "$BUN_BIN", args: "mini-landing/gridpop.ts", interpreter: "none", max_memory_restart: "150M",
      env: { NODE_ENV: "production" } },
  ],
};
EOF
else
cat > "$BASE_DIR/ecosystem.config.cjs" <<EOF
// GNC ekosistemi — pm2 süreç tanımları (port 3000-3007)
// Bu dosya kurulum.sh tarafından parolalarla birlikte üretilir (0600 önerilir).
// interpreter:"none" — betikleri node/bun İKİLİSİ olarak çalıştır.
// max_memory_restart: süreç şişerse pm2 otomatik yeniden başlatır — düşük RAM'li
// sunucularda (t3.micro) çekirdek OOM katilinden önce davranmış oluruz.
module.exports = {
  apps: [
    { name: "gnc-inc",     cwd: "$BASE_DIR/gnc-inc",     script: "$NODE_BIN", args: ".next/standalone/server.js", interpreter: "none", max_memory_restart: "300M",
      env: { NODE_ENV: "production", PORT: "3000", HOSTNAME: "127.0.0.1", DATABASE_URL: "$(PGURL gnc_inc_user "${PASS[gnc_inc]}" gnc_inc)", NEXT_PUBLIC_SERVICES_MODE: "production" } },
    { name: "gnc-erp",     cwd: "$BASE_DIR/gnc-erp",     script: "$NODE_BIN", args: ".next/standalone/server.js", interpreter: "none", max_memory_restart: "400M",
      env: { NODE_ENV: "production", PORT: "3001", HOSTNAME: "127.0.0.1", TZ: "Europe/Istanbul", DATABASE_URL: "file:/opt/gnc/gnc-erp/db/gnc-erp.db" } },
    { name: "randevu",     cwd: "$BASE_DIR/randevu",     script: "$BUN_BIN", args: "index.ts", interpreter: "none", max_memory_restart: "150M",
      env: { NODE_ENV: "production", CRM_BASE_URL: "http://127.0.0.1:3100", BASE_DOMAIN: "$DOMAIN" } },
    { name: "kaloriai",    cwd: "$BASE_DIR/kaloriai",    script: "$NODE_BIN", args: ".next/standalone/server.js", interpreter: "none", max_memory_restart: "400M",
      env: { NODE_ENV: "production", PORT: "3003", HOSTNAME: "127.0.0.1", DATABASE_URL: "$(PGURL kaloriai_user "${PASS[kaloriai]}" kaloriai)" } },
    { name: "fruitstorm",  cwd: "$BASE_DIR/fruitstorm",  script: "$NODE_BIN", args: ".next/standalone/server.js", interpreter: "none", max_memory_restart: "350M",
      env: { NODE_ENV: "production", PORT: "3004", HOSTNAME: "127.0.0.1", DATABASE_URL: "$(PGURL fruitstorm_user "${PASS[fruitstorm]}" fruitstorm)" } },
    { name: "cubiq",       cwd: "$BASE_DIR/cubiq",       script: "$BUN_BIN", args: "server.ts", interpreter: "none", max_memory_restart: "150M",
      env: { NODE_ENV: "production" } },
    { name: "petguardian", cwd: "$BASE_DIR/petguardian", script: "$NODE_BIN", args: "server.mjs", interpreter: "none", max_memory_restart: "200M",
      env: { NODE_ENV: "production", PORT: "3006", HOSTNAME: "0.0.0.0" } },
    { name: "gridpop",     cwd: "$BASE_DIR/gnc-inc",     script: "$BUN_BIN", args: "mini-landing/gridpop.ts", interpreter: "none", max_memory_restart: "150M",
      env: { NODE_ENV: "production" } },
  ],
};
EOF
fi
chmod 600 "$BASE_DIR/ecosystem.config.cjs"
pm2 start "$BASE_DIR/ecosystem.config.cjs" --update-env
pm2 save

# --- ERP ilk veri tohumu: servis ayağa kalktıktan sonra dene (hata es geçilir) ---
if [[ "$MODE" != "ana-site" ]]; then
  ( sleep 8; curl -s -m 30 -X POST http://127.0.0.1:3001/api/seed >/dev/null 2>&1 ) || true
fi

# ----------------------------------------------------------------------------
# 7) nginx + sertifikalar
# ----------------------------------------------------------------------------
info "nginx yapılandırması…"
HOSTS=("$DOMAIN" "www.$DOMAIN")
CERT_ARGS=(-d "$DOMAIN" -d "www.$DOMAIN")
if [[ "$MODE" == "ana-site" ]]; then
  # Ana site + mobil ürün vitrinleri. Mevcut ALT ALAN ADI kurulumlarına dokunulmaz:
  # crm./randevu./kaloriai./fruitstorm./cubiq. blokları kendi conf'larıyla çalışmaya devam eder.
  HOSTS+=("petguardian.$DOMAIN" "gridpop.$DOMAIN")
  CERT_ARGS+=(-d "petguardian.$DOMAIN" -d "gridpop.$DOMAIN")
  STRIP_DOMAINS=("$DOMAIN" "www.$DOMAIN" "petguardian.$DOMAIN" "gridpop.$DOMAIN")
else
  HOSTS+=("crm.$DOMAIN" "randevu.$DOMAIN" "kaloriai.$DOMAIN" "fruitstorm.$DOMAIN" "meyvepatlat.$DOMAIN" "cubiq.$DOMAIN" "petguardian.$DOMAIN" "gridpop.$DOMAIN")
  CERT_ARGS+=(-d "crm.$DOMAIN" -d "randevu.$DOMAIN" -d "kaloriai.$DOMAIN" -d "fruitstorm.$DOMAIN" -d "meyvepatlat.$DOMAIN" -d "cubiq.$DOMAIN" -d "petguardian.$DOMAIN" -d "gridpop.$DOMAIN")
  STRIP_DOMAINS=("$DOMAIN" "www.$DOMAIN" "crm.$DOMAIN" "randevu.$DOMAIN" "kaloriai.$DOMAIN" "fruitstorm.$DOMAIN" "meyvepatlat.$DOMAIN" "cubiq.$DOMAIN" "petguardian.$DOMAIN" "gridpop.$DOMAIN")
fi

# 000- öneki: aynı server_name'i iki dosa bildirirse nginx ALFABETİK olarak önce
# yükleneni seçer — bu dosya her zaman kazanır (eski kurulum kalıntılarına karşı).
rm -f /etc/nginx/sites-enabled/gncinc.online.conf /etc/nginx/sites-enabled/000-gncinc.online.conf
if [[ "$MODE" == "ana-site" ]]; then
  cp "$DEPLOY_DIR/nginx/ana-site.conf" /etc/nginx/sites-available/000-gncinc.online.conf
else
  cp "$DEPLOY_DIR/nginx/gncinc.online.conf" /etc/nginx/sites-available/000-gncinc.online.conf
fi
ln -sf /etc/nginx/sites-available/000-gncinc.online.conf /etc/nginx/sites-enabled/
rm -f /etc/nginx/sites-enabled/default

# ERP iç köprüsü: randevu ve iç servisler 127.0.0.1:3100 kullanır.
# Mavi-yeşil (mavi-yesil-erp.sh) bu dosyayı yönetir; yoksa 3001'e köprü kurulur.
# Böylece ERP slotu (3001/3012) değişse de iç adres sabit kalır.
if [[ ! -f /etc/nginx/conf.d/gnc-erp-upstream.conf ]]; then
  cat > /etc/nginx/conf.d/gnc-erp-upstream.conf <<'NGXEOF'
# GNC ERP iç köprüsü — mavi-yesil-erp.sh tarafından yönetilebilir
upstream gnc_erp_upstream {
    server 127.0.0.1:3001;
}
server {
    listen 127.0.0.1:3100;
    server_name _;
    client_max_body_size 8m;
    location / {
        proxy_pass http://gnc_erp_upstream;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto http;
        proxy_read_timeout 60s;
    }
}
NGXEOF
  info "ERP iç köprüsü yazıldı: 127.0.0.1:3100 → :3001"
fi

# Başka conf dosyalarındaki (eski kişisel site vb.) BİZİM alan adlarımızın server
# bloklarını cerrahi temizlik: yalnızca o bloklar çıkar, dosyanın diğer blokları
# (kullanıcının crm./randevu./... kurulumları) aynen kalır. Yedek: *.gnc-yedek
STRIP_FILES=()
for f in /etc/nginx/sites-enabled/* /etc/nginx/conf.d/*.conf; do
  [[ -f "$f" ]] || continue
  [[ "$(basename "$f")" == "000-gncinc.online.conf" ]] && continue
  target=$(readlink -f "$f")
  hit=0
  for d in "${STRIP_DOMAINS[@]}"; do
    grep -qE "server_name[^;]*[[:space:]]${d//./\\.}([ ;]|$)" "$target" 2>/dev/null && { hit=1; break; }
  done
  [[ $hit -eq 0 ]] && continue
  cp -a "$target" "$target.gnc-yedek"
  if awk -v doms="${STRIP_DOMAINS[*]}" '
    BEGIN { inblk=0; depth=0; drop=0; buf="" }
    {
      l=$0
      no=gsub(/\{/,"{",l); nc=gsub(/\}/,"}",l)
      if (inblk) {
        buf=buf l "\n"
        if ($0 ~ /^[[:space:]]*server_name[[:space:]]/) {
          n=split(doms,D," ")
          for (i=2;i<=NF;i++) { t=$i; gsub(/[;,]/,"",t); sub(/\*$/,"",t); for (j=1;j<=n;j++) if (t==D[j]||t=="*."D[j]) drop=1 }
        }
        depth+=no-nc
        if (depth<=0) { inblk=0; depth=0; if (!drop) printf "%s", buf; buf="" }
      } else {
        if (l ~ /^[[:space:]]*server[[:space:]]*\{/) { inblk=1; depth=1; drop=0; buf=l "\n" }
        else print $0
      }
    }' "$target" > "$target.tmp"; then
    mv "$target.tmp" "$target"
    STRIP_FILES+=("$target")
    warn "nginx: '$(basename "$target")' içindeki eski ${DOMAIN} blokları temizlendi (yedek: $(basename "$target").gnc-yedek)"
  else
    rm -f "$target.tmp"
  fi
done

# Kemer + pantolon askısı: yukarıdaki awk blok-temizliği bazı dosya biçimlerinde
# blokları KAÇIRABİLİR (örn. 'server {' satırı farklı yazılmış eski dosyalar).
# crm.gncinc.online'ın ERP yerine randevu sitesini göstermesi bu delikten olmuştu:
# eski elle-yapılmış 'gnc' dosyası temizlenememiş, certbot SSL'i o eski bloklara
# kurmuş, HTTPS trafiği yanlış porta düşmüştü. Bu yüzden: HÂLÂ bizim alan
# adlarımızı bildiren yabancı dosya varsa dosyanın TAMAMI yedeğe taşınır —
# 000-gncinc.online.conf tek yetkili config olarak kalır. (Yedek klasörü:
# /etc/nginx/gnc-nginx-yedek-<zaman>/ — elle geri alınabilir. Tek atımlık
# ayrı araç: deploy/nginx-duzelt.sh)
NGINX_YEDEK_DIR="/etc/nginx/gnc-nginx-yedek-$(date +%Y%m%d-%H%M%S)"
SWEPT_FILES=()
for f in /etc/nginx/sites-enabled/* /etc/nginx/conf.d/*.conf; do
  [[ -f "$f" ]] || continue
  [[ "$(basename "$f")" == "000-gncinc.online.conf" ]] && continue
  hit=0
  for d in "${STRIP_DOMAINS[@]}"; do
    grep -qE "server_name[^;]*[[:space:]]${d//./\\.}([ ;]|$)" "$f" 2>/dev/null && { hit=1; break; }
  done
  [[ $hit -eq 0 ]] && continue
  mkdir -p "$NGINX_YEDEK_DIR"
  warn "nginx: '$(basename "$f")' hâlâ bizim alan adlarımızı bildiriyor — dosya tamamıyla yedeğe taşınıyor: $NGINX_YEDEK_DIR/"
  if mv "$f" "$NGINX_YEDEK_DIR/"; then SWEPT_FILES+=("$f"); fi
done

# nginx KAPALI olabilir (ör. temiz kurulumda 'systemctl stop nginx' sonrası).
# 'reload' kapalı serviste "nginx.service is not active, cannot reload" verir ve
# aşağıdaki certbot adımı da başarısız olur -> SSL blokları eksik kalır.
if ! systemctl is-active --quiet nginx; then
  warn "nginx aktif değil - başlatılıyor"
  systemctl enable nginx >/dev/null 2>&1 || true
  systemctl start nginx || warn "nginx başlatılamadı - devam ediliyor"
fi

if nginx -t 2>/dev/null; then
  systemctl reload nginx
else
  for f in "${STRIP_FILES[@]:-}"; do
    [[ -n "$f" && -f "$f.gnc-yedek" ]] && cp -a "$f.gnc-yedek" "$f"
  done
  for f in "${SWEPT_FILES[@]:-}"; do
    [[ -n "$f" && -f "$NGINX_YEDEK_DIR/$(basename "$f")" ]] && mv "$NGINX_YEDEK_DIR/$(basename "$f")" "$f"
  done
  if nginx -t 2>/dev/null; then
    systemctl reload nginx
    warn "nginx temizlik sonrası hata verdi — eski conf'lar geri yüklendi, elle inceleyin"
  else
    err "nginx yapılandırması HATALI — elle inceleyin: nginx -t"
    exit 1
  fi
fi

info "Let's Encrypt sertifikaları…"
apt-get install -y certbot python3-certbot-nginx
for host in "${HOSTS[@]}"; do
  dig +short "$host" | grep -q . || warn "$host DNS kaydı yok — atlanıyor"
done
# --expand: sunucuda istenen alan adlarının BİR KISMINI içeren eski bir sertifika
# varsa (örn. eski kurulumdan kalma 6'lı set) certbot etkileşimsiz modda "mevcut
# sertifikanın üzerine genişletmek ister misiniz" diye DURUR — --expand bunu
# otomatik onaylar (tek birleşik sertifika, tek yenileme).
certbot --nginx --expand "${CERT_ARGS[@]}" --redirect -n --agree-tos \
  -m "admin@$DOMAIN" || warn "certbot ilk denemede sertifika alamadı — DNS'i kontrol edip 'certbot --nginx --expand' ile tekrar deneyin"

# Sertifika zaten MEVCUTSA üstteki komut "yenileme gerekmiyor" deyip nginx'e
# DOKUNMAZ — ama bizim taze kopyaladığımız conf SSL'siz (yalnızca :80) gelir ve
# HTTPS çöker. Bu yüzden mevcut sertifikayı nginx'e yeniden KUR (SSL blokları
# tazelensin) — yeni alındıysa zaten kuruldur, ikinci komut zararsızdır.
# SERTİFİKA SEÇİMİ: ana alan adını kapsayan EN KAPSAMLI seti seç — eskiden parça
# parça alınmış sertifikalar varsa 'cert-name gncinc.online' gibi bir isim eski
# 4'lü seti kurar ve diğer alt alan adları SSL'siz kalırdı. En geniş set tüm
# blokları tek seferde kapsar (10'lu birleşik set: gncinc.online + 9 alt alan).
BEST_CERT="$(certbot certificates 2>/dev/null | awk -v dom="$DOMAIN" '
  /Certificate Name:/ { name = $3 }
  /Domains:/ { n = NF - 1; has = 0; for (i = 2; i <= NF; i++) if ($i == dom) has = 1
                if (has && n > best) { best = n; bestname = name } }
  END { print bestname }')"
if [[ -n "$BEST_CERT" ]]; then
  info "Mevcut en kapsamlı sertifika nginx'e kuruluyor: $BEST_CERT"
  certbot install --nginx --cert-name "$BEST_CERT" -n --redirect >/dev/null 2>&1 || true
  # Emniyet turu — kalan bloklar için alan adı bazlı kurulum:
  for h in "${HOSTS[@]}"; do
    certbot install --nginx -d "$h" -n --redirect >/dev/null 2>&1 || true
  done
else
  certbot install --nginx -d "$DOMAIN" -n --redirect >/dev/null 2>&1 \
    || warn "SSL blokları tazelenemedi — elle çalıştırın: sudo bash $DEPLOY_DIR/nginx-duzelt.sh"
fi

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
# ana-site modu: yalnızca GNC'nin devraldığı portlar kontrol edilir (3001-3005 mevcut kullanıcı kurulumudur, dokunulmaz)
[[ "$MODE" == "ana-site" ]] && PORTS=(3000 3006 3007)
for port in "${PORTS[@]}"; do
  code=$(curl -s -o /dev/null -w "%{http_code}" -m 5 "http://127.0.0.1:$port/" || echo 000)
  if [[ "$code" =~ ^[23] ]]; then info ":$port → HTTP $code ✓";
  else warn ":$port → HTTP $code (pm2 logs ile inceleyin)"; fi
done

# HTTPS kontrolü — nginx + SNI üzerinden (tarayıcının göreceği şey). crm'in
# ERP'i, randevu'nun randevu sitesini göstermesi burada görünür; 2xx/3xx = iyi.
info "HTTPS sağlık kontrolü…"
for host in "${HOSTS[@]}"; do
  code=$(curl -sk --resolve "$host:443:127.0.0.1" -o /dev/null -w "%{http_code}" -m 8 "https://$host/" || echo 000)
  if [[ "$code" =~ ^[23] ]]; then info "https://$host → $code ✓";
  else warn "https://$host → $code (elle düzeltme: sudo bash $DEPLOY_DIR/nginx-duzelt.sh)"; fi
done

echo
echo "\033[0;32m==============================================\033[0m"
info "KURULUM TAMAMLANDI (mod: $MODE) — https://www.$DOMAIN"
if [[ "$MODE" == "ana-site" ]]; then
  info "Şu an yayında: ANA SİTE (gnc-inc) + mobil ürün vitrinleri (petguardian/gridpop)"
  info "Mevcut alt alan adı uygulamalarınız (crm./randevu./kaloriai./fruitstorm./cubiq.) aynen çalışır"
  info "Tüm ekosisteme GNC'den geçiş: sudo bash $DEPLOY_DIR/kurulum.sh tum"
fi
info "Tek komutla yönetim:  sudo bash $DEPLOY_DIR/servis.sh durum"
info "Tek komutla güncelleme: sudo bash $DEPLOY_DIR/guncelle.sh"
info "OTOMATİK DAĞITIM AÇIK: git push → en geç 10 dk içinde yayında"
info "  izle: tail -f /var/log/gnc/oto-guncelle.log"
info "OTOMATİK KURTARMA AÇIK: servis düşerse 5 dk içinde kendisi düzeltir"
info "  izle: tail -f /var/log/gnc/bekci.log"
info "Komut referansı: deploy/SUNUCU-KOMUTLARI.md"
echo "\033[0;32m==============================================\033[0m"
