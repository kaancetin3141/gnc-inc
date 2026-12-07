#!/bin/bash
# ============================================================================
# GNC ECOSYSTEM — repo-private-gecis.sh — REPOLARI PRIVATE'A GEÇİŞ ARACI
# ----------------------------------------------------------------------------
# GitHub'daki 8 depo private yapıldığında sunucudaki git erişimi KIRILIR:
# kurulum.sh (git clone), guncelle.sh (git pull) ve oto-guncelle.sh (git fetch)
# düz "https://github.com/..." URL'lerini kullanır → private depoda 401 verir.
#
# Bu script, root'un git yapılandırmasına URL YENİDEN YAZMA (insteadOf)
# kuralı ekler: https://github.com/... → https://<TOKEN>@github.com/...
#
# SONUÇ: depolarda ve scriptlerde TEK KARAKTER değişiklik gerekmez —
#        mevcut remote'lar, kurulum.sh klonları, oto-guncelle cron'u aynen
#        çalışmaya devam eder. Token yalnızca /root/.gitconfig'ta durur
#        (root dışı erişilemez), `git remote -v` çıktısı temiz kalır.
#
# KULLANIM (sunucuda, sudo ile):
#   sudo GNC_GIT_TOKEN=github_pat_XXXX bash /opt/gnc/gnc-inc/deploy/repo-private-gecis.sh
#
# DOĞRU SIRA (kırılma olmasın):
#   1. GitHub'da Fine-grained PAT üret (yalnız 8 depo + Contents: Read-only,
#      90 gün geçerlilik) — aşağıda "TOKEN NASIL ÜRETİLİR"
#   2. Repolar HÂLÂ PUBLIC iken bu script'i çalıştır — token'ı GitHub API'si
#      ile doğrular (fetch ile değil! bkz. NOT) ve rewrite kuralını kurar
#   3. GitHub'da repoları private yap
#   4. `sudo GNC_GIT_TOKEN=... bash ... repo-private-gecis.sh --dogrula`
#      ile private'da gerçek fetch doğrulaması yap → 8/8 [ok]
#
# DİĞER MODLAR:
#   --dogrula   hiçbir şey yazmadan sadece test eder (API + fetch)
#   --temizle   rewrite kuralını kaldırır (repolar private ise pull KIRILIR!)
#
# TOKEN ROTASYONU (eski token'ı değiştirmek): yeni token'la script'i tekrar
#   çalıştır — doğrulama GEÇİLİRSE eski kural silinir, yenisi yazılır.
#
# ÖNEMLİ NOT — fetch testi public repoda token'ı SINAYAMAZ:
#   git HTTPS'te önce ANONİM dener; public repo 401 sormadan 200 verir, bu
#   yüzden hatalı token'la bile "başarılı" fetch görünür. Gerçek sınama ancak
#   repo private olduktan sonra mümkündür. Bu yüzden bu script token'ı
#   api.github.com üzerinden doğrular (401 = geçersiz token, 404 = kapsamda
#   olmayan depo) — private'a geçmeden ÖNCE yanlış token yakalanır.
#
# TOKEN NASIL ÜRETİLİR:
#   GitHub → Settings → Developer settings → Personal access tokens →
#   Fine-grained tokens → Generate new token
#     - Repository access: "Only select repositories" → 8 GNC deposu
#     - Permissions → Repository permissions → Contents: Read-only
#     - Expiration: 90 gün (yenilemeyi takvime not et)
# ============================================================================
set -uo pipefail

BASE_DIR="${GNC_BASE_DIR:-/opt/gnc}"
OWNER="kaancetin3141"

# Depo dizin adı → GitHub URL'indeki depo adı (URL'deki yazımla birebir)
declare -A REPO_URL=(
  [gnc-inc]=gnc-inc
  [gnc-erp]=gnc-erp
  [randevu]=randevu
  [kaloriai]=KaloriAI
  [fruitstorm]=fruit-storm
  [cubiq]=cubiq
  [petguardian]=PetGuardian
  [gridpop]=gridpop
)
ORDER=(gnc-inc gnc-erp randevu kaloriai fruitstorm cubiq petguardian gridpop)

say()  { echo "[*] $*"; }
ok()   { echo "[ok] $*"; }
bad()  { echo "[x] $*"; }

MODE="kur"
[[ "${1:-}" == "--dogrula" ]] && MODE="dogrula"
[[ "${1:-}" == "--temizle" ]] && MODE="temizle"

# ---------------------------------------------------------------------------
# Rewrite kurallarını temizle (token rotasyonunda eski kural artığı kalmasın)
# ---------------------------------------------------------------------------
temizle() {
  local n=0
  while read -r key _; do
    [[ -n "$key" ]] || continue
    git config --global --unset-all "$key" 2>/dev/null || true
    masked="${key/https:\/\/*@/https:\/\/***@}"   # token'ı ekrana basma
    say "eski kural kaldırıldı: $masked"
    n=$((n+1))
  done < <(git config --global --get-regexp '^url\..+\.insteadof$' 2>/dev/null || true)
  [[ $n -eq 0 ]] && say "temizlenecek rewrite kuralı yoktu"
  return 0
}

