#!/bin/bash
# ============================================================================
# GNC ECOSYSTEM — guncelle.sh (v1.1)
# ----------------------------------------------------------------------------
# Tüm GNC servislerini TEK KOMUTLA güncel sürüme getirir:
#   1. 8 depoyu da git pull ile ilerletir
#   2. Bağımlılıkları tazeler (bun install)
#   3. Prisma şemalarını DB'ye uygular (db push) — veri KAYBETMEZ
#   4. RAM EMNİYETİ: derlenecek servisler ÖNCE DURDURULUR, sonra derleme yapılır
#      (1GB RAM'li sunucuda 8 servis çalışırken Turbopack derlemesi DONAR —
#      kurulum.sh'in başına gelen buydu). timeout ile asılma koruması,
#      .next.prev rollback'u ile eski sürüm korunur.
#   5. pm2 süreçleri geri başlatılır (derleme PATLAMIŞSA bile — eski sürümle)
#
# Kullanım:
#   sudo bash /opt/gnc/gnc-inc/deploy/guncelle.sh
#   sudo bash /opt/gnc/gnc-inc/deploy/guncelle.sh gnc-erp   # tek servisi güncelle
#
# Not: .env dosyalarına DOKUNMAZ — parolalar ve gizli ayarlar korunur.
# ============================================================================
set -uo pipefail

BASE_DIR="/opt/gnc"
REPOS=(gnc-inc gnc-erp randevu kaloriai fruitstorm cubiq petguardian gridpop)
BUILD_REPOS=(gnc-inc gnc-erp kaloriai fruitstorm)   # next build üretenler
PRISMA_REPOS=(gnc-inc gnc-erp kaloriai fruitstorm cubiq)  # db push edenler

# Depo → bağlı pm2 süreçleri (gnc-inc mini-landing'leri 3006/3007'yi besler)
declare -A RESTART_WITH=(
  [gnc-inc]="gnc-inc petguardian gridpop"
  [gnc-erp]="gnc-erp"
  [randevu]="randevu"
  [kaloriai]="kaloriai"
  [fruitstorm]="fruitstorm"
  [cubiq]="cubiq"
  [petguardian]="petguardian"
  [gridpop]="gridpop"
)

info()  { echo -e "\033[0;32m[+]\033[0m $*"; }
warn()  { echo -e "\033[0;33m[!]\033[0m $*"; }
err()   { echo -e "\033[0;31m[x]\033[0m $*" >&2; }

[[ $EUID -eq 0 ]] || { err "Root olarak çalıştırın: sudo bash $0"; exit 1; }

# Aynı anda iki güncelleme çalışmasın (RAM + dosya yarışı + çift pm2 restart).
# Kilit adı oto-guncelle.sh ve bekci.sh ile ORTAK — üçü birbirini görür.
exec 9>/var/lock/gnc-update.lock
if ! flock -n 9; then
  err "Başka bir güncelleme hâlâ çalışıyor — bitmesini bekleyin."
  err "Kilitli kaldıysa: sudo fuser -k /var/lock/gnc-update.lock"
  exit 1
fi

export BUN_INSTALL="/root/.bun"
export PATH="$BUN_INSTALL/bin:$PATH"
command -v bun >/dev/null || { export BUN_INSTALL="$HOME/.bun"; export PATH="$BUN_INSTALL/bin:$PATH"; }

# Tek servis modu
ONLY="${1:-}"
if [[ -n "$ONLY" ]]; then
  REPOS=("$ONLY")
  BUILD_REPOS=($(printf '%s\n' "${BUILD_REPOS[@]}" | grep -x "$ONLY" || true))
  PRISMA_REPOS=($(printf '%s\n' "${PRISMA_REPOS[@]}" | grep -x "$ONLY" || true))
  info "Tek servis modu: $ONLY"
fi

