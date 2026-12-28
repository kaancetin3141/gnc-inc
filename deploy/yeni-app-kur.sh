#!/usr/bin/env bash
# ============================================================
# deploy/yeni-app-kur.sh — cizer / ikimiz / usta-berber kurulumu
# ------------------------------------------------------------
# Sunucu: /opt/gnc/{cizer,ikimiz,usta-berber}
#   cizer       → statik Vite build (nginx doğrudan servis eder, port yok)
#   ikimiz      → Next.js standalone          :3008
#   usta-berber → Next.js (next start)        :3009
#
# Kullanım:
#   sudo bash yeni-app-kur.sh               # hepsini kur (idempotent)
#   sudo bash yeni-app-kur.sh cizer         # sadece biri
#   sudo bash yeni-app-kur.sh nginx         # sadece nginx + sertifika
#   sudo bash yeni-app-kur.sh --kontrol     # durum
#   sudo bash yeni-app-kur.sh --guncelle    # cron: değişenleri yeniden yayınla
#
# Notlar:
#  - cizer derlemesi GitHub'da/yerelde yapılır ve `web` dalına yazılır
#    (t3.micro'da npm workspaces + three.js derlemesi ağırdır).
#  - usta-berber demo seed'i ÇALIŞTIRILMAZ (123456 parolalı demo hesaplar).
#    Yalnızca tek bir OWNER hesabı üretilir; parola /root/gnc-usta-owner.txt'de.
#  - Kurulum ve derlemeler flock ile sıraya alınır; NODE_OPTIONS t3.micro'ya göre
#    sınırlandırılır (OOM önlemi).
# ============================================================
set -uo pipefail

# cron ortamında PATH kısadır: pm2/node/curl'ün bulunması için genişlet.
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH"

BASE=/opt/gnc
LOG_DIR=/var/log/gnc
LOG="$LOG_DIR/yeni-apps.log"
STATE=/var/lib/gnc
NGX_AVAIL=/etc/nginx/sites-available/100-gnc-yeni-apps.conf
NGX_LINK=/etc/nginx/sites-enabled/100-gnc-yeni-apps.conf
GH=https://github.com/kaancetin3141
DOMAIN=gncinc.online
MODE="${1:-hepsi}"
NODE_BIN="$(command -v node || echo /usr/bin/node)"
BUN_BIN="$(command -v bun || echo /root/.bun/bin/bun)"
LOCK=/var/lock/gnc-yeni-apps.lock
NODE_MEM=768   # t3.micro 1 GB: derlemelerde OOM'u önler

mkdir -p "$LOG_DIR" "$STATE"
say()  { printf '%s\n' "$*"; }
info() { printf '\033[36m[+] %s\033[0m\n' "$*"; }
ok()   { printf '\033[32m[+] %s\033[0m\n' "$*"; }
warn() { printf '\033[33m[!] %s\033[0m\n' "$*"; }
err()  { printf '\033[31m[x] %s\033[0m\n' "$*" >&2; }
log()  { printf '%s %s\n' "$(date '+%F %T')" "$*" >>"$LOG"; }

run() { # $1=açıklama, kalanı komut
  local desc="$1"; shift
  info "$desc"
  log "== $desc :: $*"
  "$@" >>"$LOG" 2>&1
  local rc=$?
  if [[ $rc -eq 0 ]]; then ok "$desc"; else
    err "$desc başarısız (çıkış $rc) — ayrıntı: $LOG"; return $rc; fi
}

need_root() { [[ $EUID -eq 0 ]] || { err "root gerekli: sudo bash $0"; exit 1; }; }
need_disk() {
  local free; free=$(df -Pm / | awk 'NR==2{print $4}')
  info "boş disk: ${free} MB"
  [[ $free -ge 3000 ]] || { err "disk yetersiz (${free}MB). Önce temizlik gerek."; return 1; }
  df -h / | tail -1
}

ensure_repo() { # $1=dizin $2=repo $3=branch
  local d="$BASE/$1" repo="$2" br="${3:-main}"
  git config --global --add safe.directory "$d" >/dev/null 2>&1 || true
  if [[ -d "$d/.git" ]]; then
    git -C "$d" fetch -q origin "$br" && git -C "$d" merge -q --ff-only "origin/$br" \
      || { warn "$1: güncelleme atlandı (yerel değişiklik olabilir)"; return 1; }
  else
    mkdir -p "$BASE"
    git clone -q --branch "$br" "$GH/$repo.git" "$d" || return 1
  fi
}

