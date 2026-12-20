import AppKit
import DiskeedCore

/// Asks whether a copy should leave out metadata that the destination can only store in ._ files.
@MainActor
enum MetadataQuestion {
    /// Returns whether to leave out the metadata, or nil if the copy should not start.
    static func ask(_ plan: CopyPlan) -> Bool? {
        let m = plan.splitMetadata
        let alert = NSAlert()
        alert.messageText = String(localized: "Copy without Mac metadata?")
        var text = [
            String(
                localized:
                    "“\(plan.targetVolume?.name ?? "")” cannot store metadata such as tags and download sources. For \(m.items) items, macOS would create extra “._” files that take up about \(Fmt.bytes(m.bytes)). The files themselves need \(Fmt.bytes(plan.allocatedBytes))."
            )
        ]
        if m.personal > 0 {
            text.append(
                String(
                    localized:
                        "\(m.personal) items have tags, comments, custom icons or resource forks. The copy would lose them, and old fonts may stop working."
                ))
        } else {
            text.append(String(localized: "No tags, comments or custom icons were found. The content of the files is copied completely."))
        }
        alert.informativeText = text.joined(separator: "\n\n")
        alert.addButton(withTitle: String(localized: "Leave Out"))
        alert.addButton(withTitle: String(localized: "Keep"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = String(localized: "Always do this and don’t ask again")
        let answer: Bool
        switch alert.runModal() {
        case .alertFirstButtonReturn: answer = true
        case .alertSecondButtonReturn: answer = false
        default: return nil
        }
        if alert.suppressionButton?.state == .on { UserDefaults.standard.set(answer, forKey: SettingKey.omitMetadataFiles) }
        return answer
    }
}
