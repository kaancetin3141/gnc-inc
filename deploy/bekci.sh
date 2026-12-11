#!/bin/bash
# ============================================================================
# GNC ECOSYSTEM — bekci.sh (v1.0) — SÜREKLİ BEKÇİ (cron: 5 dakikada bir)
# ----------------------------------------------------------------------------
# Sunucu kendini iyileştirir:
#   • Servis düşmüşse → pm2 restart → doğrula → hâlâ düşükse CRITICAL log
#   • PostgreSQL ayakta değilse → systemctl restart postgresql
#   • Disk %85'i aşarsa → uyarı; %95'i aşarsa eski logları budar
#   • RAM kritikse (<100MB boş) → bellek raporu loglanır
#   • Dağıtım sürerken (gnc-update.lock) MÜDAHALE ETMEZ
#
# Günlük: /var/log/gnc/bekci.log
# Elle:   sudo /usr/local/bin/gnc-bekci
# ============================================================================
set -uo pipefail

LOG_TAG="[bekci]"
LOCK_FILE="/var/lock/gnc-update.lock"
LOG_DIR="/var/log/gnc"
STATE_DIR="/var/lib/gnc/bekci"   # restart sayaçları (loop koruması)

log()  { echo "$(date '+%F %T') $LOG_TAG $*"; }
warn() { echo "$(date '+%F %T') $LOG_TAG [!] $*"; }
err()  { echo "$(date '+%F %T') $LOG_TAG [x] $*" >&2; }

mkdir -p "$LOG_DIR" "$STATE_DIR"

command -v pm2 >/dev/null 2>&1 || exit 0   # pm2 yoksa sessiz çık (kurulum öncesi)

# ---------------------------------------------------------------------------
# 0) ASKIDA KALAN DERLEME — kilit kontrolünden ÖNCE çalışmalı
#    `timeout` TERM gönderir; çocuk TERM'i yok sayarsa `--kill-after` yoksa
#    SONSUZA KADAR bekler. Sonuç: kilit 2+ saat elde kalır, bekçi "dağıtım
#    sürüyor" deyip çıkar ve HİÇBİR şey kurtarılmaz. 70 dk = kesin takılmış.
# ---------------------------------------------------------------------------
STUCK_SECS="${GNC_BUILD_STUCK_SECS:-4200}"   # 70 dk
for pid in $(pgrep -f "next build" 2>/dev/null); do
  et=$(ps -o etimes= -p "$pid" 2>/dev/null | tr -d ' ')
  [[ -z "$et" ]] && continue
  (( et > STUCK_SECS )) || continue
  err "ASKIYA TAKILMIŞ DERLEME: PID $pid, $((et/60)) dk — zorla kapatılıyor"
  pkill -KILL -f "next build" 2>/dev/null || true
  sleep 3
  err "Derleme durduruldu; kilit bırakıldı. Sonraki tur (10 dk) yeniden deneyecek."
done

# Dağıtım sürerken karışma — oto-guncelle kendi sağlık kontrollerini yapar
exec 8>"$LOCK_FILE"
flock -n 8 || { log "Dağıtım sürüyor — bu tur atlanıyor."; exit 0; }

# ---------------------------------------------------------------------------
# 1) pm2'de TANIMLI süreçleri keşfet (kurulum modu ne olursa olsun doğru liste)
#    ecosystem.config.cjs içindeki name alanları kullanılır.
# ---------------------------------------------------------------------------
declare -A PORT_OF=([gnc-inc]=3000 [gnc-erp]=3001 [randevu]=3002 [kaloriai]=3003
                   [fruitstorm]=3004 [cubiq]=3005 [petguardian]=3006 [gridpop]=3007
                   [randevu-hatirlatma]=3011)
declare -A HEALTH_OF=([gnc-inc]="/" [gnc-erp]="/api/health" [randevu]="/healthz" [kaloriai]="/api/health"
                      [fruitstorm]="/api/health" [cubiq]="/api/health" [petguardian]="/" [gridpop]="/"
                      [randevu-hatirlatma]="/health")

