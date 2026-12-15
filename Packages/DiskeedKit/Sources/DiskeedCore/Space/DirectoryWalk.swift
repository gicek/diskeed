import Foundation

/// Distributes directories over several threads until none are left. Runs once and cannot continue after `cancel`.
final class DirectoryWalk<Job>: @unchecked Sendable {
    private let condition = NSCondition()
    private var pending: [Job] = []
    private var outstanding = 0
    private var cancelled = false

    var isCancelled: Bool {
        condition.lock()
        defer { condition.unlock() }
        return cancelled
    }

    func cancel() {
        condition.lock()
        cancelled = true
        condition.broadcast()
        condition.unlock()
    }

    /// Blocks until done. `visit` handles one directory and returns the ones to visit next. It runs on several threads at once.
    /// Returns false if the walk was cancelled.
    func run(
        _ jobs: [Job], threads: Int, background: Bool = false, visit: @escaping @Sendable (Job, BulkReader) -> [Job]
    ) -> Bool {
        condition.lock()
        pending = jobs
        outstanding = jobs.count
        condition.unlock()
        if !jobs.isEmpty {
            runThreads(threads, qos: background ? .utility : .userInitiated) { [self] _ in
                if background { _ = setiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_THREAD, IOPOL_UTILITY) }
                disableMaterializationOnThisThread()
                let reader = BulkReader()
                while let job = next() { finish(visit(job, reader)) }
            }
        }
        return !isCancelled
    }

    private func next() -> Job? {
        condition.lock()
        defer { condition.unlock() }
        while pending.isEmpty, outstanding > 0, !cancelled { condition.wait() }
        return cancelled ? nil : pending.popLast()
    }

    private func finish(_ more: [Job]) {
        condition.lock()
        pending.append(contentsOf: more)
        outstanding += more.count - 1
        if !more.isEmpty || outstanding == 0 { condition.broadcast() }
        condition.unlock()
    }
}
