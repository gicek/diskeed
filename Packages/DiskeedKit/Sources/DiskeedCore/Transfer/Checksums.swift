import Foundation

/// A list of SHA-256 checksums in the format of `shasum -a 256`, which can also check it.
public struct ChecksumManifest: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        /// Relative to the folder that the list belongs to, with slashes.
        public var path: String
        /// 64 hexadecimal digits in lower case.
        public var digest: String

        public init(path: String, digest: String) {
            self.path = path
            self.digest = digest
        }
    }

    public struct Malformed: LocalizedError, Equatable {
        public let line: Int
        public var errorDescription: String? { localized("Line \(line) does not hold a SHA-256 checksum.") }
    }

    public static let fileExtension = "sha256"

    public var entries: [Entry]

    public init(_ entries: [Entry] = []) { self.entries = entries }

    /// One line per file. A name with a backslash or a line break is escaped and its line begins with a backslash, as in
    /// the GNU tools.
    public var text: String {
        entries.map { e in
            let name = e.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\n", with: "\\n")
                .replacingOccurrences(of: "\r", with: "\\r")
            return (name == e.path ? "" : "\\") + e.digest + "  " + name + "\n"
        }.joined()
    }

    /// Reads the lines of `shasum` and `sha256sum`, and those of `sha256` ("SHA256 (name) = digest"). Empty lines and
    /// comments are left out.
    public init(text: String) throws {
        var out: [Entry] = []
        // By bytes: a name may contain any other character that counts as a line break.
        for (index, raw) in text.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).enumerated() {
            var line = Substring(String(decoding: raw, as: UTF8.self))
            if line.hasSuffix("\r") { line.removeLast() }
            if index == 0, line.hasPrefix("\u{FEFF}") { line.removeFirst() }
            if line.allSatisfy(\.isWhitespace) || line.hasPrefix("#") { continue }
            guard let entry = Self.entry(line) else { throw Malformed(line: index + 1) }
            out.append(entry)
        }
        entries = out
    }

    private static func isDigest(_ s: Substring) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { $0 < 128 && Character(Unicode.Scalar($0)).isHexDigit }
    }

    private static func entry(_ line: Substring) -> Entry? {
        let bsd = "SHA256 ("
        if line.hasPrefix(bsd), let end = line.range(of: ") = ", options: .backwards) {
            let digest = line[end.upperBound...]
            guard isDigest(digest) else { return nil }
            return Entry(
                path: clean(String(line[line.index(line.startIndex, offsetBy: bsd.count)..<end.lowerBound])), digest: digest.lowercased())
        }
        let escaped = line.hasPrefix("\\")
        let rest = escaped ? line.dropFirst() : line
        let digest = rest.prefix(64), tail = rest.dropFirst(64)
        // Two spaces, or a space and an asterisk for binary mode.
        guard isDigest(digest), tail.count > 2, tail.first == " ", let mode = tail.dropFirst().first, mode == " " || mode == "*" else {
            return nil
        }
        let name = String(tail.dropFirst(2))
        return Entry(path: clean(escaped ? unescape(name) : name), digest: digest.lowercased())
    }

    private static func unescape(_ name: String) -> String {
        var out = "", pending = false
        for c in name {
            if pending {
                pending = false
                switch c {
                case "n": out.append("\n")
                case "r": out.append("\r")
                case "\\": out.append("\\")
                default: out.append("\\"); out.append(c)
                }
            } else if c == "\\" {
                pending = true
            } else {
                out.append(c)
            }
        }
        if pending { out.append("\\") }
        return out
    }

    private static func clean(_ path: String) -> String {
        var p = Substring(path)
        while p.hasPrefix("./") { p = p.dropFirst(2) }
        return String(p)
    }
}

/// The files of one transfer queue. Background writes can finish in a different order from the copies.
public struct ChecksumExports: Sendable {
    public struct Export: Identifiable, Sendable {
        public let id: URL
        public let source: URL
        public let destination: URL
        public fileprivate(set) var ready = false
    }

    private var entries: [Export] = []
    public init() {}
    public var available: [Export] { entries.filter(\.ready) }

    public mutating func begin(source: URL, destination: URL) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(
            "Diskeed-\(UUID().uuidString).\(ChecksumManifest.fileExtension)")
        entries.append(Export(id: url, source: source, destination: destination))
        return url
    }

    public mutating func finish(_ url: URL) -> Bool {
        guard let i = entries.firstIndex(where: { $0.id == url }) else { return false }
        entries[i].ready = true
        return true
    }

    public mutating func reset() -> [URL] {
        defer { entries.removeAll() }
        return entries.map(\.id)
    }
}
