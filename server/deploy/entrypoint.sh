#!/bin/sh
set -e

DATA=/data
mkdir -p "$DATA"

# ------------------------------------------------------------
# Einladungscode: aus der Umgebung – sonst einmalig erzeugt und in /data gespeichert.
# ------------------------------------------------------------
if [ -z "${SD_INVITE:-}" ]; then
    if [ ! -s "$DATA/.invite" ]; then
        head -c 64 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 12 > "$DATA/.invite"
        chmod 600 "$DATA/.invite"
        echo "SyncDrive: Neuer Einladungscode erzeugt (steht in $DATA/.invite): $(cat "$DATA/.invite")"
    fi
    SD_INVITE="$(cat "$DATA/.invite")"
fi
export SD_INVITE

: "${DB_CONNECTION:=pgsql}" "${DB_PORT:=5432}" "${PUID:=99}" "${PGID:=100}"
export DB_CONNECTION DB_PORT PUID PGID

# ------------------------------------------------------------
# Datenbank: mit DB_HOST eine vorhandene PostgreSQL-Instanz, ohne
# DB_HOST die eingebaute (hört nur im Container, Daten in /data).
#
# Die eingebaute Datenbank läuft immer in der aktuellen Hauptversion
# (PG_MAJOR, passend zum Dockerfile). Ihre Daten liegen in einem
# Unterordner je Hauptversion (pg19). Findet der Start Daten einer
# älteren Version, werden sie selbstständig übernommen; der alte
# Ordner bleibt als Sicherung liegen (nach der Prüfung löschbar).
# ------------------------------------------------------------
rm -f /etc/supervisor/conf.d/postgres.conf
EMBEDDED_DB=0
PG_MAJOR=19
PGBIN=/usr/lib/postgresql/$PG_MAJOR/bin
PG_ROOT=$DATA/postgres
PGDATA=$PG_ROOT/pg$PG_MAJOR
PGOPTS="-c listen_addresses=127.0.0.1 -c unix_socket_directories=/run/postgresql -c shared_buffers=128MB -c max_connections=60"
UPGRADE_SQL=/run/postgresql/upgrade.sql
UPGRADE_MARK=$PG_ROOT/.upgrade-incomplete

as_postgres() {
    su postgres -s /bin/sh -c "$1"
}

