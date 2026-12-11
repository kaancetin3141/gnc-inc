#!/usr/bin/env bash
# ============================================================
# mavi-yesil-erp.sh — ERP için KESİNTİSİZ (mavi-yeşil) yayın
# ------------------------------------------------------------
#   blue  : /opt/gnc/gnc-erp            port 3001  (pm2: gnc-erp)
#   green : /opt/gnc/erp-slots/green    port 3012  (pm2: gnc-erp-green)
#
# Aktif slot servis ederken DİĞER slotta derleme yapılır; sağlık
# kontrolü 200 ise nginx upstream yeni porta çevrilir (graceful reload)
# ve eski süreç durdurulur. Derleme patlarsa hiçbir şey değişmez.
#
# Kullanım:
#   sudo bash mavi-yesil-erp.sh --kur        # tek seferlik kurulum
#   sudo bash mavi-yesil-erp.sh              # şimdi güncelle (kesintisiz)
#   sudo bash mavi-yesil-erp.sh --durum      # durum
#   sudo bash mavi-yesil-erp.sh --geri-al    # önceki slota dön
#   sudo bash mavi-yesil-erp.sh --oto        # cron modu (değişiklik yoksa çıkar)
# ============================================================
set -uo pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH"

APP=/opt/gnc/gnc-erp
SLOTS=/opt/gnc/erp-slots
GREEN=$SLOTS/green
STATE=/var/lib/gnc/erp-slot
STATE_PREV=/var/lib/gnc/erp-slot.prev
LOCK=/var/lock/gnc-update.lock
LOG=/var/log/gnc/mavi-yesil.log
NGX_UP=/etc/nginx/conf.d/gnc-erp-upstream.conf
NODE_BIN="$(command -v node || echo /usr/bin/node)"
BUN_BIN="$(command -v bun || echo /root/.bun/bin/bun)"
MEM=768
TIMEOUT=45m
BLUE_PORT=3001
GREEN_PORT=3012
BLUE_NAME=gnc-erp
GREEN_NAME=gnc-erp-green

MODE=update
for a in "$@"; do
  case "$a" in
    --kur) MODE=kur ;;
    --uygula) MODE=uygula ;;
    --durum) MODE=durum ;;
    --geri-al) MODE=geri ;;
    --oto) MODE=oto ;;
    --sessiz) : ;;
    *) printf '[x] bilinmeyen argüman: %s\n' "$a" >&2; exit 2 ;;
  esac
done

say()  { printf '%s\n' "$*"; }
ok()   { printf '\033[32m[+] %s\033[0m\n' "$*"; }
warn() { printf '\033[33m[!] %s\033[0m\n' "$*"; }
err()  { printf '\033[31m[x] %s\033[0m\n' "$*" >&2; }
log()  { printf '%s %s\n' "$(date '+%F %T')" "$*" >>"$LOG"; }

[[ $EUID -eq 0 ]] || { err "root gerekli: sudo bash $0"; exit 1; }
mkdir -p /var/log/gnc /var/lib/gnc "$SLOTS"

DBURL=$(sed -n 's/^DATABASE_URL=//p' "$APP/.env" 2>/dev/null | head -1 | tr -d '"')
DBURL="${DBURL:-file:/opt/gnc/gnc-erp/db/gnc-erp.db}"
export DATABASE_URL="$DBURL"

slot_read() {
  # $1=blue|green -> NAME PORT DIR
  ACTIVE_SLOT=$(awk '{print $1}' "$STATE" 2>/dev/null || echo '')
  ACTIVE_NAME=$(awk '{print $2}' "$STATE" 2>/dev/null || echo '')
  ACTIVE_PORT=$(awk '{print $3}' "$STATE" 2>/dev/null || echo '')
}

health() { curl -s -o /dev/null -w '%{http_code}' -m 6 "http://127.0.0.1:$1/api/health" || echo 000; }
wait_health() {
  local port="$1" i
  for i in $(seq 1 25); do
    [[ "$(health "$port")" == 200 ]] && return 0
    sleep 1
  done
  return 1
}

