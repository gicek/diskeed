import Foundation
import os

/// JSON files in the data folder of the app.
public enum AppFiles {
    private static let log = Logger(subsystem: "com.gicek.diskeed", category: "files")

    public static let directory: URL = {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Diskeed", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    /// Returns nil if the file is missing or damaged. A damaged file is set aside, so that the next save does not destroy it.
    public static func load<T: Decodable>(_ type: T.Type, _ name: String, in folder: URL = directory) -> T? {
        let url = folder.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url) else { return nil }
        do { return try JSONDecoder().decode(type, from: data) } catch {
            log.error("\(name, privacy: .public) cannot be read: \(error)")
            let aside = url.appendingPathExtension("damaged")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: url, to: aside)
            return nil
        }
    }

    public static func save<T: Encodable>(_ value: T, _ name: String, in folder: URL = directory) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do { try encoder.encode(value).write(to: folder.appendingPathComponent(name), options: .atomic) } catch {
            log.error("\(name, privacy: .public) cannot be saved: \(error)")
        }
    }
}
