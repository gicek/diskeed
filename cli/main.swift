import DiskeedCore
import Foundation

// The output is always in English, so that scripts can rely on it. This must come before any text is looked up.
UserDefaults.standard.setVolatileDomain(["AppleLanguages": ["en"], "AppleLocale": "en_US"], forName: UserDefaults.argumentDomain)
setvbuf(stdout, nil, _IOLBF, 0)

let arguments = Array(CommandLine.arguments.dropFirst())
let command = Command(arguments)
command.run()

struct Command {
    private let name: String?
    private let values: [String]
    private let options: Set<String>

    /// What begins with two dashes is an option. After a bare `--`, everything is a value, so that such a name can be a path.
    init(_ arguments: [String]) {
        name = arguments.first
        let rest = arguments.dropFirst(), end = rest.firstIndex(of: "--") ?? rest.endIndex
        values = rest[..<end].filter { !$0.hasPrefix("--") } + rest[end...].dropFirst()
        options = Set(rest[..<end].filter { $0.hasPrefix("--") })
    }

    func run() {
        switch name {
        case "ports": check(); ports()
        case "volumes": check(); volumes()
        case "activity": check(); activity()
        case "finder": check(); finder()
        case "info": check(values: 1...Int.max); info()
        case "scan": check(values: 1...1, options: ["--watch"]); scan()
        case "bench": check(values: 1...3); bench()
        case "copy":
            check(values: 2...Int.max, options: ["--verify", "--overwrite", "--skip", "--no-metadata-files", "--keep-system-files"])
            copy()
        case "verify": check(values: 2...2, options: ["--checksums"]); verify()
        case "checksums": check(values: 1...Int.max); checksums()
        case nil, "help": print(Self.usageText)
        default: usage()
        }
    }

    private static let usageText =
        """
        Usage: diskeed-cli <command>
          ports                              ports, cables and devices
          volumes                            volumes, protocols and links
          activity                           live throughput for 5 seconds
          finder                             watch Finder copies (Ctrl-C to stop)
          info <item>...                     size, content types and largest items
          scan <folder> [--watch]            used space of a folder
          bench <volume> [GB] [sustained GB] benchmark a disk
          copy <source>... <folder> [--verify] [--overwrite | --skip] [--no-metadata-files] [--keep-system-files]
          verify <original> <copy>           compare a file or folder with its copy
          verify --checksums <list> <folder> check the files of a folder against a list of checksums
          checksums <item>...                print SHA-256 checksums, as shasum reads them
        A path that begins with two dashes follows a single --.
        """

    /// A wrong command line. The usage goes to the standard error, so that it never ends up in saved output.
    private func usage() -> Never {
        note(Self.usageText)
        exit(64)
    }

    /// Runs `body` while Ctrl-C calls `cancel` instead of ending the tool, so that temporary files are removed and the
    /// result so far is still printed.
    private func interruptible<R>(_ cancel: @escaping @Sendable () -> Void, _ body: () throws -> R) rethrows -> R {
        signal(SIGINT, SIG_IGN)
        let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
        interrupt.setEventHandler(handler: cancel)
        interrupt.resume()
        defer { interrupt.cancel() }
        return try body()
    }

    private func fail(_ message: String) -> Never {
        note("error: \(message)")
        exit(1)
    }

    /// Rejects missing arguments and unknown options, so that a misspelled option is never ignored.
    private func check(values count: ClosedRange<Int> = 0...0, options known: Set<String> = []) {
        if !count.contains(values.count) || !options.isSubset(of: known) { usage() }
    }

    private func number(_ index: Int, default fallback: Int64, atLeast: Int64 = 0) -> Int64 {
        guard values.indices.contains(index) else { return fallback }
        guard let n = Int64(values[index]), (atLeast...10_000).contains(n) else { usage() }
        return n
    }

    // MARK: Hardware

    private func ports() {
        for p in PortInspector.ports() {
            print("● \(p.title)  \(p.connected ? "connected" : "idle")  \(p.linkText ?? "")")
            print("    protocols: \(list(p.active.map(PortInfo.transportName))) of \(list(p.supported.map(PortInfo.transportName)))")
            if let bits = p.thunderboltMaxBits { print("    Thunderbolt limit: \(Fmt.bits(bits))") }
            if let c = p.cable { print("    cable: \(c.speedText) \(c.watts.map { "\($0) W" } ?? "")") }
            if let w = p.activePower { print("    power: \(w.text) = \(w.wattsText)") }
            if !p.powerOptions.isEmpty { print("    charger: \(list(p.powerOptions.map(\.text)))") }
            for d in p.devices {
                let indent = String(repeating: "  ", count: d.depth)
                let facts = [d.linkBitsPerSecond.map(Fmt.bits), d.versionText, d.isStorage ? "[storage]" : nil].compactMap { $0 }
                print("    \(indent)└ \(([d.name] + facts).joined(separator: " "))")
            }
            show(Diagnosis.port(p))
        }
    }