nginx_set_port() { # $1=port
  local port="$1"
  local tmp prev_content
  prev_content="$(cat "$NGX_UP" 2>/dev/null || true)"
  tmp=$(mktemp)
  cat >"$tmp" <<EOF
# GNC ERP mavi-yeşil upstream — mavi-yesil-erp.sh tarafından yönetilir
upstream gnc_erp_upstream {
    server 127.0.0.1:${port};
}

# Sabit iç köprü: randevu ve diğer iç servisler buraya bağlanır.
# Slot (3001/3012) değişse de adres 3100 sabit kalır.
server {
    listen 127.0.0.1:3100;
    server_name _;
    client_max_body_size 8m;
    location / {
        proxy_pass http://gnc_erp_upstream;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto http;
        proxy_read_timeout 60s;
    }
}
EOF
  mv "$tmp" "$NGX_UP"
  if ! nginx -t >>"$LOG" 2>&1; then
    err "nginx -t başarısız — upstream değişikliği geri alınıyor"
    if [[ -n "$prev_content" ]]; then printf '%s\n' "$prev_content" >"$NGX_UP"; else rm -f "$NGX_UP"; fi
    return 1
  fi
  systemctl reload nginx >>"$LOG" 2>&1 || { err "nginx reload başarısız"; return 1; }
  return 0
}

# ---------------------------------------------------------------- kurulum
kur() {
  say "== mavi-yeşil kurulumu =="
  command -v rsync >/dev/null 2>&1 || {
    warn "rsync kuruluyor"
    apt-get install -y rsync >>"$LOG" 2>&1 || { err "rsync kurulamadı"; exit 1; }
  }

  # CRM bloğu doğrudan 3001'e gidiyorsa bir kez upstream'e çevir
  local hit
  hit=$(grep -RlsE --include='*.conf' 'proxy_pass[[:space:]]+http://127\.0\.0\.1:3001' /etc/nginx/sites-available /etc/nginx/sites-enabled 2>/dev/null | head -1 || true)
  if [[ -n "$hit" ]]; then
    hit=$(readlink -f "$hit")
    if [[ ! -f "${hit}.gnc-erp-before-bluegreen" ]]; then
      cp -a "$hit" "${hit}.gnc-erp-before-bluegreen"
      warn "yedek: ${hit}.gnc-erp-before-bluegreen"
    fi
    sed -i -E 's#proxy_pass[[:space:]]+http://127\.0\.0\.1:3001/?#proxy_pass http://gnc_erp_upstream#g' "$hit"
    if ! grep -q 'gnc_erp_upstream' "$hit"; then
      err "nginx bloğu güncellenemedi ($hit) — kurulum durduruldu"
      exit 1
    fi
    ok "nginx CRM bloğu upstream'e çevrildi: $hit"
  elif grep -Rqs 'gnc_erp_upstream' /etc/nginx/sites-available /etc/nginx/sites-enabled 2>/dev/null; then
    say "[=] nginx bloğu zaten upstream kullanıyor"
  else
    err "CRM nginx bloğu bulunamadı (proxy_pass ...:3001). Kurulum durduruldu."
    err "Kontrol: grep -R '127.0.0.1:3001' /etc/nginx/sites-enabled"
    exit 1
  fi

  # Kurulum tekrar çalıştırılırsa AKTİF slotu bozma: state varsa onun portunu yaz.
  if [[ -f "$STATE" ]]; then
    slot_read
    if [[ -n "${ACTIVE_PORT:-}" ]]; then
      nginx_set_port "$ACTIVE_PORT" || { err "nginx yapılandırılamadı"; exit 1; }
      ok "upstream → 127.0.0.1:${ACTIVE_PORT} (aktif slot: ${ACTIVE_SLOT})"
    fi
  else
    nginx_set_port "$BLUE_PORT" || { err "nginx yapılandırılamadı"; exit 1; }
    ok "upstream → 127.0.0.1:${BLUE_PORT}"
    printf 'blue %s %s\n' "$BLUE_NAME" "$BLUE_PORT" >"$STATE"
  fi

  mkdir -p "$SLOTS"

  # cron (otomatik güncelleme, oto-guncelle'den bağımsız) — her zaman tazelenir
  local me; me="$(readlink -f "$0")"
  ( crontab -l 2>/dev/null | grep -v 'gnc-erp-bg'; \
    echo "3-59/10 * * * * /bin/bash $me --oto >> /var/log/gnc/erp-bg.log 2>&1 # gnc-erp-bg" ) | crontab - \
    && ok "cron tazelendi (:03, :13, :23 …)" || warn "cron kurulamadı"
  say ""
  ok "kurulum tamam. Güncelleme: sudo bash $me"
}

