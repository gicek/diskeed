import AppKit
import DiskeedCore
import Observation
import SwiftUI

@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    var page = AppPage(stored: UserDefaults.standard.string(forKey: SettingKey.page) ?? "") {
        didSet { UserDefaults.standard.set(page.stored, forKey: SettingKey.page) }
    }
    var transferTab = TransferTab.finder
    private(set) var volumes: [VolumeInfo] = []
    private(set) var ports: [PortInfo] = []
    /// The network connections of SMB volumes, by volume.
    private(set) var networks: [String: NetworkLink] = [:]
    private(set) var rates: [String: DiskRate] = [:]
    private(set) var history: [String: [RatePoint]] = [:]
    private(set) var totalHistory: [RatePoint] = []
    private(set) var processes: [ProcessRate] = []
    var benchmarks = BenchmarkHistory()

    let transfer = TransferModel()
    let space = SpaceModel()
    let bench = BenchModel()
    let finder = FinderModel()
    let breakdown = BreakdownModel()

    @ObservationIgnored private let queue = DispatchQueue(label: "diskeed.sampler", qos: .utility)
    /// Separate from the sampling, because a server that does not answer blocks every question about its volume.
    @ObservationIgnored private let hardwareQueue = DispatchQueue(label: "diskeed.hardware", qos: .utility)
    /// Only used on `hardwareQueue`.
    @ObservationIgnored nonisolated(unsafe) private let network = NetworkInspector()
    @ObservationIgnored private var isRefreshing = false
    @ObservationIgnored private var needsRefresh = false
    @ObservationIgnored private var timer: DispatchSourceTimer?
    @ObservationIgnored private var tick = 0
    @ObservationIgnored private var steady = SteadyProcesses()

    private init() {
        for n in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: n, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { AppModel.shared.refreshHardware() }
            }
        }
        FullDiskAccess.refresh()
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { FullDiskAccess.refresh() }
        }
        // Also when another app ejects the disk: before, so that nothing keeps it busy, and after, in case it was pulled out.
        for n in [NSWorkspace.willUnmountNotification, NSWorkspace.didUnmountNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: n, object: nil, queue: .main) { n in
                guard let p = (n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)?.path else { return }
                MainActor.assumeIsolated { AppModel.shared.release(p) }
            }
        }
        refreshHardware()
        // Only used on the sampling queue.
        nonisolated(unsafe) let sampler = ActivitySampler()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 1, leeway: .milliseconds(100))
        // Runs on the sampling queue. Without @Sendable it counts as a main-actor closure and crashes.
        t.setEventHandler { @Sendable [weak self] in
            let disks = sampler.disks(), procs = sampler.processes()
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.received(disks, procs) } }
        }
        t.resume()
        timer = t
    }

    private func received(_ disks: [String: DiskRate], _ procs: [ProcessRate]) {
        tick += 1
        rates = disks
        let list = steady.update(procs, at: ProcessInfo.processInfo.systemUptime)
        if list != processes { processes = list }
        for (k, r) in disks {
            var h = history[k] ?? []
            h.append(RatePoint(id: tick, read: r.read, write: r.write))
            if h.count > 60 { h.removeFirst(h.count - 60) }
            history[k] = h
        }
        let t = totalRate
        totalHistory.append(RatePoint(id: tick, read: t.read, write: t.write))
        if totalHistory.count > 60 { totalHistory.removeFirst(totalHistory.count - 60) }
        if tick % 3 == 0 { refreshHardware() }
        // Gives way within a second, and takes its time to begin.
        if isBusy { breakdown.yield() } else if tick >= 10, tick % 5 == 0 { breakdown.consider(volumes) }
    }

    /// Something measures or moves data, so background work has to wait and a benchmark would be wrong.
    var isBusy: Bool { isCopying || bench.isRunning || space.isScanning }
    var isCopying: Bool { transfer.isRunning || !finder.active.isEmpty }

    func refreshHardware() {
        guard !isRefreshing else { needsRefresh = true; return }
        isRefreshing = true
        hardwareQueue.async {
            let v = VolumeInspector.all(), p = PortInspector.ports(), n = self.network.links(v)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.isRefreshing = false
                    if self.volumes != v { self.volumes = v; FileIcons.reset() }
                    self.finder.watch(v)
                    // Return to the overview when the disk on screen is ejected.
                    if case .volume(let id) = self.page, !v.contains(where: { $0.id == id }) { self.page = .section(.overview) }
                    if self.ports != p { self.ports = p }
                    if self.networks != n { self.networks = n }
                    // Something was mounted or unmounted in the meantime.
                    if self.needsRefresh { self.needsRefresh = false; self.refreshHardware() }
                }
            }
        }
    }

    /// Physical disks only: reads and writes of a disk image end up on a physical disk anyway.
    var totalRate: DiskRate {
        let images = Set(volumes.filter { $0.kind == .diskImage }.compactMap(\.wholeDisk))
        return rates.filter { !images.contains($0.key) }.values.reduce(into: DiskRate()) {
            $0.read += $1.read; $0.write += $1.write
        }
    }

    func analyze(_ v: VolumeInfo) { if space.root != v.scanRoot { space.open(v.scanRoot) }; page = .section(.space) }
    func benchmark(_ v: VolumeInfo) { if !bench.isRunning { bench.volumeID = v.id }; page = .section(.benchmark) }
    func copy(to v: VolumeInfo) {
        if !transfer.isRunning {
            if transfer.status != nil { transfer.reset() }
            transfer.destination = URL(fileURLWithPath: v.isStartup ? NSHomeDirectory() : v.path); transfer.replan()
        }
        showTransfer(.own)
    }
    func showTransfer(_ tab: TransferTab) { transferTab = tab; page = .section(.transfer) }
    private func activate(_ section: AppSection) { page = .section(section); openMain?(); NSApp.activate() }
    /// Opens the main window, even when only the menu bar item is left. Set by the scene.
    @ObservationIgnored var openMain: (() -> Void)?
    /// Opens the Settings window. Set by the scene.
    @ObservationIgnored var openSettings: (() -> Void)?

    func showSpace(_ path: String) {
        let p = DataVolume.scanRoot(path)
        if space.root != p { space.open(p) }
        activate(.space)
    }
    func copyNow(_ paths: [String], to dest: String) {
        transferTab = .own; activate(.transfer)
        transfer.enqueue(paths, to: dest)
    }
    private func startBenchmark(_ path: String) {
        activate(.benchmark)
        guard !bench.isRunning else { return }
        // The list of disks may not be loaded yet right after launch, so look the disk up directly.
        hardwareQueue.async {
            let volume = VolumeInspector.all().first { $0.path == path }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let volume, !self.bench.isRunning else { return }
                    self.bench.volumeID = volume.id
                    // During a copy the result would be wrong and the copy would slow down, so only show the page.
                    if !self.isCopying { self.bench.start(volume) }
                }
            }
        }
    }

    /// A request from the Finder context menu.
    func open(_ url: URL) {
        guard let r = CopyRequest.take(url) else { return }
        switch r.action {
        case .info: InfoPanels.shared.show(r.sources); return
        case .benchmark: startBenchmark(r.sources[0]); return
        case .copy: break
        }
        transferTab = .own; activate(.transfer)
        guard let destination = r.destination ?? FolderPanel.destination()?.path else { return }
        transfer.enqueue(r.sources, to: destination)
    }

    /// Ends everything that reads from a volume. Otherwise macOS reports that the disk is in use.
    private func release(_ mountPoint: String) {
        if let root = space.root, DataVolume.isInside(root, mountPoint: mountPoint) { space.close() }
        breakdown.cancel(path: mountPoint)
        InfoPanels.shared.close(on: mountPoint)
    }

    func eject(_ v: VolumeInfo) {
        release(v.path)
        let url = URL(fileURLWithPath: v.path)
        DispatchQueue.global().async {
            do { try NSWorkspace.shared.unmountAndEjectDevice(at: url) } catch {
                DispatchQueue.main.async { NSAlert(error: error).runModal() }
            }
        }
    }

    func rate(_ v: VolumeInfo?) -> DiskRate? { v?.wholeDisk.flatMap { rates[$0] } }
    func port(_ v: VolumeInfo) -> PortInfo? { ports.first { $0.key == v.portKey } }
}

extension ProcessInfo {
    /// macOS reduces performance because of heat.
    var isThrottled: Bool { thermalState == .serious || thermalState == .critical }
}