    private func volumes() {
        let ports = PortInspector.ports(), volumes = VolumeInspector.all(), networks = NetworkInspector().links(volumes)
        let history = BenchmarkHistory()
        for v in volumes {
            let space = "\(Fmt.bytes(v.used)) of \(Fmt.bytes(v.total))"
            print("● \(v.name) [\(v.path)] \(v.kind.rawValue) \(v.fileSystemName), cluster \(v.blockSize), \(space)")
            print("    disk \(v.wholeDisk ?? "-") \(v.model ?? "-"), protocol \(v.protocolTitle), link \(v.link?.title ?? "-")")
            print("    port \(v.portTitle ?? "-")\(v.viaHub ? ", through a hub" : "")")
            if let rotational = v.rotational { print("    medium: " + (rotational ? "rotational" : "solid state")) }
            let health = v.ioHealth
            for (name, count) in [
                ("read errors", health.readErrors), ("write errors", health.writeErrors),
                ("read retries", health.readRetries), ("write retries", health.writeRetries),
            ] {
                if let count { print("    driver \(name): \(count)") }
            }
            if let smart = NVMeHealth.read(v) {
                print("    NVMe SMART critical warning mask: \(smart.warnings), endurance used: \(smart.used)%")
                if let temp = smart.celsius { print("    temperature: \(temp) °C") }
                if let spare = smart.spare { print("    available spare: \(spare)%") }
                if let errors = smart.mediaErrors { print("    media errors: \(errors)") }
                if let written = smart.written { print("    host writes: \(Fmt.bytes(written))") }
                if let count = smart.unsafeShutdowns { print("    unsafe shutdowns: \(count)") }
            }
            if let n = networks[v.id] {
                var facts = [n.title, n.bitsPerSecond.map(Fmt.bits), n.smbVersion]
                if case .wifi(let w) = n.medium {
                    facts += [w.band, w.channel.map { "channel \($0)" }, w.width.map { "\($0) MHz" }, w.signal.map { "signal \($0) dBm" }]
                }
                print("    network \(n.interface) to \(n.server), \(list(facts.compactMap { $0 }))")
            }
            show(Diagnosis.volume(v, port: ports.first { $0.key == v.portKey }, history: history.results))
        }
    }

    private func activity() {
        let sampler = ActivitySampler()
        _ = sampler.disks()
        _ = sampler.processes()
        for _ in 0..<5 {
            sleep(1)
            let disks = sampler.disks().filter { $0.value.total > 0 }.sorted { $0.key < $1.key }
            print(disks.map { "\($0.key) \(rates($0.value.read, $0.value.write))" }.joined(separator: " | "))
            for p in sampler.processes(limit: 4) { print("    \(p.name) \(rates(p.read, p.write))") }
        }
    }

    // MARK: Content

    private func info() {
        let paths = values.map(absolute)
        for p in paths where (try? FileManager.default.attributesOfItem(atPath: p)) == nil { fail("“\(p)” was not found.") }
        let job = FolderInfo(paths: paths)
        job.run()
        let s = job.summary
        print("\(Fmt.bytes(s.allocated)) on disk, \(Fmt.bytes(s.logical)) of content")
        print("\(s.files) files, \(s.folders) folders, \(s.denied) unreadable, \(seconds(s.seconds))")
        for share in KindShare.all(s.kinds) { print("  \(Fmt.bytes(share.bytes))\t\(share.kind.title)") }
        print("Largest items:")
        for c in s.largest { print("  \(Fmt.bytes(c.allocated))\t\(c.name)") }
    }

