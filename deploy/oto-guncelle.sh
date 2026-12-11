#!/bin/bash
# ============================================================================
# GNC ECOSYSTEM — oto-guncelle.sh (v1.1) — OTOMATİK DAĞITIM
# ----------------------------------------------------------------------------
# Git push'ladığınızda sunucu kendini GÜNCELLER (cron: 10 dakikada bir):
#   1. Depoları `git fetch` ile yoklar — yeni commit yoksa HIZLI çıkış (yoğunluk yok)
#   2. RAM EMNİYETİ: derlenecek repoların pm2 servisleri derleme öncesi
#      DURDURULUR (1GB RAM'li sunucuda 8 servis çalışırken Turbopack
#      derlemesi DONAR — kurulum.sh'in başına gelen buydu) ve derleme
#      timeout'a alınır (donarsa kilit sonsuza kadar tutulamaz).
#   3. Güncellenen depoları SIRAYLA: pull → bun install → prisma db push → build
#   4. Güvenli derleme: eski .next yedeği alınır; derleme patlarsa ESKİ sürüm
#      geri gelir ve mevcut yayın kesilmez (rollback)
#   5. Etkilenen pm2 süreçleri yeniden başlatılır (derleme PATLAMIŞSA bile —
#      eski sürümle geri dönerler)
#   6. Sağlık kontrolü: port yanıt vermezse bir kez daha restart + CRITICAL log
#
# Yayınlamak için sunucuda HİÇBİR ŞEY yapmayın — sadece:
#     git push origin main
#
# Günlük:   /var/log/gnc/oto-guncelle.log
# Elle zorla: sudo /usr/local/bin/gnc-oto-guncelle   (beklemeden hemen çalıştır)
# Durum:    sudo bash /opt/gnc/gnc-inc/deploy/servis.sh durum
#
# UYARI: Sunucuda elle dosya düzenlemeyin — otomatik dağıtım Git'ten gelir,
#        elle değişiklikler `git reset --hard` ile KAYBOLUR (.env hariç —
#        .env takip edilmediği için her zaman korunur).
# ============================================================================
set -uo pipefail

BASE_DIR="/opt/gnc"
LOG_TAG="[oto-guncelle]"
LOCK_FILE="/var/lock/gnc-update.lock"

# Depo → pm2 süreçleri haritası (gnc-inc mini-landing'leri 3006/3007'yi besler)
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
# Depo → sağlık portu
declare -A PORT_OF=(
  [gnc-inc]=3000 [gnc-erp]=3001 [randevu]=3002 [kaloriai]=3003
  [fruitstorm]=3004 [cubiq]=3005 [petguardian]=3006 [gridpop]=3007
)
BUILD_REPOS=(gnc-inc gnc-erp kaloriai fruitstorm)      # next build üretenler
PRISMA_REPOS=(gnc-inc gnc-erp kaloriai fruitstorm cubiq)  # db push edenler

log()  { echo "$(date '+%F %T') $LOG_TAG $*"; }
warn() { echo "$(date '+%F %T') $LOG_TAG [!] $*"; }
err()  { echo "$(date '+%F %T') $LOG_TAG [x] $*" >&2; }

mkdir -p /var/log/gnc   # build.log ve cron loglari buraya

export BUN_INSTALL="/root/.bun"
export PATH="$BUN_INSTALL/bin:$PATH"
command -v bun >/dev/null 2>&1 || { export BUN_INSTALL="$HOME/.bun"; export PATH="$BUN_INSTALL/bin:$PATH"; }

