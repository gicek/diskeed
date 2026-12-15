import DiskeedCore
import Foundation
import Observation

/// A Finder copy with its analysis. Names and findings are saved too, so it stays readable once the disk is gone.
struct FinderRecord: Identifiable, Codable {
    var copy: FinderCopy
    var source: String?, target: String?
    /// Mount points of the disks involved. Names are not unique.
    var volumes: [String]?
    var linkName: String?, ceiling: Double?
    var estimate: TransferEstimate?
    var findings: [Finding] = []
    var id: UUID { copy.id }
    var fraction: Double { copy.timeFraction(estimate) }
    func involves(_ v: VolumeInfo) -> Bool { volumes?.contains(v.id) == true }
    var route: String { "\(source ?? "…") → \(target ?? (copy.destination as NSString).lastPathComponent)" }
}

@MainActor @Observable
final class FinderModel {
    private static let file = "finder-copies.json"
    /// Always current. Views hear of progress only while a window is on screen, and at once of a copy that begins,
    /// ends or is done preparing. `Screen` has the reason. The menu bar item follows `beat` instead.
    private(set) var active: [FinderRecord] {
        get { access(keyPath: \.active); return measured }
        set {
            let stage = { (list: [FinderRecord]) in list.map { [$0.id.uuidString, $0.copy.isPreparing ? "preparing" : ""] } }
            if Screen.isOn || stage(newValue) != stage(measured) {
                withMutation(keyPath: \.active) { measured = newValue }
            } else {
                measured = newValue; isStale = true
            }
            beat &+= 1
        }
    }
    @ObservationIgnored private var measured: [FinderRecord] = []
    /// Changes with every update of the running copies.
    private(set) var beat = 0
    /// The views have not heard of the latest progress.
    @ObservationIgnored private var isStale = false
    private(set) var history: [FinderRecord] = AppFiles.load([FinderRecord].self, FinderModel.file) ?? []
    /// The entry that shows its details. Points to the latest copy when one finishes.
    var opened: UUID?
    @ObservationIgnored private let watcher = FinderWatcher()
    @ObservationIgnored private var started = false

    var current: FinderRecord? { active.first { !$0.copy.isPreparing } }

    func watch(_ volumes: [VolumeInfo]) {
        if !started {
            started = true
            watcher.onChange = { [weak self] in MainActor.assumeIsolated { self?.update() } }
            watcher.onFinish = { [weak self] c in MainActor.assumeIsolated { self?.finished(c) } }
        }
        watcher.watch(volumes)
    }

    /// Tells the views about the progress that was made without a window.
    func cameOnScreen() {
        guard isStale else { return }
        isStale = false
        withMutation(keyPath: \.active) {}
    }

    private func update() { active = watcher.copies.filter(\.isActive).map(analyze) }

    private func finished(_ c: FinderCopy) {
        // Clones and other instant copies are not worth analyzing.
        guard c.elapsed >= 2, c.itemsTotal > 0 else { return }
        history.insert(analyze(c), at: 0); opened = c.id
        if history.count > 50 { history.removeLast(history.count - 50) }
        save()
    }

    private func analyze(_ c: FinderCopy) -> FinderRecord {
        let m = AppModel.shared, s = c.sourceVolume(m.volumes), t = VolumeInspector.volume(for: c.destination, in: m.volumes)
        let e = Diagnosis.estimate(c, source: s, target: t, profile: m.benchmarks.profile)
        let link = LinkInfo.slowest(s, t)
        return FinderRecord(
            copy: c, source: s?.name, target: t?.name, volumes: [s?.id, t?.id].compactMap { $0 }, linkName: link?.name,
            ceiling: link?.ceiling, estimate: e,
            findings: Diagnosis.finder(c, estimate: e, source: s, target: t, throttled: ProcessInfo.processInfo.isThrottled))
    }

    func remove(_ id: UUID) { history.removeAll { $0.id == id }; save() }
    func clearHistory() { history = []; save() }
    private func save() { AppFiles.save(history, Self.file) }
}
