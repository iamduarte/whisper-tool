#if os(macOS)
import AppKit
import SwiftUI
import WhisperCore

/// Hosts the settings UI in a regular window. Also serves as first-run
/// setup: missing permissions and models are listed at the top.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let model: AppModel
    private var window: NSWindow?
    private var permissionTimer: Timer?

    init(model: AppModel) {
        self.model = model
    }

    func show() {
        let window = self.window ?? makeWindow()
        self.window = window
        model.refreshPermissions()
        model.refreshInstalledModels()
        startPermissionPolling()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingController(rootView: SettingsView().environmentObject(model))
        let window = NSWindow(contentViewController: hosting)
        window.title = "Whisper Tool"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        return window
    }

    /// macOS sends no notification when Accessibility is granted, so poll
    /// once a second, but only while this window is open.
    private func startPermissionPolling() {
        permissionTimer?.invalidate()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.refreshPermissions() }
        }
    }

    nonisolated func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated {
            permissionTimer?.invalidate()
            permissionTimer = nil
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Form {
            if model.needsSetup {
                SetupSection()
            }
            DictationSection()
            ModelSection()
            GeneralSection()
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .frame(minHeight: 560)
    }
}

// MARK: - Setup

private struct SetupSection: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Section {
            SetupRow(
                done: model.microphone == .granted,
                title: "Microphone access",
                detail: "Needed to hear you.",
                actionTitle: model.microphone == .denied ? "Open Settings" : "Allow",
                action: { model.requestMicrophone() }
            )
            SetupRow(
                done: model.accessibilityGranted,
                title: "Accessibility access",
                detail: "Needed for the global hotkey and to paste text. Turn on Whisper Tool in the list that opens.",
                actionTitle: "Open Settings",
                action: { model.requestAccessibility() }
            )
            SetupRow(
                done: model.isSelectedModelInstalled,
                title: "Speech model",
                detail: "\(model.selectedModel.displayName), \(model.selectedModel.formattedSize). One-time download, then everything runs offline.",
                actionTitle: model.isDownloading(model.selectedModel) ? "Downloading…" : "Download",
                action: { model.startDownload(model.selectedModel) }
            )
            .disabled(model.isDownloading(model.selectedModel))
        } header: {
            Text("Finish setting up")
        }
    }
}

private struct SetupRow: View {
    let done: Bool
    let title: String
    let detail: String
    let actionTitle: String
    let action: @MainActor () -> Void

    var body: some View {
        HStack(alignment: .top) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(done ? Color.green : Color.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !done {
                Button(actionTitle, action: action)
            }
        }
    }
}

// MARK: - Dictation

private struct DictationSection: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Section("Dictation") {
            Picker("Hotkey", selection: $model.settings.hotkey) {
                ForEach(HotkeyTrigger.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            Picker("Mode", selection: $model.settings.recordingMode) {
                ForEach(RecordingMode.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            Picker("Language", selection: $model.settings.languageCode) {
                Text(Language.auto.name).tag(Language.auto.code)
                Divider()
                ForEach(Language.featured) { Text($0.name).tag($0.code) }
                Divider()
                ForEach(Language.all.dropFirst(Language.featured.count)) { Text($0.name).tag($0.code) }
            }
            Picker(selection: $model.settings.decoding) {
                ForEach(DecodingMode.allCases, id: \.self) { Text($0.displayName).tag($0) }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Decoding")
                    Text("Accurate compares 5 candidate transcripts. Fast takes the first.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle("Play sounds", isOn: $model.settings.playSounds)
            Toggle("Show recording indicator", isOn: $model.settings.showRecordingHUD)
            Toggle("Restore clipboard after pasting", isOn: $model.settings.restoreClipboard)
        }
    }
}

// MARK: - Model

private struct ModelSection: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Section {
            ForEach(SpeechEngine.allCases, id: \.self) { engine in
                let models = model.availableModels.filter { $0.engine == engine }
                if !models.isEmpty {
                    Text(engine.displayName).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(models) { entry in
                        ModelRow(entry: entry)
                    }
                }
            }
            if model.selectedModel.engine == .parakeet {
                Text("Parakeet picks the language itself: Auto can't limit it to English, Portuguese, Ukrainian and German, and a fixed language only sets the alphabet (Latin or Cyrillic). The Decoding setting doesn't apply.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Picker(selection: $model.settings.keepLoaded) {
                ForEach(KeepLoaded.choices, id: \.self) { Text($0.displayName).tag($0) }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Keep model loaded")
                    Text(keepLoadedHint)
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Speech model")
        } footer: {
            HStack {
                Text(memoryLabel).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Show Models Folder") { model.revealModelsFolder() }
                    .buttonStyle(.link)
                    .font(.caption)
            }
        }
    }

    private var keepLoadedHint: String {
        switch model.settings.keepLoaded {
        case .always:
            return "Loaded at launch and kept in memory (\(model.selectedModel.formattedSize)) for the fastest dictation."
        case .minutes(0):
            return "Loaded only while dictating. Uses the least memory, but every dictation waits for the model to load."
        default:
            return "Loaded at launch and freed after this long without use. Frees memory when idle."
        }
    }

    private var memoryLabel: String {
        switch model.modelState {
        case .unloaded: return "Model not in memory."
        case .loading: return "Loading model…"
        case .loaded: return "Model loaded and ready."
        }
    }
}

private struct ModelRow: View {
    @EnvironmentObject private var model: AppModel
    let entry: CatalogModel

    private var isSelected: Bool { model.settings.modelID == entry.id }
    private var isInstalled: Bool { model.installedModelIDs.contains(entry.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Button {
                    model.settings.modelID = entry.id
                } label: {
                    HStack(alignment: .firstTextBaseline) {
                        Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.displayName).fontWeight(isSelected ? .semibold : .regular)
                            Text("\(entry.summary) \(entry.formattedSize).")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                actions
            }
            if let progress = model.downloads[entry.id] {
                ProgressView(value: progress.fraction) {
                    Text(progressLabel(progress)).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let error = model.downloadErrors[entry.id] {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
    }

    @ViewBuilder private var actions: some View {
        if model.isDownloading(entry) {
            Button("Cancel") { model.cancelDownload(entry) }
        } else if isInstalled {
            Button(role: .destructive) {
                model.deleteModel(entry)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Delete this model from disk")
        } else {
            Button("Download") { model.startDownload(entry) }
        }
    }

    private func progressLabel(_ p: DownloadProgress) -> String {
        switch p.phase {
        case .verifying:
            return "Verifying…"
        case .downloading:
            let done = ByteCountFormatter.string(fromByteCount: p.bytesReceived, countStyle: .file)
            return "\(done) of \(entry.formattedSize)"
        }
    }
}

// MARK: - General

private struct GeneralSection: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Section("General") {
            Toggle("Launch at login", isOn: Binding(
                get: { model.launchAtLogin },
                set: { model.setLaunchAtLogin($0) }
            ))
            if let error = model.launchAtLoginError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            Toggle(isOn: $model.settings.saveRecordings) {
                Text("Save recordings for testing")
                Text("Keeps each dictation's audio and text on this Mac, to compare models with wt-bench --compare.")
            }
            if model.settings.saveRecordings {
                Button("Show Recordings") {
                    let folder = RecordingArchive.defaultDirectory
                    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(folder)
                }
            }
            LabeledContent("Version", value: Bundle.main.appVersion)
        }
    }
}

extension Bundle {
    var appVersion: String {
        let short = infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = infoDictionary?["CFBundleVersion"] as? String
        return build.map { "\(short) (\($0))" } ?? short
    }
}
#endif