# ------------------------------------------------------------------
# 1) CIZER — statik (web dalı)
# ------------------------------------------------------------------
kur_cizer() {
  info "== CIZER (statik) =="
  local d="$BASE/cizer"
  if ! ensure_repo cizer cizer main; then warn "cizer ana dal güncellenemedi"; fi
  cd "$d" || return 1
  git fetch -q --depth 1 origin web || { err "cizer: 'web' dalı yok (önce web derlemesi yayınlanmalı)"; return 1; }
  local sha tmp
  sha=$(git rev-parse --short FETCH_HEAD)
  if [[ -f "$STATE/cizer.sha" && "$(cat "$STATE/cizer.sha")" == "$(git rev-parse FETCH_HEAD)" && -f "$d/dist/index.html" ]]; then
    say "[=] cizer $sha zaten yayında"; return 0
  fi
  tmp=$(mktemp -d /tmp/cizer.XXXXXX) || return 1
  git archive FETCH_HEAD | tar -x -C "$tmp" || { rm -rf "$tmp"; return 1; }
  [[ -f "$tmp/index.html" ]] || { err "cizer: web dalında index.html yok"; rm -rf "$tmp"; return 1; }
  rm -rf "$d/dist.old"; [[ -d "$d/dist" ]] && mv "$d/dist" "$d/dist.old"
  mv "$tmp" "$d/dist"; chmod -R a+rX "$d/dist"
  printf '%s' "$(git rev-parse FETCH_HEAD)" >"$STATE/cizer.sha"
  ok "cizer yayınlandı ($sha)"
}

# ------------------------------------------------------------------
# 2) IKIMIZ — Next.js standalone :3008 (SQLite)
# ------------------------------------------------------------------
kur_ikimiz() {
  info "== IKIMIZ (Next.js :3008) =="
  local d="$BASE/ikimiz"
  ensure_repo ikimiz ikimiz main || true
  cd "$d" || return 1
  [[ -n "$(git rev-parse --short HEAD 2>/dev/null)" ]] || return 1
  local cur; cur=$(git rev-parse HEAD)
  if [[ -f "$STATE/ikimiz.sha" && "$(cat "$STATE/ikimiz.sha")" == "$cur" && -f "$d/.next/standalone/server.js" && -f "$d/.env" ]]; then
    say "[=] ikimiz $cur zaten derlenmiş"; kur_ikimiz_pm2; return $?
  fi
  mkdir -p "$d/db"
  if [[ ! -f "$d/.env" ]]; then
    umask 077
    cat >"$d/.env" <<EOF
DATABASE_URL="file:$d/db/ikimiz.db"
NEXTAUTH_SECRET="$(openssl rand -base64 32)"
NEXTAUTH_URL="https://ikimiz.$DOMAIN"
AUTH_TRUST_HOST="true"
NODE_ENV="production"
EOF
    chmod 600 "$d/.env"
    ok "ikimiz/.env yazıldı"
  fi
  run "ikimiz: bağımlılıklar" nice -n 10 env NODE_OPTIONS="--max-old-space-size=$NODE_MEM" NEXT_TELEMETRY_DISABLED=1 timeout 900 "$BUN_BIN" install || return 1
  run "ikimiz: prisma generate + db push" env NODE_OPTIONS="--max-old-space-size=$NODE_MEM" bash -c \
    "cd '$d' && (./node_modules/.bin/prisma generate && ./node_modules/.bin/prisma db push)" || return 1
  run "ikimiz: next build" nice -n 10 env NODE_OPTIONS="--max-old-space-size=$NODE_MEM" NEXT_TELEMETRY_DISABLED=1 timeout 2400 bash -c "cd '$d' && $BUN_BIN run build" || return 1
  [[ -f "$d/.next/standalone/server.js" ]] || { err "ikimiz: standalone server.js yok"; return 1; }
  printf '%s' "$cur" >"$STATE/ikimiz.sha"
  pm2 delete ikimiz >/dev/null 2>&1 || true   # yeni derleme eski süreçte yayına girmez
  kur_ikimiz_pm2
}

