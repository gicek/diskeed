import Foundation

/// Copies a file within one network volume on the server, so that its data does not pass through this Mac.
enum ServerCopy {
    private typealias Function = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, Int32, Int32) -> Int32

    /// The system call that asks the server. It has no public declaration, so it may be missing.
    private static let function: Function? = {
        let anyLibrary = UnsafeMutableRawPointer(bitPattern: -2)  // RTLD_DEFAULT
        return dlsym(anyLibrary, "__copyfile").map { unsafeBitCast($0, to: Function.self) }
    }()

    static func isAvailable(from source: VolumeInfo?, to target: VolumeInfo?, _ destination: String) -> Bool {
        guard let source, let target, source.id == target.id, target.fileSystem == "smbfs", function != nil else { return false }
        return volumeSupports(VOL_CAP_INT_COPYFILE, destination) ?? false
    }

    /// Returns false if the server could not copy the file. `progress` receives the size of the copy so far.
    ///
    /// The call cannot be interrupted. After a cancellation, it ends in the background and then removes its file.
    static func copy(
        _ source: String, to path: String, size: Int64, isCancelled: () -> Bool, progress: (Int64) -> Void
    ) -> Bool {
        guard let function else { return false }
        enum State { case running, finished(Bool), abandoned }
        let state = Locked(State.running), done = DispatchSemaphore(value: 0)
        let thread = Thread {
            let ok = function(source, path, 0o600, 0) == 0
            let abandoned = state.withLock { s in
                if case .abandoned = s { return true }
                s = .finished(ok)
                return false
            }
            if abandoned { unlink(path) }
            done.signal()
        }
        thread.qualityOfService = .userInitiated
        thread.start()
        while done.wait(timeout: .now() + 0.25) == .timedOut {
            if isCancelled() {
                state.withLock { if case .running = $0 { $0 = .abandoned } }
                return false
            }
            if let e = DirEntry.stat(path) { progress(min(size, e.logical)) }
        }
        guard case .finished(true) = state.current, actualSize(path, expected: size) == size else { return false }
        progress(size)
        return true
    }

    /// `progress` leaves an old size in the attribute cache of macOS, which lasts for a few seconds. Opening the file usually updates it.
    private static func actualSize(_ path: String, expected: Int64) -> Int64? {
        let end = now() + 10
        while true {
            let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            var st = stat()
            guard fstat(fd, &st) == 0 else { return nil }
            if st.st_size == expected || now() > end { return st.st_size }
            usleep(200_000)
        }
    }
}
