import XCTest
@testable import WhisperCore

final class HotkeyTrackerTests: XCTestCase {
    // Raw flag words as macOS reports them in flagsChanged events.
    private let rightCommand: UInt = 0x0010_0000 | 0x10
    private let leftCommand: UInt = 0x0010_0000 | 0x08
    private let rightOption: UInt = 0x0008_0000 | 0x40
    private let leftOption: UInt = 0x0008_0000 | 0x20
    private let shift: UInt = 0x0002_0000 | 0x02
    private let fn: UInt = 0x0080_0000
    private let capsLock: UInt = 0x0001_0000

    func testPressAndReleaseOfTrigger() {
        var t = ModifierHotkeyTracker(trigger: .rightCommand)
        XCTAssertEqual(t.handleFlagsChanged(modifierFlags: rightCommand), .pressed)
        XCTAssertTrue(t.isHeld)
        XCTAssertEqual(t.handleFlagsChanged(modifierFlags: 0), .released)
        XCTAssertFalse(t.isHeld)
    }

    func testLeftSideKeyDoesNotTrigger() {
        var t = ModifierHotkeyTracker(trigger: .rightCommand)
        XCTAssertNil(t.handleFlagsChanged(modifierFlags: leftCommand))
        XCTAssertNil(t.handleFlagsChanged(modifierFlags: 0))

        var o = ModifierHotkeyTracker(trigger: .rightOption)
        XCTAssertNil(o.handleFlagsChanged(modifierFlags: leftOption))
    }

    func testEachTriggerUsesItsOwnKey() {
        var o = ModifierHotkeyTracker(trigger: .rightOption)
        XCTAssertNil(o.handleFlagsChanged(modifierFlags: rightCommand))
        XCTAssertNil(o.handleFlagsChanged(modifierFlags: 0))
        XCTAssertEqual(o.handleFlagsChanged(modifierFlags: rightOption), .pressed)

        var f = ModifierHotkeyTracker(trigger: .fn)
        XCTAssertEqual(f.handleFlagsChanged(modifierFlags: fn), .pressed)
        XCTAssertEqual(f.handleFlagsChanged(modifierFlags: 0), .released)
    }

    func testKeyDownWhileHeldCancelsAndSuppressesRelease() {
        var t = ModifierHotkeyTracker(trigger: .rightCommand)
        XCTAssertEqual(t.handleFlagsChanged(modifierFlags: rightCommand), .pressed)
        XCTAssertEqual(t.handleKeyDown(), .cancelled)
        XCTAssertNil(t.handleKeyDown(), "only one cancel per hold")
        XCTAssertNil(t.handleFlagsChanged(modifierFlags: 0), "release after a chord is not a dictation")
        // Next clean press works again.
        XCTAssertEqual(t.handleFlagsChanged(modifierFlags: rightCommand), .pressed)
        XCTAssertEqual(t.handleFlagsChanged(modifierFlags: 0), .released)
    }

    func testKeyDownWhenNotHeldIsIgnored() {
        var t = ModifierHotkeyTracker(trigger: .rightCommand)
        XCTAssertNil(t.handleKeyDown())
    }

    func testAddingAnotherModifierWhileHeldCancels() {
        var t = ModifierHotkeyTracker(trigger: .rightCommand)
        XCTAssertEqual(t.handleFlagsChanged(modifierFlags: rightCommand), .pressed)
        XCTAssertEqual(t.handleFlagsChanged(modifierFlags: rightCommand | shift), .cancelled)
        XCTAssertNil(t.handleFlagsChanged(modifierFlags: rightCommand))
        XCTAssertNil(t.handleFlagsChanged(modifierFlags: 0))
    }

    func testModifierAlreadyHeldBeforeTriggerDoesNotCancel() {
        var t = ModifierHotkeyTracker(trigger: .rightCommand)
        XCTAssertNil(t.handleFlagsChanged(modifierFlags: shift))
        XCTAssertEqual(t.handleFlagsChanged(modifierFlags: shift | rightCommand), .pressed)
        XCTAssertNil(t.handleFlagsChanged(modifierFlags: rightCommand), "releasing shift is harmless")
        XCTAssertEqual(t.handleFlagsChanged(modifierFlags: 0), .released)
    }

    func testCapsLockToggleWhileHeldIsNotAChord() {
        var t = ModifierHotkeyTracker(trigger: .rightOption)
        XCTAssertEqual(t.handleFlagsChanged(modifierFlags: rightOption), .pressed)
        XCTAssertNil(t.handleFlagsChanged(modifierFlags: rightOption | capsLock))
        XCTAssertEqual(t.handleFlagsChanged(modifierFlags: capsLock), .released)
    }

    func testChangingTriggerResetsState() {
        var t = ModifierHotkeyTracker(trigger: .rightCommand)
        _ = t.handleFlagsChanged(modifierFlags: rightCommand)
        t.trigger = .rightOption
        XCTAssertFalse(t.isHeld)
        XCTAssertNil(t.handleFlagsChanged(modifierFlags: 0))
    }
}
