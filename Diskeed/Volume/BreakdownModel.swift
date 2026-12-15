import DiskeedCore
import Observation
import SwiftUI

typealias FileKind = FolderSummary.Kind

extension FileKind {
    /// A color belongs to a kind, whatever its size.
    var color: Color {
        switch self {
        case .system: Color(light: 0x7C7C85, dark: 0x8E8E98)
        case .sidecar: Color(light: 0xA98C5C, dark: 0xB89B6B)
        case .trash: Color(light: 0x9A5B43, dark: 0xB0745C)
        case .other: Color(light: 0xB4B4BC, dark: 0x62626A)
        case .app: Color.categorical[6]
        default: Color.categorical[rawValue]
        }
    }
}

/// The content of each disk. Counted in the background with low priority and saved, so it is there when a page opens.
@MainActor @Observable
final class BreakdownModel {
    struct Saved: Codable { var date: Date, used: Int64, kinds: [Int64]; var full: Bool? }
    private(set) var saved: [String: Saved] = (AppFiles.load([String: Saved].self, BreakdownModel.file) ?? [:]).filter {
        $0.value.kinds.count == FileKind.allCases.count
    }
    private static let file = "breakdowns.json"
    /// The volume being analyzed.
    private(set) var running: String?
    @ObservationIgnored private var job: FolderInfo?
    @ObservationIgnored private var tried: [String: Date] = [:]

    private func key(_ v: VolumeInfo) -> String { v.uuid ?? v.path }
    func date(_ v: VolumeInfo) -> Date? { saved[key(v)]?.date }
    func needsPermission(_ v: VolumeInfo) -> Bool { v.isStartup && saved[key(v)] == nil && running != v.id && !FullDiskAccess.isGranted }

    /// The analyzed content, largest first. Always adds up to the used space.
    func shares(_ v: VolumeInfo) -> [KindShare]? {
        guard let kinds = saved[key(v)]?.kinds, v.used > 0 else { return nil }
        return KindShare.all(kinds, used: v.used, isStartup: v.isStartup)
    }

    /// Called regularly. Gives way to copies and benchmarks, and counts again after a notable change or a day.
    func consider(_ volumes: [VolumeInfo], busy: Bool) {
        if busy { cancel(); return }
        guard running == nil, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        for v in volumes where v.kind == .internalDisk || v.kind == .external {
            let k = key(v)
            if let t = tried[k], -t.timeIntervalSinceNow < 1800 { continue }
            // Count once more after access was granted, to include what could not be read before.
            if let s = saved[k], s.full == true || !FullDiskAccess.isGranted, abs(s.used - v.used) < max(5_000_000_000, v.total / 100),
                -s.date.timeIntervalSinceNow < 86400
            {
                continue
            }
            // Without access, scanning the startup disk would show a series of permission prompts.
            if v.isStartup, !FullDiskAccess.isGranted { continue }
            start(v); return
        }
    }

    func start(_ v: VolumeInfo) {
        cancel()
        let k = key(v), j = FolderInfo(paths: [v.path], volume: true)
        tried[k] = Date(); running = v.id; job = j
        let full = FullDiskAccess.isGranted
        Thread.detachNewThread {
            j.run(threads: 4, background: true)
            let s = j.summary
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard self.job === j else { return }
                    self.job = nil; self.running = nil
                    guard s.finished, s.files > 0 || v.used == 0 else { return }
                    self.saved[k] = Saved(date: Date(), used: v.used, kinds: s.kinds, full: full)
                    AppFiles.save(self.saved, Self.file)
                }
            }
        }
    }
    /// Must stop before a disk is ejected. Otherwise macOS reports that the disk is in use.
    func cancel(path: String? = nil) {
        guard let r = running, path == nil || path == r else { return }
        job?.cancel(); job = nil; running = nil
        tried = [:]
    }
}
