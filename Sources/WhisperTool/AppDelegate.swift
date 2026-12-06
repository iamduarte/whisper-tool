#if os(macOS)
import AppKit
import WhisperCore

/// Composition root: builds the object graph and connects the core state
/// machine to the macOS pieces (hotkey, mic, paste, menu, HUD).
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model: AppModel
    private let recorder: MicrophoneRecorder
    private let inserter: PasteboardInserter
    private let hud: HUDController

    private var lifecycle: ModelLifecycle!
    private var controller: DictationController!
    private var hotkeys: HotkeyMonitor!
    private var statusItem: StatusItemController!
    private var settingsWindow: SettingsWindowController!

    /// Delay before the HUD and start sound appear, so using the hotkey in
    /// a shortcut (Right ⌘ + Tab) doesn't flash or beep.
    private let feedbackDelay: TimeInterval = 0.25

    override init() {
        model = AppModel()
        recorder = MicrophoneRecorder()
        inserter = PasteboardInserter()
        hud = HUDController()
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let settings = model.settings

        let providers = model.providers
        lifecycle = ModelLifecycle(
            model: settings.model,
            keepWarm: settings.keepModelWarmSeconds,
            loader: { try await providers.load($0) }
        )
        let lifecycle = self.lifecycle!
        Task { [model] in
            await lifecycle.setStateHandler { state in
                Task { @MainActor in model.modelState = state }
            }
        }

        inserter.shouldRestoreClipboard = { [model] in model.settings.restoreClipboard }

        controller = DictationController(
            recorder: recorder,
            transcriber: lifecycle,
            inserter: inserter,
            settings: { [model] in model.settings },
            isModelAvailable: { [model] in model.isSelectedModelInstalled }
        )
        controller.onStateChange = { [weak self] in self?.dictationStateChanged($0) }
        controller.onOutcome = { [weak self] in self?.handle($0) }
        controller.onProcessed = { [weak self] in self?.archive($0) }

        recorder.onLevel = { [weak self] level in
            MainActor.assumeIsolated { self?.hud.updateLevel(level) }
        }

        hotkeys = HotkeyMonitor(trigger: settings.hotkey) { [weak self] event in
            self?.controller.handle(event)
        }
        hotkeys.start()

        settingsWindow = SettingsWindowController(model: model)
        statusItem = StatusItemController(model: model) { [weak self] in
            self?.settingsWindow.show()
        }

        model.onSettingsChanged = { [weak self] old, new in
            self?.settingsChanged(from: old, to: new)
        }
        model.onAccessibilityGranted = { [weak self] in
            // Global monitors installed before the grant may never fire.
            self?.hotkeys.start()
            self?.statusItem.update()
        }
        model.onModelInstalled = { [weak self] installed in
            guard let self, installed.id == self.model.settings.modelID else { return }
            self.applyModelSettings(preload: true)
        }

        // Load the model now, so the first dictation doesn't wait for it.
        applyModelSettings(preload: true)

        if model.microphone == .notDetermined {
            model.requestMicrophone()
        }
        if model.needsSetup {
            settingsWindow.show()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotkeys?.stop()
        controller?.cancelRecording()
    }

    /// Re-launching the app (e.g. from Finder) opens Settings, since there's
    /// no window to bring forward otherwise.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settingsWindow.show()
        return true
    }

    // MARK: - Reacting to state

    private func settingsChanged(from old: AppSettings, to new: AppSettings) {
        if old.hotkey != new.hotkey {
            controller.cancelRecording()
            hotkeys.trigger = new.hotkey
        }
        if old.modelID != new.modelID {
            // Swap models right away rather than on the next dictation.
            applyModelSettings(preload: true)
        } else if old.keepLoaded != new.keepLoaded {
            // Switching to Always loads the model if it isn't loaded yet.
            applyModelSettings(preload: new.keepLoaded == .always)
        }
        if !new.showRecordingHUD {
            hud.hide()
        }
        statusItem.update()
    }

    /// Points the lifecycle at the selected model and keep-loaded time and,
    /// if `preload` and the model is installed, loads it in the background.
    /// With a timed keep-loaded setting, a preloaded model unloads after that
    /// time unless it's used. "Unload right away" never preloads: the model
    /// would be freed again immediately.
    private func applyModelSettings(preload: Bool) {
        let settings = model.settings
        let selected = settings.model
        let keepWarm = settings.keepModelWarmSeconds
        let shouldLoad = preload && keepWarm > 0 && model.isSelectedModelInstalled
        let lifecycle = self.lifecycle!
        Task {
            await lifecycle.configure(model: selected, keepWarm: keepWarm)
            if shouldLoad { await lifecycle.prewarm() }
        }
    }

    private func dictationStateChanged(_ state: DictationState) {
        model.dictationState = state
        statusItem.update()
        let settings = model.settings

        switch state {
        case .recording:
            if settings.showRecordingHUD {
                hud.showListening(after: feedbackDelay)
            }
            if settings.playSounds {
                DispatchQueue.main.asyncAfter(deadline: .now() + feedbackDelay) { [weak self] in
                    MainActor.assumeIsolated {
                        guard self?.model.dictationState == .recording else { return }
                        Sounds.play(Sounds.start, enabled: true)
                    }
                }
            }
        case .transcribing:
            Sounds.play(Sounds.stop, enabled: settings.playSounds)
            if settings.showRecordingHUD {
                hud.showTranscribing()
            }
        case .idle:
            break // outcome handler decides what the HUD shows next
        }
    }

    /// Saves the dictation as a test clip when "Save recordings" is on.
    /// Taps and cancelled recordings aren't worth keeping.
    private func archive(_ dictation: ProcessedDictation) {
        let settings = model.settings
        guard settings.saveRecordings else { return }
        switch dictation.outcome {
        case .cancelled, .discardedTooShort, .modelMissing: return
        default: break
        }
        let metadata = RecordingArchive.metadata(for: dictation, model: settings.model)
        Task.detached(priority: .utility) {
            do {
                try RecordingArchive().save(dictation.audio, metadata: metadata)
            } catch {
                NSLog("Whisper Tool: couldn't save recording: %@", String(describing: error))
            }
        }
    }

    private func handle(_ outcome: DictationOutcome) {
        let settings = model.settings
        switch outcome {
        case .inserted, .cancelled, .discardedTooShort:
            hud.hide()
        case .discardedSilent, .discardedEmpty:
            if settings.showRecordingHUD {
                hud.showMessage("Didn't catch that", isError: false, duration: 1.5)
            } else {
                hud.hide()
            }
        case .modelMissing:
            Sounds.play(Sounds.error, enabled: settings.playSounds)
            hud.showMessage("Download a speech model first", isError: true)
            settingsWindow.show()
        case .failed(let message):
            Sounds.play(Sounds.error, enabled: settings.playSounds)
            // Errors always show, even with the HUD turned off.
            hud.showMessage(message, isError: true, duration: 4)
            model.refreshPermissions()
            if model.needsSetup {
                settingsWindow.show()
            }
        }
        statusItem.update()
    }
}
#endif
