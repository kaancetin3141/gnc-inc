#!/usr/bin/env bash
# ============================================================
# deploy/otomasyon-kur.sh
# ------------------------------------------------------------
# Sunucudaki otomasyonu kurar/onarir:
#   1) Yarım kalmış derlemeleri geri alır (.next.prev -> .next)
#   2) gnc-oto-guncelle  (10 dk'da bir: git push -> otomatik yayın)
#   3) gnc-bekci         (5 dk'da bir: düşen servisi kaldır)
#   4) gnc-backup        (her gün 03:30: pg_dump + sqlite + uploads)
#   5) Bekçiyi bir kez çalıştırıp düşen servisleri HEMEN kaldırır
#
# Neden var: kurulum.sh bu adımı en sonda yapıyordu; kurulum nginx
# hatasında erken durduğu için hiçbiri kurulmadı. Sonuç: site düştüğünde
# kimse kaldırmadı ve saatlerce kapalı kaldı.
#
# Kullanım:  sudo bash deploy/otomasyon-kur.sh
#            sudo bash deploy/otomasyon-kur.sh --kontrol   (sadece durum)
# ============================================================
set -uo pipefail

DEPLOY_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR=/opt/gnc
LOG_DIR=/var/log/gnc
STATE_DIR=/var/lib/gnc/bekci
BUILD_REPOS=(gnc-inc gnc-erp kaloriai fruitstorm)
PORTS=(3000 3001 3002 3003 3004 3005 3006 3007)
NAMES=(gnc-inc gnc-erp randevu kaloriai fruitstorm cubiq petguardian gridpop)
KONTROL=0
[[ "${1:-}" == "--kontrol" ]] && KONTROL=1

info() { printf '\033[36m[+] %s\033[0m\n' "$*"; }
ok()   { printf '\033[32m[+] %s\033[0m\n' "$*"; }
warn() { printf '\033[33m[!] %s\033[0m\n' "$*"; }
err()  { printf '\033[31m[x] %s\033[0m\n' "$*" >&2; }

durum() {
  echo
  info "cron kayıtları"
  crontab -l 2>/dev/null | grep -E 'gnc-' | sed 's/^/    /' || echo "    (yok)"
  echo
  info "kurulu komutlar"
  for b in gnc-oto-guncelle gnc-bekci gnc-backup; do
    printf '    %-20s %s\n' "$b" "$([[ -x /usr/local/bin/$b ]] && echo var || echo YOK)"
  done
  echo
  info "cron servisi"
  printf '    %s\n' "$(systemctl is-active cron 2>/dev/null || echo bilinmiyor)"
  echo
  info "son oto-guncelle logu"
  tail -5 "$LOG_DIR/oto-guncelle.log" 2>/dev/null | sed 's/^/    /' || echo "    (log yok)"
  echo
  info "son bekci logu"
  tail -5 "$LOG_DIR/bekci.log" 2>/dev/null | sed 's/^/    /' || echo "    (log yok)"
  echo
  info "port durumu"
  for i in "${!PORTS[@]}"; do
    printf '    :%s %-12s %s\n' "${PORTS[$i]}" "${NAMES[$i]}" \
      "$(curl -s -o /dev/null -m 5 -w '%{http_code}' "http://127.0.0.1:${PORTS[$i]}/" 2>/dev/null || echo 000)"
  done
  echo
}

if [[ $KONTROL -eq 1 ]]; then
  durum
  exit 0
fi

[[ $EUID -eq 0 ]] || { err "root gerekli: sudo bash $0"; exit 1; }
for f in oto-guncelle.sh bekci.sh backup.sh; do
  [[ -f "$DEPLOY_DIR/$f" ]] || { err "eksik dosya: $DEPLOY_DIR/$f"; exit 1; }
done

mkdir -p "$LOG_DIR" "$STATE_DIR"

# ---------- 1) yarım kalan derlemeleri geri al ----------
info "yarım kalan derlemeler kontrol ediliyor"
for r in "${BUILD_REPOS[@]}"; do
  d="$BASE_DIR/$r"
  [[ -d "$d" ]] || continue
  # DEĞİŞMEZ: .next.prev yalnızca derleme başlarken oluşturulur ve ancak
  # derleme BAŞARIYLA bitince silinir. Yani .next.prev varsa önceki derleme
  # yarım kalmıştır — .next "sağlam görünse" bile ona güvenilmez.
  if [[ -d "$d/.next.prev" ]]; then
    warn "$r: yarım kalmış derleme (.next.prev var) → sağlam sürüm geri yükleniyor"
    rm -rf "$d/.next.bozuk"
    [[ -d "$d/.next" ]] && mv "$d/.next" "$d/.next.bozuk"
    mv "$d/.next.prev" "$d/.next"
    ok "$r: eski sürüm geri geldi"
  elif [[ ! -f "$d/.next/standalone/server.js" ]]; then
    err "$r: .next eksik ve sağlam yedek yok → yeniden derleme şart"
    err "     sudo bash $DEPLOY_DIR/guncelle.sh $r"
  else
    ok "$r: derleme sağlam"
  fi