    private func scan() {
        guard let scanner = SpaceScanner(root: DataVolume.scanRoot(absolute(values[0]))) else { fail("The folder could not be opened.") }
        guard interruptible({ scanner.cancel() }, { scanner.scan() }) else { fail("The scan did not finish.") }
        @Sendable func show() {
            let p = scanner.progress
            print("\(Fmt.bytes(p.allocated))  \(p.files) files, \(p.directories) folders, \(p.denied) unreadable, \(seconds(p.seconds))")
        }
        show()
        for i in scanner.contents(scanner.root).prefix(12) { print("  \(Fmt.bytes(i.allocated))\t\(i.name)\(i.isDirectory ? "/" : "")") }
        guard options.contains("--watch") else { return }
        scanner.onChange = { show() }
        RunLoop.main.run()
    }

    // MARK: Speed

    private func bench() {
        guard let volume = VolumeInspector.volume(for: absolute(values[0])) else { fail("The volume was not found.") }
        let size = number(1, default: 1, atLeast: 1), sustained = number(2, default: 0)
        do {
            let benchmark = Benchmark(volume: volume, size: size << 30, sustainedBytes: sustained * 1_000_000_000) { _ in }
            // Ctrl-C would otherwise leave the test files on the disk.
            let r = try interruptible({ benchmark.cancel() }, benchmark.run)
            print("\(volume.name) · \(LinkInfo.displayName(r.linkName))")
            print("  sequential   \(rates(r.seqRead, r.seqWrite))")
            print(
                "  random 4K    read \(Int(r.randRead1)) (Q16: \(Int(r.randReadQ))), write \(Int(r.randWrite1)) (Q16: \(Int(r.randWriteQ))) IOPS"
            )
            let create = String(format: "%.3f", r.createOverhead * 1e3), open = String(format: "%.3f", r.openOverhead * 1e3)
            print("  small files  \(Int(r.smallFilesPerSecond)) files/s, create \(create) ms, open \(open) ms")
            guard !r.sustained.isEmpty else { return }
            print("  sustained    \(r.sustained.map { String(Int($0 / 1e6)) }.joined(separator: " ")) MB/s")
            if let c = r.cacheCliff {
                print("  slowdown     after \(Fmt.bytes(Int64(c.bytes))), \(Fmt.rate(c.before)) → \(Fmt.rate(c.after))")
            }
        } catch { fail(error.localizedDescription) }
    }

    private func finder() {
        let watcher = FinderWatcher(), volumes = VolumeInspector.all(), history = BenchmarkHistory()
        @Sendable func show(_ c: FinderCopy) {
            let source = c.sourceVolume(volumes), target = VolumeInspector.volume(for: c.destination, in: volumes)
            let estimate = Diagnosis.estimate(c, source: source, target: target, profile: history.profile)
            let rate = Fmt.rate(c.isActive ? c.rate : c.averageRate),
                left = c.remaining(estimate).map { ", \(Fmt.duration($0)) left" } ?? ""
            print("\(c.state.title): \(c.title), \(source?.name ?? "?") → \(c.destination)")
            print(
                "  \(Fmt.bytes(c.bytesDone)) of \(Fmt.bytes(c.bytesTotal)), \(c.itemsDone) of \(c.itemsTotal) items, \(rate)\(left)  \(c.currentFile)"
            )
            if !c.isActive, let estimate { print("  took \(seconds(c.elapsed)), expected \(seconds(estimate.seconds))") }
            self.show(Diagnosis.finder(c, estimate: estimate, source: source, target: target))
        }
        watcher.onChange = { [unowned watcher] in watcher.copies.forEach(show) }
        watcher.onFinish = show
        watcher.watch(volumes)
        print("Watching Finder")
        RunLoop.main.run()
    }