if [ -z "${DB_HOST:-}" ]; then
    EMBEDDED_DB=1
    : "${DB_DATABASE:=syncdrive}" "${DB_USERNAME:=syncdrive}"

    case "$DB_DATABASE$DB_USERNAME" in
        *[!a-z0-9_]*|"")
            echo "SyncDrive: DB_DATABASE und DB_USERNAME dürfen bei der eingebauten Datenbank nur a-z, 0-9 und _ enthalten."
            exit 1
            ;;
    esac

    mkdir -p "$PG_ROOT" /run/postgresql
    chown postgres:postgres "$PG_ROOT" /run/postgresql
    chmod 700 "$PG_ROOT"

    # Passwort einmalig erzeugen und in /data ablegen (wird bei jedem Start der Datenbank wieder zugewiesen).
    if [ -n "${DB_PASSWORD:-}" ]; then
        DBPASS="$DB_PASSWORD"
    else
        if [ ! -s "$DATA/.db_password" ]; then
            head -c 64 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 32 > "$DATA/.db_password"
        fi
        DBPASS="$(cat "$DATA/.db_password")"
        chmod 600 "$DATA/.db_password"
    fi
    case "$DBPASS" in
        *[!A-Za-z0-9]*|"")
            echo "SyncDrive: Das Datenbank-Passwort der eingebauten Datenbank darf nur Buchstaben und Ziffern enthalten (DB_PASSWORD leeren bzw. $DATA/.db_password löschen)."
            exit 1
            ;;
    esac

    # Eine unterbrochene Aktualisierung: den halbfertigen neuen Datenordner verwerfen, der alte ist unberührt
    if [ -e "$UPGRADE_MARK" ]; then
        echo "SyncDrive: Die letzte Aktualisierung der Datenbank wurde unterbrochen – sie wird wiederholt."
        rm -rf "$PGDATA"
        rm -f "$UPGRADE_MARK"
    fi
    rmdir "$PGDATA" 2>/dev/null || true
    rm -f "$UPGRADE_SQL"

    if [ ! -s "$PGDATA/PG_VERSION" ]; then
        # Älteren Datenordner suchen: pgNN im Volume
        OLD_DIR=""
        OLD_VER=""
        for d in $(ls -d "$PG_ROOT"/pg[0-9]* 2>/dev/null | sort -V -r); do
            v="$(cat "$d/PG_VERSION" 2>/dev/null || true)"
            if [ -n "$v" ] && [ "$v" != "$PG_MAJOR" ]; then
                OLD_DIR="$d"
                OLD_VER="$v"
                break
            fi
        done

        if [ -n "$OLD_DIR" ]; then
            OLD_BIN=/usr/lib/postgresql/$OLD_VER/bin
            if [ ! -x "$OLD_BIN/postgres" ]; then
                echo "SyncDrive: Der Datenordner $OLD_DIR stammt von PostgreSQL $OLD_VER, dieses Image enthält nur PostgreSQL $PG_MAJOR und die direkte Vorgängerversion. Mit einer älteren Image-Version sichern (bin/backup.sh) und in eine neue Datenbank einspielen."
                exit 1
            fi

            echo "SyncDrive: Aktualisiere die eingebaute Datenbank von PostgreSQL $OLD_VER auf $PG_MAJOR (der alte Datenordner $OLD_DIR bleibt als Sicherung liegen) …"
            chown -R postgres:postgres "$OLD_DIR"
            as_postgres "$OLD_BIN/pg_ctl -D '$OLD_DIR' -o '$PGOPTS' -w -t 300 -l /run/postgresql/old.log start > /dev/null" || {
                cat /run/postgresql/old.log
                echo "SyncDrive: Die bisherige Datenbank startet nicht – nichts wurde verändert."
                exit 1
            }
            as_postgres "$PGBIN/pg_dump -h /run/postgresql -U postgres -d '$DB_DATABASE' --no-owner --no-privileges -f '$UPGRADE_SQL'" || {
                as_postgres "$OLD_BIN/pg_ctl -D '$OLD_DIR' -m fast -w -t 120 stop > /dev/null" || true
                echo "SyncDrive: Die Datenbank '$DB_DATABASE' konnte in der bisherigen Datenbank nicht gelesen werden – nichts wurde verändert."
                exit 1
            }
            as_postgres "$OLD_BIN/pg_ctl -D '$OLD_DIR' -m fast -w -t 120 stop > /dev/null"
            touch "$UPGRADE_MARK"
        elif [ -n "$(ls -A "$PG_ROOT" 2>/dev/null)" ]; then
            echo "SyncDrive: Der Datenordner der eingebauten Datenbank ist nicht leer, enthält aber keine PostgreSQL-Daten."
            exit 1
        fi

        echo "SyncDrive: Lege die eingebaute PostgreSQL-Datenbank an …"
        mkdir -p "$PGDATA"
        chown postgres:postgres "$PGDATA"
        chmod 700 "$PGDATA"
        as_postgres "$PGBIN/initdb -D '$PGDATA' -U postgres -E UTF8 --locale=C.UTF-8 --auth-local=trust --auth-host=scram-sha-256 > /dev/null"
    fi

    # Gehören die Dateien einem anderen Benutzer, Besitzer angleichen
    if [ "$(stat -c %u "$PGDATA")" != "$(id -u postgres)" ] || [ "$(stat -c %u "$PGDATA/PG_VERSION")" != "$(id -u postgres)" ]; then
        echo "SyncDrive: Passe die Dateirechte des Datenordners an …"
        chown -R postgres:postgres "$PGDATA"
    fi
    rm -f /run/postgresql/start.log

    as_postgres "$PGBIN/pg_ctl -D '$PGDATA' -o '$PGOPTS' -w -t 120 -l /run/postgresql/start.log start > /dev/null" || {
        cat /run/postgresql/start.log
        echo "SyncDrive: Die eingebaute Datenbank startet nicht."
        exit 1
    }

    as_postgres "$PGBIN/psql -h /run/postgresql -d postgres -v ON_ERROR_STOP=1 -q" <<SQL
