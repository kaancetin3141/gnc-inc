#!/bin/bash
# ============================================================================
# GNC — PostgreSQL parola rotasyonu
# ----------------------------------------------------------------------------
# Neden: gnc-inc/.env dosyası 7 Ara 2026'ya kadar PUBLIC repoda izleniyordu ve
#        gnc_inc_user parolası açık metin olarak görünüyordu. Parola sızdığı
#        için değiştirilmesi zorunludur (repodan silmek yeterli DEĞİLDİR —
#        git geçmişinde ve tüm fork/klonlarda durur).
#
# Ne yapar:
#   1. Yeni güçlü parola üretir (32 karakter, alfanümerik)
#   2. PostgreSQL'de ALTER ROLE ile parolayı değiştirir
#   3. /opt/gnc/<uygulama>/.env içindeki DATABASE_URL'i günceller
#      (yedek: .env.bak.<tarih>)
#   4. pm2 sürecini yeniden başlatır, sağlığını doğrular
#
# Kullanım:
#   sudo bash /opt/gnc/gnc-inc/deploy/password-rotate.sh              # gnc-inc
#   sudo bash /opt/gnc/gnc-inc/deploy/password-rotate.sh cubiq        # başka servis
#   sudo bash /opt/gnc/gnc-inc/deploy/password-rotate.sh --dry-run    # sadece göster
#
# Rol/DB eşlemesi: gnc-inc -> gnc_inc_user/gnc_inc, cubiq -> cubiq_user/cubiq,
#                  kaloriai -> kaloriai_user/kaloriai, fruitstorm -> fruitstorm_user/fruitstorm
# ============================================================================
set -euo pipefail

BASE_DIR="${GNC_BASE_DIR:-/opt/gnc}"
DRY_RUN=0
SVC="gnc-inc"

for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    -*) echo "Bilinmeyen seçenek: $arg" >&2; exit 2 ;;
    *) SVC="$arg" ;;
  esac
done

info() { echo -e "\033[0;32m[+]\033[0m $*"; }
warn() { echo -e "\033[0;33m[!]\033[0m $*"; }
err()  { echo -e "\033[0;31m[x]\033[0m $*" >&2; }

[[ $EUID -eq 0 ]] || { err "Root olarak çalıştırın (sudo)."; exit 1; }

# ---- Rol / veritabanı eşlemesi -------------------------------------------
case "$SVC" in
  gnc-inc)    DB_ROLE="gnc_inc_user";    DB_NAME="gnc_inc" ;;
  cubiq)      DB_ROLE="cubiq_user";      DB_NAME="cubiq" ;;
  kaloriai)   DB_ROLE="kaloriai_user";   DB_NAME="kaloriai" ;;
  fruitstorm) DB_ROLE="fruitstorm_user"; DB_NAME="fruitstorm" ;;
  *)
    err "Desteklenmeyen servis: $SVC"
    err "Geçerli: gnc-inc | cubiq | kaloriai | fruitstorm"
    exit 2
    ;;
esac

ENV_FILE="$BASE_DIR/$SVC/.env"

info "Servis: $SVC   Rol: $DB_ROLE   DB: $DB_NAME"
[[ -f "$ENV_FILE" ]] || { err "$ENV_FILE bulunamadı — bu servis kurulu mu?"; exit 1; }

# ---- 1) Yeni parola -------------------------------------------------------
# Yalnızca alfanümerik: SQL kaçışı ve URL yüzde-kodlaması gerekmez.
NEW_PASS="$(LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 32)"
[[ ${#NEW_PASS} -eq 32 ]] || { err "Parola üretilemedi."; exit 1; }

if [[ $DRY_RUN -eq 1 ]]; then
  info "[dry-run] Yeni parola üretildi (gösterilmiyor), $ENV_FILE güncellenecekti."
  exit 0
fi

# ---- 2) PostgreSQL: ALTER ROLE -------------------------------------------
# psql'e parolayı argv'de vermemek için stdin'den geçiriyoruz.
info "PostgreSQL'de $DB_ROLE parolası değiştiriliyor..."
if ! printf "ALTER ROLE %s WITH PASSWORD '%s';\n" "$DB_ROLE" "$NEW_PASS" \
     | sudo -u postgres psql -v ON_ERROR_STOP=1 -q -d "$DB_NAME" >/dev/null; then
  err "ALTER ROLE başarısız. Hiçbir dosya değiştirilmedi."
  exit 1
fi
info "Parola PostgreSQL'de güncellendi."

# ---- 3) .env güncelle ----------------------------------------------------
BACKUP="$ENV_FILE.bak.$(date +%Y%m%d-%H%M%S)"
cp -p "$ENV_FILE" "$BACKUP"
info "Yedek: $BACKUP"

# DATABASE_URL satırını yeniden yaz (rol/port/db aynı kalır, yalnız parola değişir)
if ! grep -q '^DATABASE_URL=' "$ENV_FILE"; then
  err "$ENV_FILE içinde DATABASE_URL yok."
  exit 1
fi

python3 - "$ENV_FILE" "$NEW_PASS" <<'PY'
import re, sys
path, new_pass = sys.argv[1], sys.argv[2]
with open(path, 'r', encoding='utf-8') as f:
    lines = f.readlines()
pat = re.compile(r'^(DATABASE_URL=postgresql://[^:/@]+:)([^@]*)(@.*)$')
done = False
for i, line in enumerate(lines):
    m = pat.match(line.rstrip('\n'))
    if m:
        lines[i] = m.group(1) + new_pass + m.group(3) + '\n'
        done = True
if not done:
    sys.exit("DATABASE_URL deseni tanınmadı")
with open(path, 'w', encoding='utf-8') as f:
    f.writelines(lines)
PY
info ".env güncellendi."

# ---- 4) Yeniden başlat + doğrula ----------------------------------------
info "pm2: $SVC yeniden başlatılıyor..."
pm2 restart "$SVC" --update-env >/dev/null 2>&1 || pm2 start "$BASE_DIR/ecosystem.config.cjs" --only "$SVC" --update-env >/dev/null
pm2 save >/dev/null

PORT=""
case "$SVC" in
  gnc-inc) PORT=3000 ;; cubiq) PORT=3005 ;; kaloriai) PORT=3003 ;; fruitstorm) PORT=3004 ;;
esac

info "Sağlık kontrolü (5 sn bekleniyor)..."
sleep 5
for ep in /api/health /api/status /api ; do
  if curl -fsS -m 5 -o /dev/null "http://127.0.0.1:$PORT$ep" 2>/dev/null; then
    info "OK  http://127.0.0.1:$PORT$ep"
    break
  fi
done

# psql bağlantısının yeni parolayla çalıştığını doğrula
if PGPASSWORD="$NEW_PASS" psql -h 127.0.0.1 -U "$DB_ROLE" -d "$DB_NAME" -tAc 'SELECT 1' >/dev/null 2>&1; then
  info "DB kimlik doğrulaması yeni parolayla çalışıyor."
else
  warn "DB kimlik doğrulaması doğrulanamadı — pm2 loglarına bakın: pm2 logs $SVC --lines 50"
fi

echo
info "Tamamlandı. Yeni parola yalnızca $ENV_FILE içinde."
warn "Eski parola artık geçersiz. Git geçmişindeki kopyası işe yaramaz."
warn "Yedek dosyayı ($BACKUP) doğrulama sonrası silin: rm -f $BACKUP"
