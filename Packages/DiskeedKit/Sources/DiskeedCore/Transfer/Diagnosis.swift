import Foundation

public struct Finding: Identifiable, Codable, Hashable, Sendable {
    public enum Level: Int, Codable, Sendable { case good, info, warning, critical }

    /// What a diagnosis found, independent of the language of its text.
    public enum Kind: String, Codable, Sendable {
        case downgradedToUSB2, oldProtocol, hub, cableLimit, largeClusters, readOnly, lowSpace, fasterElsewhere
        case liquid, accessoryBlocked, overcurrent
        case cloned, copiedOnServer, speedNormal, speedLow, speedVeryLow, smallFiles, smallFilesNormal, finderSlow
        case sourceLimits, destinationLimits, sameDisk, cacheFull, sourceBusy, destinationBusy, hot, nearLinkLimit
        case slowerThanBefore, linkLimits, linkHeadroom, resumed, formatCost
    }

    public var id: String { title }
    public let level: Level
    public let title: String
    public let detail: String
    /// Missing in older records and in messages that are not a diagnosis.
    public let kind: Kind?

    public init(_ level: Level, _ title: String, _ detail: String, kind: Kind? = nil) {
        self.level = level
        self.title = title
        self.detail = detail
        self.kind = kind
    }
}

/// Explains the speed of disks and copies. Every finding shows the numbers behind it.
public enum Diagnosis {
    /// The average file size that separates small from large files.
    static let smallFile = SizeHistogram.limits[SizeHistogram.firstLarge - 1]

    /// Whether the files of a phase are small on average. Slow phases with less than `atLeast` files per second say too little.
    static func isSmallFilePhase(rate: Double, filesPerSecond: Double, atLeast: Double = 2) -> Bool {
        filesPerSecond >= atLeast && rate < filesPerSecond * Double(smallFile)
    }

    // MARK: Ports and volumes

    /// The part of the way from the port to the disk that sets the limit.
    public enum LinkLimit: Sendable { case cable, link }

    /// The cable sets the limit if it is rated for no more than the link runs at. Nil without a link.
    public static func linkLimit(_ v: VolumeInfo, port: PortInfo?) -> LinkLimit? {
        guard let link = v.link?.bitsPerSecond else { return nil }
        if let cable = port?.cable?.bitsPerSecond, cable <= link { return .cable }
        return .link
    }

    /// The fastest benchmark of the same disk over another link. Only a disk with a volume UUID can be recognized.
    static func fastestElsewhere(_ v: VolumeInfo, _ history: [BenchmarkResult]) -> BenchmarkResult? {
        guard v.kind != .network, let uuid = v.uuid else { return nil }
        return history.filter { $0.volumeKey.hasPrefix(uuid + "|") && $0.volumeKey != v.profileKey && $0.seqRead > 0 }
            .max { $0.seqRead < $1.seqRead }
    }

    /// What the disk reached before, as a sentence with the numbers.
    private static func reached(_ past: BenchmarkResult) -> String {
        let link = LinkInfo.displayName(past.linkName), rate = Fmt.rate(past.seqRead), date = Fmt.timestamp(past.date)
        if let port = past.portKey.flatMap(PortInfo.title(key:)) {
            return localized("At \(port), over \(link), this disk read \(rate) on \(date).")
        }
        return localized("Over \(link), this disk read \(rate) on \(date).")
    }

    /// The speed over the current link: the latest benchmark, or else the typical value of the link.
    private static func current(_ v: VolumeInfo, _ link: LinkInfo, _ history: [BenchmarkResult]) -> (rate: Double, text: String) {
        if let now = history.last(where: { $0.volumeKey == v.profileKey && $0.seqRead > 0 }) {
            return (now.seqRead, localized("Over \(link.title), it reads \(Fmt.rate(now.seqRead)) now."))
        }
        return (link.practical, localized("\(link.title) typically allows about \(Fmt.rate(link.practical))."))
    }

    /// A finding that another cable or port would fix, in parts: a notification begins with the advice, because only its
    /// first lines are on screen.
    struct ConnectionFinding {
        let kind: Finding.Kind
        let level: Finding.Level
        let title: String
        /// What is known, with the numbers.
        let facts: [String]
        let advice: String

