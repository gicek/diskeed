import DiskeedCore
import UserNotifications
import os

/// Tells with a notification when a disk is connected slower than it could be, and when an ejected disk can be unplugged. `ConnectionNotices` decides what is
/// worth telling. macOS asks for the permission with the first notification, not at launch.
@MainActor
final class ConnectionNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ConnectionNotifier()
    private static let log = Logger(subsystem: "com.gicek.diskeed", category: "notices")
    private nonisolated static let volumeKey = "volume"

    /// Nil until the first look, which goes by what the last run saved.
    private var known: Set<String>?
    /// What the last look was based on. The diagnosis only runs again when this changes.
    private var basis: [String]?

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: SettingKey.connectionNotices) as? Bool ?? true }

    /// Must be called before the launch is finished, so that a click that starts the app arrives.
    func start() { UNUserNotificationCenter.current().delegate = self }

    func look(_ volumes: [VolumeInfo], history: [BenchmarkResult]) {
        let now = volumes.filter { $0.kind == .external }.map {
            [$0.path, $0.uuid ?? "", $0.link?.name ?? "", $0.usb?.linkBitsPerSecond.map { String($0) } ?? ""].joined(separator: "|")
        }
        guard now != basis else { return }
        basis = now
        let defaults = UserDefaults.standard
        let told = Set(defaults.stringArray(forKey: SettingKey.toldConnections) ?? [])
        let due = ConnectionNotices.due(volumes, history: history, known: known, told: told)
        // What no longer applies is taken back.
        let over = (known ?? []).subtracting(due.known)
        if !over.isEmpty { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: Array(over)) }
        known = due.known
        if due.known != told { defaults.set(due.known.sorted(), forKey: SettingKey.toldConnections) }
        guard Self.isEnabled else { return }
        for n in due.notices { post(n) }
    }

    /// Tells that a disk which was ejected in Diskeed can be unplugged. This answers a request of the user, so it does not
    /// depend on the setting.
    func ejected(_ name: String) {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "“\(name)” can be unplugged now")
        content.body = String(localized: "The disk was ejected, and everything is written to it.")
        send(content, key: "ejected|" + name)
    }

    func post(_ notice: ConnectionNotices.Notice) {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.subtitle = notice.volumeName
        content.body = notice.detail
        content.userInfo = [Self.volumeKey: notice.volumeID]
        send(content, key: notice.key)
    }

    private func send(_ content: UNMutableNotificationContent, key: String) {
        Task {
            let center = UNUserNotificationCenter.current()
            do {
                guard try await center.requestAuthorization(options: [.alert]) else { return }
                try await center.add(UNNotificationRequest(identifier: key, content: content, trigger: nil))
            } catch {
                Self.log.error("The notification could not be sent: \(error)")
            }
        }
    }

    /// Whether the user turned the notifications of Diskeed off in System Settings.
    static func isDenied() async -> Bool { await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied }

    // Shown as a banner even while Diskeed is in front: the disk was just connected, and the page may show something else.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions { [.banner, .list] }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let volume = response.notification.request.content.userInfo[Self.volumeKey] as? String else { return }
        await MainActor.run { AppModel.shared.showVolume(volume) }
    }
}