SERVICES=$(node -e '
  try { const c = require("/opt/gnc/ecosystem.config.cjs");
        (c.apps||[]).forEach(a => console.log(a.name)); } catch {}' 2>/dev/null || true)

# ERP'nin hatırlatma işçisi ayrı ecosystem dosyasıyla çalışabilir; pm2'de varsa
# bekçi onu da izlemeli (yoksa 30 dk'da bir hatırlatma sessizce durur).
if pm2 describe randevu-hatirlatma >/dev/null 2>&1; then
  printf '%s\n' "$SERVICES" | grep -qx 'randevu-hatirlatma' || SERVICES="$SERVICES randevu-hatirlatma"
fi

# Mavi-yeşil ERP: hangi slot aktifse onu izle (state: "blue gnc-erp 3001")
BG_STATE=/var/lib/gnc/erp-slot
if [[ -f "$BG_STATE" ]]; then
  read -r _bg_slot _bg_name _bg_port <"$BG_STATE" || true
  if [[ -n "${_bg_name:-}" && -n "${_bg_port:-}" ]]; then
    SERVICES=$(printf '%s\n' "$SERVICES" | grep -vx -e 'gnc-erp' -e 'gnc-erp-green' || true)
    PORT_OF[$_bg_name]="$_bg_port"
    HEALTH_OF[$_bg_name]="/api/health"
    SERVICES="$SERVICES $_bg_name"
  fi
fi

# ---------------------------------------------------------------------------
# 2) Servis sağlığı — düşükse kurtar
# ---------------------------------------------------------------------------
now=$(date +%s)
for svc in $SERVICES; do
  port="${PORT_OF[$svc]:-}"
  [[ -z "$port" ]] && continue
  path="${HEALTH_OF[$svc]:-/}"
  code=$(curl -s -o /dev/null -w "%{http_code}" -m 6 "http://127.0.0.1:$port$path" || echo 000)
  if [[ "$code" =~ ^[23] ]]; then
    # sağlıklı — sayaç sıfırla
    rm -f "$STATE_DIR/$svc.restart" 2>/dev/null
    continue
  fi

  warn ":$port $svc düşük (HTTP $code) — yeniden başlatılıyor"
  pm2 restart "$svc" --update-env >/dev/null 2>&1
  sleep 7
  code=$(curl -s -o /dev/null -w "%{http_code}" -m 6 "http://127.0.0.1:$port$path" 2>/dev/null || echo 000)

  if [[ "$code" =~ ^[23] ]]; then
    log ":$port $svc kurtarıldı (HTTP $code)"
  else
    # Döngü koruması: 1 saat içinde 3+ kurtarma denemesi → artık sadece logla
    cnt_file="$STATE_DIR/$svc.restart"
    cnt=0
    if [[ -f "$cnt_file" ]]; then
      read -r c_prev ts_prev <"$cnt_file" 2>/dev/null || c_prev=0 ts_prev=0
      c_prev="${c_prev:-0}"; ts_prev="${ts_prev:-0}"
      [[ $((now - ts_prev)) -lt 3600 ]] && cnt=$c_prev
    fi
    cnt=$((cnt + 1))
    echo "$cnt $now" >"$cnt_file"
    if [[ $cnt -ge 3 ]]; then
      err ":$port $svc KALICI SORUN ($cnt. deneme) — elle bakın: pm2 logs $svc --lines 100"
    else
      warn ":$port $svc hâlâ düşük (HTTP $code, deneme $cnt/3)"
    fi
  fi
done

# ---------------------------------------------------------------------------
# 3) PostgreSQL ayakta mı?
# ---------------------------------------------------------------------------
if command -v pg_isready >/dev/null 2>&1 && ! pg_isready -q -h 127.0.0.1 -p 5432 >/dev/null 2>&1; then
  warn "PostgreSQL yanıt vermiyor — yeniden başlatılıyor"
  systemctl restart postgresql >/dev/null 2>&1
  sleep 5
  pg_isready -q -h 127.0.0.1 -p 5432 >/dev/null 2>&1 \
    && log "PostgreSQL kurtarıldı" \
    || err "PostgreSQL HÂLÂ DÜŞÜK: journalctl -u postgresql --since '10 min ago'"
fi

# ---------------------------------------------------------------------------
# 4) Disk — %85 uyarı, %95'te logları budar
# ---------------------------------------------------------------------------
DISK_PCT=$(df / | awk 'NR==2 {gsub("%",""); print $5}')
if [[ $DISK_PCT -ge 95 ]]; then
  warn "Disk %${DISK_PCT} — kritik! Eski dağıtım logları budanıyor"
  find "$LOG_DIR" -name "*.log" -size +5M -exec truncate -s 1M {} \; 2>/dev/null
  journalctl --vacuum-time=3d >/dev/null 2>&1 || true
elif [[ $DISK_PCT -ge 85 ]]; then
  warn "Disk %${DISK_PCT} dolu — /opt/gnc ve yedekleri kontrol edin (du -sh /opt/gnc /var/backups/gnc)"
fi

# ---------------------------------------------------------------------------
# 5) RAM — kritik seviyede rapor
# ---------------------------------------------------------------------------
FREE_MB=$(awk '/MemAvailable/ {printf "%d", $2/1024}' /proc/meminfo)
if [[ $FREE_MB -lt 100 ]]; then
  err "Boş RAM kritik: ${FREE_MB}MB — pm2 bellek limitleri gözden geçirin (servis.sh durum)"
fi