        var finding: Finding { Finding(level, title, Fmt.sentences(facts + [advice]), kind: kind) }
    }

    static func connection(_ v: VolumeInfo, history: [BenchmarkResult]) -> ConnectionFinding? {
        let past = fastestElsewhere(v, history)
        if let usb = v.usb, usb.mayBeDowngraded {
            var facts = [localized("The disk reports support for a faster USB version but runs at 480 Mbps.")]
            if let link = v.link, let past, past.seqRead > link.ceiling {
                let now = current(v, link, history)
                facts += [reached(past), now.text, localized("That was about \(Fmt.factor(past.seqRead / now.rate)) times as fast.")]
            } else if let fast = LinkInfo.usb(5e9), let now = history.last(where: { $0.volumeKey == v.profileKey && $0.seqRead > 0 }) {
                // Measured over this link, so the comparison starts from what the disk does now.
                facts += [
                    localized("In the benchmark, it reads \(Fmt.rate(now.seqRead)) this way."),
                    localized(
                        "USB 3 typically allows about \(Fmt.rate(fast.practical)) or more, which is at least \(Fmt.factor(fast.practical / now.seqRead)) times as fast."
                    ),
                ]
            } else if let slow = LinkInfo.usb(480e6), let fast = LinkInfo.usb(5e9) {
                facts.append(
                    localized(
                        "USB 2.0 typically allows about \(Fmt.rate(slow.practical)), and USB 3 about \(Fmt.rate(fast.practical)) or more, which is at least \(Fmt.factor(fast.practical / slow.practical)) times as fast."
                    ))
            }
            return ConnectionFinding(
                kind: .downgradedToUSB2, level: .critical, title: localized("The disk dropped to USB 2.0"), facts: facts,
                advice: localized("Try another cable that supports USB 3, or another port."))
        }
        // Only if the current link cannot carry that speed. Otherwise the disk itself may have become slower.
        guard let link = v.link, let past, past.seqRead > link.ceiling else { return nil }
        let now = current(v, link, history)
        guard past.seqRead >= now.rate * 1.5 else { return nil }
        return ConnectionFinding(
            kind: .fasterElsewhere, level: .warning, title: localized("Faster over another connection"),
            facts: [reached(past), now.text, localized("That was about \(Fmt.factor(past.seqRead / now.rate)) times as fast.")],
            advice: localized("Use the port and the cable of that time again."))
    }

    /// The latest benchmark against the best earlier one over the same link. A drop of 30% is more than benchmarks vary.
    static func slowdown(_ v: VolumeInfo, _ history: [BenchmarkResult]) -> Finding? {
        let mine = history.filter { $0.volumeKey == v.profileKey && $0.seqRead > 0 && $0.seqWrite > 0 }
        guard mine.count >= 2, let now = mine.last else { return nil }
        let earlier = mine.dropLast()
        var facts: [String] = []
        if let best = earlier.max(by: { $0.seqRead < $1.seqRead }), now.seqRead < best.seqRead * 0.7 {
            facts.append(
                localized(
                    "Over the same connection, this disk read \(Fmt.rate(best.seqRead)) on \(Fmt.timestamp(best.date)) and reads \(Fmt.rate(now.seqRead)) now, \(Fmt.percent(1 - now.seqRead / best.seqRead)) less."
                ))
        }
        if let best = earlier.max(by: { $0.seqWrite < $1.seqWrite }), now.seqWrite < best.seqWrite * 0.7 {
            facts.append(
                localized(
                    "It wrote \(Fmt.rate(best.seqWrite)) on \(Fmt.timestamp(best.date)) and writes \(Fmt.rate(now.seqWrite)) now, \(Fmt.percent(1 - now.seqWrite / best.seqWrite)) less."
                ))
        }
        guard !facts.isEmpty else { return nil }
        let advice =
            v.isNearlyFull
            ? localized("The disk is nearly full, which slows many SSDs down. Free up space and benchmark again.")
            : localized(
                "Benchmark again while nothing else uses the disk. If the result stays, the disk may be too warm or worn, or its fast cache was full."
            )
        return Finding(.warning, localized("Slower than in an earlier benchmark"), Fmt.sentences(facts + [advice]), kind: .slowerThanBefore)
    }

