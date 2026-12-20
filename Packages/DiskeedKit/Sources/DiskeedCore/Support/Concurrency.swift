import Foundation

public final class Locked<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()

    public init(_ value: Value) { self.value = value }

    @discardableResult
    public func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }

    public var current: Value { withLock { $0 } }
}

/// Runs `body` on `count` threads and returns when all of them are done.
///
/// `concurrentPerform` limits its threads to the number of cores, but the queue depth of a disk has nothing to do with it.
func runThreads(_ count: Int, qos: QualityOfService = .userInitiated, _ body: @escaping @Sendable (Int) -> Void) {
    let group = DispatchGroup()
    for i in 0..<count {
        group.enter()
        let thread = Thread {
            body(i)
            group.leave()
        }
        thread.stackSize = 1 << 20
        thread.qualityOfService = qos
        thread.start()
    }
    group.wait()
}

/// Runs `body` for every index below `count` on several threads. Stops at the first error and throws it.
/// `makeContext` runs once per thread, for example to allocate a buffer.
func runParallel<Context>(
    _ count: Int, threads: Int, context makeContext: @escaping @Sendable () -> Context,
    _ body: @escaping @Sendable (Int, Context) throws -> Void
) throws {
    let next = Locked(0), failure = Locked<Error?>(nil)
    runThreads(threads) { _ in
        let context = makeContext()
        while failure.current == nil {
            let i = next.withLock { v in
                defer { v += 1 }
                return v
            }
            if i >= count { return }
            do { try body(i, context) } catch { failure.withLock { $0 = $0 ?? error } }
        }
    }
    if let error = failure.current { throw error }
}

/// Seconds of a clock that never jumps.
@inline(__always) func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }
