import SwiftUI

@main
struct DiskeedApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared
    @AppStorage(setting: SettingKey.menuBar) private var menuBar

    /// Before anything reads a setting.
    init() { SettingKey.registerDefaults() }

    var body: some Scene {
        Window("Diskeed", id: "main") {
            RootView().environment(model).frame(minWidth: 940, minHeight: 620).background(LaunchWindowHold())
        }
        .defaultSize(width: 1160, height: 780)
        // The info panel opens without the main window, so the app decides itself when to show it.
        .opensOnRequest()
        .handlesExternalEvents(matching: [])
        .commands {
            MainWindowAccess()
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { UpdateController.shared.check() }.disabled(!UpdateController.shared.canCheck)
            }
            CommandGroup(replacing: .newItem) {
                Button("New Transfer…") {
                    model.showTransfer(.own); model.transfer.pickSources()
                }.keyboardShortcut("n")
            }
            CommandMenu("Go") {
                ForEach(Array(AppSection.allCases.enumerated()), id: \.element) { i, s in
                    Button(s.title) { model.page = .section(s) }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")))
                }
            }
        }
        Window("Edit Menu Bar Panel", id: PanelEditor.windowID) {
            PanelEditor().environment(model)
        }
        .defaultSize(width: 940, height: 700)
        .windowResizability(.contentMinSize)
        .handlesExternalEvents(matching: [])
        .notRestored()
        MenuBarExtra(isInserted: $menuBar) {
            MenuBarPanel().environment(model)
        } label: {
            MenuBarLabel().environment(model)
        }
        .menuBarExtraStyle(.window)
        Settings { SettingsView() }
    }
}

/// Provides the action that opens the main window. Menus always exist, unlike windows and the menu bar item.
private struct MainWindowAccess: Commands {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    var body: some Commands {
        let _ =
            AppModel.shared.openMain = {
                LaunchWindowHold.release(); openWindow(id: "main")
            }
        let _ = AppModel.shared.openSettings = { openSettings() }
        let _ =
            AppModel.shared.openPanelEditor = {
                openWindow(id: PanelEditor.windowID); NSApp.activate()
            }
        CommandGroup(after: .windowArrangement) { Button("Main Window") { AppModel.shared.openMain?() }.keyboardShortcut("0") }
    }
}
