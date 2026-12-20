import AppKit
import Observation
import Sparkle

/// Updates through Sparkle. The feed is a file of the latest GitHub release (`SUFeedURL` in project.yml), and updates
/// are signed with the EdDSA key whose public half is `SUPublicEDKey` (Config/Diskeed.xcconfig).
///
/// This is the only part of Diskeed that uses the network. Sparkle asks before it checks by itself, sends no
/// information about the Mac, and the check can be turned off in Settings.
@MainActor @Observable
final class UpdateController: NSObject {
    static let shared = UpdateController()

    /// False while a check or an update is in progress.
    private(set) var canCheck = false
    @ObservationIgnored private var controller: SPUStandardUpdaterController!
    @ObservationIgnored private var observation: NSKeyValueObservation?

    private override init() {
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, change in
            let value = change.newValue ?? false
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.canCheck = value } }
        }
    }

    func start() { controller.startUpdater() }

    /// Sparkle keeps this setting. Reading it here leaves one place where it is stored.
    var checksAutomatically: Bool {
        get {
            access(keyPath: \.checksAutomatically)
            return controller.updater.automaticallyChecksForUpdates
        }
        set { withMutation(keyPath: \.checksAutomatically) { controller.updater.automaticallyChecksForUpdates = newValue } }
    }

    func check() { controller.checkForUpdates(nil) }
}

extension UpdateController: SPUUpdaterDelegate {
    #if DEBUG
    // A debug build checks only when asked. By itself it would offer to replace build/debug with the latest release.
    nonisolated func updaterShouldPromptForPermissionToCheck(forUpdates updater: SPUUpdater) -> Bool { false }

    nonisolated func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        if updateCheck == .updatesInBackground { throw CocoaError(.userCancelled) }
    }
    #endif
}