# ---------------------------------------------------------------- durum
durum() {
  slot_read
  say "aktif slot : ${ACTIVE_SLOT:-bilinmiyor} ($ACTIVE_NAME :$ACTIVE_PORT)"
  say "blue  : $BLUE_NAME :$BLUE_PORT  ($APP)"
  say "green : $GREEN_NAME :$GREEN_PORT ($GREEN)"
  say "nginx upstream:"; sed -n '1,10p' "$NGX_UP" 2>/dev/null || say "  (yok)"
  say ""
  for n in "$BLUE_NAME" "$GREEN_NAME"; do
    if pm2 describe "$n" >/dev/null 2>&1; then
      say "pm2 $n: $(pm2 jlist 2>/dev/null | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{const a=JSON.parse(s).find(x=>x.name===process.argv[1]);console.log(a?a.pm2_env.status:"?")}catch{console.log("?")}})' "$n")"
    else
      say "pm2 $n: yok"
    fi
  done
  say ""
  say "blue  health: $(health "$BLUE_PORT")   green health: $(health "$GREEN_PORT")"
  say "log: $LOG"
}

# ---------------------------------------------------------------- derleme
prepare_target() { # $1=dir
  local d="$1"
  mkdir -p "$d"
  if [[ "$d" != "$APP" ]]; then
    rsync -a --delete \
      --exclude '.git' --exclude 'node_modules' --exclude '.next' --exclude '.next.*' \
      --exclude '.env' --exclude 'db' --exclude 'public/uploads' \
      "$APP"/ "$d"/ >>"$LOG" 2>&1 || return 1

    # Turbopack proje dışına işaret eden node_modules SYMLINK'ini reddediyor.
    # Bu yüzden gerçek kopya kullanılır (kaynak symlink ise readlink -f ile çözülür).
    rm -rf "$d/node_modules"
    NM_SRC="$(readlink -f "$APP/node_modules" 2>/dev/null || echo "$APP/node_modules")"
    if ! rsync -a "$NM_SRC/" "$d/node_modules/" >>"$LOG" 2>&1; then
      err "node_modules kopyalanamadı"; return 1
    fi
    if [[ -L "$d/node_modules" ]]; then
      err "node_modules hâlâ symlink — kopya başarısız"; return 1
    fi
    # Build sırasında .env gerekebilir (NEXT_PUBLIC_* / DATABASE_URL)
    [[ -f "$APP/.env" ]] && cp -a "$APP/.env" "$d/.env"

    mkdir -p "$APP/public/uploads"
    if [[ -d "$d/public" ]]; then
      rm -rf "$d/public/uploads"
      ln -sfn "$APP/public/uploads" "$d/public/uploads"
    fi
  fi
  return 0
}

build_target() { # $1=dir
  local d="$1"
  say "== bağımlılıklar + şema ($d) =="
  ( cd "$d" && nice -n 10 env NODE_OPTIONS="--max-old-space-size=$MEM" timeout 900 "$BUN_BIN" install --silent ) >>"$LOG" 2>&1 \
    || { err "bun install başarısız"; return 1; }
  ( cd "$d" && timeout 600 bash -c './node_modules/.bin/prisma generate && ./node_modules/.bin/prisma db push' ) >>"$LOG" 2>&1 \
    || { err "prisma başarısız"; return 1; }

  say "== derleme (10-20 dk; aktif slot serviste) =="
  rm -rf "$d/.next.prev"
  [[ -d "$d/.next" ]] && mv "$d/.next" "$d/.next.prev"
  if ! ( cd "$d" && nice -n 10 ionice -c2 -n7 timeout -k 30s "$TIMEOUT" \
         env NODE_OPTIONS="--max-old-space-size=$MEM" NEXT_TELEMETRY_DISABLED=1 \
         NEXT_PUBLIC_SERVICES_MODE=production \
         ./node_modules/.bin/next build ) >>"$LOG" 2>&1; then
    err "derleme başarısız — eski derleme geri konuyor"
    say "---- derleme logunun son satırları ----"
    tail -n 25 "$LOG" | sed 's/^/    /' >&2
    say "--------------------------------------"
    rm -rf "$d/.next"; [[ -d "$d/.next.prev" ]] && mv "$d/.next.prev" "$d/.next"
    return 1
  fi
  if [[ -d "$d/.next/standalone" ]]; then
    cp -r "$d/.next/static" "$d/.next/standalone/.next/" 2>>"$LOG"
    [[ -d "$d/public" ]] && cp -r "$d/public" "$d/.next/standalone/" 2>>"$LOG"
    for pkg in .prisma @prisma; do
      [[ -d "$d/node_modules/$pkg" && ! -d "$d/.next/standalone/node_modules/$pkg" ]] \
        && cp -r "$d/node_modules/$pkg" "$d/.next/standalone/node_modules/$pkg"
    done
  fi
  if [[ ! -f "$d/.next/BUILD_ID" || ! -f "$d/.next/standalone/server.js" ]]; then
    err "derleme çıktısı eksik"
    rm -rf "$d/.next"; [[ -d "$d/.next.prev" ]] && mv "$d/.next.prev" "$d/.next"
    return 1
  fi
  rm -rf "$d/.next.prev"
  ok "derleme tamam: $(cat "$d/.next/BUILD_ID")"
  return 0
}