# --- ASKIDA KALAN DERLEME TEMİZLİĞİ -----------------------------------------
# GNU `timeout` TERM gönderir; `--kill-after` verilmezse çocuk süreç TERM'i
# yok saydığında SONSUZA KADAR bekler. Next.js tam bunu yaptı: 60 dk sonra
# TERM aldı, ölmedi, kilit 2+ saat elde kaldı ve her cron turu "Başka bir
# dağıtım sürüyor" deyip çıktı. 70 dk'yı aşan build = kesin takılmış.
STUCK_SECS="${GNC_BUILD_STUCK_SECS:-4200}"   # 70 dk
for pid in $(pgrep -f "next build" 2>/dev/null); do
  et=$(ps -o etimes= -p "$pid" 2>/dev/null | tr -d ' ')
  [[ -z "$et" ]] && continue
  (( et > STUCK_SECS )) || continue
  warn "askıya takılmış derleme: PID $pid ($((et/60)) dk) — zorla kapatılıyor"
  pkill -KILL -f "next build" 2>/dev/null || true
  sleep 3   # kilit sahibi script'in düşüp kilidi bırakmasını bekle
done

# --- Kilidi al — başka bir oto-guncelle koşuyorsa sessiz çık; bekci de bu
# --- kilidi görür ve dağıtım sırasında müdahale etmez.
exec 9>"$LOCK_FILE"
# bekci (5 dk) ile aynı dakikaya denk geliyoruz; kısa süreli kilit için bekle.
# 2 dakikadan uzun sürerse gerçek bir derleme vardır, bu turu atla.
if ! flock -w 120 9; then
  log "Kilit 2 dk içinde alınamadı — süren derleme var, bu tur atlanıyor."
  exit 0
fi

# ---------------------------------------------------------------------------
# 1) Yeni commit var mı? (tüm depolar fetch — ucuz ve hızlı)
# ---------------------------------------------------------------------------
UPDATED=()
for r in "${!RESTART_WITH[@]}"; do
  d="$BASE_DIR/$r"
  # Depo yoksa sessizce atlamak, siteyi sonsuza kadar eski sürümde bırakıyordu
  # (randevu'nun canlıda 2 sürüm geride kalması bu yüzdendi). randevu yeniden
  # klonlanır; .env yoksa varsayılanı yazılır (parola/ayar içermez).
  if [[ "$r" == "randevu" && ! -d "$d/.git" ]]; then
    warn "$r: git deposu yok — yeniden klonlanıyor"
    if [[ -d "$d" && -n "$(ls -A "$d" 2>/dev/null)" ]]; then
      mv "$d" "$d.eski.$(date +%s)" || { err "$r: eski dizin taşınamadı"; continue; }
    fi
    git clone -q https://github.com/kaancetin3141/randevu.git "$d" \
      || { err "$r: klonlanamadı"; continue; }
    [[ -f "$d/.env" ]] || printf 'CRM_BASE_URL=http://127.0.0.1:3001\nBASE_DOMAIN=gncinc.online\n' >"$d/.env"
  fi
  [[ -d "$d/.git" ]] || continue
  if ! git -C "$d" fetch origin main --quiet 2>/dev/null; then
    warn "$r: fetch başarısız (ağ?) — bu tur atlanıyor"
    continue
  fi
  behind=$(git -C "$d" rev-list --count HEAD..origin/main 2>/dev/null || echo 0)
  if [[ "$behind" -gt 0 ]]; then
    UPDATED+=("$r")
    log "$r: $behind yeni commit bulundu"
  fi
done

