import Foundation

/// One module of the menu bar panel, as the user arranged it.
public struct PanelModule: Codable, Hashable, Identifiable, Sendable {
    /// Saved by name. A name that a later version no longer knows is left out when the layout is read.
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case throughput, disk, disks, apps, transfers, recentCopies, attention, connection, network, ports, content, benchmark, eject,
            shortcuts
    }
    /// Small modules take half the width of the panel, wide ones all of it.
    public enum Size: String, Codable, Sendable { case small, wide }
    /// What kind of volume a module shows.
    public enum Target: Sendable { case none, localDisk, networkVolume }

    public var id = UUID()
    public var kind: Kind
    public var size: Size
    /// `uuid` of the volume, or its path if it has none. Nil follows the first suitable volume.
    public var volume: String?
    /// The name of the volume when it was chosen, shown while the volume is not connected.
    public var volumeName: String?
    /// Rows of a list, for kinds that have `rowChoices`.
    public var rows: Int?

    public init(_ kind: Kind, _ size: Size? = nil, volume: String? = nil, volumeName: String? = nil, rows: Int? = nil) {
        self.kind = kind
        self.size = size.flatMap { kind.sizes.contains($0) ? $0 : nil } ?? kind.sizes[0]
        self.volume = kind.target == .none ? nil : volume
        self.volumeName = self.volume == nil ? nil : volumeName
        self.rows = kind.rowChoices.isEmpty ? nil : rows.flatMap { kind.rowChoices.contains($0) ? $0 : nil } ?? kind.rowChoices[1]
    }

    /// The rows of a list, within the choices of its kind.
    public var rowCount: Int { rows.flatMap { kind.rowChoices.contains($0) ? $0 : nil } ?? kind.rowChoices.dropFirst().first ?? 0 }

    /// The volume that the module shows, if it is connected.
    public func volume(in volumes: [VolumeInfo]) -> VolumeInfo? {
        let fits = volumes.filter(kind.accepts)
        guard let key = volume else { return fits.first { kind.target == .networkVolume || $0.kind == .external } }
        return fits.first { $0.uuid == key } ?? fits.first { $0.uuid == nil && $0.path == key }
    }
}

extension PanelModule.Kind {
    /// The first size is the one a new module gets.
    public var sizes: [PanelModule.Size] {
        switch self {
        case .disks, .apps, .transfers, .recentCopies, .content: [.wide]
        case .throughput, .disk, .attention, .connection, .network, .ports, .benchmark, .eject, .shortcuts: [.small, .wide]
        }
    }

    public var target: PanelModule.Target {
        switch self {
        case .disk, .connection, .content, .benchmark: .localDisk
        case .network: .networkVolume
        default: .none
        }
    }

    /// Kinds that show one volume can appear once per volume. The others show the same thing twice.
    public var isRepeatable: Bool { target != .none }

    /// The choices for the length of a list. The second one is the default.
    public var rowChoices: [Int] {
        switch self {
        case .apps: [3, 4, 6]
        default: []
        }
    }

    public func accepts(_ v: VolumeInfo) -> Bool {
        switch target {
        case .none: false
        case .networkVolume: v.kind == .network
        case .localDisk:
            switch self {
            // The connection is that of a physical disk.
            case .connection: v.kind == .internalDisk || v.kind == .external
            // A disk image holds no content of its own, and a benchmark of it measures another disk.
            case .content, .benchmark: v.kind == .internalDisk || v.kind == .external
            default: v.kind != .network
            }
        }
    }
}

extension VolumeInfo {
    /// How a panel module refers to the volume: by `uuid`, which survives a new mount point.
    public var panelKey: String { uuid ?? path }
}

/// The modules of the menu bar panel, in order.
public struct PanelLayout: Codable, Equatable, Sendable {
    public var modules: [PanelModule]

    public init(_ modules: [PanelModule]) { self.modules = modules }

