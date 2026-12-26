# SyncDrive (Arbeitsname)

Ordner-Sync zwischen Mac und Unraid, ähnlich Synology Drive. Der Server liest deine Freigaben direkt aus dem Dateisystem
(keine eigenen Formate), die Datenbank ist eingebaut. Dazu gibt es eine Mac-App und eine iPhone-App.

| Teil | Ort | Stand |
|---|---|---|
| Server (Go, ein Container mit PostgreSQL 19) | `server/` | Image gebaut und mit `server/test/probe.sh` geprüft |
| Sync-Logik (Planer, Engine, SQLite-Stand, HTTP-Client) | `Sources/SyncCore` | getestet (`swift test`) |
| Mac-App (SwiftUI, Menüleiste und Hauptfenster) | `Sources/SyncDriveApp` | läuft, Echtzeit-Sync (FSEvents und Push), integrierter Dateimanager |
| iPhone-App (Dateibrowser, Vorschau, Offline) | `Sources/SyncDriveiOS`, `ios/` | läuft im Simulator |
| Unraid-Vorlage, Compose | `deploy/unraid/`, `docker-compose.yml` | Entwurf |

## Wie der Sync funktioniert

- Jedes Ordnerpaar hat einen Modus: Zwei-Wege, nur hochladen oder nur laden.
- Die Engine vergleicht drei Stände je Datei: Mac, Server und letzter gemeinsamer Stand. Details: [docs/SYNC.md](docs/SYNC.md).
- Löschungen landen im Papierkorb, bei Konflikten bleiben beide Versionen erhalten.
- Änderungen am Mac meldet FSEvents, Änderungen auf dem Server der Push (SSE). Zusätzlich gleicht die App im Takt ab.
- Die Schnittstelle steht in [docs/API.md](docs/API.md).

## Ausprobieren

```bash
swift test                                           # Sync-Logik
(cd server && go test ./...)                         # Server
./scripts/make-app.sh && open build/SyncDrive.app    # Mac-App
docker build -t syncdrive-server:probe server && ./server/test/probe.sh syncdrive-server:probe   # Server-Image
```

Entwicklung, Branches und iPhone-App: [docs/ENTWICKLUNG.md](docs/ENTWICKLUNG.md).

## Noch offen

Fotosicherung und Anbindung an die Dateien-App auf dem iPhone, Projektname, GitHub-Repo und CI-Läufe, Test auf einem echten Unraid.
