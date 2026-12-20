import Foundation

/// Basic information about running processes.
enum Processes {
    /// The processes of the current user, which are the only ones whose activity can be read. Asking for the others
    /// costs more than half of the time of a pass over all processes, and is refused.
    static func own() -> [Int32] {
        var pids = [Int32](repeating: 0, count: 8192)
        let size = MemoryLayout<Int32>.stride
        let n = Int(proc_listpids(UInt32(PROC_UID_ONLY), getuid(), &pids, Int32(pids.count * size))) / size
        return pids.prefix(max(0, n)).filter { $0 > 0 }
    }

    static func name(_ pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 256)
        return proc_name(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cBuffer: buffer) : ""
    }

    static func path(_ pid: Int32) -> String {
        withUnsafeTemporaryAllocation(of: CChar.self, capacity: 4096) { buffer in
            let length = Int(proc_pidpath(pid, buffer.baseAddress, UInt32(buffer.count)))
            guard length > 0, let start = buffer.baseAddress else { return "" }
            return start.withMemoryRebound(to: UInt8.self, capacity: length) {
                String(decoding: UnsafeBufferPointer(start: $0, count: length), as: UTF8.self)
            }
        }
    }

    /// The outermost app bundle that contains an executable. Helper processes belong to the app around them.
    static func app(containing path: String) -> String? {
        path.range(of: ".app/").map { String(path[..<$0.lowerBound]) + ".app" }
    }

    /// Paths of the regular files that a process has open.
    static func openFiles(_ pid: Int32) -> [String] {
        let size = MemoryLayout<proc_fdinfo>.stride
        let need = Int(proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0))
        guard need > 0 else { return [] }
        var list = [proc_fdinfo](repeating: proc_fdinfo(), count: need / size + 16)
        let got = Int(proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &list, Int32(list.count * size))) / size
        return list.prefix(max(0, got)).compactMap { item in
            guard item.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) else { return nil }
            var info = vnode_fdinfowithpath()
            let infoSize = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            guard proc_pidfdinfo(pid, item.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, infoSize) > 0,
                info.pvip.vip_vi.vi_stat.vst_mode & S_IFMT == S_IFREG
            else { return nil }
            return withUnsafePointer(to: &info.pvip.vip_path) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
        }
    }
}