    /// Whether the link or the disk sets the speed, from the latest benchmark over this link. Without one, nothing is said.
    static func headroom(_ v: VolumeInfo, _ history: [BenchmarkResult]) -> Finding? {
        guard v.kind != .network, let link = v.link, let now = history.last(where: { $0.volumeKey == v.profileKey }) else { return nil }
        let top = max(now.seqRead, now.seqWrite)
        guard top > 0, link.practical > 0 else { return nil }
        let numbers = localized(
            "In the benchmark, this disk reaches \(Fmt.rate(top)), and \(link.title) allows about \(Fmt.rate(link.practical)).")
        if top >= link.practical * 0.85 {
            return Finding(
                .info, localized("The connection sets the limit"),
                Fmt.sentences([
                    numbers, localized("Over a faster port or cable it could be faster, if the disk and its enclosure support that."),
                ]), kind: .linkLimits)
        }
        if top <= link.practical * 0.6 {
            return Finding(
                .good, localized("The connection is not the limit"),
                Fmt.sentences([numbers, localized("A faster cable or port would not make this disk faster.")]), kind: .linkHeadroom)
        }
        return nil
    }

    /// - Parameter history: Saved benchmarks. They tell what the disk reached before, over this link and over others.
    public static func volume(_ v: VolumeInfo, port: PortInfo?, history: [BenchmarkResult] = []) -> [Finding] {
        var out: [Finding] = []
        let limited = connection(v, history: history)
        if let limited { out.append(limited.finding) }
        if let f = slowdown(v, history) { out.append(f) }
        // A connection that is known to be slower than it could be needs no second verdict.
        if limited == nil, let f = headroom(v, history) { out.append(f) }
        if v.protocolName == "BOT", (v.link?.bitsPerSecond ?? 0) >= 5e9 {
            out.append(
                Finding(
                    .info, localized("Uses the older BOT protocol"),
                    localized(
                        "BOT handles one request at a time, so small files are slower than with UASP. This usually depends on the enclosure. One with UASP support is faster."
                    ), kind: .oldProtocol))
        }
        if v.viaHub {
            out.append(
                Finding(
                    .info, localized("Connected through a hub"),
                    localized(
                        "The disk shares the bandwidth with other devices on the hub. Connect it directly to the Mac for the best speed."),
                    kind: .hub))
        }
        // A USB 2.0 cable is covered by the finding about USB 2.0 above.
        if linkLimit(v, port: port) == .cable, let cable = port?.cable?.bitsPerSecond, cable >= 5e9 {
            out.append(
                Finding(
                    .info, localized("The cable may set the limit"),
                    localized("The cable is rated for up to \(Fmt.bits(cable)). If the disk supports more, another cable may be faster."),
                    kind: .cableLimit))
        }
        if v.kind != .network, v.blockSize >= 65536 {
            out.append(
                Finding(
                    .info, localized("Clusters of \(v.blockSize / 1024) KB"),
                    localized("Every file takes up at least one cluster, so many small files waste a lot of space."), kind: .largeClusters))
        }
        if v.readOnly {
            out.append(
                Finding(
                    .warning, localized("Read only"),
                    v.fileSystem == FileSystem.ntfs
                        ? localized("macOS can read NTFS but cannot write to it.") : localized("This volume cannot be written to."),
                    kind: .readOnly))
        }
        if v.isNearlyFull {
            out.append(
                Finding(
                    .warning, localized("Less than 10% of the space is available"),
                    v.kind == .network
                        ? localized("\(Fmt.bytes(v.available)) of \(Fmt.bytes(v.total)) are left.")
                        : localized(
                            "\(Fmt.bytes(v.available)) of \(Fmt.bytes(v.total)) are left. Writing to an SSD usually gets slower when it is nearly full."
                        ),
                    kind: .lowSpace))
        }
        return out
    }

