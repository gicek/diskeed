/// Decides what a launch shows.
public enum LaunchPolicy {
    /// Whether the main window opens on launch.
    ///
    /// A request, such as one from the Finder menu, decides itself what to show. A launch at login stays in the menu
    /// bar, unless the menu bar item is turned off: then the window is the only sign that the app runs.
    public static func showsMainWindow(byRequest: Bool, atLogin: Bool, menuBarItem: Bool) -> Bool {
        !byRequest && !(atLogin && menuBarItem)
    }
}
