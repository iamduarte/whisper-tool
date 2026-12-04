#if os(macOS)
import AppKit
import WhisperCore

/// Watches the configured modifier key system-wide and reports
/// press/release/cancel. All decisions are made by `ModifierHotkeyTracker`.
///
/// Idle cost is near zero: macOS delivers `flagsChanged` events to the
/// monitor only when a modifier key changes, with no polling. The key-down
/// monitor used to spot shortcuts (Right ⌘ + Tab…) is only installed while
/// the trigger is held.
///
/// Global monitors need the Accessibility permission. Call `start()` again
/// after it's granted.
@MainActor
final class HotkeyMonitor {
    var trigger: HotkeyTrigger {
        get { tracker.trigger }
        set { tracker.trigger = newValue; removeChordMonitors() }
    }

    private var tracker: ModifierHotkeyTracker
    private let handler: @MainActor (HotkeyEvent) -> Void
    private var flagMonitors: [Any] = []
    private var chordMonitors: [Any] = []

    init(trigger: HotkeyTrigger, handler: @escaping @MainActor (HotkeyEvent) -> Void) {
        self.tracker = ModifierHotkeyTracker(trigger: trigger)
        self.handler = handler
    }

    func start() {
        stop()
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] event in
            let flags = UInt(event.modifierFlags.rawValue)
            MainActor.assumeIsolated { self?.handleFlags(flags) }
        }) {
            flagMonitors.append(global)
        }
        // Global monitors don't see events aimed at our own windows (Settings).
        if let local = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] event in
            let flags = UInt(event.modifierFlags.rawValue)
            MainActor.assumeIsolated { self?.handleFlags(flags) }
            return event
        }) {
            flagMonitors.append(local)
        }
    }

    func stop() {
        flagMonitors.forEach(NSEvent.removeMonitor)
        flagMonitors.removeAll()
        removeChordMonitors()
        tracker.reset()
    }

    private func handleFlags(_ flags: UInt) {
        dispatch(tracker.handleFlagsChanged(modifierFlags: flags))
    }

    private func handleChordInput() {
        dispatch(tracker.handleKeyDown())
    }

    private func dispatch(_ event: HotkeyEvent?) {
        guard let event else { return }
        switch event {
        case .pressed: installChordMonitors()
        case .released, .cancelled: removeChordMonitors()
        }
        handler(event)
    }

    private func installChordMonitors() {
        removeChordMonitors()
        let mask: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.handleChordInput() }
        }) {
            chordMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handleChordInput() }
            return event
        }) {
            chordMonitors.append(local)
        }
    }

    private func removeChordMonitors() {
        chordMonitors.forEach(NSEvent.removeMonitor)
        chordMonitors.removeAll()
    }
}
#endif
