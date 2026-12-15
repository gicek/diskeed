import FinderSync
import SwiftUI

struct SettingsView: View {
    @AppStorage(SettingKey.menuBar) private var menuBar = true
    @AppStorage(SettingKey.menuBarDisk) private var menuBarDisk = false
    @AppStorage(SettingKey.menuBarTransfer) private var menuBarTransfer = true
    @AppStorage(SettingKey.verify) private var verify = false
    @AppStorage(SettingKey.omitMetadataFiles) private var omitMetadataFiles: Bool?
    @AppStorage(SettingKey.keepSystemFiles) private var keepSystemFiles = false
    @State private var login = LoginItem.isEnabled
    @State private var loginError: String?
    @State private var finderMenu = FIFinderSyncController.isExtensionEnabled

    /// An option together with a sample of what it shows.
    private func option(_ title: LocalizedStringKey, _ note: LocalizedStringKey, _ sample: MenuBarContent) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title); Text(note).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Image(nsImage: MenuBarIcon.image(sample)).padding(.horizontal, 8).padding(.vertical, 3)
                .background(Color.cardFill, in: .rect(cornerRadius: 6)).padding(.trailing, 6).accessibilityHidden(true)
        }
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "", build = info?["CFBundleVersion"] as? String ?? ""
        return "\(version) (\(build))"
    }

    var body: some View {
        @Bindable var updates = UpdateController.shared
        Form {
            Section("Menu Bar") {
                Toggle("Show Diskeed in the menu bar", isOn: $menuBar)
                Group {
                    Toggle(isOn: $menuBarTransfer) {
                        option(
                            "Transfers", "Shows progress and speed while a transfer runs",
                            .transfer(fraction: 0.68, rate: 652e6, paused: false))
                    }
                    Toggle(isOn: $menuBarDisk) {
                        option("System throughput", "Always shows the speed of all disks", .disk(read: 128e6, write: 36e6))
                    }
                }
                .disabled(!menuBar)
                if menuBarDisk, menuBarTransfer {
                    Text("A transfer takes the place of the throughput while it runs.").font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Open at login", isOn: $login).onChange(of: login) { _, on in
                    guard on != LoginItem.isEnabled else { return }
                    do { try LoginItem.set(on); loginError = nil } catch {
                        loginError = error.localizedDescription; login = LoginItem.isEnabled
                    }
                }
                if let e = loginError { Text(e).font(.caption).foregroundStyle(.red) }
            }
            Section("Transfer") {
                Toggle("Verify with SHA-256 after copying by default", isOn: $verify)
                Picker(selection: $omitMetadataFiles) {
                    Text("Ask if it takes up a lot of space").tag(Bool?.none)
                    Text("Always keep").tag(Bool?.some(false))
                    Text("Always leave out").tag(Bool?.some(true))
                } label: {
                    Text("Mac metadata")
                    Text(
                        "Disks such as exFAT cannot store tags, download sources and custom icons. macOS puts them in extra “._” files there."
                    )
                }
                Toggle(isOn: Binding(get: { !keepSystemFiles }, set: { keepSystemFiles = !$0 })) {
                    Text("Leave out .DS_Store and similar files")
                    Text(
                        "macOS creates them to remember how a folder looks. They are left out of copies to external disks and network volumes."
                    )
                }
            }
            Section("Finder Menu") {
                LabeledContent("State") {
                    HStack {
                        Text(finderMenu ? "Enabled" : "Disabled").foregroundStyle(.secondary)
                        Button(finderMenu ? "Manage…" : "Enable…") { FIFinderSyncController.showExtensionManagementInterface() }
                    }
                }
                Text(
                    "Right-click files or folders in Finder to see their size or copy them to another disk. Right-click an external disk to benchmark it."
                ).font(.caption).foregroundStyle(.secondary)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                finderMenu = FIFinderSyncController.isExtensionEnabled
            }
            Section("Permissions") {
                LabeledContent("Full Disk Access") {
                    HStack {
                        if FullDiskAccess.isGranted { Label("Granted", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                        Button(FullDiskAccess.isGranted ? "Manage…" : "Open System Settings") { FullDiskAccess.openSettings() }
                    }
                }
                Text("Without it, some folders cannot be counted.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Updates") {
                Toggle("Check for updates automatically", isOn: $updates.checksAutomatically)
                LabeledContent("Version") {
                    HStack {
                        Text(verbatim: version).foregroundStyle(.secondary).monospacedDigit()
                        Button("Check for Updates…") { updates.check() }.disabled(!updates.canCheck)
                    }
                }
                Text("Diskeed asks GitHub for a newer version. Nothing about you or your Mac is sent.").font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped).frame(width: 440).fixedSize(horizontal: false, vertical: true)
    }
}