done

# ---------- 2) komutları kur ----------
echo
info "komutlar /usr/local/bin'e kuruluyor"
install -m 755 "$DEPLOY_DIR/oto-guncelle.sh" /usr/local/bin/gnc-oto-guncelle && ok "gnc-oto-guncelle"
install -m 755 "$DEPLOY_DIR/bekci.sh"        /usr/local/bin/gnc-bekci        && ok "gnc-bekci"
install -m 755 "$DEPLOY_DIR/backup.sh"       /usr/local/bin/gnc-backup       && ok "gnc-backup"

# Kapsam modu (yalnız ERP + Randevu) etkinse oto-guncelle yaması ezilmiş olur:
# yama olmadan cron, kapalı servisleri de çekip derlemeye çalışır.
if [[ -f /etc/gnc/kapsam ]]; then
  warn "kapsam modu etkin (/etc/gnc/kapsam) — oto-guncelle yeniden sınırlandırılıyor"
  node - /usr/local/bin/gnc-oto-guncelle <<'PATCH'
const fs = require("fs");
const p = process.argv[2];
let s = fs.readFileSync(p, "utf8");
if (s.includes("GNC_REPOLAR")) { console.log("    yama zaten var"); process.exit(0); }
s = s.replace("set -uo pipefail",
  "set -uo pipefail\n[ -f /etc/gnc/kapsam ] && . /etc/gnc/kapsam");
s = s.replace('for r in "${!RESTART_WITH[@]}"; do',
  'for r in ${GNC_REPOLAR:-"${!RESTART_WITH[@]}"}; do');
if (!s.includes("GNC_REPOLAR")) { console.error("    yama noktası bulunamadı"); process.exit(1); }
fs.writeFileSync(p, s);
console.log("    yalnız gnc-erp + randevu işlenecek");
PATCH
fi

# ---------- 3) cron ----------
echo
info "cron kayıtları yazılıyor"
( crontab -l 2>/dev/null | grep -vE 'gnc-oto-guncelle|gnc-bekci|gnc-backup'; \
  echo '*/10 * * * * /usr/local/bin/gnc-oto-guncelle >> /var/log/gnc/oto-guncelle.log 2>&1'; \
  echo '*/5 * * * * /usr/local/bin/gnc-bekci >> /var/log/gnc/bekci.log 2>&1'; \
  echo '30 3 * * * /usr/local/bin/gnc-backup >> /var/log/gnc-backup.log 2>&1' ) | crontab -

if systemctl is-active --quiet cron 2>/dev/null; then
  ok "cron çalışıyor"
else
  warn "cron servisi kapalı — başlatılıyor"
  systemctl enable --now cron >/dev/null 2>&1 || warn "cron başlatılamadı"
fi

crontab -l 2>/dev/null | grep -c 'gnc-' | xargs -I{} printf '    kurulu gnc cron kaydı: %s\n' {}

# ---------- 4) bekçiyi hemen çalıştır ----------
echo
info "bekçi bir kez çalıştırılıyor (düşen servisler kaldırılacak)"
/usr/local/bin/gnc-bekci 2>&1 | tail -20 | sed 's/^/    /'
pm2 save >/dev/null 2>&1 || true

echo
sleep 5
info "yeniden başlatma sonrası port durumu"
FAIL=0
for i in "${!PORTS[@]}"; do
  code=$(curl -s -o /dev/null -m 8 -w '%{http_code}' "http://127.0.0.1:${PORTS[$i]}/" 2>/dev/null || echo 000)
  case "$code" in
    2*|3*) printf '    \033[32m✓\033[0m :%s %-12s %s\n' "${PORTS[$i]}" "${NAMES[$i]}" "$code" ;;
    *)     printf '    \033[31m✗\033[0m :%s %-12s %s\n' "${PORTS[$i]}" "${NAMES[$i]}" "$code"; FAIL=$((FAIL+1)) ;;
  esac
done

echo
if [[ $FAIL -eq 0 ]]; then
  ok "8/8 servis ayakta — otomasyon kuruldu"
else
  warn "$FAIL servis hâlâ düşük. Log: sudo pm2 logs <servis> --lines 40"
  warn "Yarım derleme olabilir: sudo bash $DEPLOY_DIR/guncelle.sh <repo>"
fi

echo
info "bundan sonra: git push origin main → 10 dk içinde otomatik yayına girer"
info "izlemek için: tail -f /var/log/gnc/oto-guncelle.log"
