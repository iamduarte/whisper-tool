#if os(macOS)
import AppKit
import Combine
import SpeechEngines
import WhisperCore

/// Observable app state shared by the menu, settings window and HUD.
/// Owns settings persistence, model downloads and permission status.
@MainActor
final class AppModel: ObservableObject {
    @Published var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            settingsStore.save(settings)
            onSettingsChanged?(oldValue, settings)
        }
    }

    @Published var dictationState: DictationState = .idle
    @Published var modelState: ModelLifecycle.State = .unloaded
    @Published private(set) var installedModelIDs: Set<String> = []
    @Published private(set) var downloads: [String: DownloadProgress] = [:]
    @Published private(set) var downloadErrors: [String: String] = [:]
    @Published private(set) var microphone: Permissions.MicrophoneStatus = .notDetermined
    @Published private(set) var accessibilityGranted = false
    @Published private(set) var launchAtLogin = false
    @Published var launchAtLoginError: String?

    /// Called after settings change, with (old, new).
    var onSettingsChanged: (@MainActor (AppSettings, AppSettings) -> Void)?
    /// Called when Accessibility flips from denied to granted.
    var onAccessibilityGranted: (@MainActor () -> Void)?
    /// Called after a model finished downloading and is installed.
    var onModelInstalled: (@MainActor (CatalogModel) -> Void)?

    /// Where Whisper models live (shown by "Show Models Folder").
    let modelStore: ModelStore
    /// Every engine in this build: Whisper, and Parakeet on macOS.
    let providers: ModelProviders
    private let settingsStore: SettingsStore
    private var downloadTasks: [String: Task<Void, Never>] = [:]

    init(settingsStore: SettingsStore = UserDefaultsSettingsStore(), modelStore: ModelStore = ModelStore()) {
        self.settingsStore = settingsStore
        self.modelStore = modelStore
        self.providers = Engines.providers(whisperStore: modelStore)
        self.settings = settingsStore.load()
        refreshInstalledModels()
        refreshPermissions()
        launchAtLogin = LoginItem.isEnabled
    }

    // MARK: - Derived state

    var selectedModel: CatalogModel { settings.model }

    /// Models whose engine this build can run, in display order.
    var availableModels: [CatalogModel] { providers.availableModels }

    var isSelectedModelInstalled: Bool {
        installedModelIDs.contains(settings.modelID)
    }

    var needsSetup: Bool {
        !isSelectedModelInstalled || !accessibilityGranted || microphone != .granted
    }

    /// One line for the top of the menu.
    var statusLine: String {
        switch dictationState {
        case .recording: return "Listening…"
        case .transcribing: return "Transcribing…"
        case .idle:
            if downloads[settings.modelID] != nil { return "Downloading model…" }
            if !isSelectedModelInstalled { return "Model not downloaded" }
            if microphone != .granted { return "Microphone access needed" }
            if !accessibilityGranted { return "Accessibility access needed" }
            let action = settings.recordingMode == .pushToTalk ? "Hold" : "Press"
            return "\(action) \(settings.hotkey.displayName) to dictate"
        }
    }

    // MARK: - Models

    func refreshInstalledModels() {
        installedModelIDs = Set(providers.installedModels().map(\.id))
    }

    func isDownloading(_ model: CatalogModel) -> Bool {
        downloads[model.id] != nil
    }

    func startDownload(_ model: CatalogModel) {
        guard downloadTasks[model.id] == nil else { return }
        downloadErrors[model.id] = nil
        downloads[model.id] = DownloadProgress(phase: .downloading, bytesReceived: 0, totalBytes: model.sizeBytes)

        let providers = self.providers
        let throttle = ProgressThrottle()
        let report: @Sendable (DownloadProgress) -> Void = { [weak self] progress in
            guard throttle.shouldReport(progress) else { return }
            Task { @MainActor in self?.applyProgress(progress, for: model.id) }
        }
        downloadTasks[model.id] = Task { [weak self] in
            do {
                try await providers.download(model, progress: report)
                self?.finishDownload(model, error: nil)
            } catch is CancellationError {
                self?.finishDownload(model, error: nil)
            } catch let error as URLError where error.code == .cancelled {
                self?.finishDownload(model, error: nil)
            } catch {
                self?.finishDownload(model, error: error)
            }
        }
    }

    func cancelDownload(_ model: CatalogModel) {
        downloadTasks[model.id]?.cancel()
    }

    func deleteModel(_ model: CatalogModel) {
        try? providers.delete(model)
        refreshInstalledModels()
    }

    func revealModelsFolder() {
        try? FileManager.default.createDirectory(at: modelStore.directory, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([modelStore.directory])
    }

    private func applyProgress(_ progress: DownloadProgress, for modelID: String) {
        // Ignore late updates that arrive after the download finished.
        guard downloads[modelID] != nil else { return }
        downloads[modelID] = progress
    }

    private func finishDownload(_ model: CatalogModel, error: Error?) {
        downloadTasks[model.id] = nil
        downloads[model.id] = nil
        if let error {
            downloadErrors[model.id] = error.localizedDescription
        }
        refreshInstalledModels()
        if error == nil, installedModelIDs.contains(model.id) {
            onModelInstalled?(model)
        }
    }

    // MARK: - Permissions

    func refreshPermissions() {
        microphone = Permissions.microphoneStatus
        let wasGranted = accessibilityGranted
        accessibilityGranted = Permissions.isAccessibilityTrusted
        if accessibilityGranted && !wasGranted {
            onAccessibilityGranted?()
        }
    }

    func requestMicrophone() {
        Task {
            _ = await Permissions.requestMicrophone()
            refreshPermissions()
        }
    }

    func requestAccessibility() {
        Permissions.promptForAccessibility()
    }

    // MARK: - Login item

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try LoginItem.setEnabled(enabled)
            launchAtLoginError = nil
        } catch {
            launchAtLoginError = error.localizedDescription
        }
        launchAtLogin = LoginItem.isEnabled
    }
}

/// Passes download progress through at most once per 0.5% to keep main-thread
/// updates rare during a multi-gigabyte download.
private final class ProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var lastPermille = -1
    private var lastPhase: DownloadProgress.Phase?

    func shouldReport(_ p: DownloadProgress) -> Bool {
        let permille = Int(p.fraction * 200)
        lock.lock()
        defer { lock.unlock() }
        guard permille != lastPermille || p.phase != lastPhase else { return false }
        lastPermille = permille
        lastPhase = p.phase
        return true
    }
}
#endif
