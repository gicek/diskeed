import AppKit
import FinderSync
import SwiftUI

/// The Settings window: the panes in a column on the left, and the settings of the selected pane as grouped rows.
struct SettingsView: View {
    /// The pane a new window starts with.
    @MainActor static var initialPane = SettingsPane.general
    @State private var pane = SettingsView.initialPane
    @State private var hovered: SettingsPane?

    var body: some View {
        // The material of the sidebar runs from the top edge of the window to the bottom, below the window buttons.
        // Only the material and the divider extend under the title bar. The form stays in the safe area.
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(SettingsPane.allCases) { row($0) }
                Spacer()
            }
            .padding(.horizontal, 10).padding(.top, 16).frame(width: 200).frame(maxHeight: .infinity, alignment: .top)
            .background(SidebarMaterial().ignoresSafeArea())
            Divider().ignoresSafeArea()
            Form {
                switch pane {
                case .general: GeneralSettings()
                case .transfer: TransferSettings()
                case .finder: FinderSettings()
                case .about: AboutSettings()
                }
            }
            .formStyle(.grouped).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .softTopEdge().clipped()
        }
        // A fixed size, so that the window does not change with the pane.
        .frame(width: 750, height: 468)
        // Without the background of the title bar, there is also no line below it. Setting the separator of the window
        // is not enough: the line comes back when the window is not the active one.
        .withoutToolbarTitle()
        .toolbarBackground(.hidden, for: .windowToolbar)
        .background(WindowChrome())
    }

    private func row(_ p: SettingsPane) -> some View {
        Button {
            pane = p
        } label: {
            // Symbols differ in width. A fixed slot keeps the titles in one column.
            HStack(spacing: 8) {
                Image(systemName: p.symbol).frame(width: 20).accessibilityHidden(true)
                Text(p.title)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 7).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .background(
            pane == p ? Color.accentColor.opacity(0.2) : hovered == p ? Color.primary.opacity(0.06) : .clear,
            in: .rect(cornerRadius: 8, style: .continuous)
        )
        .onHover { inside in if inside { hovered = p } else if hovered == p { hovered = nil } }
        .accessibilityAddTraits(pane == p ? .isSelected : [])
    }
}

enum SettingsPane: String, CaseIterable, Identifiable {
    case general, transfer, finder, about
    var id: Self { self }

    var title: String {
        switch self {
        case .general: String(localized: "General")
        case .transfer: String(localized: "Transfer")
        case .finder: String(localized: "Finder Menu")
        case .about: String(localized: "About")
        }
    }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .transfer: "arrow.right.doc.on.clipboard"
        case .finder: "contextualmenu.and.cursorarrow"
        case .about: "info.circle"
        }
    }
}

/// The sidebar material of system windows, which shows the desktop behind the window. The materials of SwiftUI only
/// blur what is inside the window.
private struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar; view.blendingMode = .behindWindow; view.state = .followsWindowActiveState
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// Lets the content run under a transparent title bar without a title. The `Settings` scene takes no window style,
/// so the window is changed once the view is in it.
private struct WindowChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> ConfiguringView { ConfiguringView() }
    func updateNSView(_ view: ConfiguringView, context: Context) {}

    final class ConfiguringView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.styleMask.insert(.fullSizeContentView)
            window.titlebarAppearsTransparent = true; window.titleVisibility = .hidden
        }
    }
}

private struct GeneralSettings: View {
    @AppStorage(setting: SettingKey.menuBar) private var menuBar
    @AppStorage(setting: SettingKey.menuBarDisk) private var menuBarDisk
    @AppStorage(setting: SettingKey.menuBarTransfer) private var menuBarTransfer
    @AppStorage(setting: SettingKey.connectionNotices) private var connectionNotices
    @State private var noticesDenied = false
    @State private var login = LoginItem.isEnabled
    @State private var loginError: String?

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

    var body: some View {
        Section {
            Toggle("Open at login", isOn: $login).onChange(of: login) { _, on in
                guard on != LoginItem.isEnabled else { return }
                do { try LoginItem.set(on); loginError = nil } catch {
                    loginError = error.localizedDescription; login = LoginItem.isEnabled
                }
            }
            if let e = loginError { Text(e).font(.caption).foregroundStyle(.red) }
        }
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
            LabeledContent {
                Button("Edit Panel…") { AppModel.shared.openPanelEditor?() }
            } label: {
                Text("Panel")
                Text("Choose what the panel below the menu bar item shows.")
            }
            .disabled(!menuBar)
        }
        Section("Notifications") {
            Toggle(isOn: $connectionNotices) {
                Text("Notify when a disk is connected slower than it could be")
                Text("For example through a cable that only carries USB 2.0, or slower than in an earlier benchmark.")
            }
            if connectionNotices, noticesDenied {
                Text("Notifications of Diskeed are turned off in System Settings.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .task { noticesDenied = await ConnectionNotifier.isDenied() }
        Section("Permissions") {
            LabeledContent {
                HStack {
                    if FullDiskAccess.isGranted { Label("Granted", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                    Button(FullDiskAccess.isGranted ? "Manage…" : "Open System Settings") { FullDiskAccess.openSettings() }
                }
            } label: {
                Text("Full Disk Access")
                Text("Without it, some folders cannot be counted.")
            }
        }
    }
}

private struct TransferSettings: View {
    @AppStorage(setting: SettingKey.verify) private var verify
    @AppStorage(SettingKey.omitMetadataFiles) private var omitMetadataFiles: Bool?
    @AppStorage(setting: SettingKey.keepSystemFiles) private var keepSystemFiles

    var body: some View {
        Section("Options") {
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
    }
}

private struct FinderSettings: View {
    @State private var finderMenu = FIFinderSyncController.isExtensionEnabled

    var body: some View {
        Section("Finder Menu") {
            LabeledContent {
                HStack {
                    Text(finderMenu ? "Enabled" : "Disabled").foregroundStyle(.secondary)
                    Button(finderMenu ? "Manage…" : "Enable…") { FIFinderSyncController.showExtensionManagementInterface() }
                }
            } label: {
                Text("State")
                Text(
                    "Right-click files or folders in Finder to see their size or copy them to another disk. Right-click an external disk to benchmark it."
                )
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            finderMenu = FIFinderSyncController.isExtensionEnabled
        }
    }
}

private struct AboutSettings: View {
    private func info(_ key: String) -> String { Bundle.main.infoDictionary?[key] as? String ?? "" }

    var body: some View {
        @Bindable var updates = UpdateController.shared
        Section {
            HStack(spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high).frame(width: 72, height: 72)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: "Diskeed").font(.title2.weight(.semibold))
                    Text("Version \(info("CFBundleShortVersionString")) (\(info("CFBundleVersion")))").foregroundStyle(.secondary)
                        .monospacedDigit().textSelection(.enabled)
                    Text(verbatim: info("NSHumanReadableCopyright")).font(.footnote).foregroundStyle(.tertiary)
                }
            }
            .padding(.vertical, 6)
        }
        Section("Updates") {
            Toggle(isOn: $updates.checksAutomatically) {
                Text("Check for updates automatically")
                Text("Diskeed asks GitHub for a newer version. Nothing about you or your Mac is sent.")
            }
            LabeledContent {
                Button("Check for Updates…") { updates.check() }.disabled(!updates.canCheck)
            } label: {
                Text("Check now")
            }
        }
    }
}
