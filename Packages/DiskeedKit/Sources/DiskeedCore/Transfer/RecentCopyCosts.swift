import Foundation

/// Small-file latency on an unbenchmarked route. Only successful, comparable jobs contribute.
/// In memory only. A record identifies the two volumes and the size range, never the files.
public struct RecentCopyCosts {
    private struct Route: Equatable {
        let source, target: String
        let bucket: Int

        init?(_ plan: CopyPlan) {
            let h = plan.histogram
            guard let a = plan.sourceVolume, let b = plan.targetVolume, !plan.mixedSources, !plan.canClone,
                plan.datalessCount == 0, plan.conflicts == 0, h.totalCount >= 64,
                plan.directories.count <= h.totalCount / 8,
                let bucket = h.counts.prefix(SizeHistogram.firstLarge).firstIndex(of: h.totalCount)
            else { return nil }
            source = a.profileKey
            target = b.profileKey
            self.bucket = bucket
        }
    }

    private var samples: [(route: Route, cost: Double, date: Date)] = []
    public init() {}

    public mutating func record(_ plan: CopyPlan, status: TransferStatus, estimate: TransferEstimate, date: Date = Date()) {
        guard let route = Route(plan), !estimate.measured, status.phase == .finished, status.failures.isEmpty,
            status.metadataWarnings == 0, status.skipped == 0, status.cloned == 0, status.copiedOnServer == 0,
            status.copyElapsed >= 1, status.written == plan.totalBytes, status.filesDone == plan.histogram.totalCount
        else { return }
        let dataTime = Double(status.written) / (estimate.pooled ?? estimate.bandwidth)
        let cost = (status.copyElapsed - dataTime - (estimate.folderSeconds ?? 0)) / Double(status.filesDone)
        guard cost.isFinite, cost > 0 else { return }
        samples.append((route, cost, date))
        if samples.count > 32 { samples.removeFirst() }
    }

    public func perFile(_ plan: CopyPlan, date: Date = Date()) -> Double? {
        guard let route = Route(plan) else { return nil }
        let costs = samples.filter { $0.route == route && (0...3600).contains(date.timeIntervalSince($0.date)) }
            .suffix(5).map(\.cost).sorted()
        guard costs.count >= 2 else { return nil }
        let median = (costs[(costs.count - 1) / 2] + costs[costs.count / 2]) / 2
        let consistent = costs.filter { (0.67...1.5).contains($0 / median) }
        return consistent.count > costs.count / 2 ? median : nil
    }
}