start_slot() { # $1=dir $2=name $3=port
  local d="$1" name="$2" port="$3"
  # NOT: `pm2 start <ecosystem.cjs>` bazı pm2 sürümlerinde config'i script gibi
  # çalıştırıyor (ad = dosya adı). Bu yüzden doğrudan server.js başlatılır.
  (
    cd "$d" || exit 1
    export NODE_ENV=production PORT="$port" HOSTNAME=127.0.0.1 TZ=Europe/Istanbul DATABASE_URL="$DBURL"
    pm2 delete "$name" >/dev/null 2>&1 || true
    pm2 delete "$name.ecosystem" >/dev/null 2>&1 || true
    pm2 start .next/standalone/server.js --name "$name" --cwd "$d" --update-env
  ) >>"$LOG" 2>&1 || { err "$name başlatılamadı"; return 1; }
  return 0
}

# ---------------------------------------------------------------- geçiş
switch_to() { # $1=dir $2=name $3=port $4=slot
  local d="$1" name="$2" port="$3" slot="$4"
  say "== yeni slot başlatılıyor (:$port) =="
  start_slot "$d" "$name" "$port" || return 1
  if ! wait_health "$port"; then
    err "yeni slot sağlık kontrolünü geçemedi — geçiş YAPILMADI"
    pm2 logs "$name" --lines 30 --nostream 2>/dev/null | tail -30 || true
    pm2 delete "$name" >/dev/null 2>&1 || true
    return 1
  fi
  ok "yeni slot hazır: :$port → 200"

  say "== nginx geçişi (graceful) =="
  if ! nginx_set_port "$port"; then
    err "nginx geçişi başarısız — yeni slot kapatılıyor"
    pm2 delete "$name" >/dev/null 2>&1 || true
    return 1
  fi
  ok "trafik :$port üzerinde"

  if [[ "$ACTIVE_NAME" != "$name" ]] && pm2 describe "$ACTIVE_NAME" >/dev/null 2>&1; then
    pm2 delete "$ACTIVE_NAME" >/dev/null 2>&1 || true
    ok "eski slot durduruldu: $ACTIVE_NAME"
  fi

  printf '%s %s %s\n' "$ACTIVE_SLOT" "$ACTIVE_NAME" "$ACTIVE_PORT" >"$STATE_PREV"
  printf '%s %s %s\n' "$slot" "$name" "$port" >"$STATE"
  pm2 save >/dev/null 2>&1 || true
  ok "yayında: $slot ($name :$port)"
  return 0
}

# ---------------------------------------------------------------- güncelle
do_update() {
  slot_read
  if [[ -z "${ACTIVE_SLOT:-}" ]]; then
    err "kurulum yok — önce: sudo bash $0 --kur"; exit 1
  fi
  [[ -f "$APP/.git" ]] || [[ -d "$APP/.git" ]] || { err "$APP git deposu değil"; exit 1; }

  # hedef = aktif olmayan slot
  if [[ "$ACTIVE_SLOT" == "blue" ]]; then
    T_SLOT=green; T_NAME="$GREEN_NAME"; T_PORT="$GREEN_PORT"; T_DIR="$GREEN"
  else
    T_SLOT=blue; T_NAME="$BLUE_NAME"; T_PORT="$BLUE_PORT"; T_DIR="$APP"
  fi

  exec 9>"$LOCK"
  flock -w 1800 9 || { err "kilit alınamadı"; exit 1; }

  FREE_MB=$(df -Pm / | awk 'NR==2{print $4}')
  say "boş disk: ${FREE_MB} MB"
  [[ "$FREE_MB" -ge 2000 ]] || { err "disk yetersiz (${FREE_MB}MB) — en az 2 GB gerekli (node_modules kopyası)"; exit 1; }

  say "== kaynak güncelleniyor =="
  git config --global --add safe.directory "$APP" >/dev/null 2>&1 || true
  git -C "$APP" fetch origin main --quiet || { err "git fetch başarısız"; exit 1; }
  BEFORE=$(git -C "$APP" rev-parse --short HEAD)
  git -C "$APP" reset --hard origin/main --quiet || { err "git reset başarısız"; exit 1; }
  AFTER=$(git -C "$APP" rev-parse --short HEAD)
  ok "kaynak: $BEFORE → $AFTER"
  log "update $BEFORE -> $AFTER (aktif $ACTIVE_SLOT)"

  prepare_target "$T_DIR" || { err "hedef hazırlanamadı"; exit 1; }
  if ! build_target "$T_DIR"; then
    err "DERLEME BAŞARISIZ — aktif slot ($ACTIVE_SLOT) çalışmaya devam ediyor"
    log "build FAIL $AFTER"
    exit 1
  fi

  say "== yayına alınıyor =="
  if ! switch_to "$T_DIR" "$T_NAME" "$T_PORT" "$T_SLOT"; then
    log "switch FAIL $AFTER"
    exit 1
  fi
  log "deploy OK $AFTER -> $T_SLOT"
}

