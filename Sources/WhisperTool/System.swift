#if os(macOS)
import AppKit
import ApplicationServices
import AVFoundation
import ServiceManagement

/// Microphone and Accessibility permission checks.
///
/// Accessibility covers both reading the global hotkey and posting the
/// Cmd+V that pastes the transcript. Note that an ad-hoc-signed app gets a
/// new identity on every rebuild, so macOS forgets the grant. See README.
enum Permissions {
    enum MicrophoneStatus: Equatable {
        case notDetermined, granted, denied
    }

    static var microphoneStatus: MicrophoneStatus {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .granted
        case .notDetermined: return .notDetermined
        default: return .denied
        }
    }

    static func requestMicrophone() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default:
            openPrivacyPane("Privacy_Microphone")
            return false
        }
    }

    static var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    /// Adds the app to the Accessibility list and shows the system prompt,
    /// which has an "Open System Settings" button. If the app is already in
    /// the list (prompt suppressed), open the pane directly instead.
    @MainActor static func promptForAccessibility() {
        // The value of kAXTrustedCheckOptionPrompt, spelled out to avoid
        // touching an imported mutable C global.
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options), promptedForAccessibility {
            openPrivacyPane("Privacy_Accessibility")
        }
        promptedForAccessibility = true
    }

    @MainActor private static var promptedForAccessibility = false

    static func openPrivacyPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Launch at login through the modern `SMAppService` API (macOS 13+).
enum LoginItem {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}

/// Short system sounds for recording start/stop and errors.
enum Sounds {
    static func play(_ name: String, enabled: Bool) {
        guard enabled else { return }
        NSSound(named: NSSound.Name(name))?.play()
    }

    static let start = "Tink"
    static let stop = "Pop"
    static let error = "Basso"
}
#endif
