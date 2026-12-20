import AppKit

/// A request that the Finder extension hands to the app.
///
/// The content is on a separate pasteboard and the URL only carries a one-time token. A web page can open the URL scheme too,
/// but it cannot write to that pasteboard and therefore cannot start a copy.
public struct CopyRequest: Codable, Equatable, Sendable {
    /// `delete` only opens the confirmation of the app. Nothing is deleted without it.
    public enum Action: String, Codable, Sendable { case copy, info, benchmark, verify, delete }
    public var action = Action.copy
    public var sources: [String]
    /// The app asks for the folder when this is nil.
    public var destination: String?

    /// Whether the sources of a verification are one list of checksums, which is checked against the files beside it.
    public var checksumList: String? {
        guard action == .verify, sources.count == 1, (sources[0] as NSString).pathExtension.lowercased() == ChecksumManifest.fileExtension
        else { return nil }
        return sources[0]
    }
    public init(_ action: Action = .copy, sources: [String], destination: String? = nil) {
        self.action = action; self.sources = sources; self.destination = destination
    }

    private struct Envelope: Codable { let token: String; let date: Date; let request: CopyRequest }
    private static let type = NSPasteboard.PasteboardType("com.gicek.diskeed.copy-request")
    public static let pasteboardName = "com.gicek.diskeed.handoff"
    /// Seconds for which a request can be taken. Starting the app takes a few of them.
    static let lifetime = 120.0

    /// Puts the request on the pasteboard and returns the URL that opens the app.
    public func post(to name: String = pasteboardName) -> URL? { post(to: name, date: Date()) }

    /// - Parameter date: When the request was made. Tests pass an earlier time.
    func post(to name: String, date: Date) -> URL? {
        let token = UUID().uuidString, pb = NSPasteboard(name: .init(name))
        guard let data = try? JSONEncoder().encode(Envelope(token: token, date: date, request: self)) else { return nil }
        pb.clearContents()
        guard pb.setData(data, forType: Self.type) else { return nil }
        return URL(string: "diskeed://run?token=\(token)")
    }

    /// Returns the request if the token matches and has not expired. A request can be taken only once.
    public static func take(_ url: URL, from name: String = pasteboardName) -> CopyRequest? {
        let pb = NSPasteboard(name: .init(name))
        guard url.scheme == "diskeed", url.host() == "run",
            let token = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "token" })?.value,
            let data = pb.data(forType: type), let e = try? JSONDecoder().decode(Envelope.self, from: data)
        else { return nil }
        let isCurrent = abs(e.date.timeIntervalSinceNow) < lifetime
        // A request that was never taken would otherwise leave its paths on the pasteboard.
        if !isCurrent { pb.clearContents() }
        guard isCurrent, e.token == token else { return nil }
        pb.clearContents()
        let r = e.request
        guard !r.sources.isEmpty, (r.sources + [r.destination].compactMap { $0 }).allSatisfy({ $0.hasPrefix("/") }) else { return nil }
        return r
    }
}
