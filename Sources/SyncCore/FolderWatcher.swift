#if os(macOS)
import Foundation
import CoreServices

/// Meldet Änderungen in einem Ordner (FSEvents, auch in Unterordnern). Mehrere Ereignisse kurz
/// hintereinander werden zu einem zusammengefasst (`latency`). Der Inhalt des Ereignisses spielt keine Rolle:
/// die Engine gleicht ohnehin den ganzen Ordner ab.
public final class FolderWatcher: @unchecked Sendable {
    public let events: AsyncStream<Void>

    private final class Box {
        let continuation: AsyncStream<Void>.Continuation
        init(_ c: AsyncStream<Void>.Continuation) { continuation = c }
    }

    private let box: Box
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "syncdrive.folderwatcher")

    public init?(folder: URL, latency: TimeInterval = 1.0) {
        var cont: AsyncStream<Void>.Continuation!
        events = AsyncStream(bufferingPolicy: .bufferingNewest(1)) { cont = $0 }
        box = Box(cont)

        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<Box>.fromOpaque(info).takeUnretainedValue().continuation.yield(())
        }
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(box).toOpaque(),
            retain: nil, release: nil, copyDescription: nil)
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        guard let s = FSEventStreamCreate(
            nil, callback, &context, [folder.realPath.path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags) else { return nil }
        stream = s
        FSEventStreamSetDispatchQueue(s, queue)
        guard FSEventStreamStart(s) else { return nil }
    }

    public func stop() {
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
        box.continuation.finish()
    }

    deinit { stop() }
}
#endif