    private func copy() {
        if options.isSuperset(of: ["--overwrite", "--skip"]) { usage() }
        let paths = values.map(absolute)
        let plan = CopyPlanner.plan(
            sources: paths.dropLast(), destination: paths[paths.count - 1], volumes: VolumeInspector.all(),
            systemFiles: options.contains("--keep-system-files") ? .keep : .automatic)
        for w in plan.warnings { note("warning: \(w)") }
        if let v = plan.targetVolume, let f = Diagnosis.format(plan, target: BenchmarkHistory().profile(v)) { show([f]) }
        guard plan.isReady else { fail(plan.problems.isEmpty ? "There is nothing to copy." : plan.problems.joined(separator: "\n       ")) }
        print("\(plan.files.count) files, \(Fmt.bytes(plan.totalBytes)), \(plan.conflicts) with the same name")

        if plan.systemFilesLeftOut > 0 {
            print("note: \(plan.systemFilesLeftOut) system files such as .DS_Store are left out. --keep-system-files copies them")
        }

        let metadata = plan.splitMetadata
        if metadata.items > 0, !options.contains("--no-metadata-files") {
            print(
                "note: metadata of \(metadata.items) items needs about \(Fmt.bytes(metadata.bytes)) in ._ files, \(metadata.personal) with tags, comments or resource forks. --no-metadata-files leaves it out"
            )
        }

        let policy: ConflictPolicy = options.contains("--overwrite") ? .overwrite : options.contains("--skip") ? .skip : .smart
        let engine = CopyEngine(
            plan: plan, policy: policy, verify: options.contains("--verify"), metadataFiles: !options.contains("--no-metadata-files"))
        let s = interruptible({ engine.cancel() }, engine.run)
        let resumed = s.resumed > 0 ? ", \(Fmt.bytes(s.resumed)) kept from an interrupted copy" : ""
        print(
            "\(s.phase.title): \(Fmt.bytes(s.written)) written in \(seconds(s.copyElapsed)), average \(Fmt.rate(s.averageRate))\(resumed)")
        print(
            "  \(s.skipped) skipped, \(s.cloned) cloned, \(s.copiedOnServer) copied by the server, \(s.verified) verified, \(s.failures.count) failed, \(s.metadataWarnings) with incomplete metadata"
        )
        if let source = plan.sourceVolume, let target = plan.targetVolume {
            let history = BenchmarkHistory()
            let estimate = SpeedModel.estimate(
                plan.histogram, folders: plan.directories.count, from: history.profile(source), to: history.profile(target),
                sameDisk: plan.sameDisk)
            show(Diagnosis.transfer(.init(plan: plan, estimate: estimate, status: s)))
        }
        for f in s.failures { note("failed: \(f)") }
        if let f = s.fatal { fail(f) }
        exit(s.phase == .finished && s.failures.isEmpty ? 0 : 1)
    }

    // MARK: Verification

    /// Blocks until the end.
    private func run(_ verifier: Verifier) -> VerifyStatus { interruptible({ verifier.cancel() }, verifier.run) }

    private func note(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

    private func problems(_ s: VerifyStatus) {
        for p in s.problems { print("\(p.kind.rawValue): \(p.path)\(p.detail.map { " (\($0))" } ?? "")") }
        if s.problemCount > s.problems.count { print("and \(s.problemCount - s.problems.count) more") }
    }

    private func verify() {
        let paths = values.map(absolute)
        let job: Verifier.Job =
            options.contains("--checksums")
            ? .check(manifest: paths[0], folder: paths[1]) : .compare([.init(original: paths[0], copy: paths[1])])
        let s = run(Verifier(job))
        problems(s)
        if let f = s.fatal { fail(f) }
        let rate = s.elapsed > 0 ? Fmt.rate(Double(s.bytesDone) / s.elapsed) : "-"
        print("\(s.phase.title): \(s.filesDone) of \(s.filesTotal) files, \(Fmt.bytes(s.bytesDone)) in \(seconds(s.elapsed)), \(rate)")
        print(
            "  \(s.identical) identical, \(s.different) different, \(s.missing) missing, \(s.unreadable) unreadable, \(s.skipped) left out"
        )
        exit(s.phase == .finished && s.problemCount == 0 ? 0 : 1)
    }

    /// The list goes to the standard output and everything else to the standard error, so that the output can be saved as it is.
    private func checksums() {
        let verifier = Verifier(.digest(values.map(absolute)))
        let s = run(verifier)
        if let f = s.fatal { fail(f) }
        guard let list = verifier.manifest else { fail("Cancelled.") }
        print(list.text, terminator: "")
        for p in s.problems { note("\(p.kind.rawValue): \(p.path)\(p.detail.map { " (\($0))" } ?? "")") }
        note(
            "\(list.entries.count) files, \(Fmt.bytes(s.bytesDone)) in \(seconds(s.elapsed)), \(s.problemCount) unreadable, \(s.skipped) left out"
        )
        exit(s.problemCount == 0 ? 0 : 1)
    }

    // MARK: Output

    private func show(_ findings: [Finding]) { for f in findings { print("  - \(f.title): \(f.detail)") } }
    private func list(_ parts: [String]) -> String { parts.isEmpty ? "-" : Fmt.list(parts) }
    private func rates(_ read: Double, _ write: Double) -> String { "read \(Fmt.rate(read)), write \(Fmt.rate(write))" }
    private func absolute(_ path: String) -> String { URL(fileURLWithPath: path).path }
}

private func seconds(_ s: Double) -> String { String(format: "%.2f s", s) }
