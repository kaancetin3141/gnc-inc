#!/usr/bin/env bash
# ============================================================
# elle-guncelle.sh — ERP + Randevu repolarını çekip elle yayınlar
# ------------------------------------------------------------
# oto-guncelle ile AYNI kilidi kullanır: siz çalıştırırken cron
# turu beklemede kalır, iki derleme aynı anda RAM'i boğmaz.
#
# Kullanım:
#   sudo bash elle-guncelle.sh              # ikisini de çek + yayınla
#   sudo bash elle-guncelle.sh gnc-erp      # sadece CRM
#   sudo bash elle-guncelle.sh randevu      # sadece randevu
#   sudo bash elle-guncelle.sh --cek        # yalnızca git fetch/reset (derleme yok)
# ============================================================
set -uo pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH"

BASE=/opt/gnc
LOCK=/var/lock/gnc-update.lock
LOG=/var/log/gnc/elle-guncelle.log
NODE_BIN="$(command -v node || echo /usr/bin/node)"
BUN_BIN="$(command -v bun || echo /root/.bun/bin/bun)"
MEM=768                # t3.micro: derleme sırasında OOM koruması
BUILD_TIMEOUT=45m

say()  { printf '%s\n' "$*"; }
ok()   { printf '\033[32m[+] %s\033[0m\n' "$*"; }
warn() { printf '\033[33m[!] %s\033[0m\n' "$*"; }
err()  { printf '\033[31m[x] %s\033[0m\n' "$*" >&2; }
log()  { printf '%s %s\n' "$(date '+%F %T')" "$*" >>"$LOG"; }

[[ $EUID -eq 0 ]] || { err "root gerekli: sudo bash $0"; exit 1; }
mkdir -p /var/log/gnc

MODE=kur
REPOS=()
for a in "$@"; do
  case "$a" in
    --cek|--sadece-cek) MODE=cek ;;
    gnc-erp|randevu) REPOS+=("$a") ;;
    *) err "bilinmeyen argüman: $a (gnc-erp | randevu | --cek)"; exit 2 ;;
  esac