    public static func port(_ p: PortInfo) -> [Finding] {
        var out: [Finding] = []
        if p.liquidDetected {
            out.append(
                Finding(
                    .critical, localized("Liquid detected"),
                    localized("Unplug the cable now and wait until the port is dry before using it again."), kind: .liquid))
        }
        if !p.restricted.isEmpty {
            let transports = Fmt.list(p.restricted.map(PortInfo.transportName))
            out.append(
                Finding(
                    .warning, localized("An accessory is waiting for your permission"),
                    localized(
                        "macOS has not allowed the accessory to use \(transports) yet. Plug it in again and choose Allow, or check the accessory option under Privacy & Security in System Settings."
                    ), kind: .accessoryBlocked))
        }
        if p.overcurrentCount > 0 {
            out.append(
                Finding(
                    .warning, localized("Overcurrent protection was triggered"),
                    localized("\(p.overcurrentCount) times since startup. Check the cable and the device."), kind: .overcurrent))
        }
        return out
    }

    // MARK: Transfers

    public struct Context: Sendable {
        public var plan: CopyPlan
        public var estimate: TransferEstimate
        public var status: TransferStatus
        /// Total throughput of the disks involved, including other programs.
        public var sourceDisk: DiskRate?
        public var targetDisk: DiskRate?
        public var throttled: Bool

        public init(
            plan: CopyPlan, estimate: TransferEstimate, status: TransferStatus, sourceDisk: DiskRate? = nil,
            targetDisk: DiskRate? = nil, throttled: Bool = false
        ) {
            self.plan = plan
            self.estimate = estimate
            self.status = status
            self.sourceDisk = sourceDisk
            self.targetDisk = targetDisk
            self.throttled = throttled
        }
    }

    /// A reasonable speed at this moment, which depends on the size of the files being copied.
    public static func expectedNow(_ c: Context) -> Double {
        guard c.status.phase == .copying else { return c.estimate.expectedRate }
        guard c.status.currentSize < CopyEngine.pooledLimit else { return c.estimate.rate(forFileSize: c.status.currentSize) }
        // Several files are copied at once, so the average size of the last seconds stands for the current ones.
        let near = c.status.samples.suffix(6)
        let files = near.reduce(0) { $0 + $1.filesPerSecond }, bytes = near.reduce(0) { $0 + $1.rate }
        guard files > 0, bytes > 0 else { return c.estimate.expectedRate }
        return c.estimate.rate(forFileSize: max(1, Int64(bytes / files)))
    }

    /// What the format of an external disk costs for the files of a plan, compared with APFS: the space that large
    /// clusters and ._ files take up, and the time to create the files. Said only if it matters for these files.
    ///
    /// - Parameter target: The speeds of the destination, measured or typical.
    public static func format(_ p: CopyPlan, target: SpeedProfile) -> Finding? {
        guard let v = p.targetVolume, v.kind == .external, v.isFAT, !v.readOnly else { return nil }
        let count = p.histogram.totalCount
        guard count > 0 else { return nil }
        // On APFS, a file wastes half a block of 4 KB on average.
        let space = p.allocatedBytes - p.totalBytes + p.splitMetadata.bytes - Int64(count) * 2048
        let time = Double(count) * (target.createOverhead - SpeedProfile.externalAPFSCreate)
        let spaceMatters = space >= 100_000_000 && Double(space) >= Double(p.totalBytes) * 0.05, timeMatters = time >= 30
        guard spaceMatters || timeMatters else { return nil }
        var text: [String] = []
        if spaceMatters {
            text.append(
                localized(
                    "With clusters of \(Fmt.blockSize(v.blockSize)), these \(count) files take up about \(Fmt.bytes(space)) more than on APFS."
                ))
        }
        if timeMatters {
            text.append(
                target.measured
                    ? localized("Creating them takes about \(Fmt.duration(time)) longer than on APFS.")
                    : localized("Creating them probably takes about \(Fmt.duration(time)) longer than on APFS, going by typical values."))
        }
        text.append(
            localized(
                "APFS avoids this on a disk that is only used with Macs. Changing the format erases the disk, and Windows cannot read APFS."
            ))
        return Finding(.info, localized("\(v.fileSystemName) costs space or time with these files"), Fmt.sentences(text), kind: .formatCost)
    }

