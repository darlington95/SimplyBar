import AppKit
import SwiftUI

/// The always-on-top overlay window (issue #1): RAM and GPU readouts in a floating panel that stays in front of
/// the app being used. It lives in the app process and reads the samples `SystemMonitor` takes, so it needs no
/// WidgetKit budget (see `docs/overlay-proposal.md`).
///
/// The "Show overlay window" setting is the single source of truth: this controller follows it, creating the
/// panel when it turns on (restoring the window at launch) and hiding it when it turns off. The panel is never
/// closed while the app runs - a closed window drops its saved frame, and with it the position the user moved
/// the window to - so the close button hides it instead and turns the setting off; the two never disagree.
/// The position is saved explicitly on every move, and a quit leaves both the window and the setting alone.
///
/// The window level (`.statusBar`) and the collection behaviour are what keep the panel in front under Stage
/// Manager and across Spaces, as verified on the proto/1 branch.
@MainActor
final class OverlayWindowController: NSObject, NSWindowDelegate {
    static let shared = OverlayWindowController()

    /// Where the window's frame is kept between moves and launches. Saved explicitly (AppKit's own autosave only
    /// fires on a clean close, and this window is never closed while the app runs).
    private static let frameKey = "SimplyBarOverlayFrame"
    private static let contentSize = NSSize(width: 320, height: 300)
    /// Distance of the default spot from the top-right corner of the main screen (prototype values).
    private static let defaultInset = NSSize(width: 20, height: 20)

    private var settings: AppSettings?
    private var monitor: SystemMonitor?
    private var window: NSPanel?
    /// Set while the controller hides the window itself, so the delegate does not write the setting back.
    private var closingFromSettings = false
    /// Set once the app starts quitting: the window may close then, and the setting must survive it.
    private var isTerminating = false
    private var screenObserver: (any NSObjectProtocol)?
    private var terminationObserver: (any NSObjectProtocol)?

    /// Starts following the setting: shows the window when it is on, hides it when it is off.
    func start(settings: AppSettings, monitor: SystemMonitor) {
        self.settings = settings
        self.monitor = monitor
        observeScreenChanges()
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.isTerminating = true }
        }
        sync()
        observeSettings()
    }

    // MARK: - Following the setting

    private func sync() {
        guard settings != nil else { return }
        if settings!.overlay.shown {
            // Keep the panel alive while the setting is on (see `windowWillClose`); showing it again only needs
            // a second `makeKeyAndOrderFront`, which keeps the frame the user moved it to.
            if let window {
                window.makeKeyAndOrderFront(nil)
            } else {
                show()
            }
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

    private func show() {
        guard let monitor else { return }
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
        panel.makeKeyAndOrderFront(nil)
        window = panel
        position(panel)
    }

    /// The saved frame when it is on a screen, the default spot (top-right of the main screen, below the menu
    /// bar) otherwise: a display that was there once may be gone, and a window off every screen cannot be reached.
    private func position(_ panel: NSPanel) {
        if let saved = savedFrame(), onScreen(saved) {
            panel.setFrame(saved, display: true)
            return
        }
        moveToDefaultSpot(panel)
    }

    /// The frame as saved by `saveFrame`, when it decodes.
    private func savedFrame() -> NSRect? {
        guard let values = UserDefaults.standard.array(forKey: Self.frameKey) as? [Double],
              values.count == 4 else { return nil }
        return NSRect(x: values[0], y: values[1], width: values[2], height: values[3])
    }

    private func saveFrame(_ window: NSWindow) {
        let frame = window.frame
        UserDefaults.standard.set(
            [Double(frame.origin.x), Double(frame.origin.y), Double(frame.width), Double(frame.height)],
            forKey: Self.frameKey
        )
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

    /// Hiding the panel when the setting turns off. It stays alive: a closed window would drop its saved frame,
    /// and with it the position the user moved it to (see `windowShouldClose`).
    private func close(_ panel: NSWindow) {
        saveFrame(panel)
        closingFromSettings = true
        panel.orderOut(nil)
        closingFromSettings = false
        window = nil
    }

    // MARK: - NSWindowDelegate

    /// The close button (or ⌘W) hides the panel and turns the setting off, instead of closing it: a closed
    /// window would drop its saved frame, and with it the position the user moved it to. A quit closes the
    /// window for real, and leaves the setting - and the panel - alone.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !isTerminating, !closingFromSettings else { return true }
        close(sender)
        settings?.overlay.shown = false
        return false
    }

    func windowDidMove(_ notification: Notification) {
        guard let window else { return }
        saveFrame(window)
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard let window else { return }
        saveFrame(window)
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
        VStack(alignment: .leading, spacing: 4) {
            row(symbol: "memorychip", title: "RAM",
                value: monitor.memory.map { Format.percent($0.usage) } ?? "…",
                detail: monitor.memory.map {
                    Text("\(Format.memoryGigabytes($0.used)) of \(Format.memoryGigabytes($0.total)) \(String(localized: "GB"))")
                })
            // The breakdown the memory widget shows: apps, wired and compressed against the total.
            if let memory = monitor.memory, memory.total > 0 {
                TickBar(stacked: [
                    (memory.app / memory.total, Palette.app),
                    (memory.wired / memory.total, Palette.wired),
                    (memory.compressed / memory.total, Palette.compressed),
                ], height: 20)
            }
            // The memory pressure, worded as the memory popup words it.
            if let memory = monitor.memory {
                HStack(spacing: 4) {
                    Text("Pressure:")
                    Text(verbatim: Format.percent(memory.pressure)).monospacedDigit()
                }
                .font(.system(size: 11, weight: .medium))
                TickBar(stacked: [(memory.pressure, Palette.green)], height: 14)
            }
        }
    }

    private var gpuRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            row(symbol: "square.3.layers.3d", title: "GPU",
                value: gpu.map { Format.percent($0.utilization) } ?? "…",
                detail: gpu.map { Text(verbatim: $0.model) } ?? Text(verbatim: String(localized: "Unavailable")))
            // The usage history the GPU popup draws, kept short to suit the overlay.
            HistoryChart(
                values: monitor.gpuHistory.values, capacity: SystemMonitor.historyLength,
                scale: ChartScale(values: monitor.gpuHistory.values, minimum: 0.1),
                barColor: { _ in Palette.orange }, axisLabel: { Format.percent($0) }
            )
            .frame(height: 64)
        }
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
