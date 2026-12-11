#!/usr/bin/env bash
# ============================================================
# kaloriai-onar.sh — KaloriAI (:3003) 502'sini onarır
# ------------------------------------------------------------
# Sırayla dener:
#   1. pm2 sürecini tazele (en hızlı, kod sağlamsa yeter)
#   2. pm2'den silip ecosystem'den yeniden tanımla (bozuk tanım/port)
#   3. gerekiyorsa yeniden derle (.next.nextprev rollback korumalı)
#
# Kullanım:
#   sudo bash kaloriai-onar.sh            # teşhis + onarım
#   sudo bash kaloriai-onar.sh --derle    # doğrudan derle
# ============================================================
set -uo pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH"

APP=/opt/gnc/kaloriai
PORT=3003
LOCK=/var/lock/gnc-update.lock
LOG=/var/log/gnc/kaloriai-onar.log
NODE_BIN="$(command -v node || echo /usr/bin/node)"
BUN_BIN="$(command -v bun || echo /root/.bun/bin/bun)"
MEM=768
FORCE_BUILD=0
[[ "${1:-}" == "--derle" ]] && FORCE_BUILD=1

say()  { printf '%s\n' "$*"; }
ok()   { printf '\033[32m[+] %s\033[0m\n' "$*"; }
warn() { printf '\033[33m[!] %s\033[0m\n' "$*"; }
err()  { printf '\033[31m[x] %s\033[0m\n' "$*" >&2; }
log()  { printf '%s %s\n' "$(date '+%F %T')" "$*" >>"$LOG"; }

health() { curl -s -o /dev/null -w '%{http_code}' -m 6 "http://127.0.0.1:$PORT/api/health" || echo 000; }
wait_health() {
  local i
  for i in $(seq 1 12); do
    [[ "$(health)" == 200 ]] && return 0
    sleep 2
  done
  return 1
}

[[ $EUID -eq 0 ]] || { err "root gerekli: sudo bash $0"; exit 1; }
[[ -d "$APP/.git" ]] || { err "$APP git deposu değil"; exit 1; }
mkdir -p /var/log/gnc

exec 9>"$LOCK"
flock -w 1800 9 || { err "kilit alınamadı (süren dağıtım var)"; exit 1; }

say "== mevcut durum =="
say "  :$PORT sağlık → $(health)"
pm2 describe kaloriai 2>/dev/null | sed -n '1,14p' || warn "pm2'de kaloriai tanımlı değil"
if [[ -f "$APP/.next/standalone/server.js" && -f "$APP/.next/BUILD_ID" ]]; then
  say "  derleme çıktısı: var"
else
  warn "  derleme çıktısı EKSİK (.next/standalone/server.js veya BUILD_ID yok)"
fi
say "  disk: $(df -h / | awk 'NR==2{print $4" boş ("$5" dolu)"}')"
say ""

if [[ "$(health)" == 200 && $FORCE_BUILD -eq 0 ]]; then
  ok "KaloriAI zaten çalışıyor (:$PORT 200)"
  exit 0
fi

start_proc() {
  if pm2 describe kaloriai >/dev/null 2>&1; then
    pm2 restart kaloriai --update-env >/dev/null 2>&1 && return 0
  fi
  if "$NODE_BIN" -e 'const c=require("/opt/gnc/ecosystem.config.cjs");process.exit((c.apps||[]).some(a=>a.name==="kaloriai")?0:1)' 2>/dev/null; then
    pm2 start /opt/gnc/ecosystem.config.cjs --only kaloriai >/dev/null 2>&1 && return 0
  fi
  # ecosystem'de yoksa (ör. sadece ERP+Randevu modu) kendi tanımını üret
  local db
  db=$(sed -n 's/^DATABASE_URL=//p' "$APP/.env" 2>/dev/null | head -1 | tr -d '"')
  cat >"$APP/ecosystem.cjs" <<EOF
module.exports = { apps: [{
  name: "kaloriai", cwd: "$APP", script: "$NODE_BIN",
  args: ".next/standalone/server.js", interpreter: "none", max_memory_restart: "400M",
  env: { NODE_ENV: "production", PORT: "$PORT", HOSTNAME: "127.0.0.1", DATABASE_URL: "$db" },
}]};
EOF
  pm2 delete kaloriai >/dev/null 2>&1 || true
  pm2 start "$APP/ecosystem.cjs" >/dev/null 2>&1
}

