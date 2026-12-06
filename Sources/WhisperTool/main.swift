#if os(macOS)
import AppKit

// Menu-bar-only app: no Dock icon, no main window (LSUIElement in Info.plist,
// plus .accessory here for `swift run` during development).
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) {
        app.run()
    }
}
#else
import Foundation

// The app is macOS-only. On other platforms this target builds to a stub
// so `swift build` and `swift test` work for the cross-platform core.
FileHandle.standardError.write(Data("WhisperTool is a macOS app. Use wt-bench to try transcription on this platform.\n".utf8))
exit(1)
#endif