kur_ikimiz_pm2() {
  local d="$BASE/ikimiz" dburl nsecret nurl
  # Sağlıklı süreç varsa yeniden başlatma (cron her 10 dk çalışıyor).
  if pm2 describe ikimiz >/dev/null 2>&1 \
     && [[ "$(curl -s -o /dev/null -w '%{http_code}' -m 6 http://127.0.0.1:3008/ || echo 000)" != "000" ]]; then
    ok "ikimiz :3008 ayakta (yeniden başlatılmadı)"; return 0
  fi
  # Standalone sunucu .env'i kendisi yüklemez: değerleri pm2 ortamına taşı.
  dburl=$(sed -n 's/^DATABASE_URL="\(.*\)"$/\1/p' "$d/.env" 2>/dev/null)
  nsecret=$(sed -n 's/^NEXTAUTH_SECRET="\(.*\)"$/\1/p' "$d/.env" 2>/dev/null)
  nurl=$(sed -n 's/^NEXTAUTH_URL="\(.*\)"$/\1/p' "$d/.env" 2>/dev/null)
  cat >"$d/ecosystem.config.cjs" <<EOF
module.exports = { apps: [{
  name: "ikimiz", cwd: "$d", script: "$NODE_BIN", args: ".next/standalone/server.js",
  interpreter: "none", max_memory_restart: "350M",
  env: {
    NODE_ENV: "production", PORT: "3008", HOSTNAME: "127.0.0.1",
    DATABASE_URL: "$dburl", NEXTAUTH_SECRET: "$nsecret", NEXTAUTH_URL: "$nurl",
  },
}]};
EOF
  chmod 600 "$d/ecosystem.config.cjs"
  pm2 delete ikimiz >/dev/null 2>&1 || true
  pm2 start "$d/ecosystem.config.cjs" >/dev/null 2>&1 || { err "ikimiz: pm2 başlatamadı"; return 1; }
  pm2 save >/dev/null 2>&1 || true
  ok "ikimiz :3008 ayakta"
}

# ------------------------------------------------------------------
# 3) USTA BERBER — Next.js :3009 (SQLite, next start)
# ------------------------------------------------------------------
kur_usta() {
  info "== USTA BERBER (Next.js :3009) =="
  local d="$BASE/usta-berber"
  ensure_repo usta-berber usta-berber main || true
  cd "$d" || return 1
  [[ -n "$(git rev-parse --short HEAD 2>/dev/null)" ]] || return 1
  local cur; cur=$(git rev-parse HEAD)
  if [[ -f "$STATE/usta.sha" && "$(cat "$STATE/usta.sha")" == "$cur" && -f "$d/.next/BUILD_ID" && -f "$d/.env" ]]; then
    say "[=] usta-berber $cur zaten derlenmiş"; usta_owner_seed || true; kur_usta_pm2; return $?
  fi
  if [[ ! -f "$d/.env" ]]; then
    umask 077
    cat >"$d/.env" <<EOF
AUTH_SECRET="$(openssl rand -base64 32)"
AUTH_URL="https://usta-berber.$DOMAIN"
AUTH_TRUST_HOST="true"
NODE_ENV="production"
EOF
    chmod 600 "$d/.env"
    ok "usta-berber/.env yazıldı"
  fi
  run "usta-berber: bağımlılıklar (npm ci)" nice -n 10 env NODE_OPTIONS="--max-old-space-size=$NODE_MEM" NEXT_TELEMETRY_DISABLED=1 timeout 1800 npm ci --no-audit --no-fund || return 1
  run "usta-berber: prisma generate + db push" env NODE_OPTIONS="--max-old-space-size=$NODE_MEM" bash -c \
    "cd '$d' && (./node_modules/.bin/prisma generate && ./node_modules/.bin/prisma db push)" || return 1
  usta_owner_seed
  run "usta-berber: next build" nice -n 10 env NODE_OPTIONS="--max-old-space-size=$NODE_MEM" NEXT_TELEMETRY_DISABLED=1 timeout 2400 bash -c "cd '$d' && ./node_modules/.bin/next build" || return 1
  [[ -f "$d/.next/BUILD_ID" ]] || { err "usta-berber: build çıktısı yok"; return 1; }
  printf '%s' "$cur" >"$STATE/usta.sha"
  pm2 delete usta-berber >/dev/null 2>&1 || true   # yeni derleme eski süreçte yayına girmez
  kur_usta_pm2
}