# Mavi-yeşil ERP modu: gnc-erp bu scriptle derlenmez/durdurulmaz.
# Kesintisiz yayın için: sudo /usr/local/bin/gnc-erp-mavi-yesil
if [[ -f /var/lib/gnc/erp-slot ]]; then
  REPOS=($(printf '%s\n' "${REPOS[@]:-}" | grep -vx gnc-erp || true))
  BUILD_REPOS=($(printf '%s\n' "${BUILD_REPOS[@]:-}" | grep -vx gnc-erp || true))
  PRISMA_REPOS=($(printf '%s\n' "${PRISMA_REPOS[@]:-}" | grep -vx gnc-erp || true))
  warn "gnc-erp mavi-yeşil ile yönetiliyor — bu turda atlandı"
  if [[ ${#REPOS[@]} -eq 0 ]]; then
    info "Güncellenecek başka servis yok. ERP için: sudo /usr/local/bin/gnc-erp-mavi-yesil"
    exit 0
  fi
fi

info "GNC güncelleme başladı — $(date)"

# ----------------------------------------------------------------------------
# 1) Depoları ilerlet
# ----------------------------------------------------------------------------
for r in "${REPOS[@]}"; do
  d="$BASE_DIR/$r"
  if [[ ! -d "$d/.git" ]]; then
    warn "$r: $d altında depo yok — atlanıyor"
    continue
  fi
  info "$r: git pull…"
  git -C "$d" pull --ff-only || warn "$r: çakışma/elle değişiklik — atlandı (inceleyin: git -C $d status)"
done

# ----------------------------------------------------------------------------
# 2) Bağımlılıklar
# ----------------------------------------------------------------------------
for r in "${REPOS[@]}"; do
  d="$BASE_DIR/$r"
  [[ -d "$d/.git" ]] || continue
  [[ -f "$d/package.json" ]] || continue
  info "$r: bun install…"
  ( cd "$d" && bun install )
done

# ----------------------------------------------------------------------------
# 3) Prisma şemaları (idempotent — veri kaybı yok)
# ----------------------------------------------------------------------------
for r in "${PRISMA_REPOS[@]}"; do
  d="$BASE_DIR/$r"
  [[ -f "$d/prisma/schema.prisma" ]] || continue
  info "$r: prisma db push…"
  ( cd "$d" && bunx prisma generate >/dev/null 2>&1 && bunx prisma db push )
done

# ----------------------------------------------------------------------------
# 4) Üretim derlemeleri — RAM EMNİYETİ + timeout + rollback
# ----------------------------------------------------------------------------
TOTAL_MB=$(awk '/MemTotal/ {printf "%d", $2/1024}' /proc/meminfo)
BUILD_MEM=2048; [[ $TOTAL_MB -le 2048 ]] && BUILD_MEM=1024
BUILD_TIMEOUT=30; [[ $TOTAL_MB -le 2048 ]] && BUILD_TIMEOUT=60   # dk — düşük RAM'de derlemeler uzundur

# Derlenecek repoların servislerini ÖNCE durdur — 8 servis + derleme aynı anda
# RAM'i aşınca derleme DONMUŞ GİBİ kilitlenir (swap thrash; OOM işçiyi öldürür,
# next build habersiz bekler). Servisler aşağıda geri başlatılacak.
STOPPED=()
RESTART_DONE=0

# Durdurulan servisleri HER durumda geri getir: normal bitiş, hata, Ctrl-C,
# terminal kapanması/SIGHUP, SSH kopması. Aksi halde güncelleme yarıda kalınca
# servisler KAPALI kalır ve nginx 502 vermeye başlar (yaşandı).
geri_getir() {
  [[ $RESTART_DONE -eq 1 ]] && return 0
  [[ ${#STOPPED[@]} -eq 0 ]] && return 0
  command -v pm2 >/dev/null 2>&1 || return 0
  RESTART_DONE=1
  info "pm2: durdurulan servisler geri başlatılıyor: ${STOPPED[*]}"
  for svc in "${STOPPED[@]}"; do
    pm2 restart "$svc" --update-env >/dev/null 2>&1 \
      || pm2 start "$svc" >/dev/null 2>&1 \
      || warn "$svc başlatılamadı — elle: pm2 start $svc"
  done
  pm2 save >/dev/null 2>&1 || true
}
trap 'geri_getir' EXIT
trap 'geri_getir; exit 130' INT TERM HUP

for r in "${BUILD_REPOS[@]}"; do
  [[ -d "$BASE_DIR/$r" ]] || continue
  for svc in ${RESTART_WITH[$r]}; do
    if command -v pm2 >/dev/null && pm2 describe "$svc" >/dev/null 2>&1; then
      pm2 stop "$svc" >/dev/null 2>&1 || true
      STOPPED+=("$svc")
    fi
  done
done
if [[ ${#STOPPED[@]} -gt 0 ]]; then
  info "RAM emniyeti — derleme süresince durduruldu (sonda geri gelecek): ${STOPPED[*]}"
  info "(bu arada nginx 502 verir — normal, derleme bitince yayına döner)"
fi

BUILD_FAILED=()
for r in "${BUILD_REPOS[@]}"; do
  d="$BASE_DIR/$r"
  [[ -d "$d" ]] || continue
  # KaloriAI: middleware.ts derlemeyi bozuyor — kaldır (repo içi dev script de aynısını yapar)
  [[ "$r" == "kaloriai" ]] && rm -f "$d/src/middleware.ts" || true
  info "$r: next build (en çok ${BUILD_TIMEOUT} dk)…"
  # Güvenli derleme: eski .next'i sakla → başarısızsa/timeout'ta GERİ AL
  rm -rf "$d/.next.prev"
  [[ -d "$d/.next" ]] && mv "$d/.next" "$d/.next.prev"
  # NEXT_PUBLIC_* DERLEME anında gömülür → üretimde servis linkleri prod alan adlarına çözülür
  # timeout -k 30s: TERM'i yok sayan next.js süreci 30 sn sonra SIGKILL alır
  # (yoksa timeout sonsuza kadar bekler ve kilidi saatlerce tutar)
  if ( cd "$d" && nice -n 10 ionice -c2 -n7 timeout -k 30s "${BUILD_TIMEOUT}m" env \
       NODE_OPTIONS=--max-old-space-size=$BUILD_MEM NEXT_TELEMETRY_DISABLED=1 \
       NEXT_PUBLIC_SERVICES_MODE=production node_modules/.bin/next build ); then  # node runtime — `bunx` React SSR prerender'ı kırıyor
    if [[ -d "$d/.next/standalone" ]]; then
      cp -r "$d/.next/static" "$d/.next/standalone/.next/"
      if [[ -d "$d/public" ]]; then cp -r "$d/public" "$d/.next/standalone/"; fi
      # Prisma sorgu motoru (.node) izleme ağacına düşmezse diye emniyet kopyası
      for pkg in .prisma @prisma; do
        if [[ -d "$d/node_modules/$pkg" && ! -d "$d/.next/standalone/node_modules/$pkg" ]]; then
          cp -r "$d/node_modules/$pkg" "$d/.next/standalone/node_modules/$pkg"
        fi
      done
    fi
    # Derleme "başarılı" görünse de yarım kalabilir (OOM, timeout, kesilen süreç).
    # BUILD_ID veya pm2'nin çalıştırdığı standalone/server.js yoksa eski sürüme dön.
    if [[ ! -f "$d/.next/BUILD_ID" || ! -f "$d/.next/standalone/server.js" ]]; then
      err "$r: derleme çıktısı EKSİK (BUILD_ID / standalone/server.js yok) — ESKİ derleme geri alınıyor"
      rm -rf "$d/.next"; [[ -d "$d/.next.prev" ]] && mv "$d/.next.prev" "$d/.next"
      BUILD_FAILED+=("$r")
      continue
    fi
    rm -rf "$d/.next.prev"
    info "$r: derleme tamam"
  else
    err "$r: derleme başarısız ya da ${BUILD_TIMEOUT} dk içinde bitmedi — ESKİ derleme geri alınıyor"
    rm -rf "$d/.next"; [[ -d "$d/.next.prev" ]] && mv "$d/.next.prev" "$d/.next"
    BUILD_FAILED+=("$r")
  fi
done

# ----------------------------------------------------------------------------
# 5) Yeniden başlat — durdurulan HER servis geri gelir (derleme patlamışsa ESKİ
#    sürümüyle). Yalnız GNC servislerine dokunulur — yabancı pm2 süreçlerine değil.
# ----------------------------------------------------------------------------
if command -v pm2 >/dev/null; then
  geri_getir
  if [[ -n "$ONLY" ]] && [[ ${#STOPPED[@]} -eq 0 ]]; then
    info "pm2: $ONLY yeniden başlatılıyor…"
    pm2 restart "$ONLY" --update-env >/dev/null 2>&1 || warn "$ONLY pm2'de değil"
  elif [[ -f /opt/gnc/ecosystem.config.cjs ]]; then
    # Derleme yapılmamış kardeşleri de tazele (prisma db push sonrası)
    while read -r svc; do
      [[ -z "$svc" ]] && continue
      pm2 restart "$svc" --update-env >/dev/null 2>&1 \
        || warn "$svc pm2'de değil — atlandı (kurulu değil olabilir)"
    done < <(node -e '
      try{const c=require("/opt/gnc/ecosystem.config.cjs");
      (c.apps||[]).forEach(a=>console.log(a.name))}catch{}' 2>/dev/null || true)
  fi
  pm2 save >/dev/null 2>&1 || true
else
  warn "pm2 bulunamadı — systemd kullanan dağıtımlarda: systemctl restart gnc-*.service"
fi

# ----------------------------------------------------------------------------
# 6) Sağlık kontrolü
# ----------------------------------------------------------------------------
info "Sağlık kontrolü…"
sleep 4
PORTS=(3000 3001 3002 3003 3004 3005 3006 3007)
NAMES=(gnc-inc gnc-erp randevu kaloriai fruitstorm cubiq petguardian gridpop)
if [[ -n "$ONLY" ]]; then
  PORTS=(); NAMES=()
  case "$ONLY" in
    gnc-inc)     PORTS=(3000 3006 3007); NAMES=(gnc-inc petguardian gridpop) ;;
    gnc-erp)     PORTS=(3001); NAMES=(gnc-erp) ;;
    randevu)     PORTS=(3002); NAMES=(randevu) ;;
    kaloriai)    PORTS=(3003); NAMES=(kaloriai) ;;
    fruitstorm)  PORTS=(3004); NAMES=(fruitstorm) ;;
    cubiq)       PORTS=(3005); NAMES=(cubiq) ;;
    petguardian) PORTS=(3006); NAMES=(petguardian) ;;
    gridpop)     PORTS=(3007); NAMES=(gridpop) ;;
  esac
fi
for i in "${!PORTS[@]}"; do
  code=$(curl -s -o /dev/null -w "%{http_code}" -m 6 "http://127.0.0.1:${PORTS[$i]}/" || echo 000)
  if [[ "$code" =~ ^[23] ]]; then info ":${PORTS[$i]} ${NAMES[$i]} → HTTP $code ✓"
  else warn ":${PORTS[$i]} ${NAMES[$i]} → HTTP $code (pm2 logs ${NAMES[$i]})"; fi
done

if [[ ${#BUILD_FAILED[@]} -gt 0 ]]; then
  err "Derlemesi başarısız olanlar (ESKİ sürümleriyle yayında): ${BUILD_FAILED[*]}"
  err "Yeniden deneyin (idempotent): sudo bash $0 ${BUILD_FAILED[*]}"
  exit 1
fi

info "GÜNCELLEME TAMAMLANDI — $(date)"
