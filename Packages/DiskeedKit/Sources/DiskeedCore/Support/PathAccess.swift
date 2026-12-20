import Foundation

/// A process-local reservation. Resolve paths before taking the lock so a slow disk cannot block unrelated work.
public final class PathAccess: Sendable {
    private struct Path: Sendable {
        let name: String
        let identity: FileIdentity?
        let ancestors: [FileIdentity]

        init(_ path: String) {
            name = trimmedPath((path as NSString).resolvingSymlinksInPath)
            identity = FileIdentity(path)
            var ids: [FileIdentity] = []
            var current = name
            while !current.isEmpty {
                if let id = FileIdentity(current) { ids.append(id) }
                let parent = (current as NSString).deletingLastPathComponent
                if parent == current { break }
                current = parent
            }
            ancestors = ids
        }

        func overlaps(_ other: Path) -> Bool {
            contains(other) || other.contains(self)
        }

        private func contains(_ other: Path) -> Bool {
            name == other.name || other.name.hasPrefix(name == "/" ? "/" : name + "/")
                || identity.map { other.ancestors.contains($0) } == true
        }
    }

    private struct Claim: Sendable {
        let paths: [Path]
        let deleting: Bool

        func conflicts(_ other: Claim) -> Bool {
            guard deleting || other.deleting else { return false }
            return paths.contains { a in other.paths.contains(where: a.overlaps) }
        }
    }

    /// Use the same containment rules for preflight checks and live reservations.
    static func overlaps(_ path: String, _ others: [String]) -> Bool {
        guard !others.isEmpty else { return false }
        let item = Path(path)
        return others.contains { item.overlaps(Path($0)) }
    }

    private static let claims = Locked<[UUID: Claim]>([:])
    private let id = UUID()
    private init() {}

    public static func acquire(_ paths: [String], deleting: Bool = false) throws -> PathAccess {
        let claim = Claim(paths: paths.map(Path.init), deleting: deleting)
        let access = PathAccess()
        let accepted = claims.withLock { active in
            guard !active.values.contains(where: claim.conflicts) else { return false }
            active[access.id] = claim
            return true
        }
        guard accepted else { throw POSIXFailure("The item could not be read", code: EBUSY) }
        return access
    }

    public func release() { Self.claims.withLock { $0[id] = nil } }
    deinit { release() }
}