# Yönetim paneline giriş için ilk OWNER hesabı (uygulamada kayıt CUSTOMER üretir).
# Parola yalnızca /root/gnc-usta-owner.txt içinde tutulur.
usta_owner_seed() {
  local d="$BASE/usta-berber" out rc
  local mail="owner@usta-berber.$DOMAIN"
  local pw
  pw=$(openssl rand -base64 24 | tr -dc 'A-Za-z0-9' | cut -c1-16)
  out=$(cd "$d" && OWNER_MAIL="$mail" OWNER_PW="$pw" "$NODE_BIN" -e '
    const bcrypt = require("bcryptjs");
    const { PrismaClient } = require("@prisma/client");
    const p = new PrismaClient();
    (async () => {
      const email = process.env.OWNER_MAIL, pw = process.env.OWNER_PW;
      const u = await p.user.findFirst({ where: { role: "OWNER" }, select: { email: true } });
      if (u) { console.log("OWNER_EXISTS:" + u.email); return; }
      const hash = await bcrypt.hash(pw, 10);
      await p.user.create({ data: { name: "Isletme Sahibi", email, passwordHash: hash, role: "OWNER" } });
      console.log("OWNER_CREATED:" + email);
    })().catch((e) => { console.error(e); process.exit(1); }).finally(() => p.$disconnect());
  ' 2>>"$LOG"); rc=$?
  if [[ $rc -ne 0 ]]; then
    warn "usta-berber: sahip hesabı doğrulanamadı (log: $LOG)"; return 1
  fi
  case "$out" in
    OWNER_CREATED:*)
      umask 077
      {
        echo "# Usta Berber yönetim paneli"
        echo "Adres : https://usta-berber.$DOMAIN/giris"
        echo "E-posta: $mail"
        echo "Parola : $pw"
      } >/root/gnc-usta-owner.txt
      chmod 600 /root/gnc-usta-owner.txt
      ok "usta-berber: sahip hesabı oluşturuldu — parola: /root/gnc-usta-owner.txt"
      ;;
    OWNER_EXISTS:*)
      if [[ ! -f /root/gnc-usta-owner.txt ]]; then
        umask 077
        {
          echo "# Usta Berber — mevcut OWNER hesabı (parola bilinmiyor)"
          echo "E-posta: ${out#OWNER_EXISTS:}"
          echo "Parolayı sıfırlamak için: sudo bash $0 usta-berber"
        } >/root/gnc-usta-owner.txt
      fi
      ok "usta-berber: sahip hesabı mevcut (${out#OWNER_EXISTS:})"
      ;;
    *) warn "usta-berber: sahip hesabı durumu belirsiz ($out)"; return 1 ;;
  esac
}

kur_usta_pm2() {
  local d="$BASE/usta-berber"
  if pm2 describe usta-berber >/dev/null 2>&1 \
     && [[ "$(curl -s -o /dev/null -w '%{http_code}' -m 6 http://127.0.0.1:3009/ || echo 000)" != "000" ]]; then
    ok "usta-berber :3009 ayakta (yeniden başlatılmadı)"; return 0
  fi
  cat >"$d/ecosystem.config.cjs" <<EOF
module.exports = { apps: [{
  name: "usta-berber", cwd: "$d", script: "$NODE_BIN",
  args: "node_modules/next/dist/bin/next start -p 3009 -H 127.0.0.1",
  interpreter: "none", max_memory_restart: "400M",
  env: { NODE_ENV: "production" },
}]};
EOF
  chmod 600 "$d/ecosystem.config.cjs"
  pm2 delete usta-berber >/dev/null 2>&1 || true
  pm2 start "$d/ecosystem.config.cjs" >/dev/null 2>&1 || { err "usta-berber: pm2 başlatamadı"; return 1; }
  pm2 save >/dev/null 2>&1 || true
  ok "usta-berber :3009 ayakta"
}

# ------------------------------------------------------------------
# 4) NGINX + sertifika
# ------------------------------------------------------------------
kur_nginx() {
  info "== NGINX + sertifika =="
  local src
  src="$(cd "$(dirname "$0")" && pwd)/nginx/yeni-apps.conf"
  [[ -f "$src" ]] || { err "nginx bloğu bulunamadı: $src"; return 1; }
  install -m 644 "$src" "$NGX_AVAIL"
  ln -sf "$NGX_AVAIL" "$NGX_LINK"
  if nginx -t >>"$LOG" 2>&1; then
    systemctl reload nginx && ok "nginx yapılandırması yüklendi"
  else
    rm -f "$NGX_LINK"
    err "nginx -t başarısız — blok devre dışı bırakıldı (log: $LOG)"; return 1
  fi

  command -v certbot >/dev/null 2>&1 || {
    info "certbot kuruluyor"
    apt-get install -y certbot python3-certbot-nginx >>"$LOG" 2>&1 \
      || { err "certbot kurulamadı"; return 1; }
  }

  # Mevcut sertifikadaki adları KORU, yalnızca yenileri ekle: --expand ile
  # verilen -d listesi aksi halde eski adları (db, meyvepatlat…) sertifikadan düşürür.
  local cert_name=gncinc.online n cur
  local -a names=()
  local seen=" "
  add_name() {
    [[ -n "$1" && "$seen" != *" $1 "* ]] && { names+=("$1"); seen+="$1 "; }
  }
  cur=$(certbot certificates --cert-name "$cert_name" 2>/dev/null | sed -n 's/^ *Domains: //p' | head -1)
  for n in $cur; do add_name "$n"; done
  for n in gncinc.online www.gncinc.online crm.gncinc.online randevu.gncinc.online \
           kaloriai.gncinc.online fruitstorm.gncinc.online meyvepatlat.gncinc.online \
           cubiq.gncinc.online petguardian.gncinc.online gridpop.gncinc.online \
           db.gncinc.online cizer.gncinc.online ikimiz.gncinc.online usta-berber.gncinc.online; do
    add_name "$n"
  done
  local -a cargs=()
  for n in "${names[@]}"; do cargs+=(-d "$n"); done

  info "sertifika genişletiliyor (${#names[@]} alan adı)…"
  certbot certonly --nginx --cert-name "$cert_name" --expand --non-interactive \
    --agree-tos -m admin@gncinc.online "${cargs[@]}" >>"$LOG" 2>&1 \
    && { systemctl reload nginx; ok "sertifika ${#names[@]} alan adını kapsıyor"; } \
    || warn "certbot başarısız — HTTP 80 doğrulaması engellenmiş olabilir (log: $LOG)"
}

