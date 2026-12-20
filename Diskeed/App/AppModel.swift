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
    /// The throughput of all disks for the menu bar, which is on screen when no window is.
    private(set) var menuBarRate = DiskRate()
    var benchmarks = BenchmarkHistory()

    let transfer = TransferModel()
    let space = SpaceModel()
    let bench = BenchModel()
    let finder = FinderModel()
    let verify = VerifyModel()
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

    /// What the sampler measured last. The properties above pass it on to the views.
    private struct Live {
        var rates: [String: DiskRate] = [:]
        var history: [String: [RatePoint]] = [:]
        var totalHistory: [RatePoint] = []
        var processes: [ProcessRate] = []
    }
    @ObservationIgnored private var live = Live()
    /// The tick whose values the views have.
    @ObservationIgnored private var publishedTick = 0
    /// The tick of the last read of volumes and ports.
    @ObservationIgnored private var hardwareTick = 0
    /// Seconds between two reads of the processes, and those since the last one. Shared with the sampling queue.
    @ObservationIgnored private let processPace = Locked((every: 1, waited: 0))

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
        for n in [NSWindow.didChangeOcclusionStateNotification, NSApplication.didChangeOcclusionStateNotification] {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { AppModel.shared.lookAtWindows() }
            }
        }
        refreshHardware()
        // Only used on the sampling queue.
        nonisolated(unsafe) let sampler = ActivitySampler()
        let pace = processPace
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 1, leeway: .milliseconds(100))
        // Runs on the sampling queue. Without @Sendable it counts as a main-actor closure and crashes.
        t.setEventHandler { @Sendable [weak self] in
            let isDue = pace.withLock { p in
                p.waited += 1
                guard p.waited >= p.every else { return false }
                p.waited = 0
                return true
            }
            let disks = sampler.disks(), procs = isDue ? sampler.processes() : nil
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.received(disks, procs) } }
        }
        t.resume()
        timer = t
    }

    /// - Parameter procs: Nil in a second in which the processes were not read.
    private func received(_ disks: [String: DiskRate], _ procs: [ProcessRate]?) {
        tick += 1
        live.rates = disks
        if let procs { live.processes = steady.update(procs, at: ProcessInfo.processInfo.systemUptime) }
        for (k, r) in disks {
            // Taken out first, so that the list is changed in place and not copied.
            var h = live.history.removeValue(forKey: k) ?? []
            h.append(RatePoint(id: tick, read: r.read, write: r.write))
            if h.count > 60 { h.removeFirst(h.count - 60) }
            live.history[k] = h
        }
        let t = total(disks)
        live.totalHistory.append(RatePoint(id: tick, read: t.read, write: t.write))
        if live.totalHistory.count > 60 { live.totalHistory.removeFirst(live.totalHistory.count - 60) }
        // The average of the last three seconds keeps the numbers from jumping.
        let near = live.totalHistory.suffix(3), n = Double(max(1, near.count))
        let recent = DiskRate(read: near.reduce(0) { $0 + $1.read } / n, write: near.reduce(0) { $0 + $1.write } / n)
        if recent != menuBarRate { menuBarRate = recent }
        lookAtWindows()
        if Screen.isOn { publish() }
        if tick - hardwareTick >= SamplingPolicy.hardwareInterval(onScreen: Screen.isOn, busy: isBusy) { refreshHardware() }
        // Gives way within a second, and takes its time to begin.
        if isBusy { breakdown.yield() } else if tick >= 10, tick % 5 == 0 { breakdown.consider(volumes) }
    }

    /// Hands the measured values to the views, which happens only while a window is on screen. `Screen` has the reason.
    private func publish() {
        guard publishedTick != tick else { return }
        publishedTick = tick
        if rates != live.rates { rates = live.rates }
        if processes != live.processes { processes = live.processes }
        history = live.history
        totalHistory = live.totalHistory
    }

    /// Finds out whether a window is on screen. The item in the menu bar always is, and it has its own value.
    /// The lists of processes that exist in a window. Set by the lists themselves.
    @ObservationIgnored var processLists = 0 { didSet { paceProcesses() } }

    private func paceProcesses() {
        let every = SamplingPolicy.processInterval(listShown: Screen.isOn && processLists > 0)
        processPace.withLock { p in
            guard p.every != every else { return }
            // A list that appears gets its first values with the next sample.
            p.every = every; p.waited = every
        }
    }

    private func lookAtWindows() {
        let visible = NSApplication.shared.windows.contains {
            $0.isVisible && $0.occlusionState.contains(.visible) && !$0.className.contains("StatusBar")
        }
        guard visible != Screen.isOn else { return }
        Screen.isOn = visible
        paceProcesses()
        guard visible else { return }
        publish()
        Screen.catchUp()
        if tick - hardwareTick >= SamplingPolicy.hardwareInterval(onScreen: true, busy: isBusy) { refreshHardware() }
    }

    /// Something measures or moves data, so background work has to wait and a benchmark would be wrong.
    var isBusy: Bool { isCopying || bench.isRunning || space.isScanning || verify.isRunning }
    var isCopying: Bool { transfer.isRunning || !finder.active.isEmpty }

    func refreshHardware() {
        guard !isRefreshing else { needsRefresh = true; return }
        isRefreshing = true
        hardwareTick = tick
        hardwareQueue.async {
            let devices = PortInspector.usbDevices()
            let v = VolumeInspector.all(usbDevices: devices), p = PortInspector.ports(usbDevices: devices), n = self.network.links(v)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.isRefreshing = false
                    if self.volumes != v {
                        // The available space changes all the time, and the icons do not depend on it.
                        let disks = { (list: [VolumeInfo]) in list.map { [$0.path, $0.name, $0.uuid ?? "", $0.bsdName ?? ""] } }
                        if disks(self.volumes) != disks(v) { FileIcons.reset() }
                        self.volumes = v
                    }
                    self.finder.watch(v)
                    // Return to the overview when the disk on screen is ejected.
                    if case .volume(let id) = self.page, !v.contains(where: { $0.id == id }) { self.page = .section(.overview) }
                    if self.ports != p { self.ports = p }
                    if self.networks != n { self.networks = n }
                    ConnectionNotifier.shared.look(v, history: self.benchmarks.results)
                    // Something was mounted or unmounted in the meantime.
                    if self.needsRefresh { self.needsRefresh = false; self.refreshHardware() }
                }
            }
        }
    }

    /// Physical disks only: reads and writes of a disk image end up on a physical disk anyway.
    var totalRate: DiskRate { total(rates) }
    private func total(_ rates: [String: DiskRate]) -> DiskRate {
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
    /// Opens the page of a disk, from a notification. A disk that is gone by now leads to the overview.
    func showVolume(_ id: String) { page = .volume(id); openMain?(); NSApp.activate(); refreshHardware() }
    /// Compares the items of the finished transfer with their copies.
    func verifyCopies() {
        guard let folder = transfer.destination, !verify.isRunning else { return }
        verify.reset(); verify.comparesOnly = true; verify.originals = transfer.sources; verify.folder = folder
        showTransfer(.verify); verify.start()
    }
    @ObservationIgnored private var finderSelection = UUID()

    /// Prepares the comparison of a copy made in Finder. The originals are filled in where Finder showed them and they
    /// still exist. The user starts it, since the record may be old.
    func verifyFinderCopy(_ copy: FinderCopy) {
        guard !verify.isRunning else { showTransfer(.verify); return }
        verify.reset()
        let folder = URL(fileURLWithPath: copy.destination, isDirectory: true)
        verify.folder = folder
        let selection = UUID()
        finderSelection = selection
        let paths = copy.originals ?? []
        Task {
            let items = await Task.detached {
                paths.filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
            }.value
            guard selection == finderSelection, !verify.isRunning, verify.folder == folder, verify.originals.isEmpty else { return }
            verify.originals = items
        }
        showTransfer(.verify)
    }
    /// Compares the items that were chosen in Finder with their copies in a folder, which the user chooses here. A list of
    /// checksums is checked against the files beside it.
    private func verify(_ r: CopyRequest) {
        transferTab = .verify; activate(.transfer)
        guard !verify.isRunning else { return }
        verify.reset(); verify.add(r.sources.map { URL(fileURLWithPath: $0) })
        if let list = r.checksumList {
            verify.folder = URL(fileURLWithPath: list).deletingLastPathComponent()
        } else {
            guard let folder = FolderPanel.copies() else { return }
            verify.folder = folder
        }
        verify.start()
    }
    private func activate(_ section: AppSection) { page = .section(section); openMain?(); NSApp.activate() }
    /// Opens the main window, even when only the menu bar item is left. Set by the scene.
    @ObservationIgnored var openMain: (() -> Void)?
    /// Opens the Settings window. Set by the scene.
    @ObservationIgnored var openSettings: (() -> Void)?
    /// Opens the editor of the menu bar panel. Set by the scene.
    @ObservationIgnored var openPanelEditor: (() -> Void)?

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
        case .verify: verify(r); return
        case .delete: DeletePanels.shared.start(r.sources); return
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
        DeletePanels.shared.cancel(on: mountPoint)
    }

    /// Paths that a copy or a verification reads or writes. They must not be deleted meanwhile.
    var busyPaths: [String] {
        var paths: [String] = []
        if transfer.isRunning { paths += transfer.sources.map(\.path) + [transfer.destination?.path].compactMap { $0 } }
        if verify.isRunning { paths += verify.originals.map(\.path) + [verify.folder?.path].compactMap { $0 } }
        for r in finder.active { paths += [r.copy.destination] + (r.copy.originals ?? []) }
        return paths
    }

    private nonisolated static let ejectAttempts = 5, ejectPause = 0.3

    func eject(_ v: VolumeInfo) {
        release(v.path)
        let url = URL(fileURLWithPath: v.path), name = v.name, tells = v.kind == .external
        DispatchQueue.global().async {
            // A reader only stops after the folder that it is reading, so the disk may still be in use for a moment.
            var failure: Error?
            for attempt in 0..<Self.ejectAttempts {
                if attempt > 0 { Thread.sleep(forTimeInterval: Self.ejectPause) }
                do {
                    try NSWorkspace.shared.unmountAndEjectDevice(at: url)
                    failure = nil
                    break
                } catch { failure = error }
            }
            if let failure {
                DispatchQueue.main.async { NSAlert(error: failure).runModal() }
            } else if tells {
                // macOS has written everything by now. Only then is it safe to pull the cable.
                DispatchQueue.main.async { MainActor.assumeIsolated { ConnectionNotifier.shared.ejected(name) } }
            }
        }
    }

    /// The problems of all disks, each titled with the name of its disk. General notes are on the page of the disk.
    var issues: [Finding] {
        volumes.flatMap { v in
            Diagnosis.volume(v, port: port(v), history: benchmarks.results).filter {
                $0.level.rawValue >= Finding.Level.warning.rawValue
            }
            .map { Finding($0.level, Fmt.labeled(v.name, $0.title), $0.detail, kind: $0.kind) }
        }
    }

    func rate(_ v: VolumeInfo?) -> DiskRate? { v?.wholeDisk.flatMap { rates[$0] } }
    /// For a diagnosis, which also runs without a window. Views use `rate`.
    func measuredRate(_ v: VolumeInfo?) -> DiskRate? { v?.wholeDisk.flatMap { live.rates[$0] } }
    func port(_ v: VolumeInfo) -> PortInfo? { ports.first { $0.key == v.portKey } }
}

extension ProcessInfo {
    /// macOS reduces performance because of heat.
    var isThrottled: Bool { thermalState == .serious || thermalState == .critical }
}
