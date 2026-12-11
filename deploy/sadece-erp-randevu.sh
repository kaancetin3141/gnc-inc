#!/usr/bin/env bash
# ============================================================
# sadece-erp-randevu.sh — sunucuyu "ERP + Randevu" moduna alır
# ------------------------------------------------------------
# t3.micro (1 GB) üzerinde 8 servis birlikte çalışırken RAM/derleme
# sıkışıyor. Bu mod YALNIZCA şunları ayakta tutar:
#     · gnc-erp  → CRM       :3001  (crm.gncinc.online)
#     · randevu  → Randevu   :3002  (randevu.gncinc.online)
# Kalan servisleri pm2'den siler, ecosystem dosyasını filtreler,
# otomatik dağıtımı bu iki repoyla sınırlar ve randevu deposunu onarır.
#
# Kullanım:
#   sudo bash sadece-erp-randevu.sh             # modu kur
#   sudo bash sadece-erp-randevu.sh --durum     # sadece durum göster
#   sudo bash sadece-erp-randevu.sh --geri-al   # tüm servisleri geri getir
# ============================================================
set -uo pipefail

BASE=/opt/gnc
ECO="$BASE/ecosystem.config.cjs"
BACKUP="$BASE/ecosystem.config.cjs.yedek"
KAPSAM=/etc/gnc/kapsam
OTO=/usr/local/bin/gnc-oto-guncelle
KEEP="gnc-erp randevu"
ALL="gnc-inc gnc-erp randevu kaloriai fruitstorm cubiq petguardian gridpop"
MODE="${1:-kur}"

say()  { printf '%s\n' "$*"; }
ok()   { printf '\033[32m[+] %s\033[0m\n' "$*"; }
warn() { printf '\033[33m[!] %s\033[0m\n' "$*"; }
err()  { printf '\033[31m[x] %s\033[0m\n' "$*" >&2; }

is_kept() { case " $KEEP " in *" $1 "*) return 0 ;; esac; return 1; }

# ERP'nin randevu hatırlatma cron'u (mini-services/appointment-reminders, :3011).
# Ayrı pm2 süreci olarak çalışır; CRON_SECRET iki tarafta aynı olmalı.
setup_reminders() {
  local erp="$BASE/gnc-erp" svc="$BASE/gnc-erp/mini-services/appointment-reminders"
  local bun secret
  bun="$(command -v bun || echo /root/.bun/bin/bun)"
  if [[ ! -f "$svc/index.ts" ]]; then
    warn "hatırlatma servisi kaynağı yok ($svc) — atlandı"
    return 0
  fi
  secret=$(sed -n 's/^CRON_SECRET=//p' "$erp/.env" 2>/dev/null | head -1 | tr -d '"')
  if [[ -z "$secret" ]]; then
    secret=$(openssl rand -hex 24)
    printf '\n# randevu hatırlatma servisi (mini-services) ile paylaşılır\nCRON_SECRET=%s\n' "$secret" >>"$erp/.env"
    ok "ERP .env içine CRON_SECRET eklendi"
  fi
  printf 'APP_URL=http://127.0.0.1:3001\nCRON_SECRET=%s\n' "$secret" >"$svc/.env"
  chmod 600 "$svc/.env"

  # Süreci ANA ecosystem'e ekle: bekci.sh ve servis.sh yalnız oradan okuyor,
  # ayrı dosyada kalırsa hatırlatma işçisi ölünce kimse kaldırmaz.
  if [[ -f "$ECO" ]] && node - "$ECO" "$svc" "$bun" <<'NODE'
const fs = require("fs");
const p = process.argv[2], cwd = process.argv[3], bun = process.argv[4];
let c;
try { c = require(p); } catch { process.exit(1); }
const apps = (c.apps || []).filter((a) => a.name !== "randevu-hatirlatma");
apps.push({
  name: "randevu-hatirlatma",
  cwd,
  script: bun,
  args: "index.ts",
  interpreter: "none",
  max_memory_restart: "120M",
  env: { NODE_ENV: "production" },
});
fs.writeFileSync(p, "module.exports = " + JSON.stringify({ apps }, null, 2) + ";\n");
NODE
  then
    pm2 delete randevu-hatirlatma >/dev/null 2>&1 || true
    if pm2 start "$ECO" --only randevu-hatirlatma >/dev/null 2>&1; then
      ok "randevu-hatirlatma :3011 başlatıldı (ecosystem'e kayıtlı, bekçi izliyor)"
    else
      warn "randevu-hatirlatma başlatılamadı — pm2 logs randevu-hatirlatma"
    fi
  else
    # ecosystem yok/okunamıyorsa kendi tanımıyla çalıştır
    cat >"$svc/ecosystem.cjs" <<EOF
module.exports = { apps: [{
  name: "randevu-hatirlatma", cwd: "$svc", script: "$bun", args: "index.ts",
  interpreter: "none", max_memory_restart: "120M",
  env: { NODE_ENV: "production" },
}]};
EOF
    pm2 delete randevu-hatirlatma >/dev/null 2>&1 || true
    pm2 start "$svc/ecosystem.cjs" >/dev/null 2>&1 \
      && ok "randevu-hatirlatma :3011 başlatıldı (ayrı ecosystem)" \
      || warn "randevu-hatirlatma başlatılamadı — pm2 logs randevu-hatirlatma"
  fi
}