build_app() {
  cd "$APP" || return 1
  local free
  free=$(df -Pm / | awk 'NR==2{print $4}')
  if [[ "$free" -lt 900 ]]; then
    err "disk yetersiz (${free}MB) — derleme başlatılmadı"
    return 1
  fi
  say "== bağımlılıklar =="
  ( cd "$APP" && nice -n 10 env NODE_OPTIONS="--max-old-space-size=$MEM" timeout 900 "$BUN_BIN" install --silent ) >>"$LOG" 2>&1 \
    || { err "bun install başarısız (log: $LOG)"; return 1; }
  say "== veritabanı şeması =="
  ( cd "$APP" && env NODE_OPTIONS="--max-old-space-size=$MEM" timeout 600 bash -c \
      './node_modules/.bin/prisma generate && ./node_modules/.bin/prisma db push' ) >>"$LOG" 2>&1 \
    || { err "prisma generate/db push başarısız (log: $LOG)"; return 1; }

  say "== derleme (5-15 dk) =="
  rm -rf "$APP/.next.prev"
  [[ -d "$APP/.next" ]] && mv "$APP/.next" "$APP/.next.prev"
  if ! ( cd "$APP" && nice -n 10 ionice -c2 -n7 timeout -k 30s 45m \
         env NODE_OPTIONS="--max-old-space-size=$MEM" NEXT_TELEMETRY_DISABLED=1 \
         NEXT_PUBLIC_SERVICES_MODE=production \
         ./node_modules/.bin/next build ) >>"$LOG" 2>&1; then
    err "derleme başarısız — eski sürüm geri alınıyor"
    rm -rf "$APP/.next"; [[ -d "$APP/.next.prev" ]] && mv "$APP/.next.prev" "$APP/.next"
    return 1
  fi
  if [[ -d "$APP/.next/standalone" ]]; then
    cp -r "$APP/.next/static" "$APP/.next/standalone/.next/" 2>>"$LOG"
    [[ -d "$APP/public" ]] && cp -r "$APP/public" "$APP/.next/standalone/" 2>>"$LOG"
    for pkg in .prisma @prisma; do
      [[ -d "$APP/node_modules/$pkg" && ! -d "$APP/.next/standalone/node_modules/$pkg" ]] \
        && cp -r "$APP/node_modules/$pkg" "$APP/.next/standalone/node_modules/$pkg"
    done
  fi
  if [[ ! -f "$APP/.next/BUILD_ID" || ! -f "$APP/.next/standalone/server.js" ]]; then
    err "derleme çıktısı eksik — geri alınıyor"
    rm -rf "$APP/.next"; [[ -d "$APP/.next.prev" ]] && mv "$APP/.next.prev" "$APP/.next"
    return 1
  fi
  rm -rf "$APP/.next.prev"
  ok "derleme tamam"
}

if [[ $FORCE_BUILD -eq 0 ]]; then
  say "== 1) süreç tazeleniyor =="
  if start_proc; then
    if wait_health; then ok "KaloriAI :$PORT → 200 (restart yetti)"; pm2 save >/dev/null 2>&1; exit 0; fi
    warn "restart yetmedi; süreç hatası aşağıda:"
    pm2 logs kaloriai --lines 20 --nostream 2>/dev/null | tail -20 || true
  else
    warn "pm2 başlatamadı"
  fi

  say ""
  say "== 2) süreç yeniden tanımlanıyor =="
  pm2 delete kaloriai >/dev/null 2>&1 || true
  fuser -k "$PORT/tcp" >/dev/null 2>&1 || true
  sleep 1
  if start_proc && wait_health; then
    ok "KaloriAI :$PORT → 200 (yeniden tanım yetti)"; pm2 save >/dev/null 2>&1; exit 0
  fi
  warn "yeniden tanım da yetmedi — derleme gerekiyor"
fi

say ""
say "== 3) yeniden derleme =="
if ! build_app; then
  err "onarım başarısız — günlük: $LOG"
  pm2 logs kaloriai --lines 30 --nostream 2>/dev/null | tail -30 || true
  exit 1
fi

start_proc || true
if wait_health; then
  ok "KaloriAI :$PORT → 200"
  pm2 save >/dev/null 2>&1 || true
  say ""
  say "push durumu: $(curl -s -m 8 http://127.0.0.1:$PORT/api/push/cron 2>/dev/null | head -c 200)"
else
  err "derleme sonrası hâlâ yanıt yok — ayrıntı: pm2 logs kaloriai --lines 60"
  pm2 logs kaloriai --lines 40 --nostream 2>/dev/null | tail -40 || true
  exit 1
fi
