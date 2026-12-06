# Overlay Window Proposal

Design and implementation notes for an always-on-top overlay window that shows
near-real-time RAM/GPU readouts.

- **Issue:** darlington95/SimplyBar#1 — "Add an always-on-top overlay window
  for near-real-time RAM/GPU readouts"
- **Prototype:** branch `proto/1` @ `d175448` (verified on real hardware)
- **Status:** prototype complete; this document is the basis for the
  production implementation.

## Background and motivation

The starting point was customizing the desktop widgets' 5-minute refresh
interval. Findings:

- The app-side `widgetReloadInterval` (`SystemMonitor`, 5 × 60 s) can be
  changed, and app-requested widget reloads are exempt from WidgetKit's daily
  budget (`containerApp`), **but macOS still decides when visible widgets
  actually redraw**. Near-real-time refreshes (~10 s) are throttled by the OS.
- The realistic range for widget updates is 1–5 minutes; ~10 s is not
  achievable through WidgetKit.

Requirement pivot (from the repository owner): instead of a widget, add a
window that is **always visible and stays frontmost** — even with Stage
Manager ON and across app switches — showing RAM and GPU values refreshed at a
~10-second cadence.

## Requirements

1. Show memory and GPU readouts, refreshed at a user-selectable interval
   (default ~10 s).
2. Stay frontmost: across app switches, full-screen apps, and Space changes,
   with Stage Manager ON (verified including secondary displays).
3. Do not steal focus from the active application.
4. Coexist with the existing desktop widgets (both can be enabled).

## Prototype and verification (proto/1 @ d175448)

Minimal implementation, ad-hoc signed, verified manually by the repository
owner with Stage Manager ON:

- `OverlayWindowController`: a non-activating `NSPanel` with
  `level = .statusBar`,
  `collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]`,
  `isMovableByWindowBackground`, and frame persistence via
  `setFrameAutosaveName`. Default position: top-right of the main screen,
  just below the menu bar.
- `OverlayView`: placeholder rows for RAM/GPU (static strings; no live data).
- A temporary `Overlay` MenuBarExtra item for show/hide (debug only — to be
  removed in the production implementation).

Verification results:

| Scenario | Result |
| --- | --- |
| Stays frontmost across app switches (Stage Manager ON) | ✅ |
| Position kept across Space changes | ✅ |
| Position kept on a secondary display while the primary display runs a full-screen app | ✅ |
| Moved over the menu bar | pushed back below it automatically (standard macOS behavior) |
| Dark / light mode | ✅ |
| Position kept across launches | ✅ |

Conclusion: the `.statusBar`-level approach is technically sound.

## Technical rationale

### Data is already fresh enough

No changes are needed on the sampling side:

- Memory is sampled every 3 s; GPU every 2–59 s (configurable,
  `Sampling.intervals`); network every 2 s (see `SystemMonitor`).
- The key difference from widgets: the overlay reads `SystemMonitor`
  **directly, in-process**. No App Group JSON payload, no WidgetKit timeline
  budget — those constraints are bypassed entirely. A 10-second display just
  needs a timer/publish on the display path.

### Why the window stays frontmost

Windows at `.statusBar` level are treated like the menu bar / floating
panels, which are **outside Stage Manager's management**. They therefore stay
in front across app switches, full-screen apps, and Space changes. A
`nonactivatingPanel` additionally never takes focus. Both behaviors were
confirmed on real hardware.

### Reusable assets

- `MemoryWidgetView` / `GPUWidgetView` (in `SimplyBarWidgets.swift`) are plain
  SwiftUI views and can be embedded in the panel as-is.
- Window infrastructure exists: `SettingsWindowController` demonstrates the
  NSWindow + NSHostingController pattern.
- The production change is mostly additive; impact on existing code is small.

## Implementation plan

1. Port `OverlayWindow.swift` from `proto/1`; remove the temporary debug
   MenuBarExtra item.
2. Bind the overlay view to `SystemMonitor` in-process (reuse the existing
   sampling/publish plumbing) instead of placeholder strings.
3. Settings additions:
   - show/hide toggle (restore state on launch — "show overlay on launch").
   No dedicated refresh interval: the overlay shows the samples `SystemMonitor`
   takes for RAM and GPU at the pace those modules already run at (implemented
   after review — a second pace would only compete with the module settings;
   see "Interval alignment" below).
4. Position: keep the frame explicitly (saved on every move, restored on
   show) with a sane fallback on display reconfiguration (reposition to the
   default top-right spot on the main screen). The panel is never closed while
   the app runs — a closed window drops its saved frame — so the close button
   hides it and turns the setting off.
5. Refresh immediately after wake (same idea as the existing "refresh after
   wake" behavior, commit `0bea918`).

## Design considerations and edge cases

- **Display reconfiguration:** frame restoration after resolution changes or
  display disconnects is a known AppKit pitfall; the secondary-display case
  passed verification, but the fallback path must be designed explicitly.
- **Interval alignment (resolved during implementation):** the overlay has no
  pace of its own. It reads whatever samples arrive for RAM and GPU, at the
  modules' own paces — the same cost as showing both in the menu bar, which is
  on by default. A separate overlay interval was tried and removed: it either
  made the readouts refresh faster than the module settings asked for, or (as
  a floor) overrode the menu bar's own cadence.
- **Coexistence:** keep the desktop widgets unchanged; the overlay is a
  separate opt-in feature.
- **Energy:** a 10-second display timer is cheap; GPU read cost was already
  measured in the probe work (commit `2dd2fc6`).
- **Sleep / App Nap:** the timer stops during sleep; ensure an immediate
  refresh on wake.
- **UI polish (optional follow-ups):** click-through mode, vibrancy /
  translucency, size and position details, VoiceOver support.
- **App Store:** always-on-top windows are fine under the guidelines; removal
  of the temporary debug UI is mandatory.

## Acceptance criteria

- Stays frontmost under Stage Manager across app switches, full-screen apps,
  and Space changes (including secondary displays).
- RAM/GPU values refresh as the modules are sampled (the modules' own paces;
  the overlay adds no pace of its own).
- Position kept across launches; sane fallback on display reconfiguration.
- Show/hide toggle in Settings; the prototype's debug menu item removed.
- Coexists with the desktop widgets (both can be enabled at the same time).

## Open questions

- Click-through and vibrancy options.
- ~~GPU sampling floor vs. display interval~~ — resolved: the overlay follows
  the modules' paces and has no interval setting of its own.

## AI usage

Prepared with AI assistance (personal policy disclosure):

- Agent: OpenClaw ("さくら" / Sakura)
- Model: `unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M`
- The AI drafted this document and implemented the `proto/1` prototype. All
  hardware behavior claims were verified manually by the repository owner on
  real hardware.