durum() {
  say "== pm2 =="
  pm2 list 2>/dev/null | sed -n '1,30p' || warn "pm2 yok"
  say ""
  say "== sağlık =="
  printf '  CRM      :3001  %s\n' "$(curl -s -o /dev/null -w '%{http_code}' -m 6 http://127.0.0.1:3001/api/health || echo 000)"
  printf '  Randevu  :3002  %s\n' "$(curl -s -o /dev/null -w '%{http_code}' -m 6 http://127.0.0.1:3002/healthz || echo 000)"
  printf '  Hatırlatma :3011 %s\n' "$(curl -s -o /dev/null -w '%{http_code}' -m 6 http://127.0.0.1:3011/health || echo 000)"
  if [[ -f "$KAPSAM" ]]; then say ""; say "kapsam: $(cat "$KAPSAM")"; else say ""; say "kapsam: (tam mod)"; fi
  say ""
  say "== randevu sürümü =="
  curl -s -m 8 "http://127.0.0.1:3002/isletme/sik-kuafor" | grep -o 'style.css?v=[a-z0-9]*' | head -1 || true
  [[ -f /root/gnc-usta-owner.txt ]] && say "usta-berber parolası: /root/gnc-usta-owner.txt" || true
}

kur() {
  [[ $EUID -eq 0 ]] || { err "root gerekli: sudo bash $0"; exit 1; }
  command -v pm2 >/dev/null 2>&1 || { err "pm2 bulunamadı"; exit 1; }
  [[ -f "$ECO" ]] || { err "$ECO yok — önce deploy/kurulum.sh çalışmış olmalı"; exit 1; }

  say "== 1) ecosystem yalnız ERP + Randevu =="
  node - "$ECO" "$BACKUP" <<'NODE'
const fs = require("fs");
const src = process.argv[2];
const bak = process.argv[3];
const c = require(src);
const keep = new Set(["gnc-erp", "randevu"]);
const all = c.apps || [];
const apps = all.filter((a) => keep.has(a.name));
if (apps.length < 2) {
  console.error("ecosystem'de eksik süreç: " + apps.map((a) => a.name).join(", "));
  process.exit(2);
}
// Yedek yalnızca TAM yapılandırmadan alınır; ikinci çalıştırma yedeği ezmez.
if (!fs.existsSync(bak) || all.length > 2) fs.copyFileSync(src, bak);
fs.writeFileSync(src, "module.exports = " + JSON.stringify({ apps }, null, 2) + ";\n");
console.log("tutulan: " + apps.map((a) => a.name).join(" "));
NODE
  [[ $? -eq 0 ]] || { err "ecosystem filtrelenemedi — değişiklik yapılmadı"; exit 1; }
  ok "yedek: $BACKUP"

  say "== 2) kapsam dışı pm2 süreçleri kaldırılıyor =="
  for svc in $ALL; do
    is_kept "$svc" && continue
    if pm2 describe "$svc" >/dev/null 2>&1; then
      pm2 delete "$svc" >/dev/null 2>&1 && ok "$svc durduruldu ve pm2'den silindi" || warn "$svc silinemedi"
    fi
  done

  say "== 3) randevu deposu Git main ile eşitleniyor =="
  local app="$BASE/randevu"
  if [[ -d "$app/.git" ]]; then
    cd "$app" || exit 1
    git remote set-url origin https://github.com/kaancetin3141/randevu.git
  else
    if [[ -d "$app" ]]; then
      mv "$app" "$app.eski.$(date +%s)" && warn "eski randevu dizini yedeklendi"
    fi
    git clone -q https://github.com/kaancetin3141/randevu.git "$app" \
      || { err "randevu klonlanamadı"; exit 1; }
    cd "$app" || exit 1
  fi
  git config --global --add safe.directory "$app" >/dev/null 2>&1 || true
  git fetch -q origin main && git reset --hard -q origin/main \
    || { err "randevu güncellenemedi"; exit 1; }
  [[ -f .env ]] || printf 'CRM_BASE_URL=http://127.0.0.1:3001\nBASE_DOMAIN=gncinc.online\n' >.env
  ok "randevu $(git rev-parse --short HEAD) · bk-shell: $(grep -c 'bk-shell' views.ts 2>/dev/null || true)"

  say "== 4) süreçler başlatılıyor =="
  for svc in $KEEP; do
    pm2 restart "$svc" --update-env >/dev/null 2>&1 \
      || pm2 start "$ECO" --only "$svc" >/dev/null 2>&1 \
      || warn "$svc başlatılamadı (pm2 logs $svc)"
  done
  setup_reminders
  pm2 save >/dev/null 2>&1 && ok "pm2 dump kaydedildi (sunucu açılışında yalnız ERP + Randevu + hatırlatma gelir)"

  say "== 5) otomasyon kapsamı =="
  mkdir -p /etc/gnc
  printf 'GNC_REPOLAR="gnc-erp randevu"\n' >"$KAPSAM"
  ok "$KAPSAM yazıldı"
  if [[ -f "$OTO" ]]; then
    node - "$OTO" <<'PATCH'
const fs = require("fs");
const p = process.argv[2];
let s = fs.readFileSync(p, "utf8");
if (s.includes("GNC_REPOLAR")) {
  console.log("oto-guncelle: yama zaten var");
  process.exit(0);
}
s = s.replace(
  "set -uo pipefail",
  "set -uo pipefail\n[ -f /etc/gnc/kapsam ] && . /etc/gnc/kapsam"
);
s = s.replace(
  'for r in "${!RESTART_WITH[@]}"; do',
  'for r in ${GNC_REPOLAR:-"${!RESTART_WITH[@]}"}; do'
);
if (!s.includes("GNC_REPOLAR")) {
  console.error("oto-guncelle: yama noktası bulunamadı");
  process.exit(1);
}
fs.writeFileSync(p, s);
console.log("oto-guncelle: yalnız gnc-erp + randevu repoları işlenecek");
PATCH
    [[ $? -eq 0 ]] && ok "oto-guncelle kapsamlandı (gnc-erp, randevu)" || warn "oto-guncelle yamalanamadı"
  else
    warn "$OTO yok — otomatik dağıtım zaten kurulu değil"
  fi

  # Kapsam dışı uygulamaların cron'ları: PetGuardian web (pm2'ye geri ekler)
  # ve KaloriAI push (kapalı uygulamaya istek atar).
  local before after
  before="$(crontab -l 2>/dev/null || true)"
  after="$(printf '%s\n' "$before" | grep -vE 'gnc-pg-web|gnc-kaloriai-push' || true)"
  if [[ "$before" != "$after" ]]; then
    printf '%s\n' "$after" | crontab - \
      && ok "kapsam dışı cron'lar kaldırıldı (petguardian web, kaloriai push)" \
      || warn "crontab güncellenemedi"
  fi

  say ""
  say "== 6) doğrulama =="
  local crm=000 rdv=000
  for _ in $(seq 1 12); do
    crm=$(curl -s -o /dev/null -w '%{http_code}' -m 6 http://127.0.0.1:3001/api/health || echo 000)
    rdv=$(curl -s -o /dev/null -w '%{http_code}' -m 6 http://127.0.0.1:3002/healthz || echo 000)
    [[ "$crm" == 200 && "$rdv" == 200 ]] && break
    sleep 2
  done
  [[ "$crm" == 200 ]] && ok "CRM      :3001 → 200" || err "CRM      :3001 → $crm (pm2 logs gnc-erp --lines 40)"
  [[ "$rdv" == 200 ]] && ok "Randevu  :3002 → 200" || err "Randevu  :3002 → $rdv (pm2 logs randevu --lines 40)"
  say ""
  say "https://crm.gncinc.online · https://randevu.gncinc.online"
  say "Kapalı: gncinc.online, kaloriai, fruitstorm, cubiq, petguardian, gridpop"
  say "Geri almak için: sudo bash $0 --geri-al"
}

geri_al() {
  [[ $EUID -eq 0 ]] || { err "root gerekli: sudo bash $0"; exit 1; }
  say "== ecosystem geri yükleniyor =="
  if [[ -f "$BACKUP" ]]; then
    cp -a "$BACKUP" "$ECO" && ok "ecosystem eski haline döndü"
  else
    warn "$BACKUP yok — tüm süreçleri kurulum.sh yeniden tanımlamalı"
  fi
  rm -f "$KAPSAM" && ok "kapsam sınırı kaldırıldı"
  if [[ -f "$BASE/gnc-inc/deploy/oto-guncelle.sh" ]]; then
    install -m 755 "$BASE/gnc-inc/deploy/oto-guncelle.sh" "$OTO" \
      && ok "oto-guncelle tam sürümle değiştirildi"
  fi
  if [[ -f "$ECO" ]]; then
    pm2 start "$ECO" >/dev/null 2>&1 && ok "pm2 süreçleri başlatıldı"
    setup_reminders
    pm2 save >/dev/null 2>&1
  fi
  say "PetGuardian web yayını için: sudo bash $BASE/petguardian/deploy/petguardian-web-kur.sh"
  durum
}

case "$MODE" in
  --durum|-d) durum ;;
  --geri-al|-g) geri_al ;;
  kur) kur; say ""; durum ;;
  *) err "bilinmeyen mod: $MODE (kur | --durum | --geri-al)"; exit 2 ;;
esac