done
[[ ${#REPOS[@]} -eq 0 ]] && REPOS=(gnc-erp randevu)

# oto-guncelle ile ORTAK kilit (fd 9). 30 dk'ya kadar sıra bekler.
exec 9>"$LOCK"
if ! flock -w 1800 9; then
  err "kilit alınamadı — süren bir derleme var. 'sudo tail -20 /var/log/gnc/oto-guncelle.log'"
  exit 1
fi

# ---------------------------------------------------------------- repo çek
cek() {
  local d="$BASE/$1"
  [[ -d "$d/.git" ]] || { err "$1: depo yok ($d)"; return 1; }
  git config --global --add safe.directory "$d" >/dev/null 2>&1 || true
  git -C "$d" fetch origin main --quiet || { err "$1: fetch başarısız (ağ)"; return 1; }
  local before after
  before=$(git -C "$d" rev-parse --short HEAD)
  git -C "$d" reset --hard origin/main --quiet || { err "$1: reset başarısız"; return 1; }
  after=$(git -C "$d" rev-parse --short HEAD)

  # .env ve db/ takip edilmez; reset bunlara dokunmaz (DATABASE_URL/SMTP korunur)
  ok "$1: $before → $after"
  log "$1: $before -> $after"
}

# ---------------------------------------------------------------- ERP derle
erp_build() {
  local d="$BASE/gnc-erp"
  if ! ( cd "$d" && nice -n 10 env NODE_OPTIONS="--max-old-space-size=$MEM" \
         NEXT_TELEMETRY_DISABLED=1 timeout 900 "$BUN_BIN" install --silent ) >>"$LOG" 2>&1; then
    err "gnc-erp: bağımlılık kurulumu başarısız (log: $LOG)"; return 1
  fi
  ok "gnc-erp: bağımlılıklar"

  if ! ( cd "$d" && env NODE_OPTIONS="--max-old-space-size=$MEM" timeout 600 bash -c \
         './node_modules/.bin/prisma generate && ./node_modules/.bin/prisma db push' ) >>"$LOG" 2>&1; then
    err "gnc-erp: prisma generate/db push başarısız (log: $LOG)"; return 1
  fi
  ok "gnc-erp: veritabanı şeması"

  rm -rf "$d/.next.prev"
  [[ -d "$d/.next" ]] && mv "$d/.next" "$d/.next.prev"

  if ! ( cd "$d" && nice -n 10 ionice -c2 -n7 timeout -k 30s "$BUILD_TIMEOUT" \
         env NODE_OPTIONS="--max-old-space-size=$MEM" NEXT_TELEMETRY_DISABLED=1 \
         NEXT_PUBLIC_SERVICES_MODE=production \
         ./node_modules/.bin/next build ) >>"$LOG" 2>&1; then
    err "gnc-erp: derleme başarısız — ESKİ sürüm geri alınıyor"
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
    err "gnc-erp: derleme çıktısı eksik (BUILD_ID/standalone) — geri alınıyor"
    rm -rf "$d/.next"; [[ -d "$d/.next.prev" ]] && mv "$d/.next.prev" "$d/.next"
    return 1
  fi
  rm -rf "$d/.next.prev"
  ok "gnc-erp: derleme tamam"
}

# ---------------------------------------------------------------- süreçler
svc_restart() {
  local svc="$1"
  if pm2 describe "$svc" >/dev/null 2>&1; then
    pm2 restart "$svc" --update-env >/dev/null 2>&1 && ok "$svc yeniden başlatıldı"
  else
    warn "$svc pm2'de yok — atlandı (sadece ERP+Randevu modundasınız)"
  fi
}

saglik() {
  local crm rdv cron
  for _ in $(seq 1 15); do
    crm=$(curl -s -o /dev/null -w '%{http_code}' -m 6 http://127.0.0.1:3001/api/health || echo 000)
    rdv=$(curl -s -o /dev/null -w '%{http_code}' -m 6 http://127.0.0.1:3002/healthz || echo 000)
    [[ "$crm" == 200 && "$rdv" == 200 ]] && break
    sleep 2
  done
  cron=$(curl -s -o /dev/null -w '%{http_code}' -m 6 http://127.0.0.1:3011/health || echo 000)
  say ""
  [[ "$crm" == 200 ]] && ok "CRM      :3001 → 200" || err "CRM      :3001 → $crm"
  [[ "$rdv" == 200 ]] && ok "Randevu  :3002 → 200" || err "Randevu  :3002 → $rdv"
  [[ "$cron" == 200 ]] && ok "Hatırlatma :3011 → 200" || warn "Hatırlatma :3011 → $cron (kapalı olabilir)"
  say ""
  say "randevu sürümü: $(curl -s -m 8 http://127.0.0.1:3002/isletme/sik-kuafor | grep -o 'style.css?v=[a-z0-9]*' | head -1)"
}

# ---------------------------------------------------------------- akış
say "== repolar çekiliyor: ${REPOS[*]} =="
for r in "${REPOS[@]}"; do cek "$r" || exit 1; done

if [[ "$MODE" == "cek" ]]; then
  say ""; ok "yalnızca çekildi (derleme/restart yapılmadı)"; exit 0
fi

for r in "${REPOS[@]}"; do
  if [[ "$r" == "gnc-erp" ]]; then
    say "== gnc-erp derleniyor (site birkaç dakika kapalı olabilir) =="
    if pm2 describe gnc-erp >/dev/null 2>&1; then pm2 stop gnc-erp >/dev/null 2>&1 || true; fi
    if erp_build; then
      svc_restart gnc-erp
    else
      svc_restart gnc-erp   # eski .next ile geri gel
      err "gnc-erp güncellenemedi — log: $LOG"; exit 1
    fi
  elif [[ "$r" == "randevu" ]]; then
    say "== randevu (derleme yok, doğrudan çalışır) =="
    svc_restart randevu
  fi
done

# ERP hatırlatma işçisi gnc-erp kaynağından çalışır: güncelleme sonrası tazelenir.
if pm2 describe randevu-hatirlatma >/dev/null 2>&1; then
  svc_restart randevu-hatirlatma
fi
pm2 save >/dev/null 2>&1 || true

saglik
say "günlük: $LOG"
