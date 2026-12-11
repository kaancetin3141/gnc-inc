#!/usr/bin/env bash
# ============================================================
# hizli-yayin.sh — ERP'yi yan dizinde derleyip 1-3 sn'de yayına alır
# ------------------------------------------------------------
# Klasik yöntemde build boyunca gnc-erp DURDURULUYOR → 10-20 dk 502.
# Bu script:
#   1. kaynağı /opt/gnc/gnc-erp'de günceller (çalışan süreç etkilenmez)
#   2. /opt/gnc/gnc-erp-build içinde AYRI derler (eski sürüm serviste kalır)
#   3. derleme sağlamsa .next'i atomik takas eder + pm2 restart (1-3 sn)
#   4. derleme patlarsa HİÇBİR ŞEY değişmez; eski sürüm çalışmaya devam eder
#
# Kullanım:
#   sudo bash hizli-yayin.sh              # derle + yayına al
#   sudo bash hizli-yayin.sh --kuru       # sadece derle (yayına alma)
#   sudo bash hizli-yayin.sh --geri-al    # son takası geri al (.next.old)
#   sudo bash hizli-yayin.sh --ram-bosalt # build sırasında diğer servisleri durdur
# ============================================================
set -uo pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH"

APP=/opt/gnc/gnc-erp
BUILD=/opt/gnc/gnc-erp-build
LOCK=/var/lock/gnc-update.lock
LOG=/var/log/gnc/hizli-yayin.log
NODE_BIN="$(command -v node || echo /usr/bin/node)"
BUN_BIN="$(command -v bun || echo /root/.bun/bin/bun)"
MEM=768
TIMEOUT=45m
MODE=kur
RAM_BOSALT=0

for a in "$@"; do
  case "$a" in
    --kuru) MODE=kuru ;;
    --uygula) MODE=uygula ;;
    --geri-al) MODE=geri ;;
    --ram-bosalt) RAM_BOSALT=1 ;;
    *) printf '[x] bilinmeyen argüman: %s\n' "$a" >&2; exit 2 ;;
  esac
done

say()  { printf '%s\n' "$*"; }
ok()   { printf '\033[32m[+] %s\033[0m\n' "$*"; }
warn() { printf '\033[33m[!] %s\033[0m\n' "$*"; }
err()  { printf '\033[31m[x] %s\033[0m\n' "$*" >&2; }
log()  { printf '%s %s\n' "$(date '+%F %T')" "$*" >>"$LOG"; }

[[ $EUID -eq 0 ]] || { err "root gerekli: sudo bash $0"; exit 1; }
[[ -d "$APP/.git" ]] || { err "$APP git deposu değil"; exit 1; }
mkdir -p /var/log/gnc

# DB adresi (pm2 env ile aynı)
DBURL=$(sed -n 's/^DATABASE_URL=//p' "$APP/.env" 2>/dev/null | head -1 | tr -d '"')
DBURL="${DBURL:-file:/opt/gnc/gnc-erp/db/gnc-erp.db}"
export DATABASE_URL="$DBURL"

health() { curl -s -o /dev/null -w '%{http_code}' -m 6 "http://127.0.0.1:3001/api/health" || echo 000; }
wait_health() { local i; for i in $(seq 1 15); do [[ "$(health)" == 200 ]] && return 0; sleep 1; done; return 1; }

# ---------- geri alma ----------
if [[ "$MODE" == "geri" ]]; then
  if [[ ! -d "$APP/.next.old" ]]; then
    err "Geri alınacak önceki derleme yok ($APP/.next.old)"
    exit 1
  fi
  exec 9>"$LOCK"; flock -w 900 9 || { err "kilit alınamadı"; exit 1; }
  pm2 stop gnc-erp >/dev/null 2>&1 || true
  rm -rf "$APP/.next.yeni-gecici"
  [[ -d "$APP/.next" ]] && mv "$APP/.next" "$APP/.next.yeni-gecici"
  mv "$APP/.next.old" "$APP/.next"
  pm2 start gnc-erp >/dev/null 2>&1 || pm2 restart gnc-erp >/dev/null 2>&1 || true
  if wait_health; then
    ok "önceki sürüm geri geldi (:$(health))"
    rm -rf "$APP/.next.yeni-gecici"
    pm2 save >/dev/null 2>&1 || true
    exit 0
  fi
  err "geri alma sonrası sağlık kontrolü başarısız"
  exit 1
