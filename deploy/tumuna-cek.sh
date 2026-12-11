#!/usr/bin/env bash
# ============================================================
# tumuna-cek.sh — sunucudaki TÜM git depolarını güncel hale getirir
# ------------------------------------------------------------
# /opt/gnc altındaki her depo için:
#   1. tüm dallar fetch edilir (git fetch --all --prune)
#   2. çalışma dalı origin/<dal> ile eşitlenir (git reset --hard)
#   3. .env ve takip edilmeyen dosyalar korunur
# Derleme/restart YAPMAZ — sadece kodu çeker.
# Yayına almak için: deploy/elle-guncelle.sh
#
# Kullanım:
#   sudo bash tumuna-cek.sh            # hepsini çek
#   sudo bash tumuna-cek.sh gnc-erp    # tek depo
#   sudo bash tumuna-cek.sh --durum    # sadece durum (ağa çıkmaz)
# ============================================================
set -uo pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH"

BASE="${GNC_BASE:-/opt/gnc}"
LOCK="${GNC_LOCK:-/var/lock/gnc-update.lock}"
MODE=pull
ONLY=""
DETAY=0

for a in "$@"; do
  case "$a" in
    --durum|-d) MODE=durum ;;
    --detay|-v) DETAY=1 ;;
    -*) printf '[x] bilinmeyen seçenek: %s\n' "$a" >&2; exit 2 ;;
    *) ONLY="$a" ;;
  esac
done

say()  { printf '%s\n' "$*"; }
ok()   { printf '\033[32m[+] %s\033[0m\n' "$*"; }
warn() { printf '\033[33m[!] %s\033[0m\n' "$*"; }
err()  { printf '\033[31m[x] %s\033[0m\n' "$*" >&2; }

depolar() {
  local d name
  for d in "$BASE"/*/; do
    [[ -d "${d}.git" ]] || continue
    name=$(basename "$d")
    [[ -n "$ONLY" && "$name" != "$ONLY" ]] && continue
    printf '%s\n' "$name"
  done
}

if [[ "$MODE" == "durum" ]]; then
  printf '%-16s %-10s %-10s %s\n' "DEPO" "DAL" "HEAD" "DEĞİŞEN"
  for r in $(depolar); do
    d="$BASE/$r"
    br=$(git -C "$d" symbolic-ref --short -q HEAD || echo "(detached)")
    head=$(git -C "$d" rev-parse --short HEAD 2>/dev/null || echo "?")
    dirty=$(git -C "$d" status --porcelain 2>/dev/null | wc -l)
    printf '%-16s %-10s %-10s %s\n' "$r" "$br" "$head" "${dirty} dosya"
  done
  exit 0
fi

[[ $EUID -eq 0 ]] || { err "root gerekli: sudo bash $0"; exit 1; }

# oto-guncelle ile aynı kilit: fetch sırasında reset/build yarışı olmasın
exec 9>"$LOCK"
if ! flock -w 900 9; then
  err "kilit alınamadı — süren bir dağıtım var, birkaç dakika sonra tekrar deneyin"
  exit 1
fi

CHANGED=0
FAILED=0
printf '%-16s %-8s %-18s %s\n' "DEPO" "DAL" "SÜRÜM" "SONUÇ"
printf '%s\n' "------------------------------------------------------------------------------"

for r in $(depolar); do
  d="$BASE/$r"
  git config --global --add safe.directory "$d" >/dev/null 2>&1 || true
  br=$(git -C "$d" symbolic-ref --short -q HEAD || echo "")
  if [[ -z "$br" ]]; then
    warn "$r: detached HEAD — atlandı"
    FAILED=$((FAILED + 1)); continue
  fi

  before=$(git -C "$d" rev-parse --short HEAD 2>/dev/null || echo "?")
  if [[ $DETAY -eq 1 ]]; then
    say ""
    say "── $r ($br)"
    say "   remote: $(git -C "$d" remote get-url origin 2>/dev/null || echo '?')"
    say "   yerel : $before  $(git -C "$d" log -1 --format='%s' 2>/dev/null | head -c 90)"
  fi

  ferr=$(git -C "$d" fetch --all --prune --quiet 2>&1)
  if [[ $? -ne 0 ]]; then
    printf '%-16s %-8s %-18s %s\n' "$r" "$br" "$before" "FETCH HATASI"
    [[ -n "$ferr" ]] && say "   ↳ $(printf '%s' "$ferr" | tail -2 | tr '\n' ' ')"
    FAILED=$((FAILED + 1)); continue
  fi

  target="origin/$br"
  if [[ -z "$(git -C "$d" rev-parse --verify -q "$target" 2>/dev/null)" ]]; then
    printf '%-16s %-8s %-18s %s\n' "$r" "$br" "$before" "UZAK DAL YOK"
    say "   ↳ uzakta '$br' dalı yok (mevcut: $(git -C "$d" branch -r 2>/dev/null | sed 's/^ *//' | tr '\n' ' '))"
    FAILED=$((FAILED + 1)); continue
  fi

  if [[ $DETAY -eq 1 ]]; then
    say "   uzak  : $(git -C "$d" rev-parse --short "$target")  geride: $(git -C "$d" rev-list --count "HEAD..$target" 2>/dev/null) commit"
  fi

  # Yerelde takip edilmeyen/commit edilmiş değişiklik varsa onları da atarız;
  # sunucuda tek doğru kaynak Git'tir (oto-guncelle de reset --hard kullanır).
  rerr=$(git -C "$d" reset --hard "$target" --quiet 2>&1)
  if [[ $? -ne 0 ]]; then
    printf '%-16s %-8s %-18s %s\n' "$r" "$br" "$before" "RESET HATASI"
    [[ -n "$rerr" ]] && say "   ↳ $(printf '%s' "$rerr" | tail -2 | tr '\n' ' ')"
    FAILED=$((FAILED + 1)); continue
  fi

  after=$(git -C "$d" rev-parse --short HEAD 2>/dev/null || echo "?")
  if [[ "$before" == "$after" ]]; then
    printf '%-16s %-8s %-18s %s\n' "$r" "$br" "$before" "güncel"
  else
    printf '%-16s %-8s %-18s %s\n' "$r" "$br" "$before→$after" "güncellendi"
    CHANGED=$((CHANGED + 1))
  fi
done

printf '%s\n' "------------------------------------------------------------------------------"
if [[ $DETAY -eq 1 ]]; then
  for d in "$BASE"/*/; do
    [[ -d "${d}.git" ]] || say "   GIT YOK: $(basename "$d") — pull edilemez (elle kurulmuş/klonlanmamış)"
  done
fi
say "değişen depo: $CHANGED · sorunlu: $FAILED"
say ""
say "Not: kod çekildi, süreçler yeniden başlatılmadı."
say "Yayına almak için: sudo bash $BASE/gnc-inc/deploy/elle-guncelle.sh   (ERP + randevu)"
[[ $FAILED -gt 0 ]] && exit 1 || exit 0