    public static func transfer(_ c: Context) -> [Finding] {
        let s = c.status, done = !s.isActive
        if s.cloned > 0, s.written == 0 {
            return [
                Finding(
                    .good, localized("Cloned with APFS"),
                    localized("The source and the destination are on the same volume, so the copy is instant and takes up no extra space."),
                    kind: .cloned)
            ]
        }
        // The benchmark measures the way through this Mac, so it says nothing about the speed of the server.
        if done, s.copiedOnServer > 0, s.copiedOnServer == s.filesDone - s.skipped - s.failures.count {
            return [
                Finding(
                    .good, localized("Copied by the server"),
                    localized(
                        "The source and the destination are on the same network volume, so the data did not pass through this Mac. Average: \(Fmt.rate(s.averageRate))."
                    ), kind: .copiedOnServer)
            ]
        }
        var out: [Finding] = []
        if s.resumed > 0 {
            out.append(
                Finding(
                    .good, localized("Continued an interrupted copy"),
                    localized(
                        "\(Fmt.bytes(s.resumed)) of a large file were already at the destination and were not written again. Every retained block was compared with the source first."
                    ), kind: .resumed))
        }
        guard s.written > 0, s.copyElapsed >= 1 else { return out }

        let actual = done ? s.averageRate : s.rate, expected = done ? c.estimate.expectedRate : expectedNow(c)
        if expected > 0, actual > 0, s.phase == .copying || done, s.skipped == 0 || !done {
            let text =
                done
                ? localized("Average: \(Fmt.rate(actual)). Reasonable: about \(Fmt.rate(expected)).")
                : localized("Now: \(Fmt.rate(actual)). Reasonable: about \(Fmt.rate(expected)).")
            out.append(speed(actual / expected, [text, basis(c.estimate)]))
        }

        let time = s.bucketSeconds.reduce(0, +)
        let share = done && time > 0 ? s.bucketSeconds[..<SizeHistogram.firstLarge].reduce(0, +) / time : c.estimate.smallFileShare
        if share > 0.4, let f = smallFiles(c.plan.histogram, total: c.plan.totalBytes, share: share, done: done, estimate: c.estimate) {
            out.append(f)
        }

        // Small files mostly cost time for creating and closing them. Without enough reading and writing, this says nothing.
        if s.readSeconds + s.writeSeconds > max(1, s.copyElapsed * 0.5), !c.plan.sameDisk {
            let detail = localized("Reading took \(Fmt.duration(s.readSeconds)) in total, writing \(Fmt.duration(s.writeSeconds)).")
            if s.writeSeconds > s.readSeconds * 1.5 {
                out.append(Finding(.info, localized("The destination sets the speed"), detail, kind: .destinationLimits))
            } else if s.readSeconds > s.writeSeconds * 1.5 {
                out.append(Finding(.info, localized("The source sets the speed"), detail, kind: .sourceLimits))
            }
        }
        if c.plan.sameDisk { out.append(sameDisk) }
        if let f = cacheFull(s.samples) { out.append(f) }

        if s.phase == .copying, !s.paused, s.rate > 0, !c.plan.sameDisk {
            if let f = busy(c.targetDisk?.write, s.rate, localized("Other programs are using the destination"), .destinationBusy) {
                out.append(f)
            }
            if let f = busy(c.sourceDisk?.read, s.rate, localized("Other programs are using the source"), .sourceBusy) { out.append(f) }
        }
        if c.throttled, !done { out.append(hot) }
        return out
    }

    // MARK: Finder copies

    /// A reasonable duration for a Finder copy. Only the destination counts when the source is unknown.
    public static func estimate(
        _ c: FinderCopy, source: VolumeInfo?, target: VolumeInfo?, profile: (VolumeInfo) -> SpeedProfile
    ) -> TransferEstimate? {
        guard let target, c.itemsTotal > 0 else { return nil }
        let to = profile(target)
        let from =
            source.map(profile)
            ?? SpeedProfile(read: .infinity, write: .infinity, createOverhead: 0, openOverhead: 0, measured: to.measured)
        return SpeedModel.estimate(c.histogram, from: from, to: to, sameDisk: source?.sharesDisk(with: target) ?? false)
    }

