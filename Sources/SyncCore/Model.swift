import Foundation

/// Sync-Modus pro Ordnerpaar.
public enum SyncMode: String, Codable, Sendable {
    case twoWay, uploadOnly, downloadOnly
}

/// Zustand einer Datei auf einer Seite (Mac oder Server).
public struct FileState: Equatable, Codable, Sendable {
    public var hash: String
    public var size: Int64
    public init(hash: String, size: Int64) { self.hash = hash; self.size = size }
}

/// Eine Aktion, die die Sync-Engine für einen Pfad ausführen soll.
public enum SyncAction: Equatable, Sendable {
    case upload(String)
    case download(String)
    case deleteLocal(String)      // Mac -> Papierkorb
    case deleteRemote(String)     // Server -> Papierkorb des Servers
    case conflict(String)         // beide behalten, Mac-Version umbenennen
    case forget(String)           // auf beiden Seiten weg, Basis-Eintrag entfernen
}
