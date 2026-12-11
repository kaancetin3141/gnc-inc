#!/bin/bash
# GNC ekosistemi — günlük yedekleme
# Tüm PostgreSQL veritabanları + kullanıcı yüklemeleri, 14 günlük rotasyon.
set -euo pipefail

BACKUP_ROOT="/var/backups/gnc"
DATE=$(date +%F)
DEST="$BACKUP_ROOT/$DATE"
mkdir -p "$DEST"

# Aynı anda iki yedek çalışmasın (cron tıklaması + elle çalıştırma).
exec 8>/var/lock/gnc-backup.lock
flock -n 8 || { echo "[$(date '+%H:%M:%S')] başka bir yedekleme sürüyor — bu tur atlandı"; exit 0; }

info() { echo "[$(date '+%H:%M:%S')] $*"; }
warn() { echo "[$(date '+%H:%M:%S')] [!] $*"; }

info "PostgreSQL dump başlıyor…"
for db in gnc_inc gnc_erp kaloriai fruitstorm cubiq; do
  # Veritabanı yoksa atla (ör. ana-site modunda yalnız gnc_inc bulunur)
  if ! sudo -u postgres psql -tAc "SELECT 1 FROM pg_database WHERE datname='$db'" | grep -q 1; then
    info "  $db yok — atlandı"
    continue
  fi
  # Tek veritabanının hatası tüm yedeklemeyi durdurmasın (set -e tuzağı).
  if sudo -u postgres pg_dump "$db" | gzip > "$DEST/$db.sql.gz" && [[ -s "$DEST/$db.sql.gz" ]]; then
    info "  $db → $DEST/$db.sql.gz ($(du -h "$DEST/$db.sql.gz" | cut -f1))"
  else
    warn "  $db dump BAŞARISIZ — boş dosya silindi"
    rm -f "$DEST/$db.sql.gz"
  fi
done

# ERP SQLite veritabanı (gnc-erp sqlite provider — dosya tabanlı)
if [[ -d /opt/gnc/gnc-erp/db ]]; then
  if tar -czf "$DEST/gnc-erp-sqlite.tar.gz" -C /opt/gnc/gnc-erp/db . 2>/dev/null; then
    info "  gnc-erp SQLite → $DEST/gnc-erp-sqlite.tar.gz ($(du -h "$DEST/gnc-erp-sqlite.tar.gz" | cut -f1))"
  else
    warn "  gnc-erp SQLite arşivlenemedi"
  fi
fi

# Yeni uygulamaların SQLite veritabanları (ikimiz/usta-berber).
# sqlite3 .backup = uygulama açıkken bile tutarlı kopya; yoksa düz kopya.
for f in /opt/gnc/ikimiz/db/ikimiz.db /opt/gnc/usta-berber/prisma/dev.db; do
  [[ -f "$f" ]] || continue
  name=$(basename "$f")
  if command -v sqlite3 >/dev/null 2>&1; then
    if ! sqlite3 "$f" ".backup '$DEST/$name'" 2>/dev/null; then
      warn "  $f yedeklenemedi (sqlite3)"
      continue
    fi
  else
    cp -a "$f" "$DEST/$name" 2>/dev/null || { warn "  $f yedeklenemedi (cp)"; continue; }
  fi
  info "  $f → $DEST/$name ($(du -h "$DEST/$name" | cut -f1))"
done

# Kullanıcı yüklemeleri (ERP faturaları, oyun temaları vs.)
for dir in /opt/gnc/gnc-erp/public/uploads /opt/gnc/kaloriai/public/uploads; do
  [[ -d "$dir" ]] || continue
  if tar -czf "$DEST/$(basename "$(dirname "$dir")")-uploads.tar.gz" -C "$dir" . 2>/dev/null; then
    info "  $dir arşivlendi"
  else
    warn "  $dir arşivlenemedi"
  fi
done

info "Eski yedekler temizleniyor (14 gün)…"
find "$BACKUP_ROOT" -maxdepth 1 -type d -name "20*" | sort | head -n -14 | xargs -r rm -rf

info "Yedekleme tamamlandı: $DEST ($(du -sh "$DEST" | cut -f1))"
