#!/usr/bin/env bash
# Probelauf für das SyncDrive-Server-Image (lokal und in der CI):
#   ./test/probe.sh syncdrive-server:probe
# Prüft: frischer Start, Anmelden, Hochladen, Neustart, Sicherung → Löschen → Wiederherstellung,
# Datenbank von außen nicht erreichbar, Aktualisierung PostgreSQL 18 → 19, Fehlermeldungen.
set -uo pipefail

IMG="${1:?Aufruf: $0 <image>}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
PORT="${PORT:-18081}"
TMP="$(mktemp -d)"
fails=0

fail() { echo "FEHLER: $1"; fails=$((fails + 1)); }
ok()   { echo "ok: $1"; }
check() { # check <Beschreibung> <Befehl...>
  local d="$1"; shift
  if "$@" > /dev/null 2>&1; then ok "$d"; else fail "$d"; fi
}

cleanup() {
  docker rm -f probe-embedded probe-upgrade probe-old probe-db > /dev/null 2>&1
  docker volume rm probe-data probe-shares probe-udata probe-ushares > /dev/null 2>&1
  docker network rm probe > /dev/null 2>&1
  rm -rf "$TMP"
}
trap cleanup EXIT
cleanup_early() { docker rm -f probe-embedded probe-upgrade probe-old probe-db > /dev/null 2>&1; docker volume rm probe-data probe-shares probe-udata probe-ushares > /dev/null 2>&1; docker network rm probe > /dev/null 2>&1; }
cleanup_early

wait_healthy() {
  local state=starting
  for _ in $(seq 1 60); do
    state="$(docker inspect -f '{{.State.Health.Status}}' "$1" 2>/dev/null)"
    [ "$state" = healthy ] && return 0
    [ "$(docker inspect -f '{{.State.Running}}' "$1")" = true ] || break
    sleep 3
  done
  docker logs "$1" 2>&1 | tail -40
  fail "$1 wurde nicht bereit (Zustand: $state)"
  return 1
}

http() { curl -sS -o /dev/null -w '%{http_code}' "$@"; }

docker network create probe > /dev/null
docker volume create probe-data > /dev/null
docker volume create probe-shares > /dev/null

# Freigabe mit einer Datei, Besitzer wie auf Unraid (99:100)
docker run --rm --entrypoint sh -v probe-shares:/s "$IMG" -c 'echo hallo > /s/a.txt && chown -R 99:100 /s' > /dev/null

echo "== Frischer Start (eingebaute Datenbank)"
docker run -d --name probe-embedded --network probe -p "$PORT:8080" \
  -v probe-data:/data -v probe-shares:/shares/doku "$IMG" > /dev/null
wait_healthy probe-embedded || { echo "Abbruch"; exit 1; }

