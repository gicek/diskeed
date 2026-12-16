import Foundation

enum TransferTab: CaseIterable {
    case finder, own, verify

    var title: String {
        switch self {
        case .finder: String(localized: "Finder Copies")
        case .own: String(localized: "New Transfer")
        case .verify: String(localized: "Verify")
        }
    }
}
