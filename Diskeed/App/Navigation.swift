import Foundation

enum AppSection: String, CaseIterable, Identifiable {
    case overview, transfer, space, benchmark, ports
    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: String(localized: "Overview")
        case .transfer: String(localized: "Transfer")
        case .space: String(localized: "Space")
        case .benchmark: String(localized: "Benchmark")
        case .ports: String(localized: "Ports")
        }
    }
    var symbol: String {
        switch self {
        case .overview: "waveform.path.ecg"
        case .transfer: "arrow.right.doc.on.clipboard"
        case .space: "square.grid.3x3.topleft.filled"
        case .benchmark: "gauge.with.dots.needle.67percent"
        case .ports: "cable.connector"
        }
    }
}

enum AppPage: Hashable {
    case section(AppSection), volume(String)

    init(stored: String) {
        if stored.hasPrefix("volume:") {
            self = .volume(String(stored.dropFirst(7)))
        } else {
            self = .section(AppSection(rawValue: stored) ?? .overview)
        }
    }
    var stored: String {
        switch self {
        case .section(let s): s.rawValue;
        case .volume(let v): "volume:" + v
        }
    }
}
