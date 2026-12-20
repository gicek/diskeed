import Foundation

/// The part of the used space that one kind of content takes up.
public struct KindShare: Identifiable, Equatable, Sendable {
    public let kind: FolderSummary.Kind
    public let bytes: Int64
    public var id: Int { kind.rawValue }

    public init(kind: FolderSummary.Kind, bytes: Int64) {
        self.kind = kind
        self.bytes = bytes
    }

    /// Everything above zero, largest first. `kinds` is indexed by `FolderSummary.Kind`.
    public static func all(_ kinds: [Int64]) -> [KindShare] {
        FolderSummary.Kind.allCases.map { KindShare(kind: $0, bytes: kinds[$0.rawValue]) }
            .filter { $0.bytes > 0 }.sorted { $0.bytes > $1.bytes }
    }

    /// Adjusts counted content to the used space of the volume, so that the shares always add up to it.
    /// Space that was not counted is System on the startup disk and Other elsewhere.
    public static func all(_ kinds: [Int64], used: Int64, isStartup: Bool) -> [KindShare] {
        var kinds = kinds
        let counted = kinds.reduce(0, +)
        if counted > used {
            // Every APFS clone counts with its full size, so scale the numbers down.
            let factor = Double(used) / Double(counted)
            kinds = kinds.map { Int64(Double($0) * factor) }
        }
        let rest = used - kinds.reduce(0, +)
        kinds[(isStartup && counted <= used ? FolderSummary.Kind.system : .other).rawValue] += rest
        return all(kinds)
    }

    /// Merges shares below 1% into Other, since their segments would be too thin to see.
    public static func merged(_ shares: [KindShare], of total: Int64) -> [KindShare] {
        let limit = max(1, total / 100)
        let small = shares.filter { $0.bytes < limit && $0.kind != .other }.reduce(0) { $0 + $1.bytes }
        guard small > 0 else { return shares }
        let other = shares.first { $0.kind == .other }?.bytes ?? 0
        return (shares.filter { $0.bytes >= limit && $0.kind != .other } + [KindShare(kind: .other, bytes: small + other)])
            .sorted { $0.bytes > $1.bytes }
    }
}
