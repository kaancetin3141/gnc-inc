#!/bin/bash
# GNC ekosistemi — günlük yedekleme
# Tüm PostgreSQL veritabanları + kullanıcı yüklemeleri, 14 günlük rotasyon.
set -euo pipefail

BACKUP_ROOT="/var/backups/gnc"
DATE=$(date +%F)
DEST="$BACKUP_ROOT/$DATE"
mkdir -p "$DEST"

info() { echo "[$(date '+%H:%M:%S')] $*"; }

info "PostgreSQL dump başlıyor…"
for db in gnc_inc gnc_erp kaloriai fruitstorm cubiq; do
  # Veritabanı yoksa atla (ör. ana-site modunda yalnız gnc_inc bulunur)
  if ! sudo -u postgres psql -tAc "SELECT 1 FROM pg_database WHERE datname='$db'" | grep -q 1; then
    info "  $db yok — atlandı"
    continue
  fi
  sudo -u postgres pg_dump "$db" | gzip > "$DEST/$db.sql.gz"
  info "  $db → $DEST/$db.sql.gz ($(du -h "$DEST/$db.sql.gz" | cut -f1))"
done

# ERP SQLite veritabanı (gnc-erp sqlite provider — dosya tabanlı)
if [[ -d /opt/gnc/gnc-erp/db ]]; then
  tar -czf "$DEST/gnc-erp-sqlite.tar.gz" -C /opt/gnc/gnc-erp/db . \
    && info "  gnc-erp SQLite → $DEST/gnc-erp-sqlite.tar.gz ($(du -h "$DEST/gnc-erp-sqlite.tar.gz" | cut -f1))"
fi

# Yeni uygulamaların SQLite veritabanları (ikimiz/usta-berber).
# sqlite3 .backup = uygulama açıkken bile tutarlı kopya; yoksa düz kopya.
for f in /opt/gnc/ikimiz/db/ikimiz.db /opt/gnc/usta-berber/prisma/dev.db; do
  [[ -f "$f" ]] || continue
  name=$(basename "$f")
  if command -v sqlite3 >/dev/null 2>&1; then
    sqlite3 "$f" ".backup '$DEST/$name'" \
      && info "  $f → $DEST/$name ($(du -h "$DEST/$name" | cut -f1))"
  else
    cp -a "$f" "$DEST/$name" && info "  $f → $DEST/$name (cp)"
  fi
done

# Kullanıcı yüklemeleri (ERP faturaları, oyun temaları vs.)
for dir in /opt/gnc/gnc-erp/public/uploads /opt/gnc/kaloriai/public/uploads; do
  [[ -d "$dir" ]] && tar -czf "$DEST/$(basename "$(dirname "$dir")")-uploads.tar.gz" -C "$dir" . \
    && info "  $dir arşivlendi"
done

info "Eski yedekler temizleniyor (14 gün)…"
find "$BACKUP_ROOT" -maxdepth 1 -type d -name "20*" | sort | head -n -14 | xargs -r rm -rf

info "Yedekleme tamamlandı: $DEST ($(du -sh "$DEST" | cut -f1))"
