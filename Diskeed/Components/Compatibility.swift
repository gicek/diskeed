import SwiftUI

// The interface is designed for macOS 26. These stand in for what earlier systems lack, with the closest look that
// they offer, so that the pages themselves hold no availability checks.

/// A gap between groups of toolbar items. Earlier systems set the groups apart by themselves.
struct ToolbarGap: ToolbarContent {
    var flexible = false

    var body: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarSpacer(flexible ? .flexible : .fixed)
        } else if flexible {
            ToolbarItem { Spacer() }
        }
    }
}

extension Scene {
    /// A window that the app opens itself and that is not restored. macOS 14 opens the window on launch regardless.
    /// `LaunchWindowHold` keeps that one out of sight there, so that the app decides in the same way on every system.
    func opensOnRequest() -> some Scene {
        if #available(macOS 15.0, *) {
            return defaultLaunchBehavior(LaunchWindowHold.isNeeded ? .automatic : .suppressed).restorationBehavior(.disabled)
        } else {
            return self
        }
    }
}

extension Scene {
    /// A window that stays closed after a relaunch. macOS 14 has no such option and may restore it.
    func notRestored() -> some Scene {
        if #available(macOS 15.0, *) {
            return defaultLaunchBehavior(.suppressed).restorationBehavior(.disabled)
        } else {
            return self
        }
    }
}

/// Keeps the window that the system opens on launch out of sight, until the app opens the main window itself.
///
/// The window is made transparent before it is shown and then ordered out. It is not closed, since closing the last
/// window can quit the app.
struct LaunchWindowHold: NSViewRepresentable {
    /// Whether the system opens the main window on launch by itself.
    static let isNeeded: Bool = {
        if #available(macOS 15.0, *) {
            #if DEBUG
            return UserDefaults.standard.bool(forKey: "debugOpensOnLaunch")
            #else
            return false
            #endif
        } else {
            return true
        }
    }()

    /// True from launch until the app opens the main window itself.
    @MainActor static var isHolding = isNeeded
    @MainActor private static weak var held: NSWindow?

    /// Ends the hold. The app opens the main window after this.
    @MainActor
    static func release() {
        isHolding = false
        held?.alphaValue = 1; held = nil
    }

    func makeNSView(context: Context) -> HoldingView { HoldingView() }
    func updateNSView(_ view: HoldingView, context: Context) {}

    final class HoldingView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, LaunchWindowHold.isNeeded else { return }
            window.isRestorable = false
            guard LaunchWindowHold.isHolding else { return }
            LaunchWindowHold.isHolding = false; LaunchWindowHold.held = window
            window.alphaValue = 0
            DispatchQueue.main.async {
                guard LaunchWindowHold.held === window else { return }
                window.orderOut(nil); LaunchWindowHold.release()
            }
        }
    }
}

extension View {
    /// Hides the title in the toolbar. The window keeps its name for the Window menu.
    @ViewBuilder
    func withoutToolbarTitle() -> some View {
        if #available(macOS 15.0, *) { toolbar(removing: .title) } else { self }
    }

    /// A glass button, or a bordered one on earlier systems.
    @ViewBuilder
    func glassButton(prominent: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            if prominent { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
        } else {
            if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
        }
    }

    /// A capsule of glass behind a floating bar, or of material on earlier systems.
    @ViewBuilder
    func glassCapsule() -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular, in: .capsule)
        } else {
            background(.regularMaterial, in: Capsule()).overlay(Capsule().strokeBorder(.separator)).shadow(
                color: .black.opacity(0.12), radius: 8, y: 2)
        }
    }

    /// A bar at the bottom that content scrolls under. Earlier systems inset the content without the blur at the edge.
    @ViewBuilder
    func bottomBar(@ViewBuilder _ bar: () -> some View) -> some View {
        if #available(macOS 26.0, *) {
            safeAreaBar(edge: .bottom, content: bar)
        } else {
            safeAreaInset(edge: .bottom, content: bar)
        }
    }

    /// Fades content softly under the top edge. Earlier systems have no such effect.
    @ViewBuilder
    func softTopEdge() -> some View {
        if #available(macOS 26.0, *) { scrollEdgeEffectStyle(.soft, for: .top) } else { self }
    }
}
