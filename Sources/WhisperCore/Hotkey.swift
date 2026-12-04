/// The key that triggers dictation.
///
/// Only single modifier keys are offered. They can be held for push-to-talk
/// without typing anything, and macOS reports them through `flagsChanged`
/// events, which cost nothing at idle (no polling).
public enum HotkeyTrigger: String, Codable, CaseIterable, Sendable {
    case rightCommand
    case rightOption
    case rightControl
    case fn

    public var displayName: String {
        switch self {
        case .rightCommand: return "Right ⌘ Command"
        case .rightOption: return "Right ⌥ Option"
        case .rightControl: return "Right ⌃ Control"
        case .fn: return "fn / 🌐 Globe"
        }
    }

    /// Bit in `NSEvent.modifierFlags.rawValue` / `CGEventFlags.rawValue` that is
    /// set while this specific key is held. The right-hand keys use the
    /// device-dependent `NX_DEVICER*KEYMASK` bits, which tell left from right.
    public var modifierMask: UInt {
        switch self {
        case .rightCommand: return 0x0000_0010 // NX_DEVICERCMDKEYMASK
        case .rightOption: return 0x0000_0040  // NX_DEVICERALTKEYMASK
        case .rightControl: return 0x0000_2000 // NX_DEVICERCTLKEYMASK
        case .fn: return 0x0080_0000           // NSEvent.ModifierFlags.function
        }
    }
}

public enum HotkeyEvent: Equatable, Sendable {
    case pressed
    case released
    /// The trigger was used as part of a shortcut (e.g. Right ⌘ + Tab), so
    /// whatever recording it started should be thrown away.
    case cancelled
}

/// Turns raw modifier-flag and key-down events into hotkey press/release.
///
/// Pure logic with no AppKit dependency, so it is unit-tested on any platform.
/// The macOS event monitor feeds it events and forwards what it returns.
public struct ModifierHotkeyTracker: Sendable {
    public var trigger: HotkeyTrigger {
        didSet { if trigger != oldValue { reset() } }
    }

    /// Device-independent ⇧ ⌃ ⌥ ⌘ bits (NSEvent.ModifierFlags .shift/.control/.option/.command).
    static let shiftControlOptionCommand: UInt = 0x0002_0000 | 0x0004_0000 | 0x0008_0000 | 0x0010_0000

    public private(set) var isHeld = false
    private var usedInChord = false
    private var lastFlags: UInt = 0

    public init(trigger: HotkeyTrigger) {
        self.trigger = trigger
    }

    /// Handles a `flagsChanged` event. `modifierFlags` is the raw flag word
    /// after the change.
    public mutating func handleFlagsChanged(modifierFlags: UInt) -> HotkeyEvent? {
        defer { lastFlags = modifierFlags }
        let down = modifierFlags & trigger.modifierMask != 0

        if down && !isHeld {
            isHeld = true
            usedInChord = false
            return .pressed
        }
        if !down && isHeld {
            isHeld = false
            if usedInChord {
                usedInChord = false
                return nil // already reported as .cancelled
            }
            return .released
        }
        if down && isHeld {
            // Trigger still held, another modifier went down: a chord such as
            // Right ⌘ + Shift. Releasing a different modifier is harmless.
            let newlyPressed = modifierFlags & ~lastFlags & Self.shiftControlOptionCommand
            if newlyPressed != 0 { return markChord() }
        }
        return nil
    }

    /// Handles a key-down of any non-modifier key.
    public mutating func handleKeyDown() -> HotkeyEvent? {
        isHeld ? markChord() : nil
    }

    public mutating func reset() {
        isHeld = false
        usedInChord = false
        lastFlags = 0
    }

    private mutating func markChord() -> HotkeyEvent? {
        guard !usedInChord else { return nil }
        usedInChord = true
        return .cancelled
    }
}
