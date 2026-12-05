import CoreServices
import Foundation

final class VaultWatcher {
    struct Event {
        let path: String
        let ownFileEvent: Bool
    }

    private let stream: FSEventStreamRef

    init?(root: URL, refresh: @escaping @MainActor ([Event]) -> Void) {
        let handler = Handler(refresh)
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(handler).toOpaque(),
            retain: { pointer in
                guard let pointer else { return nil }
                return UnsafeRawPointer(Unmanaged<Handler>.fromOpaque(pointer).retain().toOpaque())
            },
            release: { pointer in
                if let pointer { Unmanaged<Handler>.fromOpaque(pointer).release() }
            },
            copyDescription: nil
        )
        guard let stream = FSEventStreamCreate(
            nil, { _, info, count, paths, flags, _ in
                guard let info else { return }
                let handler = Unmanaged<Handler>.fromOpaque(info).takeUnretainedValue()
                let paths = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
                let fullScanFlags = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs
                    | kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagEventIdsWrapped)
                let ownFileFlags = FSEventStreamEventFlags(kFSEventStreamEventFlagOwnEvent | kFSEventStreamEventFlagItemIsFile)
                let events = (0..<count).map { index in
                    Event(path: String(cString: paths[index]),
                          ownFileEvent: flags[index] & ownFileFlags == ownFileFlags && flags[index] & fullScanFlags == 0)
                }
                MainActor.assumeIsolated { handler.refresh(events) }
            }, &context, [root.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.15, FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot
                | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagMarkSelf)
        ) else { return nil }
        FSEventStreamSetDispatchQueue(stream, .main)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        self.stream = stream
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    private final class Handler: Sendable {
        let refresh: @MainActor ([Event]) -> Void
        init(_ refresh: @escaping @MainActor ([Event]) -> Void) { self.refresh = refresh }
    }
}
