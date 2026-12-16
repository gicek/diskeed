import AppKit
import DiskeedCore
import Observation

@MainActor @Observable
final class TransferModel {
    var sources: [URL] = []
    var destination: URL?
    var policy = ConflictPolicy.smart
    /// Starts from the setting for every new transfer.
    var verify = TransferModel.verifiesByDefault
    /// Whether the copy on screen is verified. The option above may already belong to the next one.
    private(set) var isVerified = false
    private(set) var plan: CopyPlan?
    private(set) var isPlanning = false
    /// Always current. Views hear of progress only while a window is on screen, and of a start, an end and a pause at
    /// once. `Screen` has the reason. The menu bar item follows `beat` instead.
    private(set) var status: TransferStatus? {
        get { access(keyPath: \.status); return measuredStatus }
        set {
            if Screen.isOn || newValue?.phase != measuredStatus?.phase || newValue?.paused != measuredStatus?.paused {
                withMutation(keyPath: \.status) { measuredStatus = newValue }
            } else {
                measuredStatus = newValue; isStale = true
            }
            beat &+= 1
        }
    }
    @ObservationIgnored private var measuredStatus: TransferStatus?
    /// Changes with every new status.
    private(set) var beat = 0
    /// The views have not heard of the latest progress.
    @ObservationIgnored private var isStale = false
    private(set) var findings: [Finding] = []
    private(set) var estimate: TransferEstimate?
    /// Passed on like the progress in `status`.
    private(set) var expectedNow: Double {
        get { access(keyPath: \.expectedNow); return measuredExpectedNow }
        set {
            if Screen.isOn {
                withMutation(keyPath: \.expectedNow) { measuredExpectedNow = newValue }
            } else {
                measuredExpectedNow = newValue; isStale = true
            }
        }
    }
    @ObservationIgnored private var measuredExpectedNow = 0.0

    /// The checksums of the verified copy on screen, in a temporary file. In memory, the list of a large copy would take
    /// up much space for as long as the result is on screen.
    private(set) var checksumFile: URL?
    /// The file that is being written. Another value by the time it is complete means that the result is gone.
    @ObservationIgnored private var pendingChecksums: URL?
    /// A finished copy without verification can be compared with its originals afterwards. With files of the same name,
    /// the copies may have other names, so there is nothing to compare by name.
    var canVerifyLater: Bool { status?.phase == .finished && !isVerified && plan?.conflicts == 0 && destination != nil }

    /// Copies requested from Finder that have not started yet.
    private(set) var queue: [CopyRequest] = []
    private var autoStart = false
    /// The question about metadata is open. Until it is answered, no other copy may take the place of this one.
    private var isAsking = false

    @ObservationIgnored private var engine: CopyEngine?
    /// Cancelled before the engine was ready.
    @ObservationIgnored private var cancelsAtStart = false
    /// Folders created by the last unfinished copy. A retry with the same sources and destination finishes them.
    @ObservationIgnored private var unfinished: (sources: [String], destination: String, folders: Set<String>)?
    @ObservationIgnored private var planToken = Locked(0)

    private static var verifiesByDefault: Bool { UserDefaults.standard.bool(forKey: SettingKey.verify) }

    var isRunning: Bool { status?.isActive == true }
    /// The queue waits for the user, because the last copy did not finish without errors.
    var isQueueHalted: Bool { !queue.isEmpty && !isRunning && !autoStart && !isAsking }
    var fraction: Double { status?.fraction(estimate) ?? 0 }
    var remaining: Double? { status?.remaining(estimate) }

    func pickSources() {
        guard !isRunning else { return }
        let urls = FolderPanel.sources()
        if !urls.isEmpty { add(urls) }
    }
    func pickDestination() {
        if let folder = FolderPanel.destination() { destination = folder; replan() }
    }
    func add(_ urls: [URL]) {
        guard !isRunning else { return }
        if status != nil { reset() }
        for u in urls where u.isFileURL && !sources.contains(u) { sources.append(u) }
        replan()
    }
    func remove(_ u: URL) { sources.removeAll { $0 == u }; replan() }

