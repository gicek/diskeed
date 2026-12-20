import Observation

/// Whether a window of the app is on screen. The item in the menu bar does not count as one.
///
/// A window that is closed, minimized or covered still draws itself again for every value that changes, and without
/// the graphics hardware. Models therefore keep the progress that only a window shows in an `OnScreenValue`. It stays
/// current, but the views hear of a change only while a window is on screen, and of the latest one when a window appears.
@MainActor
enum Screen {
    /// Until the first look at the windows, every change is passed on.
    static var isOn = true

    private static var values: [() -> Void] = []
    fileprivate static func onAppear(_ tell: @escaping () -> Void) { values.append(tell) }

    /// Tells the views about the progress that was made without a window. `AppModel` calls it when a window appears.
    static func catchUp() { values.forEach { $0() } }
}

/// A value of a model that only a window shows. Models live as long as the app, and so do their values.
@MainActor @Observable
final class OnScreenValue<Value> {
    @ObservationIgnored private var current: Value
    /// The views have not heard of the latest value.
    @ObservationIgnored private var isStale = false

    init(_ value: Value) {
        current = value
        Screen.onAppear { [weak self] in self?.tellIfStale() }
    }

    /// What views read. They are told of a change only while a window is on screen.
    var value: Value {
        access(keyPath: \.value)
        return current
    }
    /// Always current, and not followed by any view.
    var latest: Value { current }

    /// - Parameter atOnce: The change is told without a window too, such as a start or an end, which the menu bar item
    ///   and the next copy depend on.
    func set(_ new: Value, atOnce: Bool = false) {
        if Screen.isOn || atOnce {
            withMutation(keyPath: \.value) { current = new }
            isStale = false
        } else {
            current = new; isStale = true
        }
    }

    private func tellIfStale() {
        guard isStale else { return }
        isStale = false
        withMutation(keyPath: \.value) {}
    }
}

/// Brings the state of work on another thread to the main thread at regular intervals, until `read` returns false.
/// Every page that shows such work follows it this way.
@MainActor @discardableResult
func follow(every interval: Duration = .milliseconds(250), _ read: @escaping @MainActor () -> Bool) -> Task<Void, Never> {
    Task { @MainActor in
        while !Task.isCancelled {
            try? await Task.sleep(for: interval)
            guard !Task.isCancelled, read() else { return }
        }
    }
}