# ------------------------------------------------------------------
# 5) Doğrulama
# ------------------------------------------------------------------
dogrula() {
  info "== DOĞRULAMA =="
  local p
  for p in 3008 3009; do
    printf '  :%s → %s\n' "$p" "$(curl -s -o /dev/null -w '%{http_code}' -m 8 "http://127.0.0.1:$p/" || echo 000)"
  done
  printf '  cizer dist/index.html → %s\n' "$([[ -f $BASE/cizer/dist/index.html ]] && echo var || echo YOK)"
  local h
  for h in cizer ikimiz usta-berber; do
    printf '  https://%s.%s → %s\n' "$h" "$DOMAIN" \
      "$(curl -sk -o /dev/null -w '%{http_code}' -m 12 "https://$h.$DOMAIN/" || echo 000)"
  done
  pm2 ls | sed -n '1,18p'
}

durum() {
  info "durum"
  [[ -f "$STATE/cizer.sha" ]] && say "  cizer sha : $(cat "$STATE/cizer.sha")" || warn "  cizer kurulmamış"
  [[ -f "$STATE/ikimiz.sha" ]] && say "  ikimiz sha: $(cat "$STATE/ikimiz.sha")" || warn "  ikimiz kurulmamış"
  [[ -f "$STATE/usta.sha" ]] && say "  usta sha  : $(cat "$STATE/usta.sha")" || warn "  usta kurulmamış"
  [[ -L "$NGX_LINK" ]] && ok "  nginx bloğu bağlı" || warn "  nginx bloğu yok"
  dogrula
}

cron_kur() {
  local me; me=$(readlink -f "$0")
  if crontab -l 2>/dev/null | grep -q 'gnc-yeni-apps'; then
    info "cron zaten kurulu"; return 0
  fi
  ( crontab -l 2>/dev/null
    echo "*/10 * * * * /bin/bash $me --guncelle >>$LOG 2>&1 # gnc-yeni-apps"
  ) | crontab - && ok "cron kuruldu (10 dk'da bir otomatik güncelleme)"
}

guncelle() {
  kur_cizer
  kur_ikimiz
  kur_usta
  systemctl reload nginx 2>/dev/null || true
}

need_root

# Aynı anda iki kurulum/derleme çalışmasın (cron + elle tetikleme).
exec 8>"$LOCK"
if ! flock -n 8; then
  if [[ "$MODE" == "--guncelle" || "$MODE" == "--kontrol" ]]; then
    say "[=] başka bir kurulum sürüyor — bu tur atlandı"; exit 0
  fi
  info "başka bir kurulum sürüyor — bitmesi bekleniyor"
  flock 8
fi

case "$MODE" in
  --kontrol) durum; exit 0 ;;
  --guncelle) guncelle; exit 0 ;;
esac

need_disk || exit 1
case "$MODE" in
  cizer) kur_cizer ;;
  ikimiz) kur_ikimiz ;;
  usta-berber|usta) kur_usta ;;
  nginx) kur_nginx ;;
  hepsi)
    kur_cizer
    kur_nginx          # önce nginx: sertifika genişletme HTTP-01'i buradan geçer
    kur_ikimiz
    kur_usta
    cron_kur
    dogrula
    ;;
  *) err "bilinmeyen mod: $MODE"; exit 1 ;;
esac
