#!/usr/bin/env bash
# ============================================================
# randevu-onar.sh — canlı randevu servisini Git main ile eşitler
# ------------------------------------------------------------
# Neden: oto-guncelle.sh, /opt/gnc/randevu bir git deposu değilse
# repoyu sessizce atlar; site eski views.ts ile servis edilmeye
# devam eder. Bu script depoyu garanti eder, .env'i korur, pm2
# sürecini doğru dizinle yeniden tanımlar ve sürümü doğrular.
#
# Kullanım:
#   sudo bash deploy/randevu-onar.sh            # onar + doğrula
#   sudo bash deploy/randevu-onar.sh rkcphc     # beklenen sürümü de doğrula
# ============================================================
set -uo pipefail

APP=/opt/gnc/randevu
REPO=https://github.com/kaancetin3141/randevu.git
PORT=3002
EXPECT_VER="${1:-}"

say()  { printf '%s\n' "$*"; }
ok()   { printf '\033[32m[+] %s\033[0m\n' "$*"; }
warn() { printf '\033[33m[!] %s\033[0m\n' "$*"; }
err()  { printf '\033[31m[x] %s\033[0m\n' "$*" >&2; }

[[ $EUID -eq 0 ]] || { err "root gerekli: sudo bash $0"; exit 1; }

say "== mevcut durum =="
if [[ -d "$APP/.git" ]]; then
  cd "$APP" || exit 1
  say "remote  : $(git remote get-url origin 2>/dev/null)"
  say "HEAD    : $(git rev-parse --short HEAD 2>/dev/null)"
  say "kirli   : $(git status --porcelain | wc -l) dosya"
  say "bk-shell: $(grep -c 'bk-shell' views.ts 2>/dev/null || true)"
else
  warn "$APP git deposu değil (oto-guncelle bu repoyu atlıyor)"
fi
say "--- pm2 ---"
pm2 describe randevu 2>&1 | sed -n '1,20p' || true
say "--- şu anki sürüm ---"
curl -s -m 8 "http://127.0.0.1:$PORT/isletme/sik-kuafor" \
  | grep -o 'style.css?v=[a-z0-9]*' | head -1 || true

say ""
say "== onarım =="
if [[ ! -d "$APP/.git" ]]; then
  if [[ -d "$APP" ]]; then
    mv "$APP" "$APP.eski.$(date +%s)"
    warn "eski dizin yedeklendi: $APP.eski.*"
  fi
  git clone -q "$REPO" "$APP" || { err "git clone başarısız"; exit 1; }
  printf 'CRM_BASE_URL=http://127.0.0.1:3100\nBASE_DOMAIN=gncinc.online\n' >"$APP/.env"
fi
cd "$APP" || exit 1
git config --global --add safe.directory "$APP" >/dev/null 2>&1 || true
git remote set-url origin "$REPO"
git fetch origin main --quiet || { err "git fetch başarısız (ağ/kimlik)"; exit 1; }
git reset --hard origin/main || { err "git reset başarısız"; exit 1; }
[[ -f .env ]] || printf 'CRM_BASE_URL=http://127.0.0.1:3100\nBASE_DOMAIN=gncinc.online\n' >.env
ok "HEAD $(git rev-parse --short HEAD) · bk-shell: $(grep -c 'bk-shell' views.ts 2>/dev/null || true)"

BUN_BIN="$(command -v bun || echo /root/.bun/bin/bun)"
[[ -x "$BUN_BIN" ]] || { err "bun bulunamadı ($BUN_BIN)"; exit 1; }
cat >ecosystem.prod.cjs <<EOF
module.exports = { apps: [{
  name: "randevu", cwd: "$APP", script: "$BUN_BIN", args: "index.ts",
  interpreter: "none", max_memory_restart: "200M",
  env: { NODE_ENV: "production", PORT: "$PORT" },
}]};
EOF
pm2 delete randevu >/dev/null 2>&1 || true
pm2 start ecosystem.prod.cjs >/dev/null 2>&1 || { err "pm2 start başarısız"; exit 1; }
pm2 save >/dev/null 2>&1 || true
sleep 2

say "--- sağlık ---"
curl -s -m 8 "http://127.0.0.1:$PORT/healthz"; echo
say "--- yeni sürüm ---"
VER=$(curl -s -m 10 "http://127.0.0.1:$PORT/isletme/sik-kuafor" \
  | grep -o 'style.css?v=[a-z0-9]*' | head -1 || true)
say "${VER:-sürüm okunamadı}"
if [[ -n "$EXPECT_VER" && "$VER" != *"$EXPECT_VER"* ]]; then
  err "beklenen sürüm $EXPECT_VER gelmedi — pm2 logs randevu --lines 40"
  exit 1
fi
ok "randevu :$PORT güncel"
