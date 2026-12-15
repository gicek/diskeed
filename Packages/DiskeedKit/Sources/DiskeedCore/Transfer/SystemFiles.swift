import Foundation

/// Files that macOS creates for itself, such as `.DS_Store`. They mean nothing on another disk or to another system.
public enum SystemFiles {
    public enum Handling: Sendable {
        /// Left out unless the destination is a disk built into the Mac.
        case automatic
        case keep, leaveOut
    }

    /// `.DS_Store` and `.localized` appear in any folder. The others belong to the root of a volume and cannot be copied
    /// in a meaningful way: the Spotlight index, the event log, the Trash and the storage of versions.
    static let names: Set<String> = [
        ".DS_Store", ".localized", ".Spotlight-V100", ".fseventsd", ".Trashes", ".TemporaryItems", ".DocumentRevisions-V100", ".apdisk",
    ]

    /// Decided by the exact name. Names are compared as they are, since macOS always writes them this way.
    public static func contains(_ name: String) -> Bool { names.contains(name) }

    /// Without information about the destination, nothing is left out.
    public static func leavesOut(_ handling: Handling, destination: VolumeInfo?) -> Bool {
        switch handling {
        case .keep: false
        case .leaveOut: true
        case .automatic: destination.map { $0.kind != .internalDisk } ?? false
        }
    }
}