    public static func finder(
        _ c: FinderCopy, estimate: TransferEstimate?, source: VolumeInfo?, target: VolumeInfo?, throttled: Bool = false
    ) -> [Finding] {
        guard let e = estimate, c.elapsed >= 2, c.bytesDone > c.bytesBefore, c.state != .stopped else { return [] }
        var out: [Finding] = []
        let done = !c.isActive, phases = c.phases
        let nowSmall = isSmallFilePhase(rate: c.rate, filesPerSecond: c.itemsPerSecond)
        let small = done ? phases.largeBytes < 50e6 : nowSmall
        let actual = !done ? c.rate : small ? c.averageRate : phases.largeBytes / max(0.5, phases.largeSeconds)

        // Large files show the speed of the disk and its link. Small files mostly show how fast Finder works. Judge them separately.
        if !small, actual > 0 {
            let size = c.itemsPerSecond >= 2 && !done ? Int64(c.rate / c.itemsPerSecond) : max(c.averageSize, 16 << 20)
            let expected = e.rate(forFileSize: max(1, size)), ratio = actual / expected
            let text =
                done
                ? localized("Average of large files: \(Fmt.rate(actual)). Reasonable for this disk: about \(Fmt.rate(expected)).")
                : localized("Now: \(Fmt.rate(actual)). Reasonable for this disk: about \(Fmt.rate(expected)).")
            let advice =
                source?.kind == .network || target?.kind == .network
                ? localized("Check the network connection, and whether other devices are using the server.")
                : localized("Check the cable and the port, and whether other programs are using the disk.")
            out.append(speed(ratio, [text, basis(e)] + (ratio < 0.4 ? [advice] : [])))
        }
        if phases.smallItems >= 100, phases.smallSeconds > 2, small || done {
            let perFile = phases.smallSeconds / phases.smallItems
            let fair = phases.smallBytes / phases.smallItems / e.bandwidth + e.perFile
            let text = localized(
                "Finder handles about \(Fmt.count(Int(1 / perFile))) small files per second. This disk can do about \(Fmt.count(Int(1 / fair)))."
            )
            if perFile > fair * 1.5 {
                let advice = localized("This does not have to be the fault of the disk. A new transfer in Diskeed is usually faster.")
                let gain = localized(
                    "For these \(Int(phases.smallItems)) files, that is about \(Fmt.duration(fair * phases.smallItems)) instead of \(Fmt.duration(phases.smallSeconds))."
                )
                out.append(
                    Finding(
                        .info, localized("Finder is slow with small files"), Fmt.sentences([text, basis(e), gain, advice]),
                        kind: .finderSlow))
            } else {
                out.append(
                    Finding(
                        .good, localized("Small files are copied at normal speed"), Fmt.sentences([text, basis(e)]), kind: .smallFilesNormal
                    ))
            }
        }
        let share = done ? phases.smallSeconds / c.elapsed : e.smallFileShare
        if share > 0.3, let f = smallFiles(c.histogram, total: c.bytesTotal, share: share, done: done) { out.append(f) }

        if !small, let link = LinkInfo.slowest(source, target), actual / link.ceiling >= 0.7 {
            out.append(
                Finding(
                    .good, localized("Close to the limit of the link"),
                    localized(
                        "The copy reaches \(Fmt.percent(min(1, actual / link.ceiling))) of the theoretical limit of \(link.title). Only a faster link or disk would be quicker."
                    ), kind: .nearLinkLimit))
        }
        if let source, let target, source.sharesDisk(with: target) { out.append(sameDisk) }
        if let f = cacheFull(c.samples) { out.append(f) }
        if !done, throttled { out.append(hot) }
        return out
    }

    // MARK: Shared findings

    /// At least 70% of the expected speed is normal, and below 40% it is clearly low.
    private static func speed(_ ratio: Double, _ text: [String]) -> Finding {
        let detail = Fmt.sentences(text)
        if ratio >= 0.7 { return Finding(.good, localized("The speed is normal"), detail, kind: .speedNormal) }
        if ratio >= 0.4 { return Finding(.info, localized("Slightly slower than expected"), detail, kind: .speedLow) }
        return Finding(.warning, localized("Much slower than expected"), detail, kind: .speedVeryLow)
    }