DO \$\$ BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '$DB_USERNAME') THEN CREATE ROLE "$DB_USERNAME" LOGIN; END IF;
END \$\$;
ALTER ROLE "$DB_USERNAME" WITH LOGIN PASSWORD '$DBPASS';
SELECT 'CREATE DATABASE "$DB_DATABASE" OWNER "$DB_USERNAME"' WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = '$DB_DATABASE')\gexec
SQL

    # Daten der älteren Version einspielen (nur beim Wechsel der Hauptversion)
    if [ -s "$UPGRADE_SQL" ]; then
        as_postgres "$PGBIN/psql -h /run/postgresql -U '$DB_USERNAME' -d '$DB_DATABASE' -v ON_ERROR_STOP=1 -q -f '$UPGRADE_SQL' > /dev/null" || {
            echo "SyncDrive: Das Einspielen der bisherigen Daten ist fehlgeschlagen. Der alte Datenordner ist unberührt; der Start wird beim nächsten Mal wiederholt."
            exit 1
        }
        TABLES="$(as_postgres "$PGBIN/psql -h /run/postgresql -U '$DB_USERNAME' -d '$DB_DATABASE' -tAc \"SELECT count(*) FROM information_schema.tables WHERE table_schema = 'public'\"")"
        if [ "${TABLES:-0}" -lt 1 ]; then
            echo "SyncDrive: Nach dem Einspielen fehlen die Tabellen. Der alte Datenordner ist unberührt; der Start wird beim nächsten Mal wiederholt."
            exit 1
        fi
        rm -f "$UPGRADE_MARK" "$UPGRADE_SQL"
        echo "SyncDrive: Datenbank auf PostgreSQL $PG_MAJOR aktualisiert ($TABLES Tabellen übernommen). Der alte Datenordner kann nach einer Prüfung gelöscht werden."
    fi
    rm -f "$UPGRADE_MARK"

    DB_HOST=127.0.0.1
    DB_PORT=5432
    DB_PASSWORD="$DBPASS"
    DB_SSLMODE=disable
    export DB_HOST DB_PORT DB_DATABASE DB_USERNAME DB_PASSWORD DB_SSLMODE

    # Die Einrichtung ist fertig: die Datenbank läuft ab jetzt unter supervisord (Neustart bei Absturz).
    as_postgres "$PGBIN/pg_ctl -D '$PGDATA' -m fast -w -t 120 stop > /dev/null"
    cat > /etc/supervisor/conf.d/postgres.conf <<CONF
[program:postgres]
command=$PGBIN/postgres -D $PGDATA $PGOPTS
user=postgres
priority=1
autorestart=true
stopsignal=INT
stopwaitsecs=60
stdout_logfile=/dev/stdout
stdout_logfile_maxbytes=0
stderr_logfile=/dev/stderr
stderr_logfile_maxbytes=0
CONF
elif [ -z "${DB_PASSWORD:-}" ]; then
    echo "SyncDrive: Für die PostgreSQL-Instanz $DB_HOST fehlt das Passwort (DB_PASSWORD)."
    exit 1
fi

# Der Server läuft mit der Benutzer-ID der Freigaben (Unraid: 99:100), damit neue Dateien richtig gehören.
cat > /etc/supervisor/conf.d/syncdrive.conf <<CONF
[program:syncdrive]
command=setpriv --reuid=$PUID --regid=$PGID --clear-groups /usr/local/bin/syncdrive-server
priority=10
autorestart=true
startretries=10
stopwaitsecs=10
stdout_logfile=/dev/stdout
stdout_logfile_maxbytes=0
stderr_logfile=/dev/stderr
stderr_logfile_maxbytes=0
CONF

if [ -z "$(ls -A /shares 2>/dev/null)" ] && [ -z "${SD_SHARES:-}" ]; then
    echo "SyncDrive: Unter /shares ist nichts eingebunden. Binde je Freigabe einen Ordner ein, z. B. /mnt/user/dokumente nach /shares/dokumente."
fi

exec "$@"