INVITE="$(docker exec probe-embedded cat /data/.invite)"
[ -n "$INVITE" ] && ok "Einladungscode erzeugt" || fail "Einladungscode fehlt"
[ "$(http "http://127.0.0.1:$PORT/healthz")" = 200 ] && ok "healthz" || fail "healthz"
[ "$(http -X POST "http://127.0.0.1:$PORT/v1/devices" -d '{"invite":"falsch","name":"x"}')" = 403 ] && ok "falscher Code abgelehnt" || fail "falscher Code"

TOKEN="$(curl -sS -X POST "http://127.0.0.1:$PORT/v1/devices" -d "{\"invite\":\"$INVITE\",\"name\":\"probe\"}" | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')"
[ -n "$TOKEN" ] && ok "Gerät angemeldet" || fail "Anmeldung"
AUTH="Authorization: Bearer $TOKEN"
curl -sS -H "$AUTH" "http://127.0.0.1:$PORT/v1/shares/doku/changes?since=0" | grep -q '"a.txt"' && ok "vorhandene Datei erkannt" || fail "a.txt nicht erkannt"
[ "$(http -X PUT -H "$AUTH" --data 'neu' "http://127.0.0.1:$PORT/v1/shares/doku/files/ordner/b.txt")" = 200 ] && ok "Hochladen" || fail "Hochladen"
# Push (SSE): sofort der aktuelle Stand, und ohne Anmeldung kein Zugriff
ev="$(curl -sS -N -m 3 -H "$AUTH" "http://127.0.0.1:$PORT/v1/shares/doku/events" 2>/dev/null | head -1)"
echo "$ev" | grep -q '^data: {"seq":[0-9]*}' && ok "Push-Endpunkt liefert den Stand" || fail "Push-Endpunkt: '$ev'"
[ "$(http "http://127.0.0.1:$PORT/v1/shares/doku/events")" = 401 ] && ok "Push-Endpunkt verlangt Anmeldung" || fail "Push ohne Anmeldung"
docker exec probe-embedded stat -c %u:%g /shares/doku/ordner/b.txt | grep -qx '99:100' && ok "neue Datei gehört 99:100" || fail "Besitzer der neuen Datei"

# Prozesse und Erreichbarkeit
procs="$(docker exec probe-embedded sh -c 'for p in /proc/[0-9]*; do tr "\0" " " < $p/cmdline 2>/dev/null; echo; done')"
echo "$procs" | grep -q 'postgres -D /data/postgres/pg19' && ok "PostgreSQL 19 läuft im Container" || fail "PostgreSQL läuft nicht"
echo "$procs" | grep -q 'syncdrive-server' && ok "Server läuft" || fail "Server läuft nicht"
IP="$(docker inspect -f '{{.NetworkSettings.Networks.probe.IPAddress}}' probe-embedded)"
if docker run --rm --network probe --entrypoint curl "$IMG" -sS -m 3 "$IP:5432" > /dev/null 2>&1; then fail "PostgreSQL ist von außen erreichbar"; else ok "PostgreSQL von außen nicht erreichbar"; fi

echo "== Neustart"
SEQ_BEFORE="$(curl -sS -H "$AUTH" "http://127.0.0.1:$PORT/v1/shares/doku/changes?since=0" | sed -n 's/.*"seq":\([0-9]*\)}.*/\1/p')"
docker restart probe-embedded > /dev/null
wait_healthy probe-embedded
[ "$(docker logs probe-embedded 2>&1 | grep -c 'Lege die eingebaute PostgreSQL-Datenbank an')" = 1 ] && ok "Datenbank nicht neu angelegt" || fail "Datenbank wurde neu angelegt"
[ "$(http -H "$AUTH" "http://127.0.0.1:$PORT/v1/shares")" = 200 ] && ok "Token gilt nach Neustart" || fail "Token ungültig nach Neustart"
SEQ_AFTER="$(curl -sS -H "$AUTH" "http://127.0.0.1:$PORT/v1/shares/doku/changes?since=0" | sed -n 's/.*"seq":\([0-9]*\)}.*/\1/p')"
[ -n "$SEQ_BEFORE" ] && [ "$SEQ_BEFORE" = "$SEQ_AFTER" ] && ok "Änderungsnummer bleibt ($SEQ_AFTER)" || fail "Änderungsnummer: $SEQ_BEFORE → $SEQ_AFTER"

echo "== Datei außerhalb der App geändert"
docker stop probe-embedded > /dev/null
docker run --rm --entrypoint sh -v probe-shares:/s "$IMG" -c 'rm /s/a.txt && echo extern > /s/c.txt && chown 99:100 /s/c.txt' > /dev/null
docker start probe-embedded > /dev/null
wait_healthy probe-embedded
ch="$(curl -sS -H "$AUTH" "http://127.0.0.1:$PORT/v1/shares/doku/changes?since=$SEQ_AFTER")"
echo "$ch" | grep -q '"path":"c.txt"' && ok "neue Datei beim Start erkannt" || fail "c.txt nicht erkannt"
echo "$ch" | grep -q '"path":"a.txt","deleted":true' && ok "gelöschte Datei beim Start erkannt" || fail "a.txt-Löschung nicht erkannt"

echo "== Sicherung, Löschen, Wiederherstellung"
export SYNCDRIVE_CONTAINER=probe-embedded BACKUP_DIR="$TMP/backups"
bash "$HERE/bin/backup.sh" > /dev/null
dump="$(ls "$BACKUP_DIR"/syncdrive-db-*.sql.gz | head -1)"
state="$(ls "$BACKUP_DIR"/syncdrive-state-*.tar.gz | head -1)"
gunzip -c "$dump" | grep -q 'CREATE TABLE public.devices' && ok "Sicherung enthält Tabellen" || fail "Sicherung leer"
docker exec probe-embedded /usr/lib/postgresql/19/bin/psql -h /run/postgresql -U syncdrive -d syncdrive -c 'DELETE FROM devices' > /dev/null
[ "$(http -H "$AUTH" "http://127.0.0.1:$PORT/v1/shares")" = 401 ] && ok "nach dem Löschen ist das Token ungültig" || fail "Token noch gültig"
echo ja | bash "$HERE/bin/restore.sh" "$dump" "$state" > /dev/null
wait_healthy probe-embedded
[ "$(http -H "$AUTH" "http://127.0.0.1:$PORT/v1/shares")" = 200 ] && ok "nach der Wiederherstellung ist das Token gültig" || fail "Token nach Wiederherstellung ungültig"

echo "== Aktualisierung PostgreSQL 18 → 19"
docker volume create probe-udata > /dev/null
docker volume create probe-ushares > /dev/null
# Alte Daten mit der PostgreSQL 18 aus demselben Image anlegen, genau dort, wo frühere Versionen sie ablegen
cat > "$TMP/seed.sh" <<'EOS'
set -e
mkdir -p /data/postgres/pg18 /run/postgresql
chown -R postgres:postgres /data/postgres /run/postgresql
B=/usr/lib/postgresql/18/bin
su postgres -s /bin/sh -c "$B/initdb -D /data/postgres/pg18 -U postgres -E UTF8 --locale=C.UTF-8 --auth-local=trust > /dev/null"
su postgres -s /bin/sh -c "$B/pg_ctl -D /data/postgres/pg18 -o '-c listen_addresses= -c unix_socket_directories=/run/postgresql' -w start > /dev/null"
su postgres -s /bin/sh -c "$B/psql -h /run/postgresql -d postgres -q" <<'SQL'
CREATE ROLE syncdrive LOGIN;
CREATE DATABASE syncdrive OWNER syncdrive;
SQL
su postgres -s /bin/sh -c "$B/psql -h /run/postgresql -d syncdrive -q" <<'SQL'
CREATE TABLE marker (v text);
INSERT INTO marker VALUES ('vorher');
ALTER TABLE marker OWNER TO syncdrive;
SQL
su postgres -s /bin/sh -c "$B/pg_ctl -D /data/postgres/pg18 -m fast -w stop > /dev/null"
EOS
docker run --rm --entrypoint sh -v probe-udata:/data -v "$TMP/seed.sh:/seed.sh:ro" "$IMG" /seed.sh > /dev/null 2>"$TMP/old.err" || { cat "$TMP/old.err"; fail "alte Daten konnten nicht angelegt werden"; }
docker run -d --name probe-upgrade --network probe -p "$((PORT + 1)):8080" \
  -v probe-udata:/data -v probe-ushares:/shares/doku "$IMG" > /dev/null
wait_healthy probe-upgrade
log="$(docker logs probe-upgrade 2>&1)"
echo "$log" | grep -q 'Aktualisiere die eingebaute Datenbank von PostgreSQL 18 auf 19' && ok "Aktualisierung gestartet" || fail "Aktualisierung nicht gestartet"
echo "$log" | grep -q 'Datenbank auf PostgreSQL 19 aktualisiert' && ok "Aktualisierung abgeschlossen" || fail "Aktualisierung nicht abgeschlossen"
[ "$(docker exec probe-upgrade /usr/lib/postgresql/19/bin/psql -h /run/postgresql -U syncdrive -d syncdrive -tAc 'SELECT v FROM marker')" = vorher ] && ok "Daten übernommen" || fail "Daten fehlen"
[ "$(docker exec probe-upgrade cat /data/postgres/pg18/PG_VERSION)" = 18 ] && ok "alter Ordner bleibt als Sicherung" || fail "alter Ordner fehlt"
[ "$(docker exec probe-upgrade cat /data/postgres/pg19/PG_VERSION)" = 19 ] && ok "neuer Ordner pg19 angelegt" || fail "pg19 fehlt"
docker restart probe-upgrade > /dev/null
wait_healthy probe-upgrade
[ "$(docker logs probe-upgrade 2>&1 | grep -c 'Aktualisiere die eingebaute Datenbank')" = 1 ] && ok "nach Neustart nicht erneut aktualisiert" || fail "erneut aktualisiert"

echo "== Fehlermeldungen"
if docker run --rm -e DB_DATABASE='Falscher-Name' "$IMG" true > "$TMP/n.log" 2>&1; then fail "ungültiger Name akzeptiert"; else grep -q 'nur a-z, 0-9 und _' "$TMP/n.log" && ok "ungültiger Datenbankname abgelehnt" || fail "Meldung für Namen fehlt"; fi
if docker run --rm -e DB_HOST=gibt-es-nicht "$IMG" true > "$TMP/p.log" 2>&1; then fail "vorhandene DB ohne Passwort gestartet"; else grep -q 'fehlt das Passwort' "$TMP/p.log" && ok "fehlendes Passwort gemeldet" || fail "Meldung für Passwort fehlt"; fi

echo
if [ "$fails" = 0 ]; then echo "Probelauf bestanden."; else echo "$fails Prüfung(en) fehlgeschlagen."; exit 1; fi
