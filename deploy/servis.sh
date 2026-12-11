#!/bin/bash
# ============================================================================
# GNC ECOSYSTEM — servis.sh (v1.0)
# ----------------------------------------------------------------------------
# 8 servisi TEK komutla yönetin:
#
#   sudo bash deploy/servis.sh durum      # renkli durum tablosu (portlar + pm2)
#   sudo bash deploy/servis.sh baslat     # tümünü başlat
#   sudo bash deploy/servis.sh durdur     # tümünü durdur (sunucu açık kalır)
#   sudo bash deploy/servis.sh yeniden    # tümünü yeniden başlat
#   sudo bash deploy/servis.sh loglar     # son 25 satır log (hepsi)
#   sudo bash deploy/servis.sh loglar gnc-erp     # tek servisin logu
#   sudo bash deploy/servis.sh saglik     # curl sağlık kontrolü + yanıt süresi
#
# Kalıcılık: pm2 + 'pm2 save' → sunucu yeniden açıldığında 'pm2 resurrect'
# otomatik çalışır (pm2 startup systemd kayıtlıdır).
# ============================================================================
set -euo pipefail

BASE_DIR="/opt/gnc"
SERVICES=(gnc-inc gnc-erp randevu kaloriai fruitstorm cubiq petguardian gridpop)
# declare -A ZORUNLU: yoksa bash bunu sıralı dizi sanır, [gnc-inc] alt indisini
# ARİTMETİK ifade olarak çözer (gnc − inc değişkenleri) → set -u altında
# "gnc: unbound variable" patlar. (bekci.sh'teki PORT_OF doğru örnektir.)
declare -A PORTS=([gnc-inc]=3000 [gnc-erp]=3001 [randevu]=3002 [kaloriai]=3003
                  [fruitstorm]=3004 [cubiq]=3005 [petguardian]=3006 [gridpop]=3007)

# Mavi-yeşil ERP: aktif slotu state'ten öğren (ad + port)
BG_STATE=/var/lib/gnc/erp-slot
if [[ -f "$BG_STATE" ]]; then
  read -r _bg_slot _bg_name _bg_port <"$BG_STATE" || true
  if [[ -n "${_bg_name:-}" && -n "${_bg_port:-}" ]]; then
    SERVICES=($(printf '%s\n' "${SERVICES[@]}" | grep -vx -e gnc-erp -e gnc-erp-green || true))
    SERVICES+=("$_bg_name")
    PORTS[$_bg_name]="$_bg_port"
  fi
fi

info()  { echo -e "\033[0;32m[+]\033[0m $*"; }
warn()  { echo -e "\033[0;33m[!]\033[0m $*"; }
err()   { echo -e "\033[0;31m[x]\033[0m $*" >&2; }

[[ $EUID -eq 0 ]] || { err "Root olarak çalıştırın: sudo bash $0"; exit 1; }

CMD="${1:-durum}"
SVC="${2:-}"

# ecosystem.config.cjs'te tanımlı YALNIZ GNC servislerinin adları — pm2'deki
# yabancı süreçlere (kullanıcının eski kişisel kurulumları vb.) DOKUNMAZ.
# Dosya yoksa/okunamıyorsa bilinen 8 servise düşer.
# (DIKKAT: node catch{} hatayı yutup BOŞ çıkış 0 döndürür — fallback için
#  `||` yetmez, çıktının boş olup olmadığı da kontrol edilmeli.)
gnc_services() {
  local out
  out="$(node -e 'try{const c=require("'$BASE_DIR'/ecosystem.config.cjs");
    (c.apps||[]).forEach(a=>console.log(a.name))}catch{}' 2>/dev/null || true)"
  if [[ -n "$out" ]]; then
    if [[ -f "$BG_STATE" ]]; then
      local n
      n=$(awk '{print $2}' "$BG_STATE")
      out=$(printf '%s\n' "$out" | grep -vx -e gnc-erp -e gnc-erp-green || true)
      [[ -n "$n" ]] && out="${out}"$'\n'"${n}"
    fi
    printf '%s\n' "$out"
  else
    printf '%s\n' "${SERVICES[@]}"
  fi
}