fi

[[ $MODE == "kur" ]] || [[ $MODE == "kuru" ]] || [[ $MODE == "uygula" ]] || { err "bilinmeyen mod"; exit 2; }

# ---------- tek örnek kilidi ----------
exec 9>"$LOCK"
flock -w 1800 9 || { err "kilit alınamadı (süren dağıtım var)"; exit 1; }

command -v rsync >/dev/null 2>&1 || {
  warn "rsync yok — kuruluyor"
  apt-get install -y rsync >>"$LOG" 2>&1 || { err "rsync kurulamadı"; exit 1; }
}

FREE_MB=$(df -Pm / | awk 'NR==2{print $4}')
say "boş disk: ${FREE_MB} MB"
[[ "$FREE_MB" -ge 900 ]] || { err "disk yetersiz (${FREE_MB}MB) — en az 900MB gerekli"; exit 1; }

# ---------- 1) kaynağı güncelle (çalışan süreç etkilenmez) ----------
if [[ "$MODE" != "uygula" ]]; then
say "== 1) kaynak güncelleniyor =="
git config --global --add safe.directory "$APP" >/dev/null 2>&1 || true
git -C "$APP" fetch origin main --quiet || { err "git fetch başarısız"; exit 1; }
BEFORE=$(git -C "$APP" rev-parse --short HEAD)
git -C "$APP" reset --hard origin/main --quiet || { err "git reset başarısız"; exit 1; }
AFTER=$(git -C "$APP" rev-parse --short HEAD)
ok "kaynak: $BEFORE → $AFTER"
log "kaynak $BEFORE -> $AFTER"

# ---------- 2) yan dizine senkron ----------
say "== 2) yan dizin hazırlanıyor ($BUILD) =="
mkdir -p "$BUILD"
rsync -a --delete \
  --exclude '.git' --exclude 'node_modules' --exclude '.next' --exclude '.next.*' \
  --exclude '.env' --exclude 'db' --exclude 'public/uploads' \
  "$APP"/ "$BUILD"/ || { err "rsync başarısız"; exit 1; }

# Ortak node_modules ve uploads (disk iki katına çıkmasın)
ln -sfn "$APP/node_modules" "$BUILD/node_modules"
mkdir -p "$APP/public/uploads"
if [[ -d "$BUILD/public" ]]; then
  rm -rf "$BUILD/public/uploads"
  ln -sfn "$APP/public/uploads" "$BUILD/public/uploads"
fi
ok "yan dizin hazır (node_modules/uploads ortak)"

