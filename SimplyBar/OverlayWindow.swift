import AppKit
import SwiftUI

/// The always-on-top overlay window (issue #1): RAM and GPU readouts in a floating panel that stays in front of
/// the app being used. It lives in the app process and reads the samples `SystemMonitor` takes, so it needs no
/// WidgetKit budget (see `docs/overlay-proposal.md`).
///
/// The "Show overlay window" setting is the single source of truth: this controller follows it, creating the
/// panel when it turns on (restoring the window at launch) and closing it when it turns off. Closing the panel
/// with its button turns the setting off too, so the two never disagree.
///
/// The window level (`.statusBar`) and the collection behaviour are what keep the panel in front under Stage
/// Manager and across Spaces, as verified on the proto/1 branch.
@MainActor
final class OverlayWindowController: NSObject, NSWindowDelegate {
    static let shared = OverlayWindowController()

    private static let frameName = "SimplyBarOverlay"
    private static let contentSize = NSSize(width: 320, height: 180)
    /// Distance of the default spot from the top-right corner of the main screen (prototype values).
    private static let defaultInset = NSSize(width: 20, height: 20)

    private var settings: AppSettings?
    private var monitor: SystemMonitor?
    private var window: NSPanel?
    /// Set while the controller closes the window itself, so the delegate does not write the setting back.
    private var closingFromSettings = false
    private var screenObserver: (any NSObjectProtocol)?

    /// Starts following the setting: shows the window when it is on, hides it when it is off.
    func start(settings: AppSettings, monitor: SystemMonitor) {
        self.settings = settings
        self.monitor = monitor
        observeScreenChanges()
        sync()
        observeSettings()
    }

    // MARK: - Following the setting

    private func sync() {
        guard let settings, let monitor else { return }
        if settings.overlay.shown {
            show(monitor: monitor)
        } else if let window {
            close(window)
        }
    }

    /// `withObservationTracking` fires once: registered again after every change.
    private func observeSettings() {
        guard let settings else { return }
        withObservationTracking {
            _ = settings.overlay.shown
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.sync()
                self?.observeSettings()
            }
        }
    }

    // MARK: - Window

    private func show(monitor: SystemMonitor) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.contentSize),
            styleMask: [.nonactivatingPanel, .titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = String(localized: "SimplyBar Overlay")
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isFloatingPanel = true
        panel.isMovableByWindowBackground = true
        // The level and collection behaviour are what keep the panel in front under Stage Manager and across
        // Spaces; see the comment on the class.
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: OverlayView(monitor: monitor))
        panel.setContentSize(Self.contentSize)
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.setFrameAutosaveName(Self.frameName)
        position(panel)
        panel.makeKeyAndOrderFront(nil)
        window = panel
    }

    /// The saved frame when it is on a screen, the default spot (top-right of the main screen, below the menu
    /// bar) otherwise: a display that was there once may be gone, and a window off every screen cannot be reached.
    private func position(_ panel: NSPanel) {
        if panel.setFrameUsingName(Self.frameName), onScreen(panel.frame) { return }
        moveToDefaultSpot(panel)
    }

    private func moveToDefaultSpot(_ window: NSWindow) {
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            window.setFrameOrigin(NSPoint(
                x: frame.maxX - Self.contentSize.width - Self.defaultInset.width,
                y: frame.maxY - Self.contentSize.height - Self.defaultInset.height
            ))
        } else {
            window.center()
        }
    }

    /// Unplugging a display or changing the resolution can leave the window off every screen: it comes back to
    /// the default spot then.
    private func observeScreenChanges() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let window = self.window, window.isVisible, !self.onScreen(window.frame) else { return }
                self.moveToDefaultSpot(window)
            }
        }
    }

    private func onScreen(_ frame: NSRect) -> Bool {
        NSScreen.screens.contains { $0.frame.intersects(frame) }
    }

    private func close(_ panel: NSPanel) {
        closingFromSettings = true
        panel.close()
        closingFromSettings = false
        window = nil
    }

    // MARK: - NSWindowDelegate

    /// The close button (or ⌘W) turns the setting off too, so a relaunch does not bring the window back.
    func windowWillClose(_ notification: Notification) {
        guard !closingFromSettings else { return }
        window = nil
        settings?.overlay.shown = false
    }
}

/// The overlay content: RAM and GPU as the monitor reads them, refreshed as the samples arrive.
private struct OverlayView: View {
    let monitor: SystemMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ramRow
            gpuRow
            Spacer(minLength: 0)
            Text("Drag the window to move it. The position is kept between launches.")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// The busiest GPU, like the GPU widget; a Mac can have more than one.
    private var gpu: GPUSample? { monitor.gpus.max { $0.utilization < $1.utilization } }

    private var ramRow: some View {
        row(symbol: "memorychip", title: "RAM",
            value: monitor.memory.map { Format.percent($0.usage) } ?? "…",
            detail: monitor.memory.map {
                Text("\(Format.memoryGigabytes($0.used)) of \(Format.memoryGigabytes($0.total)) \(String(localized: "GB"))")
            })
    }

    private var gpuRow: some View {
        row(symbol: "square.3.layers.3d", title: "GPU",
            value: gpu.map { Format.percent($0.utilization) } ?? "…",
            detail: gpu.map { Text(verbatim: $0.model) } ?? Text(verbatim: String(localized: "Unavailable")))
    }

    private func row(symbol: String, title: LocalizedStringKey, value: String, detail: Text?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 8)
                Text(verbatim: value)
                    .font(.system(size: 20, weight: .bold))
                    .monospacedDigit()
            }
            detail?
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}