case "$CMD" in
  baslat)
    if [[ -f "$BG_STATE" ]]; then
      err "Mavi-yeşil ERP modu etkin — ecosystem'deki eski gnc-erp tanımı başlatılmaz."
      err "ERP için: sudo /usr/local/bin/gnc-erp-mavi-yesil --durum"
      err "Diğer servisler için: sudo bash $0 yeniden"
      exit 1
    fi
    info "Tüm GNC servisleri başlatılıyor…"
    pm2 start "$BASE_DIR/ecosystem.config.cjs" --update-env >/dev/null
    pm2 save >/dev/null
    info "Tamam. Durum için: sudo bash $0 durum"
    ;;
  durdur)
    info "GNC servisleri durduruluyor…"
    while read -r s; do
      [[ -z "$s" ]] && continue
      pm2 stop "$s" >/dev/null 2>&1 || true
    done < <(gnc_services)
    info "Tamam."
    ;;
  yeniden)
    info "GNC servisleri yeniden başlatılıyor…"
    while read -r s; do
      [[ -z "$s" ]] && continue
      pm2 restart "$s" --update-env >/dev/null 2>&1 || pm2 start "$s" >/dev/null 2>&1 || true
    done < <(gnc_services)
    pm2 save >/dev/null
    info "Tamam."
    ;;
  loglar)
    if [[ -n "$SVC" ]]; then
      pm2 logs "$SVC" --lines 40
    else
      for s in "${SERVICES[@]}"; do
        echo "──── $s ────"
        pm2 logs "$s" --lines 25 --nostream 2>/dev/null | tail -n 25 || true
      done
    fi
    ;;
  saglik)
    info "HTTP sağlık kontrolü…"
    for s in "${SERVICES[@]}"; do
      p="${PORTS[$s]}"
      t=$( { curl -s -o /dev/null -w "%{time_total} %{http_code}" -m 6 "http://127.0.0.1:$p/"; } 2>/dev/null || echo "0.000 000")
      code="${t##* }"; ms=$(awk -v s="${t% *}" 'BEGIN{printf "%.0f", s*1000}')
      if [[ "$code" =~ ^[23] ]]; then info ":$p $s → HTTP $code (${ms}ms)"
      else warn ":$p $s → HTTP $code"; fi
    done
    ;;
  durum)
    echo
    printf "\033[1m%-13s %-7s %-10s %-8s %-26s\033[0m\n" "SERVİS" "PORT" "DURUM" "SÜRE" "YENİDEN BAŞLATMA"
    for s in "${SERVICES[@]}"; do
      p="${PORTS[$s]}"
      row=$(pm2 jlist 2>/dev/null | python3 -c "
import json,sys
apps={a['name']:a for a in json.load(sys.stdin)}
a=apps.get('$s')
if not a: print('yok')
else:
    pm=a.get('pm2_env',{})
    status=pm.get('status','?')
    up=pm.get('pm_uptime',0)   # pm2 bunu MİLİSANİYE verir
    restarts=pm.get('restart_time','?')
    import datetime
    dur=(datetime.datetime.now().timestamp()*1000-up) if up else 0
    h=int(dur//3600000); m=int((dur%3600000)//60000)
    print(f'{status} {h}s {m}dk {restarts}')
" 2>/dev/null || echo "yok")
      if [[ "$row" == "yok" ]]; then
        printf "%-13s %-7s \033[31m%-10s\033[0m %-8s %-26s\n" "$s" ":$p" "KAPALI" "-" "-"
      else
        st=$(echo "$row" | awk '{print $1}')
        rest=$(echo "$row" | awk '{print $2, $3, $4}')
        rst=$(echo "$row" | awk '{print $5}')
        if [[ "$st" == "online" ]]; then
          printf "%-13s %-7s \033[32m%-10s\033[0m %-8s %-26s\n" "$s" ":$p" "ÇALIŞIYOR" "$rest" "$rst"
        elif [[ "$st" == "stopped" ]]; then
          printf "%-13s %-7s \033[31m%-10s\033[0m %-8s %-26s\n" "$s" ":$p" "DURDU" "-" "$rst"
        else
          printf "%-13s %-7s \033[33m%-10s\033[0m %-8s %-26s\n" "$s" ":$p" "$st" "-" "$rst"
        fi
      fi
    done
    echo
    up=$(pm2 jlist 2>/dev/null | python3 -c "
import json,sys
apps=json.load(sys.stdin)
on=[a['name'] for a in apps if a.get('pm2_env',{}).get('status')=='online']
print(f'{len(on)}/{len(apps)}')" 2>/dev/null || echo "?")
    info "Özet: $up servis online · 'sudo bash $0 saglik' ile HTTP testi"
    ;;
  *)
    err "Bilinmeyen komut: $CMD"
    echo "Kullanılabilir: durum | baslat | durdur | yeniden | loglar [servis] | saglik"
    exit 1
    ;;
esac
