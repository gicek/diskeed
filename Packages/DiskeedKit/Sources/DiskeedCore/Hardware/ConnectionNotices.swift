import Foundation

/// Decides which findings are worth a notification when a disk is connected.
///
/// Only findings that another cable or port would fix are told, and only for external disks. Each one is told once for as
/// long as it lasts: when the disk is removed or the finding goes away, it can be told again.
public enum ConnectionNotices {
    public struct Notice: Hashable, Sendable {
        /// Identifies the finding of a disk over a link, independent of the language.
        public let key: String
        /// The mount point, which leads to the page of the disk.
        public let volumeID: String
        public let volumeName: String
        public let title: String
        public let detail: String

        public init(key: String, volumeID: String, volumeName: String, title: String, detail: String) {
            self.key = key
            self.volumeID = volumeID
            self.volumeName = volumeName
            self.title = title
            self.detail = detail
        }
    }

    /// Everything that could be told about the connected disks now.
    static func current(_ volumes: [VolumeInfo], history: [BenchmarkResult]) -> [Notice] {
        volumes.filter { $0.kind == .external }.compactMap { v in
            guard let c = Diagnosis.connection(v, history: history) else { return nil }
            let key = [v.uuid ?? v.path, c.kind.rawValue, v.link?.name ?? ""].joined(separator: "|")
            // The title says what happened. The explanation of how it was noticed is on the page of the disk.
            let facts = c.kind == .downgradedToUSB2 ? Array(c.facts.dropFirst()) : c.facts
            return Notice(key: key, volumeID: v.id, volumeName: v.name, title: c.title, detail: Fmt.sentences([c.advice] + facts))
        }
    }

    /// - Parameters:
    ///   - known: The keys of the previous call, or nil for the first look after launch.
    ///   - told: The keys that the last run of the app saved. At the first look, a disk that is still connected in the same
    ///     way is not told again, but one that was connected while the app did not run is.
    /// - Returns: What to tell now, and the keys to save and to pass to the next call.
    public static func due(
        _ volumes: [VolumeInfo], history: [BenchmarkResult], known: Set<String>?, told: Set<String> = []
    ) -> (notices: [Notice], known: Set<String>) {
        let all = current(volumes, history: history)
        let before = known ?? told
        return (all.filter { !before.contains($0.key) }, Set(all.map(\.key)))
    }
}
