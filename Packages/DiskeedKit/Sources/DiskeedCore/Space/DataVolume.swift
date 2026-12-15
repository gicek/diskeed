import Foundation

/// The startup disk consists of a read-only system volume and a data volume, joined under "/". Files of the user exist only
/// on the data volume, so counting starts there. The user never sees that path.
public enum DataVolume {
    public static let path = "/System/Volumes/Data"

    /// Where to count the content of a path.
    public static func scanRoot(_ path: String) -> String { path == "/" ? self.path : path }

    /// Whether a path is on the volume mounted at `mountPoint`. The startup volume holds every path that no other volume holds,
    /// so the answer for it is always no: it is never ejected.
    public static func isInside(_ path: String, mountPoint: String) -> Bool {
        mountPoint != "/" && (path == mountPoint || path.hasPrefix(mountPoint + "/"))
    }

    /// The path as the user knows it.
    public static func display(_ path: String) -> String {
        guard path.hasPrefix(self.path) else { return path }
        let rest = String(path.dropFirst(self.path.count))
        return rest.isEmpty ? "/" : rest.hasPrefix("/") ? rest : path
    }
}
