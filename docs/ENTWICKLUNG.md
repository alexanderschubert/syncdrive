# Entwicklung: Branches und Images

| Branch | Zweck | Image |
|---|---|---|
| `main` | freigegebener Stand | `ghcr.io/alexanderschubert/syncdrive:latest` |
| `dev` | Stand zum Ausprobieren auf dem NAS | `ghcr.io/alexanderschubert/syncdrive:dev` |
| `feature/...`, `fix/...` | eine einzelne Änderung | wird nur beim Pull Request gebaut und geprüft |

## Ablauf

1. Von `dev` einen Branch abzweigen: `git checkout dev && git pull && git checkout -b feature/name`.
2. Pull Request **nach `dev`** (nicht nach `main`). Die CI muss grün sein.
3. Nach dem Merge baut GitHub das Image `:dev`. Auf dem NAS ausprobieren:

   ```bash
   SYNCDRIVE_IMAGE=ghcr.io/alexanderschubert/syncdrive:dev docker compose pull
   SYNCDRIVE_IMAGE=ghcr.io/alexanderschubert/syncdrive:dev docker compose up -d
   ```

4. Passt alles, Pull Request **`dev` → `main`**, als **Merge-Commit** (kein Squash, sonst laufen die Branches auseinander). Daraus entsteht `:latest`.

Kleinigkeiten wie ein Tippfehler dürfen als Pull Request direkt nach `main`; danach `main` in `dev` mergen.

## Aufräumen

Gemergte Branches löscht der Workflow `branches.yml` auf GitHub. `main` und `dev` bleiben stehen. Dafür muss die
Repo-Einstellung „Automatically delete head branches“ **aus** sein: `gh repo edit --delete-branch-on-merge=false`.

## Lokal prüfen

```bash
swift test                                   # Sync-Planer, Engine, SQLite-Speicher
(cd server && go vet ./... && go test ./...) # Server (PostgreSQL-Test: SD_TEST_PG=postgres://… setzen)
docker build -t syncdrive-server:probe server
./server/test/probe.sh syncdrive-server:probe   # Image: Start, Neustart, Sicherung, Aktualisierung 18 → 19
./scripts/make-app.sh                        # Mac-App nach build/SyncDrive.app
./scripts/make-ios-sim-app.sh                # iOS-App nur für den Simulator (ohne Xcode-Projekt)
./scripts/make-xcodeproj.sh                  # Xcode-Projekt für die iOS-App (brew install xcodegen)
```

## iOS-App

Die Quellen liegen in `Sources/SyncDriveiOS`, die gemeinsame Logik in `SyncCore`. `ios/project.yml` beschreibt das Xcode-Projekt;
`./scripts/make-xcodeproj.sh` erzeugt daraus `ios/SyncDrive.xcodeproj` (nicht eingecheckt). Zum Starten auf einem iPhone:
`open ios/SyncDrive.xcodeproj`, unter „Signing & Capabilities“ das eigene Team wählen, Gerät auswählen, Start. Für den Simulator:

```bash
xcodebuild -project ios/SyncDrive.xcodeproj -scheme SyncDrive -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath ios/build CODE_SIGNING_ALLOWED=NO build
```

## Datenbank

Das Image bringt PostgreSQL 19 mit, dazu 18 als Vorgängerversion (Datenordner je Hauptversion unter `/data/postgres/pgNN`).
Alte Datenordner aktualisiert der Start selbst und lässt den alten als Sicherung liegen. Erscheint eine neue Hauptversion:
`PG_MAJOR`/`PG_PREVIOUS` im `server/Dockerfile`, `PG_MAJOR` in `server/deploy/entrypoint.sh` und `server/bin/*.sh`, den Test
in `server/test/probe.sh` und `postgres:NN-alpine` in den Workflows anheben.

Sicherung und Wiederherstellung: `server/bin/backup.sh` und `server/bin/restore.sh` (siehe Kopf der Dateien). Gesichert wird die
Datenbank (Geräte, Änderungsprotokoll) und der Einladungscode, nicht der Inhalt der Freigaben.
