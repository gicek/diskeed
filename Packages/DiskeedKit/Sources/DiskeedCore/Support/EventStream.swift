import CoreServices
import Foundation

/// A file system event stream that runs until it is released.
final class EventStream {
    struct Event {
        let path: String
        let flags: UInt32
        let id: UInt64

        func has(_ flag: Int) -> Bool { flags & UInt32(truncatingIfNeeded: flag) != 0 }
    }

    private final class Handler {
        let body: ([Event]) -> Void
        init(_ body: @escaping ([Event]) -> Void) { self.body = body }
    }

    private let stream: FSEventStreamRef
    private let queue: DispatchQueue

    /// `handler` runs on `queue`, which must be serial. It must not keep the owner of the stream alive.
    init?(
        _ paths: [String], since: UInt64 = UInt64(kFSEventStreamEventIdSinceNow), latency: Double, flags: Int,
        excluding: [String] = [], queue: DispatchQueue, handler: @escaping ([Event]) -> Void
    ) {
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passRetained(Handler(handler)).toOpaque(), retain: nil,
            release: { if let p = $0 { Unmanaged<Handler>.fromOpaque(p).release() } }, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, ids in
            guard let info else { return }
            let paths = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            Unmanaged<Handler>.fromOpaque(info).takeUnretainedValue()
                .body(zip(paths, 0..<count).map { Event(path: $0, flags: flags[$1], id: ids[$1]) })
        }
        guard
            let stream = FSEventStreamCreate(
                nil, callback, &context, paths as CFArray, since, latency,
                FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | flags))
        else { return nil }
        self.stream = stream
        self.queue = queue
        if !excluding.isEmpty { FSEventStreamSetExclusionPaths(stream, excluding as CFArray) }
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        // A handler may still be running on the queue. Releasing the stream frees it, so that has to wait its turn.
        nonisolated(unsafe) let stream = stream
        queue.async { FSEventStreamRelease(stream) }
    }
}
