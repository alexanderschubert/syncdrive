#!/usr/bin/env bash
# Stellt eine Sicherung von bin/backup.sh wieder her.
#
#   ./bin/restore.sh backups/syncdrive-db-2026-12-19_030000.sql.gz [backups/syncdrive-state-2026-12-19_030000.tar.gz]
#
# ACHTUNG: überschreibt die Tabellen der SyncDrive-Datenbank (Geräte, Änderungsprotokoll). Die Dateien in den
# Freigaben bleiben unberührt; der Server gleicht sie beim Neustart wieder mit der Datenbank ab.
set -euo pipefail

APP="${SYNCDRIVE_CONTAINER:-syncdrive}"
PG_IMAGE="${PG_IMAGE:-postgres:19-alpine}"
PGBIN=/usr/lib/postgresql/19/bin
DB_DUMP="${1:-}"
STATE="${2:-}"

[ -f "$DB_DUMP" ] || { echo "Aufruf: $0 <db-dump.sql.gz> [state.tar.gz]" >&2; exit 1; }
[ -z "$STATE" ] || [ -f "$STATE" ] || { echo "Datei nicht gefunden: $STATE" >&2; exit 1; }
docker inspect "$APP" > /dev/null 2>&1 || { echo "Container '$APP' nicht gefunden (SYNCDRIVE_CONTAINER setzen)." >&2; exit 1; }

env_of() { docker exec "$APP" printenv "$1" 2>/dev/null || true; }

DB_HOST="$(env_of DB_HOST)"
DB_PORT="$(env_of DB_PORT)"
DB_DATABASE="$(env_of DB_DATABASE)"
DB_USERNAME="$(env_of DB_USERNAME)"
: "${DB_DATABASE:=syncdrive}" "${DB_USERNAME:=syncdrive}" "${DB_PORT:=5432}"

echo "Alle aktuellen SyncDrive-Daten der Datenbank werden ersetzt durch: $DB_DUMP${STATE:+ und $STATE}"
read -r -p "Zum Fortfahren 'ja' eingeben: " answer
[ "$answer" = "ja" ] || { echo "Abgebrochen."; exit 1; }

echo "Datenbank wiederherstellen …"
# Dumps aus PostgreSQL 17 und neuer enthalten eine Zeile (transaction_timeout), die ältere Server nicht kennen – sie ist ohne Wirkung
if [ "$DB_HOST" = "127.0.0.1" ] || [ -z "$DB_HOST" ]; then
    gunzip -c "$DB_DUMP" | grep -v '^SET transaction_timeout' | docker exec -i "$APP" "$PGBIN/psql" \
        -v ON_ERROR_STOP=1 -q -h /run/postgresql -U "$DB_USERNAME" -d "$DB_DATABASE" > /dev/null
else
    export PGPASSWORD="$(env_of DB_PASSWORD)"
    export PGSSLMODE="$(env_of DB_SSLMODE)"
    : "${PGSSLMODE:=prefer}"
    export PGSSLMODE

    gunzip -c "$DB_DUMP" | grep -v '^SET transaction_timeout' | docker run --rm -i --network "container:$APP" -e PGPASSWORD -e PGSSLMODE "$PG_IMAGE" \
        psql -v ON_ERROR_STOP=1 -q -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USERNAME" -d "$DB_DATABASE" > /dev/null
fi

if [ -n "$STATE" ]; then
    echo "Zustand wiederherstellen …"
    docker exec -i "$APP" tar -C /data -xzf - < "$STATE"
fi

echo "Server neu starten (gleicht die Freigaben mit der Datenbank ab) …"
docker restart "$APP" > /dev/null

echo "Fertig. Prüfen: In der Mac-App synchronisieren."