# ---------------------------------------------------------------- hazır derlemeyi yayına al
uygula() {
  slot_read
  [[ -n "${ACTIVE_SLOT:-}" ]] || { err "kurulum yok — önce: sudo bash $0 --kur"; exit 1; }
  if [[ "$ACTIVE_SLOT" == "blue" ]]; then
    T_SLOT=green; T_NAME="$GREEN_NAME"; T_PORT="$GREEN_PORT"; T_DIR="$GREEN"
  else
    T_SLOT=blue; T_NAME="$BLUE_NAME"; T_PORT="$BLUE_PORT"; T_DIR="$APP"
  fi
  [[ -f "$T_DIR/.next/BUILD_ID" && -f "$T_DIR/.next/standalone/server.js" ]] \
    || { err "hazır derleme yok ($T_DIR) — önce normal güncelleme çalıştır"; exit 1; }

  exec 9>"$LOCK"
  flock -w 1800 9 || { err "kilit alınamadı"; exit 1; }

  say "== hazır derleme yayına alınıyor: $T_SLOT =="
  if ! switch_to "$T_DIR" "$T_NAME" "$T_PORT" "$T_SLOT"; then
    log "publish FAIL $T_SLOT"
    exit 1
  fi
  log "publish OK $T_SLOT"
}

# ---------------------------------------------------------------- geri al
geri() {
  [[ -f "$STATE_PREV" ]] || { err "önceki slot kaydı yok"; exit 1; }
  exec 9>"$LOCK"; flock -w 900 9 || { err "kilit alınamadı"; exit 1; }
  read -r P_SLOT P_NAME P_PORT <"$STATE_PREV" || true
  if [[ -z "${P_SLOT:-}" ]]; then err "önceki slot okunamadı"; exit 1; fi
  P_DIR=$APP; [[ "$P_SLOT" == "green" ]] && P_DIR="$GREEN"
  [[ -f "$P_DIR/.next/standalone/server.js" ]] || { err "önceki derleme yok ($P_DIR)"; exit 1; }

  say "== geri alınıyor: $P_SLOT ($P_NAME :$P_PORT) =="
  if ! pm2 describe "$P_NAME" >/dev/null 2>&1; then
    start_slot "$P_DIR" "$P_NAME" "$P_PORT" || exit 1
  fi
  wait_health "$P_PORT" || { err "önceki slot açılamadı"; exit 1; }
  nginx_set_port "$P_PORT" || exit 1

  slot_read
  if [[ "$ACTIVE_NAME" != "$P_NAME" ]] && pm2 describe "$ACTIVE_NAME" >/dev/null 2>&1; then
    pm2 delete "$ACTIVE_NAME" >/dev/null 2>&1 || true
  fi
  printf '%s %s %s\n' "$P_SLOT" "$P_NAME" "$P_PORT" >"$STATE"
  rm -f "$STATE_PREV"
  pm2 save >/dev/null 2>&1 || true
  ok "geri alındı: $P_SLOT"
}

# ---------------------------------------------------------------- akış
case "$MODE" in
  kur) kur; say ""; durum ;;
  durum) durum ;;
  geri) geri ;;
  uygula) uygula; say ""; durum ;;
  oto)
    # yalnızca origin/main ilerlemişse çalış
    [[ -f "$STATE" ]] || exit 0
    git -C "$APP" fetch origin main --quiet 2>/dev/null || exit 0
    BEHIND=$(git -C "$APP" rev-list --count HEAD..origin/main 2>/dev/null || echo 0)
    [[ "$BEHIND" -gt 0 ]] || exit 0
    do_update
    ;;
  update)
    do_update
    say ""; durum
    ;;
  *) err "bilinmeyen mod"; exit 2 ;;
esac