    private static func basis(_ e: TransferEstimate) -> String {
        if e.calibrated == true { return localized("Estimated from recent transfers of similar files between these disks.") }
        return e.measured
            ? localized("Based on the benchmark.")
            : localized("Estimated from typical values. A benchmark makes this more precise.")
    }

    /// How long the copy would take if the files were one archive, when that saves at least a third and five seconds.
    /// Packing takes time as well, which depends on the source and is not part of this.
    static func archiveSeconds(_ e: TransferEstimate) -> Double? {
        guard e.bandwidth > 0, e.bandwidth.isFinite else { return nil }
        let packed = Double(e.totalBytes) / e.bandwidth + e.perFile
        return e.seconds >= packed * 1.5 && e.seconds - packed >= 5 ? packed : nil
    }

    /// - Parameter estimate: The expected time of the copy in Diskeed. Without it, the advice has no numbers.
    private static func smallFiles(
        _ h: SizeHistogram, total: Int64, share: Double, done: Bool, estimate: TransferEstimate? = nil
    ) -> Finding? {
        let count = h.counts[0] + h.counts[1], bytes = h.bytes[0] + h.bytes[1]
        guard count > 100, total > 0 else { return nil }
        let data = Fmt.share(Double(bytes) / Double(total)), time = Fmt.share(share)
        let advice =
            estimate.flatMap { e in
                archiveSeconds(e).map {
                    localized(
                        "As one archive, the copy itself would take about \(Fmt.duration(max($0, 1))) instead of about \(Fmt.duration(e.seconds))."
                    )
                }
            } ?? localized("Packing them into one archive first is much faster.")
        return Finding(
            .info, localized("Small files slow down the copy"),
            Fmt.sentences([
                done
                    ? localized("\(count) files below 1 MB hold \(data) of the data but took \(time) of the time.")
                    : localized("\(count) files below 1 MB hold \(data) of the data but will probably take \(time) of the time."),
                advice,
            ]), kind: .smallFiles)
    }

    private static func cacheFull(_ samples: [TransferSample]) -> Finding? {
        guard let cliff = CacheCliff(largeFiles(samples)), cliff.bytes > 2e9 else { return nil }
        return Finding(
            .warning, localized("The write cache is probably full"),
            localized(
                "After about \(Fmt.bytes(Int64(cliff.bytes))), the speed dropped from \(Fmt.rate(cliff.before)) to \(Fmt.rate(cliff.after)). Most SSDs slow down once their fast cache is full, and recover after some idle time."
            ), kind: .cacheFull)
    }

    /// `rate` is the total throughput of the disk, `own` the part of this copy.
    private static func busy(_ rate: Double?, _ own: Double, _ title: String, _ kind: Finding.Kind) -> Finding? {
        guard let rate, rate > own * 1.5, rate - own > 50e6 else { return nil }
        return Finding(
            .warning, title,
            localized("They add about \(Fmt.rate(rate - own)). The overview shows which app it is."), kind: kind)
    }

    private static var sameDisk: Finding {
        Finding(
            .info, localized("Source and destination are on the same disk"),
            localized("Reading and writing share the bandwidth, so the speed is about half of either one alone."), kind: .sameDisk)
    }

    private static var hot: Finding {
        Finding(
            .warning, localized("The Mac is hot"),
            localized("macOS is reducing its performance, which may slow down the copy."), kind: .hot)
    }

    /// The speed and duration of samples with large files only. Small files are slow by nature, which is not a drop in speed.
    static func largeFiles(_ samples: [TransferSample]) -> [(rate: Double, seconds: Double)] {
        zip(samples, [0] + samples.map(\.time)).compactMap { sample, last in
            // Here, a single small file is enough to leave a sample out.
            guard sample.rate > 0, !isSmallFilePhase(rate: sample.rate, filesPerSecond: sample.filesPerSecond, atLeast: 0) else {
                return nil
            }
            return (sample.rate, max(0, sample.time - last))
        }
    }
}
