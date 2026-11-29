#!/bin/bash
# ============================================================================
# GNC ECOSYSTEM — oto-guncelle.sh (v1.0) — OTOMATİK DAĞITIM
# ----------------------------------------------------------------------------
# Git push'ladığınızda sunucu kendini GÜNCELLER (cron: 10 dakikada bir):
#   1. Depoları `git fetch` ile yoklar — yeni commit yoksa HIZLI çıkış (yoğunluk yok)
#   2. Güncellenen depoları SIRAYLA: pull → bun install → prisma db push → build
#   3. Güvenli derleme: eski .next yedeği alınır; derleme patlarsa ESKİ sürüm
#      geri gelir ve mevcut yayın kesilmez (rollback)
#   4. Sadece etkilenen pm2 süreçleri yeniden başlatılır (kesinti en aza iner)
#   5. Sağlık kontrolü: port yanıt vermezse bir kez daha restart + CRITICAL log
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
)
# Depo → sağlık portu
declare -A PORT_OF=(
  [gnc-inc]=3000 [gnc-erp]=3001 [randevu]=3002 [kaloriai]=3003
  [fruitstorm]=3004 [cubiq]=3005
)
BUILD_REPOS=(gnc-inc gnc-erp kaloriai fruitstorm)      # next build üretenler
PRISMA_REPOS=(gnc-inc gnc-erp kaloriai fruitstorm cubiq)  # db push edenler

log()  { echo "$(date '+%F %T') $LOG_TAG $*"; }
warn() { echo "$(date '+%F %T') $LOG_TAG [!] $*"; }
err()  { echo "$(date '+%F %T') $LOG_TAG [x] $*" >&2; }

export BUN_INSTALL="/root/.bun"
export PATH="$BUN_INSTALL/bin:$PATH"
command -v bun >/dev/null 2>&1 || { export BUN_INSTALL="$HOME/.bun"; export PATH="$BUN_INSTALL/bin:$PATH"; }

# --- Kilidi al — başka bir oto-guncelle koşuyorsa sessiz çık; bekci de bu
# --- kilidi görür ve dağıtım sırasında müdahale etmez.
exec 9>"$LOCK_FILE"
if ! flock -n 9; then
  log "Başka bir dağıtım sürüyor — çıkılıyor."
  exit 0
fi

# ---------------------------------------------------------------------------
# 1) Yeni commit var mı? (tüm depolar fetch — ucuz ve hızlı)
# ---------------------------------------------------------------------------
UPDATED=()
for r in "${!RESTART_WITH[@]}"; do
  d="$BASE_DIR/$r"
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

# ---------------------------------------------------------------------------
# 2) Kaynak kontrolü — düşük RAM'de derlemeyi sonraki tura ertele
# ---------------------------------------------------------------------------
FREE_MB=$(awk '/MemAvailable/ {printf "%d", $2/1024}' /proc/meminfo)
if [[ $FREE_MB -lt 600 ]]; then
  warn "Boş RAM ${FREE_MB}MB (<600MB) — derleme sonraki tura ertelendi"
  exit 0
fi
TOTAL_MB=$(awk '/MemTotal/ {printf "%d", $2/1024}' /proc/meminfo)
BUILD_MEM=2048; [[ $TOTAL_MB -le 2048 ]] && BUILD_MEM=1024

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

  # Güvenli next build: eski .next'i sakla → derle → patlarsa geri al
  if printf '%s\n' "${BUILD_REPOS[@]}" | grep -qx "$r"; then
    rm -rf "$d/.next.prev"
    [[ -d "$d/.next" ]] && mv "$d/.next" "$d/.next.prev"
    # NEXT_PUBLIC_* DERLEME anında gömülür → üretimde servis linkleri prod alan adlarına çözümlenir
    if ( cd "$d" && NODE_OPTIONS=--max-old-space-size=$BUILD_MEM \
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
      rm -rf "$d/.next.prev"
      log "$r: derleme TAMAM"
    else
      err "$r: derleme BAŞARISIZ — eski sürüm geri alınıyor (rollback)"
      rm -rf "$d/.next"; [[ -d "$d/.next.prev" ]] && mv "$d/.next.prev" "$d/.next"
      FAILED+=("$r"); continue
    fi
  fi
done

# ---------------------------------------------------------------------------
# 4) Sadece etkilenen süreçleri yeniden başlat
# ---------------------------------------------------------------------------
TO_RESTART=()
for r in "${UPDATED[@]}"; do
  # Derlemesi patlayan depo zaten eski build'ini korudu — restart ETME (kesinti olmasın)
  if printf '%s\n' "${FAILED[@]:-}" | grep -qx "$r"; then continue; fi
  for svc in ${RESTART_WITH[$r]}; do
    if pm2 describe "$svc" >/dev/null 2>&1; then
      TO_RESTART+=("$svc")
    fi
  done
done

if [[ ${#TO_RESTART[@]} -gt 0 ]] && command -v pm2 >/dev/null 2>&1; then
  log "pm2 restart: ${TO_RESTART[*]}"
  for svc in "${TO_RESTART[@]}"; do pm2 restart "$svc" --update-env >/dev/null 2>&1; done
  pm2 save >/dev/null 2>&1 || true
else
  [[ ${#TO_RESTART[@]} -eq 0 ]] && log "Yeniden başlatılacak süreç yok"
fi

# ---------------------------------------------------------------------------
# 5) Sağlık kontrolü — bir kez daha restart, hâlâ düşükse CRITICAL
# ---------------------------------------------------------------------------
sleep 6
for r in "${UPDATED[@]}"; do
  printf '%s\n' "${FAILED[@]:-}" | grep -qx "$r" && continue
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

log "Tur tamamlandı."
