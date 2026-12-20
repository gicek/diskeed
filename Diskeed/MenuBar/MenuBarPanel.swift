import DiskeedCore
import SwiftUI

struct MenuBarPanel: View {
    @Environment(AppModel.self) private var model
    @State private var contentHeight: CGFloat = 0
    private let store = PanelStore.shared

    var body: some View {
        VStack(spacing: 0) {
            // Grows with the modules up to three fifths of the screen, then scrolls.
            ScrollView {
                content.padding(PanelMetrics.inset)
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.height
                    } action: {
                        contentHeight = $0
                    }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: max(1, min(contentHeight, maxHeight)))
            Divider()
            footer.padding(.horizontal, 16).frame(height: PanelMetrics.footer)
        }
        .buttonStyle(.borderless).frame(width: PanelMetrics.width)
    }

    @ViewBuilder
    private var content: some View {
        if store.layout.modules.isEmpty {
            ModuleCard(height: PanelMetrics.small) {
                VStack(spacing: 6) {
                    Text("The panel has no modules.").foregroundStyle(.secondary)
                    Button("Edit Panel…") { openEditor() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            PanelGrid(layout: store.layout) { PanelModuleView(module: $0) }
        }
    }

    private var maxHeight: CGFloat { (NSScreen.main?.visibleFrame.height ?? 900) * 0.6 - PanelMetrics.footer }

    private var footer: some View {
        HStack(spacing: 2) {
            Button("Open Diskeed") { showMainWindow() }.buttonStyle(PanelButtonStyle(kind: .text))
            Spacer()
            Button("Edit Panel", systemImage: "slider.horizontal.3") { openEditor() }.labelStyle(.iconOnly).help("Edit Panel")
                .buttonStyle(PanelButtonStyle(kind: .icon))
            SettingsLink { Image(systemName: "gearshape") }.help("Settings").accessibilityLabel("Settings")
                .buttonStyle(PanelButtonStyle(kind: .icon))
            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "power")
            }
            .help("Quit Diskeed").accessibilityLabel("Quit Diskeed").buttonStyle(PanelButtonStyle(kind: .icon))
        }
    }

    private func openEditor() { model.openPanelEditor?() }
}

/// The buttons at the bottom of the panel. Drawn here, so that they look the same on every version of macOS, and
/// lighter under the pointer, as buttons in a menu bar panel of the system do.
struct PanelButtonStyle: ButtonStyle {
    enum Kind { case text, icon }
    let kind: Kind

    func makeBody(configuration: Configuration) -> some View { StyledButton(configuration: configuration, kind: kind) }

    private struct StyledButton: View {
        let configuration: Configuration, kind: Kind
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            let pressed = configuration.isPressed
            Group {
                if kind == .text {
                    configuration.label.font(.callout.weight(.medium)).padding(.horizontal, 12).frame(height: 26)
                        .background(Color.primary.opacity(pressed ? 0.18 : hovering ? 0.12 : 0.07), in: .capsule)
                } else {
                    configuration.label.font(.body).frame(width: 28, height: 28)
                        .foregroundStyle(hovering || pressed ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                        .background(
                            Color.primary.opacity(pressed ? 0.14 : hovering ? 0.08 : 0),
                            in: .rect(cornerRadius: 7, style: .continuous))
                }
            }
            .opacity(isEnabled ? 1 : 0.5)
            .contentShape(kind == .text ? AnyShape(Capsule()) : AnyShape(.rect(cornerRadius: 7)))
            .onHover { hovering = isEnabled && $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}
