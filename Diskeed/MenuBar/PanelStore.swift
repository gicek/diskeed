import DiskeedCore
import Observation
import SwiftUI

/// The arrangement of the menu bar panel, saved as it changes.
@MainActor @Observable
final class PanelStore {
    static let shared = PanelStore()

    var layout: PanelLayout {
        didSet { if layout != oldValue, persists { UserDefaults.standard.set(layout.encoded(), forKey: SettingKey.menuBarModules) } }
    }
    /// Off for layouts that only debug builds show.
    @ObservationIgnored private var persists = true

    private init() { layout = PanelLayout.decode(UserDefaults.standard.data(forKey: SettingKey.menuBarModules)) }

    #if DEBUG
    /// Shows a layout without saving it, for screenshots.
    func preview(_ l: PanelLayout) { persists = false; layout = l }
    #endif
}

/// The groups of the module library.
enum PanelGroup: CaseIterable {
    case activity, copies, health, space, actions

    var title: LocalizedStringKey {
        switch self {
        case .activity: "Activity"
        case .copies: "Copies"
        case .health: "Health"
        case .space: "Space and Speed"
        case .actions: "Actions"
        }
    }
    var kinds: [PanelModule.Kind] { PanelModule.Kind.allCases.filter { $0.group == self } }
}

extension PanelModule.Kind {
    var group: PanelGroup {
        switch self {
        case .throughput, .disk, .disks, .apps: .activity
        case .transfers, .recentCopies: .copies
        case .attention, .connection, .network, .ports: .health
        case .content, .benchmark: .space
        case .eject, .shortcuts: .actions
        }
    }

    var title: String {
        switch self {
        case .throughput: String(localized: "Throughput")
        case .disk: String(localized: "Disk")
        case .disks: String(localized: "All Disks")
        case .apps: String(localized: "Active Apps")
        case .transfers: String(localized: "Copies in Progress")
        case .recentCopies: String(localized: "Recent Finder Copies")
        case .attention: String(localized: "Needs Attention")
        case .connection: String(localized: "Connection")
        case .network: String(localized: "Network Volume")
        case .ports: String(localized: "Ports")
        case .content: String(localized: "Content")
        case .benchmark: String(localized: "Latest Benchmark")
        case .eject: String(localized: "Eject")
        case .shortcuts: String(localized: "Shortcuts")
        }
    }

    /// What the module answers, for the library.
    var summary: String {
        switch self {
        case .throughput: String(localized: "Read and write speed of all disks. Wide adds the last minute as a chart.")
        case .disk: String(localized: "Free space and activity of one disk, such as the drive of a project.")
        case .disks: String(localized: "Every mounted disk with its space and activity.")
        case .apps: String(localized: "The apps that read or write the most right now.")
        case .transfers: String(localized: "Progress, speed and time left of your transfers and Finder copies.")
        case .recentCopies: String(localized: "Whether the last Finder copies finished, and how fast they were.")
        case .attention: String(localized: "Problems with disks, such as a slow cable or little free space.")
        case .connection: String(localized: "How a disk is connected, and which part limits its speed.")
        case .network: String(localized: "The network path to a server, with Wi-Fi signal and link speed.")
        case .ports: String(localized: "Which ports are in use, with speed and power.")
        case .content: String(localized: "What takes up the space of a disk, by kind of file.")
        case .benchmark: String(localized: "The measured speed of a disk, to know what to expect.")
        case .eject: String(localized: "Ejects external disks before you unplug them.")
        case .shortcuts: String(localized: "Start a transfer, an analysis, a verification or a benchmark.")
        }
    }

    var symbol: String {
        switch self {
        case .throughput: "waveform.path.ecg"
        case .disk: "externaldrive"
        case .disks: "internaldrive"
        case .apps: "app.badge"
        case .transfers: "arrow.right.doc.on.clipboard"
        case .recentCopies: "clock.arrow.circlepath"
        case .attention: "exclamationmark.triangle"
        case .connection: "cable.connector.horizontal"
        case .network: "network"
        case .ports: "cable.connector"
        case .content: "square.grid.3x3.topleft.filled"
        case .benchmark: "gauge.with.dots.needle.67percent"
        case .eject: "eject"
        case .shortcuts: "bolt"
        }
    }

    /// The volume a module of this kind follows when none is chosen.
    var automaticTitle: String {
        target == .networkVolume ? String(localized: "First network volume") : String(localized: "First external disk")
    }
}

extension PanelModule.Size {
    var title: LocalizedStringKey { self == .small ? "Small" : "Wide" }
}

extension PanelLayout.Preset {
    var title: String {
        switch self {
        case .standard: String(localized: "Standard")
        case .externalDisks: String(localized: "External Disks")
        case .networkStorage: String(localized: "Network Storage")
        case .minimal: String(localized: "Minimal")
        }
    }
}