    /// The panel as it was before it could be arranged.
    public static let standard = PanelLayout([.init(.transfers), .init(.disks), .init(.apps, rows: 4)])

    public enum Preset: String, CaseIterable, Sendable { case standard, externalDisks, networkStorage, minimal }

    public static func preset(_ p: Preset) -> PanelLayout {
        switch p {
        case .standard: standard
        case .externalDisks:
            PanelLayout([
                .init(.throughput, .small), .init(.attention, .small), .init(.transfers), .init(.disk, .small), .init(.connection, .small),
                .init(.recentCopies), .init(.eject, .wide),
            ])
        case .networkStorage:
            PanelLayout([.init(.network, .wide), .init(.transfers), .init(.recentCopies), .init(.disks)])
        case .minimal:
            PanelLayout([.init(.throughput, .small), .init(.attention, .small), .init(.disks)])
        }
    }

    /// The layout that was saved, or the standard one. Modules of unknown kinds are left out, so that a layout from a
    /// later version still opens.
    public static func decode(_ data: Data?) -> PanelLayout {
        guard let data, let list = try? JSONDecoder().decode([Lossy].self, from: data) else { return standard }
        return PanelLayout(list.compactMap(\.module).map { PanelModule.checked($0) })
    }

    public func encoded() -> Data { (try? JSONEncoder().encode(modules)) ?? Data() }

    private struct Lossy: Decodable {
        let module: PanelModule?
        init(from decoder: Decoder) throws { module = try? PanelModule(from: decoder) }
    }

    /// Small modules share a row with the next small module. A small module without a partner keeps its width and
    /// leaves the other half empty, so that it looks the same wherever it is.
    public var rows: [[PanelModule]] {
        var out: [[PanelModule]] = []
        for m in modules {
            if m.size == .small, let last = out.last, last.count == 1, last[0].size == .small {
                out[out.count - 1].append(m)
            } else {
                out.append([m])
            }
        }
        return out
    }

    /// Whether the panel can take another module of this kind.
    public func canAdd(_ kind: PanelModule.Kind) -> Bool { kind.isRepeatable || !modules.contains { $0.kind == kind } }

    /// Adds a module before the one with the given id, or at the end.
    @discardableResult
    public mutating func add(_ module: PanelModule, before id: UUID? = nil) -> Bool {
        guard canAdd(module.kind) else { return false }
        modules.insert(PanelModule.checked(module), at: id.flatMap { i in modules.firstIndex { $0.id == i } } ?? modules.endIndex)
        return true
    }

    /// Moves a module to the place of another one, or to the end.
    public mutating func move(_ id: UUID, before target: UUID?) {
        guard id != target, let from = modules.firstIndex(where: { $0.id == id }) else { return }
        let m = modules.remove(at: from)
        modules.insert(m, at: target.flatMap { t in modules.firstIndex { $0.id == t } } ?? modules.endIndex)
    }

    /// Moves a module one place up or down.
    public mutating func shift(_ id: UUID, by offset: Int) {
        guard let i = modules.firstIndex(where: { $0.id == id }) else { return }
        let to = min(max(0, i + offset), modules.count - 1)
        guard to != i else { return }
        modules.swapAt(i, to)
    }

    public mutating func remove(_ id: UUID) { modules.removeAll { $0.id == id } }

    /// Changes a module. Values that its kind does not allow are replaced.
    public mutating func update(_ id: UUID, _ change: (inout PanelModule) -> Void) {
        guard let i = modules.firstIndex(where: { $0.id == id }) else { return }
        var m = modules[i]
        change(&m)
        m.id = id
        modules[i] = PanelModule.checked(m)
    }
}

extension PanelModule {
    /// The same module, with values that its kind allows.
    static func checked(_ m: PanelModule) -> PanelModule {
        var c = PanelModule(m.kind, m.size, volume: m.volume, volumeName: m.volumeName, rows: m.rows)
        c.id = m.id
        return c
    }
}