if [[ ${#UPDATED[@]} -eq 0 ]]; then
  exit 0   # sessiz — log şişirmesin
fi
log "Güncellenecek depolar: ${UPDATED[*]}"

# Mavi-yeşil ERP modu: gnc-erp artık oto-guncelle tarafından derlenmez
# (kesintisiz yayını /usr/local/bin/gnc-erp-mavi-yesil cron'u yapar).
if [[ -f /var/lib/gnc/erp-slot ]]; then
  _new_updated=()
  for _r in "${UPDATED[@]:-}"; do
    [[ "$_r" == "gnc-erp" ]] && continue
    [[ -n "$_r" ]] && _new_updated+=("$_r")
  done
  if [[ ${#_new_updated[@]} -ne ${#UPDATED[@]} ]]; then
    warn "gnc-erp mavi-yeşil ile yönetiliyor — oto-guncelle bu repoyu atladı"
  fi
  UPDATED=()
  for _r in "${_new_updated[@]:-}"; do [[ -n "$_r" ]] && UPDATED+=("$_r"); done
  if [[ ${#UPDATED[@]} -eq 0 ]]; then exit 0; fi
fi

TOTAL_MB=$(awk '/MemTotal/ {printf "%d", $2/1024}' /proc/meminfo)
BUILD_MEM=2048; [[ $TOTAL_MB -le 2048 ]] && BUILD_MEM=1024
# 1GB'in altinda heap'i kucult: swap'a daha az tasar, OOM riski duser
[[ $TOTAL_MB -le 1200 ]] && BUILD_MEM=768
BUILD_TIMEOUT=30; [[ $TOTAL_MB -le 2048 ]] && BUILD_TIMEOUT=60   # dk

# ---------------------------------------------------------------------------
# 2) RAM EMNİYETİ — derlenecek repoların servislerini ÖNCE durdur, sonra
#    boş RAM'e bak. (Durdurmadan bakılırsa 8 servis çalışan 1GB sunucuda
#    boş RAM nadiren 600MB üstü olur → güncelleme sonsuza dek ertelenir;
#    ya da derleme donar.) Erteleme gerekirse durdurulanlar GERİ başlatılır.
# ---------------------------------------------------------------------------
TO_BUILD=()
for r in "${UPDATED[@]}"; do
  printf '%s\n' "${BUILD_REPOS[@]}" | grep -qx "$r" && TO_BUILD+=("$r")
done

STOPPED=()
RESTART_DONE=0

# Durdurulan servisleri HER durumda geri getir (hata, Ctrl-C, SIGHUP, OOM).
# Aksi halde bu script yarida kalinca servisler KAPALI kalir -> nginx 502.
geri_getir() {
  [[ $RESTART_DONE -eq 1 ]] && return 0
  [[ ${#STOPPED[@]} -eq 0 ]] && return 0
  command -v pm2 >/dev/null 2>&1 || return 0
  RESTART_DONE=1
  log "pm2: durdurulan servisler geri baslatiliyor: ${STOPPED[*]}"
  for svc in "${STOPPED[@]}"; do
    pm2 restart "$svc" --update-env >/dev/null 2>&1 \
      || pm2 start "$svc" >/dev/null 2>&1 \
      || err "$svc baslatilamadi - elle: pm2 start $svc"
  done
  pm2 save >/dev/null 2>&1 || true
}
trap 'geri_getir' EXIT
trap 'geri_getir; exit 130' INT TERM HUP

pm2_ok=1
command -v pm2 >/dev/null 2>&1 || pm2_ok=0
if [[ $pm2_ok -eq 1 ]]; then
  for r in "${TO_BUILD[@]}"; do
    for svc in ${RESTART_WITH[$r]}; do
      if pm2 describe "$svc" >/dev/null 2>&1; then
        pm2 stop "$svc" >/dev/null 2>&1 || true
        STOPPED+=("$svc")
      fi
    done
  done
fi
if [[ ${#STOPPED[@]} -gt 0 ]]; then
  log "RAM emniyeti — derleme süresince durduruldu: ${STOPPED[*]} (sonda geri gelecek)"
fi

FREE_MB=$(awk '/MemAvailable/ {printf "%d", $2/1024}' /proc/meminfo)
SWAP_FREE_MB=$(awk '/SwapFree/ {printf "%d", $2/1024}' /proc/meminfo)
# 909MB'lik t3.micro'da 8 servis calisirken MemAvailable 200-350MB arasindadir;
# eski 450MB esigi HIC saglanmiyordu -> otomatik dagitim sonsuza dek erteleniyordu.
# 4GB swap oldugu icin 200MB yeterli: derleme yavaslar ama tamamlanir.
MIN_FREE_MB="${GNC_MIN_FREE_MB:-200}"
if [[ $FREE_MB -lt $MIN_FREE_MB ]]; then
  if [[ -n "${GNC_BUILD_FORCE:-}" ]]; then
    warn "Boş RAM ${FREE_MB}MB < ${MIN_FREE_MB}MB ama GNC_BUILD_FORCE=1 — devam ediliyor"
  else
    warn "Boş RAM ${FREE_MB}MB (<${MIN_FREE_MB}MB) — bu tur erteleniyor; durdurulan servisler geri başlatılıyor"
    warn "Hemen denemek icin: sudo GNC_BUILD_FORCE=1 /usr/local/bin/gnc-oto-guncelle"
    geri_getir
    exit 0
  fi
fi
if [[ $SWAP_FREE_MB -lt 400 ]]; then
  warn "Swap neredeyse dolu (${SWAP_FREE_MB}MB bos) — bu tur erteleniyor"
  geri_getir
  exit 0
fi
log "RAM: ${FREE_MB}MB bos, swap: ${SWAP_FREE_MB}MB bos — derlemeye baslaniyor"

# ---------------------------------------------------------------------------
# 3) Güncellenen depoları SIRAYLA derle (paralel YOK — düşük RAM dostu)
# ---------------------------------------------------------------------------
FAILED=()
for r in "${UPDATED[@]}"; do
  d="$BASE_DIR/$r"
  log "$r: uygulanıyor…"
  git -C "$d" reset --hard origin/main --quiet || { err "$r: reset başarısız"; FAILED+=("$r"); continue; }

  # KaloriAI: middleware.ts derlemeyi bozuyor — yeniden kaldır (kurulum'daki gibi)
  [[ "$r" == "kaloriai" ]] && rm -f "$d/src/middleware.ts"

  if [[ -f "$d/package.json" ]]; then
    ( cd "$d" && bun install --silent ) >/dev/null 2>&1 \
      || warn "$r: bun install uyarısı (devam)"
  fi

  # Prisma şeması (idempotent — veri kaybı yok)
  if printf '%s\n' "${PRISMA_REPOS[@]}" | grep -qx "$r" && [[ -f "$d/prisma/schema.prisma" ]]; then
    ( cd "$d" && bunx prisma generate >/dev/null 2>&1 && bunx prisma db push ) \
      || { err "$r: prisma db push başarısız"; FAILED+=("$r"); continue; }
  fi

  # Güvenli next build: eski .next'i sakla → derle (timeout'lu) → patlarsa geri al
  if printf '%s\n' "${BUILD_REPOS[@]}" | grep -qx "$r"; then
    rm -rf "$d/.next.prev"
    [[ -d "$d/.next" ]] && mv "$d/.next" "$d/.next.prev"
    # NEXT_PUBLIC_* DERLEME anında gömülür → üretimde servis linkleri prod alan adlarına çözümlenir
    # nice/ionice: derleme CPU ve diskte dusuk oncelikli calissin, siteler
    # yavaslamasin (1 CPU'lu t3.micro'da fark belirgin).
    # timeout -k: TERM'i yok sayan süreç 30 sn sonra SIGKILL alır. Bu olmadan
    # derleme asılı kalıyor ve kilidi saatlerce tutuyordu.
    if ( cd "$d" && nice -n 10 ionice -c2 -n7 timeout -k 30s "${BUILD_TIMEOUT}m" env NODE_OPTIONS=--max-old-space-size=$BUILD_MEM \
         NEXT_TELEMETRY_DISABLED=1 NEXT_PUBLIC_SERVICES_MODE=production \
         node_modules/.bin/next build ) >>/var/log/gnc/build.log 2>&1; then
      if [[ -d "$d/.next/standalone" ]]; then
        cp -r "$d/.next/static" "$d/.next/standalone/.next/"
        [[ -d "$d/public" ]] && cp -r "$d/public" "$d/.next/standalone/"
        # Prisma sorgu motoru (.node) izleme ağacına düşmezse diye emniyet kopyası
        for pkg in .prisma @prisma; do
          if [[ -d "$d/node_modules/$pkg" && ! -d "$d/.next/standalone/node_modules/$pkg" ]]; then
            cp -r "$d/node_modules/$pkg" "$d/.next/standalone/node_modules/$pkg"
          fi
        done
      fi
      # Yarim derleme korumasi: BUILD_ID veya standalone/server.js yoksa
      # "basarili" sayma, eski surume don.
      if [[ ! -f "$d/.next/BUILD_ID" || ! -f "$d/.next/standalone/server.js" ]]; then
        err "$r: derleme ciktisi EKSIK (BUILD_ID/standalone yok) - eski surum geri aliniyor"
        rm -rf "$d/.next"; [[ -d "$d/.next.prev" ]] && mv "$d/.next.prev" "$d/.next"
        FAILED+=("$r"); continue
      fi
      rm -rf "$d/.next.prev"
      log "$r: derleme TAMAM"
    else
      err "$r: derleme BAŞARISIZ/timeout (${BUILD_TIMEOUT} dk) — eski sürüm geri alınıyor (rollback)"
      rm -rf "$d/.next"; [[ -d "$d/.next.prev" ]] && mv "$d/.next.prev" "$d/.next"
      FAILED+=("$r"); continue
    fi
  fi
done

# ---------------------------------------------------------------------------
# 4) Etkilenen süreçleri yeniden başlat. Derlemesi PATLAMIŞ depoların
#    servisleri de dahil — durdurulmuşlardı, ESKİ derlemeleriyle geri
#    gelmek zorundalar (yoksa yayından düşük kalırlar).
# ---------------------------------------------------------------------------
TO_RESTART=()
for r in "${UPDATED[@]}"; do
  for svc in ${RESTART_WITH[$r]}; do
    if [[ $pm2_ok -eq 1 ]] && pm2 describe "$svc" >/dev/null 2>&1; then
      TO_RESTART+=("$svc")
    elif printf '%s\n' "${STOPPED[@]:-}" | grep -qx "$svc"; then
      TO_RESTART+=("$svc")
    fi
  done
done

if [[ ${#TO_RESTART[@]} -gt 0 && $pm2_ok -eq 1 ]]; then
  log "pm2 restart: ${TO_RESTART[*]}"
  for svc in "${TO_RESTART[@]}"; do
    pm2 restart "$svc" --update-env >/dev/null 2>&1 \
      || pm2 start "$svc" >/dev/null 2>&1 \
      || err "$svc başlatılamadı — elle: pm2 start $svc"
  done
  pm2 save >/dev/null 2>&1 || true
  RESTART_DONE=1   # trap'in tekrar restart etmesini engelle
else
  [[ ${#TO_RESTART[@]} -eq 0 ]] && log "Yeniden başlatılacak süreç yok"
fi

# ---------------------------------------------------------------------------
# 5) Sağlık kontrolü — bir kez daha restart, hâlâ düşükse CRITICAL
# ---------------------------------------------------------------------------
sleep 6
for r in "${UPDATED[@]}"; do
  [[ $pm2_ok -eq 1 ]] || break
  port="${PORT_OF[$r]:-}"
  [[ -z "$port" ]] && continue
  code=$(curl -s -o /dev/null -w "%{http_code}" -m 8 "http://127.0.0.1:$port/" || echo 000)
  if [[ "$code" =~ ^[23] ]]; then
    log ":$port $r → HTTP $code — YAYINDA"
  else
    warn ":$port $r → HTTP $code — bir kez daha deneniyor"
    for svc in ${RESTART_WITH[$r]}; do pm2 restart "$svc" >/dev/null 2>&1; done
    sleep 8
    code=$(curl -s -o /dev/null -w "%{http_code}" -m 8 "http://127.0.0.1:$port/" || echo 000)
    if [[ "$code" =~ ^[23] ]]; then
      log ":$port $r → kurtarıldı (HTTP $code)"
    else
      err ":$port $r → HÂLÂ DÜŞÜK (HTTP $code). Elle bakın: pm2 logs ${RESTART_WITH[$r]}"
    fi
  fi
done

log "Tur tamamlandı. (başarısız: ${FAILED[*]:-yok})"
