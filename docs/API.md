# API (Entwurf v0)

Token pro Gerät (`Authorization: Bearer …`). Im LAN läuft der Server per HTTP; für den Zugriff von außen gehört ein Proxy mit HTTPS davor.

- `POST /v1/devices` – Gerät registrieren (Einladungscode) → Token
- `GET  /v1/shares` – verfügbare Freigaben
- `GET  /v1/shares/{id}/changes?since={seq}` – `{"seq":N,"changes":[{"seq","path","hash","size","deleted"}]}`: je Pfad der letzte Eintrag mit Nummer > `since`, `seq` ist der aktuelle Stand. `since=0` liefert alle Dateien. Die Nummern gelten je Freigabe.
- `GET  /v1/shares/{id}/files/{path}` – Datei laden (Range unterstützt)
- `PUT  /v1/shares/{id}/files/{path}` – Datei hochladen. `If-Match: <hash>` schreibt nur, wenn die Datei noch diesen Hash hat, `If-Match: none` nur, wenn es sie noch nicht gibt (sonst 412). Ohne Header wird überschrieben. Antwort: die Änderung (`seq`, `hash`, `size`).
- `DELETE /v1/shares/{id}/files/{path}` – verschiebt die Datei in `.syncdrive-trash/<Zeitstempel>/…` der Freigabe
- `GET  /v1/shares/{id}/events` – SSE-Strom (`data: {"seq":N}`): sofort der aktuelle Stand, danach bei jeder Änderung; alle 25 s ein Lebenszeichen. Danach `changes?since=` abfragen.
- `GET  /healthz` – ohne Anmeldung, prüft die Datenbank

Offen: Blockweises Übertragen (Delta), Versionierung, Freigabelinks.

Pfade sind relativ zur Freigabe, mit `/` getrennt; `..` und `.syncdrive-trash` sind nicht erlaubt (400). Der Server gleicht beim Start das Dateisystem mit dem Änderungsprotokoll ab, so werden auch Änderungen außerhalb der App erkannt.
