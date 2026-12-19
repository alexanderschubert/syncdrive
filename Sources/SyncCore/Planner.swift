import Foundation

/// Dreiwege-Vergleich: lokal, Server und letzter gemeinsamer Stand (Basis).
/// Rein funktional und damit gut testbar.
public enum SyncPlanner {
    public static func plan(
        local: [String: FileState],
        remote: [String: FileState],
        base: [String: FileState],
        mode: SyncMode
    ) -> [SyncAction] {
        let paths = Set(local.keys).union(remote.keys).union(base.keys).sorted()
        var actions: [SyncAction] = []
        for p in paths {
            if let a = decide(p, local[p], remote[p], base[p], mode) { actions.append(a) }
        }
        return actions
    }

    private static func decide(
        _ p: String, _ l: FileState?, _ r: FileState?, _ b: FileState?, _ mode: SyncMode
    ) -> SyncAction? {
        let up = mode != .downloadOnly
        let down = mode != .uploadOnly
        switch (l, r, b) {
        case (nil, nil, nil): return nil
        case (nil, nil, _?): return .forget(p)
        case let (l?, r?, _) where l == r: return nil
        case let (l?, r?, b):
            let localChanged = l != b, remoteChanged = r != b
            if localChanged && remoteChanged { return mode == .twoWay ? .conflict(p) : (up ? .upload(p) : .download(p)) }
            if localChanged { return up ? .upload(p) : nil }
            if remoteChanged { return down ? .download(p) : nil }
            return nil
        case let (l?, nil, b):
            if b == nil { return up ? .upload(p) : nil }            // neu lokal
            if l == b { return down ? .deleteLocal(p) : nil } // remote gelöscht
            return up ? .upload(p) : nil                             // lokal geändert, remote gelöscht: behalten
        case let (nil, r?, b):
            if b == nil { return down ? .download(p) : nil }        // neu auf Server
            if r == b { return mode == .twoWay ? .deleteRemote(p) : nil } // lokal gelöscht
            return down ? .download(p) : nil                         // remote geändert, lokal gelöscht: behalten
        }
    }
}
