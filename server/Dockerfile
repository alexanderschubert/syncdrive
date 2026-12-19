# syntax=docker/dockerfile:1

# ============================================================
# SyncDrive-Server – Produktions-Image
# Ein Container: der Go-Server und eine eingebaute PostgreSQL.
# Wer eine vorhandene PostgreSQL nutzt, trägt DB_HOST ein – dann bleibt die eingebaute aus.
# Dauerhaft gespeichert wird /data (Einladungscode, Datenbank) und was unter /shares eingebunden ist.
# ============================================================

FROM golang:1.27-bookworm AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/syncdrive-server .


FROM debian:bookworm-slim AS runtime

# Die eingebaute Datenbank richtet der Entrypoint unter /data/postgres ein; das Paket legt kein eigenes Cluster an.
RUN mkdir -p /etc/postgresql-common \
    && echo 'create_main_cluster = false' > /etc/postgresql-common/createcluster.conf

# PostgreSQL immer in der aktuellen Hauptversion (PG_MAJOR) aus der offiziellen Paketquelle (Debian liefert nur eine ältere).
# Die direkte Vorgängerversion (PG_PREVIOUS) bleibt installiert, damit der Entrypoint alte Datenordner selbst aktualisieren kann.
# Neue Hauptversion: PG_MAJOR/PG_PREVIOUS hier und PG_MAJOR in deploy/entrypoint.sh sowie in bin/*.sh anheben.
ARG PG_MAJOR=19
ARG PG_PREVIOUS=18
# Feste Benutzer-ID: Die Datenordner im Volume gehören dem Benutzer postgres; ändert sich seine ID zwischen zwei Image-Builds,
# kann das neue Image die Dateien nicht mehr lesen.
RUN groupadd -r -g 999 postgres \
    && useradd -r -u 999 -g postgres -d /var/lib/postgresql -s /bin/bash postgres
RUN apt-get update \
    && apt-get install -y --no-install-recommends supervisor curl gnupg ca-certificates util-linux \
    && install -d /usr/share/postgresql-common/pgdg \
    && curl -fsSL --max-time 60 -o /usr/share/postgresql-common/pgdg/apt.postgresql.org.asc https://www.postgresql.org/media/keys/ACCC4CF8.asc \
    && gpg --show-keys --with-colons /usr/share/postgresql-common/pgdg/apt.postgresql.org.asc | grep -q '^fpr:.*ACCC4CF8:' \
    && echo "deb [signed-by=/usr/share/postgresql-common/pgdg/apt.postgresql.org.asc] https://apt.postgresql.org/pub/repos/apt bookworm-pgdg main" > /etc/apt/sources.list.d/pgdg.list \
    && apt-get update \
    && apt-get install -y --no-install-recommends "postgresql-${PG_MAJOR}" "postgresql-${PG_PREVIOUS}" \
    && test -x "/usr/lib/postgresql/${PG_MAJOR}/bin/postgres" \
    && test "$(id -u postgres)" = "999" \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

COPY --from=build /out/syncdrive-server /usr/local/bin/syncdrive-server
COPY deploy/supervisord.conf /etc/supervisor/syncdrive.conf
COPY deploy/entrypoint.sh /usr/local/bin/syncdrive-entrypoint
RUN chmod +x /usr/local/bin/syncdrive-entrypoint && mkdir -p /etc/supervisor/conf.d /data /shares

ENV SD_ADDR=:8080 PUID=99 PGID=100
EXPOSE 8080
VOLUME ["/data"]

HEALTHCHECK --interval=30s --timeout=5s --start-period=60s --retries=3 \
    CMD curl -fsS http://127.0.0.1:8080/healthz > /dev/null || exit 1

ENTRYPOINT ["syncdrive-entrypoint"]
CMD ["supervisord", "-c", "/etc/supervisor/syncdrive.conf"]
