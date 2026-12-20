# API (Entwurf v0)

HTTPS, Token pro Gerät (`Authorization: Bearer …`).

- `POST /v1/devices` – Gerät registrieren (Einladungscode) → Token
- `GET  /v1/shares` – verfügbare Freigaben
- `GET  /v1/shares/{id}/changes?since={seq}` – Änderungen ab Nummer `seq` (Pfad, Hash, Größe, gelöscht)
- `GET  /v1/shares/{id}/files/{path}` – Datei laden (Range unterstützt)
- `PUT  /v1/shares/{id}/files/{path}` – Datei hochladen (`If-Match: <hash>` gegen Überschreiben)
- `DELETE /v1/shares/{id}/files/{path}` – in den Papierkorb
- `GET  /v1/shares/{id}/events` – SSE-Strom (`data: {"seq":N}`): sofort der aktuelle Stand, danach bei jeder Änderung; alle 25 s ein Lebenszeichen. Danach `changes?since=` abfragen.
- `GET  /healthz` – ohne Anmeldung, prüft die Datenbank

Offen: Blockweises Übertragen (Delta), Versionierung, Freigabelinks.
