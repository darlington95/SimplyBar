import AppKit
import SwiftUI

// PROTOTYPE (proto/1): a floating always-on-top window to check the feel of a `.statusBar` level window
// under Stage Manager. The content is a fixed string; the position is chosen by dragging the window.
// TODO(prototype): remove the debug menu item and the automatic launch once the feel is confirmed.

/// The overlay window, kept in AppKit like the settings window.
@MainActor
final class OverlayWindowController {
    static let shared = OverlayWindowController()

    private var window: NSPanel?

    func show() {
        if window == nil {
            let hosting = NSHostingView(rootView: OverlayView())
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 320, height: 180),
                styleMask: [.nonactivatingPanel, .titled, .closable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            panel.title = String(localized: "SimplyBar Overlay")
            panel.titlebarAppearsTransparent = true
            panel.titleVisibility = .hidden
            panel.isFloatingPanel = true
            panel.isMovableByWindowBackground = true
            // The window level and collection behaviour are what keep it in front under Stage Manager and across
            // Spaces; see the comment on `level` in `OverlayView` for the reasoning.
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            panel.contentView = hosting
            panel.setContentSize(NSSize(width: 320, height: 180))
            panel.isReleasedWhenClosed = false
            panel.setFrameAutosaveName("SimplyBarOverlay")
            if !panel.setFrameUsingName("SimplyBarOverlay") {
                // Default: top-right of the main screen, below the menu bar.
                if let screen = NSScreen.main {
                    let frame = screen.visibleFrame
                    panel.setFrameOrigin(NSPoint(x: frame.maxX - 340, y: frame.maxY - 200))
                } else {
                    panel.center()
                }
            }
            panel.makeKeyAndOrderFront(nil)
            self.window = panel
        } else {
            window?.makeKeyAndOrderFront(nil)
        }
    }

    func hide() {
        window?.orderOut(nil)
    }

    func toggle() {
        if let window, window.isVisible { hide() } else { show() }
    }
}

/// The prototype content: fixed strings standing in for the memory and GPU widgets.
private struct OverlayView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Overlay prototype")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            row(symbol: "memorychip", title: "RAM", value: "42 %")
            row(symbol: "square.3.layers.3d", title: "GPU", value: "17 %")
            Spacer(minLength: 0)
            Text("Drag the window to move it. The position is kept between launches.")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func row(symbol: String, title: String, value: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.system(size: 13, weight: .semibold))
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 20, weight: .bold))
                .monospacedDigit()
        }
    }
}