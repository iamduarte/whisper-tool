import Foundation

/// Anything that can turn 16 kHz mono samples into text.
public protocol Transcribing: AnyObject, Sendable {
    /// Starts loading the model in the background, if it isn't loaded yet,
    /// so it's ready by the time the user stops talking.
    func prewarm() async
    func transcribe(_ samples: [Float], options: TranscriptionOptions) async throws -> Transcription
}

/// Suspends for a duration. Injected so tests can control time.
public protocol Sleeper: Sendable {
    func sleep(seconds: TimeInterval) async throws
}

public struct TaskSleeper: Sleeper {
    public init() {}
    public func sleep(seconds: TimeInterval) async throws {
        try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
    }
}

/// Owns the speech model's memory: loads it on first use (or ahead of time
/// via `prewarm()`), keeps it warm for a while after each use, then unloads
/// it so an idle app holds close to no RAM or GPU memory (see "Resource
/// lifecycle" in the design doc). A `keepWarm` of `.infinity` never unloads.
///
/// Engine-agnostic: the loader decides how a catalog model is loaded, and
/// the loaded model serializes its own inference.
public actor ModelLifecycle: Transcribing {
    public typealias Loader = @Sendable (CatalogModel) async throws -> LoadedSpeechModel

    public enum State: Equatable, Sendable {
        case unloaded
        case loading
        case loaded
    }

    public private(set) var state: State = .unloaded {
        didSet { if state != oldValue { onStateChange?(state) } }
    }

    private let loader: Loader
    private let sleeper: Sleeper

    private var selectedModel: CatalogModel
    private var keepWarm: TimeInterval
    private var model: LoadedSpeechModel?
    private var loadTask: Task<LoadedSpeechModel, Error>?
    private var unloadTask: Task<Void, Never>?
    private var activeTranscriptions = 0
    private var onStateChange: (@Sendable (State) -> Void)?

    public init(
        model: CatalogModel,
        keepWarm: TimeInterval,
        sleeper: Sleeper = TaskSleeper(),
        loader: @escaping Loader
    ) {
        self.selectedModel = model
        self.keepWarm = keepWarm
        self.sleeper = sleeper
        self.loader = loader
    }

    public func setStateHandler(_ handler: (@Sendable (State) -> Void)?) {
        onStateChange = handler
    }

    /// Applies new settings. Switching to a different model unloads the
    /// current one; the new one loads on the next `prewarm()` or use.
    public func configure(model: CatalogModel, keepWarm: TimeInterval) {
        self.keepWarm = keepWarm
        if model != selectedModel {
            selectedModel = model
            unloadNow()
        } else if self.model != nil, activeTranscriptions == 0 {
            scheduleUnload()
        }
    }

    public func prewarm() async {
        cancelScheduledUnload()
        _ = try? await loadedModel()
        if activeTranscriptions == 0 { scheduleUnload() }
    }

    public func transcribe(_ samples: [Float], options: TranscriptionOptions) async throws -> Transcription {
        cancelScheduledUnload()
        activeTranscriptions += 1
        defer {
            activeTranscriptions -= 1
            if activeTranscriptions == 0 { scheduleUnload() }
        }
        let model = try await loadedModel()
        return try await model.transcribe(samples, options: options)
    }

    /// Frees the model immediately, unless a transcription is running.
    public func unloadNow() {
        cancelScheduledUnload()
        guard activeTranscriptions == 0 else { return }
        loadTask?.cancel()
        loadTask = nil
        model = nil
        state = .unloaded
    }

    // MARK: - Private

    private func loadedModel() async throws -> LoadedSpeechModel {
        if let model { return model }
        if let loadTask { return try await loadTask.value }

        let selected = selectedModel
        let loader = self.loader
        state = .loading
        let task = Task { try await loader(selected) }
        loadTask = task
        do {
            let loaded = try await task.value
            // A configure()/unloadNow() during loading replaced loadTask; drop the stale result.
            guard loadTask == task else { throw CancellationError() }
            loadTask = nil
            model = loaded
            state = .loaded
            return loaded
        } catch {
            if loadTask == task {
                loadTask = nil
                state = .unloaded
            }
            throw error
        }
    }

    private func scheduleUnload() {
        cancelScheduledUnload()
        guard model != nil || loadTask != nil else { return }
        // Kept loaded for good ("Always").
        guard keepWarm.isFinite else { return }
        let delay = keepWarm
        let sleeper = self.sleeper
        unloadTask = Task {
            do { try await sleeper.sleep(seconds: delay) } catch { return }
            guard !Task.isCancelled else { return }
            // Runs on this actor (the Task inherits its isolation).
            self.unloadIfIdle()
        }
    }

    private func unloadIfIdle() {
        guard activeTranscriptions == 0 else { return }
        unloadTask = nil
        unloadNow()
    }

    private func cancelScheduledUnload() {
        unloadTask?.cancel()
        unloadTask = nil
    }
}