# ---------- 3) RAM boşaltma (opsiyonel) ----------
STOPPED=()
if [[ $RAM_BOSALT -eq 1 ]]; then
  for svc in gnc-inc kaloriai fruitstorm cubiq petguardian gridpop; do
    if pm2 describe "$svc" >/dev/null 2>&1; then
      pm2 stop "$svc" >/dev/null 2>&1 && STOPPED+=("$svc")
    fi
  done
  [[ ${#STOPPED[@]} -gt 0 ]] && warn "build sırasında durduruldu: ${STOPPED[*]}"
fi
restore_stopped() {
  [[ ${#STOPPED[@]} -eq 0 ]] && return 0
  for svc in "${STOPPED[@]}"; do pm2 restart "$svc" >/dev/null 2>&1 || true; done
  pm2 save >/dev/null 2>&1 || true
  STOPPED=()
}
trap 'restore_stopped' EXIT

# ---------- 4) derleme ----------
say "== 3) bağımlılıklar ve şema =="
if ! ( cd "$BUILD" && nice -n 10 env NODE_OPTIONS="--max-old-space-size=$MEM" timeout 900 "$BUN_BIN" install --silent ) >>"$LOG" 2>&1; then
  err "bun install başarısız (log: $LOG)"; exit 1
fi
if ! ( cd "$BUILD" && timeout 600 bash -c './node_modules/.bin/prisma generate && ./node_modules/.bin/prisma db push' ) >>"$LOG" 2>&1; then
  err "prisma generate/db push başarısız (log: $LOG)"; exit 1
fi
ok "bağımlılıklar + şema tamam"

say "== 4) derleme (10-20 dk sürebilir; eski sürüm serviste) =="
log "build başladı $AFTER"
if ! ( cd "$BUILD" && nice -n 10 ionice -c2 -n7 timeout -k 30s "$TIMEOUT" \
       env NODE_OPTIONS="--max-old-space-size=$MEM" NEXT_TELEMETRY_DISABLED=1 \
       NEXT_PUBLIC_SERVICES_MODE=production \
       ./node_modules/.bin/next build ) >>"$LOG" 2>&1; then
  err "DERLEME BAŞARISIZ — eski sürüm çalışmaya devam ediyor (log: $LOG)"
  log "build FAIL $AFTER"
  exit 1
fi

# standalone için static/public kopyaları
if [[ -d "$BUILD/.next/standalone" ]]; then
  cp -r "$BUILD/.next/static" "$BUILD/.next/standalone/.next/" 2>>"$LOG"
  [[ -d "$BUILD/public" ]] && cp -r "$BUILD/public" "$BUILD/.next/standalone/" 2>>"$LOG"
  for pkg in .prisma @prisma; do
    if [[ -d "$BUILD/node_modules/$pkg" && ! -d "$BUILD/.next/standalone/node_modules/$pkg" ]]; then
      cp -r "$BUILD/node_modules/$pkg" "$BUILD/.next/standalone/node_modules/$pkg"
    fi
  done
fi

if [[ ! -f "$BUILD/.next/BUILD_ID" || ! -f "$BUILD/.next/standalone/server.js" ]]; then
  err "derleme çıktısı EKSİK (BUILD_ID/standalone) — yayına alınmadı"
  exit 1
fi
ok "derleme tamam: $(cat "$BUILD/.next/BUILD_ID")"
log "build OK $AFTER"
else
  # --uygula: önceki --kuru derlemesini yeniden derlemeden yayına al
  AFTER=$(git -C "$APP" rev-parse --short HEAD 2>/dev/null || echo '?')
  say "== hazır derleme kullanılacak: $BUILD =="
fi

if [[ "$MODE" == "kuru" ]]; then
  say ""
  ok "--kuru: derleme hazır, YAYINA ALINMADI. Uygulamak için: sudo bash $0"
  exit 0
fi

# ---------- 5) atomik takas ----------
say "== 5) yayına alma (1-3 sn) =="
rm -rf "$APP/.next.old"
[[ -d "$APP/.next" ]] && mv "$APP/.next" "$APP/.next.old"
mv "$BUILD/.next" "$APP/.next" || {
  err "takas başarısız — eski sürüm geri konuyor"
  [[ -d "$APP/.next.old" ]] && mv "$APP/.next.old" "$APP/.next"
  exit 1
}

# public (uploads hariç) senkronu — varsa
if [[ -d "$BUILD/public" ]]; then
  rsync -a --delete --exclude 'uploads' "$BUILD/public/" "$APP/public/" 2>>"$LOG" || true
fi

START_MS=$(date +%s%3N)
pm2 restart gnc-erp --update-env >/dev/null 2>&1 || pm2 start gnc-erp >/dev/null 2>&1 || true

if wait_health; then
  END_MS=$(date +%s%3N)
  ok "yayında: $(health) · takas+restart $(( (END_MS-START_MS)/1000 )).$(( (END_MS-START_MS)%1000 /100 ))s"
  pm2 save >/dev/null 2>&1 || true
  log "deploy OK $AFTER"
  # build dizinini bir sonraki tur için temizle (node_modules symlink kalsın)
  rm -rf "$BUILD/.next"
  exit 0
fi

# ---------- 6) rollback ----------
err "yeni sürüm sağlık kontrolünü geçemedi — GERİ ALINIYOR"
pm2 logs gnc-erp --lines 30 --nostream 2>/dev/null | tail -30 || true
pm2 stop gnc-erp >/dev/null 2>&1 || true
rm -rf "$APP/.next.basarisiz"
[[ -d "$APP/.next" ]] && mv "$APP/.next" "$APP/.next.basarisiz"
[[ -d "$APP/.next.old" ]] && mv "$APP/.next.old" "$APP/.next"
pm2 start gnc-erp >/dev/null 2>&1 || true
if wait_health; then
  ok "eski sürüm geri geldi (:$(health))"
  log "deploy FAIL -> rollback OK $AFTER"
else
  err "ROLLBACK SONRASI DA SAĞLIKSIZ — pm2 logs gnc-erp --lines 60"
  log "deploy FAIL -> rollback FAIL $AFTER"
fi
exit 1
