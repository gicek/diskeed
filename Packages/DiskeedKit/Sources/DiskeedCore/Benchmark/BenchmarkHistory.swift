import Foundation

/// Saved benchmarks, oldest first.
public struct BenchmarkHistory: Sendable {
    private static let file = "benchmarks.json"
    private static let limit = 200
    private let folder: URL
    public private(set) var results: [BenchmarkResult]

    public init(folder: URL = AppFiles.directory) {
        self.folder = folder
        results = AppFiles.load([BenchmarkResult].self, Self.file, in: folder) ?? []
    }

    /// The latest result for the disk over its current link.
    public func latest(_ volume: VolumeInfo) -> BenchmarkResult? { results.last { $0.volumeKey == volume.profileKey } }

    /// Measured speeds, or typical ones for a disk that was not benchmarked.
    public func profile(_ volume: VolumeInfo) -> SpeedProfile { latest(volume)?.profile ?? .estimated(for: volume) }

    public mutating func add(_ result: BenchmarkResult) {
        results = (results + [result]).suffix(Self.limit)
        save()
    }

    public mutating func remove(_ id: UUID) {
        results.removeAll { $0.id == id }
        save()
    }

    private func save() { AppFiles.save(results, Self.file, in: folder) }
}