    /// Adds a copy to the queue. It starts right away when nothing else is running.
    func enqueue(_ paths: [String], to dest: String) {
        let halted = isQueueHalted
        queue.append(CopyRequest(sources: paths, destination: dest))
        if !halted { startNext() }
    }
    /// Never interrupts a copy that is being prepared or running. The queue continues when that one ends.
    func startNext() {
        guard !isRunning, !autoStart, !isAsking, !queue.isEmpty else { return }
        let r = queue.removeFirst()
        if status != nil { reset() }
        // A request starts without showing the options, so it never takes over a choice to overwrite.
        policy = .smart
        sources = r.sources.map { URL(fileURLWithPath: $0) }
        destination = r.destination.map { URL(fileURLWithPath: $0) }
        replan(auto: true)
    }
    func clearQueue() { queue = [] }

    func replan(auto: Bool = false) {
        autoStart = auto
        plan = nil; estimate = nil
        let token = planToken.withLock {
            $0 += 1; return $0
        }
        guard !sources.isEmpty, let destination else { isPlanning = false; autoStart = false; return }
        isPlanning = true
        let s = sources.map(\.path), d = destination.path, vols = AppModel.shared.volumes, box = planToken
        let systemFiles: SystemFiles.Handling = UserDefaults.standard.bool(forKey: SettingKey.keepSystemFiles) ? .keep : .automatic
        DispatchQueue.global(qos: .userInitiated).async {
            // Right after launch, the list can still be empty. Without it, the copy would treat a network volume like a disk.
            let p = CopyPlanner.plan(
                sources: s, destination: d, volumes: vols.isEmpty ? VolumeInspector.all() : vols, systemFiles: systemFiles
            ) {
                box.current != token
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard box.current == token else { return }
                    self.isPlanning = false; self.plan = p; self.updateEstimate()
                    // With problems, `start` does nothing and the page shows them.
                    if self.autoStart { self.autoStart = false; self.start() }
                }
            }
        }
    }

    private func updateEstimate() {
        guard let p = plan, let a = p.sourceVolume, let b = p.targetVolume else { estimate = nil; return }
        let m = AppModel.shared
        estimate = SpeedModel.estimate(p.histogram, from: m.benchmarks.profile(a), to: m.benchmarks.profile(b), sameDisk: p.sameDisk)
    }

    func start() {
        guard let plan, plan.isReady, !isRunning, !isAsking else { return }
        if let omit = UserDefaults.standard.object(forKey: SettingKey.omitMetadataFiles) as? Bool {
            run(plan, omitsMetadata: omit)
        } else if plan.shouldAskAboutMetadata {
            isAsking = true
            if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
            // Called from the run loop and not from the main queue, which would otherwise stand still while the alert is open.
            RunLoop.main.perform {
                MainActor.assumeIsolated {
                    let answer = MetadataQuestion.ask(plan)
                    self.isAsking = false
                    if let answer { self.run(plan, omitsMetadata: answer) }
                }
            }
        } else {
            run(plan, omitsMetadata: false)
        }
    }

    private func run(_ plan: CopyPlan, omitsMetadata: Bool) {
        updateEstimate()
        let resuming = unfinished.flatMap { $0.sources == plan.sources && $0.destination == plan.destination ? $0.folders : nil } ?? []
        let policy = policy, verify = verify
        unfinished = nil; engine = nil; cancelsAtStart = false; isVerified = verify; findings = []
        dropChecksums()
        var first = TransferStatus()
        first.phase = .preparing
        status = first
        // The engine asks the destination what it supports, and a server may take its time to answer.
        Thread.detachNewThread {
            let e = CopyEngine(plan: plan, policy: policy, verify: verify, metadataFiles: !omitsMetadata, resuming: resuming)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.engine = e
                    if self.cancelsAtStart { e.cancel() }
                }
            }
            e.run()
        }
        Task { [weak self] in
            while true {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self else { return }
                guard let e = self.engine else { continue }
                self.update(e.status)
                if !self.isRunning { self.finished(); return }
            }
        }
    }

    /// Tells the views about the progress that was made without a window.
    func cameOnScreen() {
        guard isStale else { return }
        isStale = false
        withMutation(keyPath: \.status) {}
        withMutation(keyPath: \.expectedNow) {}
    }

    private func update(_ s: TransferStatus) {
        status = s
        guard let plan, let estimate else { return }
        let m = AppModel.shared
        let c = Diagnosis.Context(
            plan: plan, estimate: estimate, status: s, sourceDisk: m.measuredRate(plan.sourceVolume),
            targetDisk: m.measuredRate(plan.targetVolume), throttled: ProcessInfo.processInfo.isThrottled)
        let f = Diagnosis.transfer(c)
        if f != findings { findings = f }
        expectedNow = Diagnosis.expectedNow(c)
    }

    private func finished() {
        if status?.phase != .finished, let e = engine { unfinished = (e.plan.sources, e.plan.destination, e.createdDirectories) }
        let done = engine
        engine = nil
        // The list of a large copy takes up much memory. The result page only needs the totals, and a retry plans again.
        plan?.discardItems()
        // Stop after a failure or a cancellation, so that the next copy does not hide the result.
        if let s = status, s.phase == .finished, s.failures.isEmpty, !queue.isEmpty { startNext(); return }
        if isVerified, let s = status, s.phase == .finished, s.verified > 0, let done { keepChecksums(done) }
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
        AppModel.shared.refreshHardware()
    }

    func togglePause() { if let e = engine { e.setPaused(!e.status.paused); status = e.status } }
    func cancel() { if let engine { engine.cancel() } else if isRunning { cancelsAtStart = true } }
    private func keepChecksums(_ engine: CopyEngine) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(
            "Diskeed-\(UUID().uuidString).\(ChecksumManifest.fileExtension)")
        pendingChecksums = url
        DispatchQueue.global(qos: .utility).async {
            let written = (try? engine.checksums.text.write(to: url, atomically: true, encoding: .utf8)) != nil
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if written, self.pendingChecksums == url {
                        self.checksumFile = url
                    } else {
                        try? FileManager.default.removeItem(at: url)
                    }
                }
            }
        }
    }

    /// Also called when the app quits, so that the temporary file does not stay behind.
    func dropChecksums() {
        if let checksumFile { try? FileManager.default.removeItem(at: checksumFile) }
        checksumFile = nil; pendingChecksums = nil
    }

    /// Saves the list next to the copies by default, because its paths start from the destination folder.
    func saveChecksums() {
        guard let checksumFile, let name = sources.first?.deletingPathExtension().lastPathComponent,
            let url = FolderPanel.checksums(name: name, in: destination)
        else { return }
        // Not on the main thread: the list can be large, and the folder is on the disk of the copies by default.
        DispatchQueue.global(qos: .userInitiated).async {
            // Written to a temporary file first and renamed when complete.
            let result = Result { try Data(contentsOf: checksumFile).write(to: url, options: .atomic) }
            DispatchQueue.main.async {
                switch result {
                case .success: NSWorkspace.shared.activateFileViewerSelecting([url])
                case .failure(let error): NSAlert(error: error).runModal()
                }
            }
        }
    }

    func reset() {
        guard !isRunning else { return }
        dropChecksums()
        unfinished = nil; status = nil; findings = []; sources = []; plan = nil; estimate = nil
        verify = Self.verifiesByDefault; policy = .smart
    }
    /// Runs the same copy again. Finished files are skipped.
    func retry() { guard !isRunning else { return }; dropChecksums(); status = nil; findings = []; replan() }
}
