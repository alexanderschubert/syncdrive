# Sync-Regeln

Jedes Ordnerpaar hat einen Modus: `twoWay`, `uploadOnly`, `downloadOnly`.
Die Engine vergleicht drei Stände pro Pfad: lokal, Server, Basis (letzter gemeinsamer Stand, lokale SQLite).

| lokal | Server | Basis | Aktion (Zwei-Wege) |
|---|---|---|---|
| neu | – | – | hochladen |
| – | neu | – | herunterladen |
| geändert | gleich Basis | ja | hochladen |
| gleich Basis | geändert | ja | herunterladen |
| geändert | geändert (anders) | ja | Konflikt: beide behalten, Mac-Version bekommt Namenszusatz |
| fehlt | gleich Basis | ja | auf Server in den Papierkorb |
| gleich Basis | fehlt | ja | lokal in den Papierkorb |
| fehlt | geändert | ja | Datei behalten (herunterladen) |
| geändert | fehlt | ja | Datei behalten (hochladen) |
| fehlt | fehlt | ja | Basis-Eintrag entfernen |

Sicherungen: Löschungen sind nie endgültig (Papierkorb). Bei Massenlöschungen
(Schwelle einstellbar) hält die Engine an und fragt nach.
Der Server vergibt je Änderung eine fortlaufende Nummer; Geräte holen nur Neueres.