if [[ "$MODE" == "temizle" ]]; then
  temizle
  say "Bitirdi. Not: repolar private ise sunucudan pull/fetch artık ÇALIŞMAZ."
  exit 0
fi

# ---------------------------------------------------------------------------
# Token zorunlu — sonra GitHub API ile doğrula (fetch değil, API: bkz. NOT)
# ---------------------------------------------------------------------------
if [[ -z "${GNC_GIT_TOKEN:-}" ]]; then
  bad "GNC_GIT_TOKEN eksik. Kullanım:"
  bad "  sudo GNC_GIT_TOKEN=github_pat_XXXX bash deploy/repo-private-gecis.sh"
  exit 1
fi
if ! command -v curl >/dev/null 2>&1; then
  bad "curl gerekli ama kurulu değil (apt install curl)"
  exit 1
fi

api() { curl -fsS -o /dev/null -H "Authorization: Bearer $GNC_GIT_TOKEN" "$1"; }

# 1) Token'ın kendisi geçerli mi? (401 = çürük/süresi dolmuş token)
if ! api "https://api.github.com/user"; then
  bad "Token GEÇERSİZ (api.github.com 401) — Developer settings → tokens'ta süreyi/kapsamı kontrol edin."
  exit 1
fi
ok "Token geçerli"

# 2) Token doğru hesaba mı ait?
login=$(curl -fsS -H "Authorization: Bearer $GNC_GIT_TOKEN" https://api.github.com/user 2>/dev/null | grep -oP '"login"\s*:\s*"\K[^"]+' || true)
if [[ "$login" != "$OWNER" ]]; then
  bad "Token '$OWNER' hesabına ait değil (gelen: '${login:-?}') — repolar bu hesapta."
  exit 1
fi
ok "Hesap doğrulandı: $login"

# 3) Token 8 deponun HEPSİNE erişebiliyor mu?
#    Fine-grained PAT'de kapsama girmeyen depo → 404 (public olsa bile).
say "Depo erişimi sınanıyor (API)…"
api_fail=0
for name in "${ORDER[@]}"; do
  if api "https://api.github.com/repos/$OWNER/${REPO_URL[$name]}"; then
    ok "$name — erişilebilir"
  else
    bad "$name (${REPO_URL[$name]}): token bu depoya erişemiyor — token kapsamına ekleyin (Contents: Read)"
    api_fail=$((api_fail+1))
  fi
done
if [[ $api_fail -gt 0 ]]; then
  bad "$api_fail depoya erişim yok — DOĞRULAMA GEÇİLEMEDİ, hiçbir şey yazılmadı."
  bad "Token'ı GitHub'da düzeltip script'i yeniden çalıştırın."
  exit 1
fi

# ---------------------------------------------------------------------------
# Doğrulama geçti → rewrite kuralını kur (--dogrula modunda yazma, atla)
# ---------------------------------------------------------------------------
if [[ "$MODE" == "kur" ]]; then
  temizle
  git config --global url."https://${GNC_GIT_TOKEN}@github.com/".insteadOf "https://github.com/"
  ok "URL rewrite kuralı /root/.gitconfig'a yazıldı"
  say "Artık tüm 'https://github.com/...' adresleri token ile çekilir (remote'lar temiz kalır)"
else
  say "--dogrula modu: yapılandırmaya DOKUNULMADI"
fi

# ---------------------------------------------------------------------------
# Diskteki depolarda gerçek fetch testi (oto-guncelle.sh'in ilk adımıyla aynı)
# Not: repolar henüz public ise bu test anonim gidebilir (bkz. üstteki NOT) —
#      token'ı gerçek sınamak private olduktan sonra --dogrula ile yapın.
# ---------------------------------------------------------------------------
ok_n=0; fail_n=0; skip_n=0
for name in "${ORDER[@]}"; do
  d="$BASE_DIR/$name"
  if [[ ! -d "$d/.git" ]]; then
    say "$name: $d altında depo yok — atlandı (kurulum.sh sonra klonlar)"
    skip_n=$((skip_n+1))
    continue
  fi
  if git -C "$d" fetch origin --quiet 2>/dev/null; then
    ok "$name: fetch çalışıyor"
    ok_n=$((ok_n+1))
  else
    bad "$name: fetch başarısız (repolar private ise token kapsamı yanlış olabilir)"
    fail_n=$((fail_n+1))
  fi
done

echo "----"
echo "Sonuç: fetch $ok_n başarılı / $fail_n başarısız / $skip_n atlandı"

if [[ $fail_n -gt 0 ]]; then
  bad "Başarısız depo var — yukarıdaki notlara bakın."
  exit 1
fi
if [[ "$MODE" == "kur" ]]; then
  ok "Tamam — repolar şimdi private yapılabilir (GitHub → Settings → Danger Zone → Change visibility)."
  ok "Private'a geçtikten sonra doğrulama: sudo GNC_GIT_TOKEN=... bash $0 --dogrula"
fi
exit 0
