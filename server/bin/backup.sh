#!/usr/bin/env bash
# Sichert die Datenbank (pg_dump) und die Zustandsdateien (Einladungscode) des SyncDrive-Servers.
# Die Dateien in den Freigaben gehören dir und werden nicht mitgesichert.
#
#   ./bin/backup.sh                       # Container "syncdrive", Ziel ./backups
#   SYNCDRIVE_CONTAINER=SyncDrive BACKUP_DIR=/mnt/user/backups/syncdrive KEEP=14 ./bin/backup.sh
#
# Funktioniert mit der eingebauten Datenbank (ein Container) und mit einer vorhandenen PostgreSQL.
# Auf Unraid per Plugin "User Scripts" täglich ausführen.
set -euo pipefail

APP="${SYNCDRIVE_CONTAINER:-syncdrive}"
DEST="${BACKUP_DIR:-./backups}"
KEEP="${KEEP:-14}"
# Für vorhandene Datenbanken: pg_dump in der neuesten Version kann auch ältere Server lesen (nicht umgekehrt)
PG_IMAGE="${PG_IMAGE:-postgres:19-alpine}"
PGBIN=/usr/lib/postgresql/19/bin

docker inspect "$APP" > /dev/null 2>&1 || { echo "Container '$APP' nicht gefunden (SYNCDRIVE_CONTAINER setzen)." >&2; exit 1; }

env_of() { docker exec "$APP" printenv "$1" 2>/dev/null || true; }

DB_HOST="$(env_of DB_HOST)"
DB_PORT="$(env_of DB_PORT)"
DB_DATABASE="$(env_of DB_DATABASE)"
DB_USERNAME="$(env_of DB_USERNAME)"
: "${DB_DATABASE:=syncdrive}" "${DB_USERNAME:=syncdrive}" "${DB_PORT:=5432}"

stamp="$(date +%Y-%m-%d_%H%M%S)"
mkdir -p "$DEST"
db_file="$DEST/syncdrive-db-$stamp.sql.gz"
state_file="$DEST/syncdrive-state-$stamp.tar.gz"

echo "Datenbank sichern …"
if [ "$(env_of DB_HOST)" = "127.0.0.1" ] || [ -z "$DB_HOST" ]; then
    # Eingebaute Datenbank: Unix-Socket im Container, lokal ohne Passwort
    docker exec "$APP" test -s "/data/postgres/pg19/PG_VERSION" || { echo "Keine eingebaute Datenbank gefunden." >&2; exit 1; }
    docker exec "$APP" "$PGBIN/pg_dump" -h /run/postgresql -U "$DB_USERNAME" -d "$DB_DATABASE" \
        --no-owner --no-privileges --clean --if-exists | gzip > "$db_file.part"
else
    export PGPASSWORD="$(env_of DB_PASSWORD)"
    export PGSSLMODE="$(env_of DB_SSLMODE)"
    : "${PGSSLMODE:=prefer}"
    export PGSSLMODE

    docker run --rm --network "container:$APP" -e PGPASSWORD -e PGSSLMODE "$PG_IMAGE" \
        pg_dump -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USERNAME" -d "$DB_DATABASE" \
        --no-owner --no-privileges --clean --if-exists | gzip > "$db_file.part"
fi
mv "$db_file.part" "$db_file"

echo "Zustand sichern …"
docker exec "$APP" sh -c 'cd /data && tar -czf - --exclude=./postgres .' > "$state_file.part"
mv "$state_file.part" "$state_file"

chmod 600 "$db_file" "$state_file"

# Nur die jüngsten KEEP Sicherungen behalten
for pattern in "syncdrive-db-*.sql.gz" "syncdrive-state-*.tar.gz"; do
    # shellcheck disable=SC2012
    ls -1t "$DEST"/$pattern 2>/dev/null | tail -n +"$((KEEP + 1))" | while read -r old; do rm -f -- "$old"; done
done

echo "Fertig:"
ls -lh "$db_file" "$state_file"
