/// Whether a window of the app is on screen. The item in the menu bar does not count as one.
///
/// A window that is closed, minimized or covered still draws itself again for every value that changes, and without
/// the graphics hardware. Models therefore hold back the progress that only a window shows. Their values stay current,
/// but the views hear of a change only in `cameOnScreen`, which `AppModel` calls when a window appears.
@MainActor
enum Screen {
    /// Until the first look at the windows, every change is passed on.
    static var isOn = true
}
