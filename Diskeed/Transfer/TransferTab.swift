import Foundation

enum TransferTab: CaseIterable {
    case finder, own

    var title: String {
        switch self {
        case .finder: String(localized: "Finder Copies")
        case .own: String(localized: "New Transfer")
        }
    }
}
