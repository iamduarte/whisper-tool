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
/// All whisper.cpp work runs on one serial dispatch queue, off Swift's
/// cooperative thread pool, because loading and inference block for seconds.
public actor ModelLifecycle: Transcribing {
    public typealias Loader = @Sendable (URL) throws -> SpeechModel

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
    private let queue = DispatchQueue(label: "whisper-tool.inference", qos: .userInitiated)

    private var modelURL: URL
    private var keepWarm: TimeInterval
    private var model: SpeechModelBox?
    private var loadTask: Task<SpeechModelBox, Error>?
    private var unloadTask: Task<Void, Never>?
    private var activeTranscriptions = 0
    private var onStateChange: (@Sendable (State) -> Void)?

    public init(
        modelURL: URL,
        keepWarm: TimeInterval,
        sleeper: Sleeper = TaskSleeper(),
        loader: @escaping Loader = { url in try WhisperSpeechModel(modelURL: url) }
    ) {
        self.modelURL = modelURL
        self.keepWarm = keepWarm
        self.sleeper = sleeper
        self.loader = loader
    }

    public func setStateHandler(_ handler: (@Sendable (State) -> Void)?) {
        onStateChange = handler
    }

    /// Applies new settings. Switching to a different model file unloads the
    /// current one; the new one loads on the next `prewarm()` or use.
    public func configure(modelURL: URL, keepWarm: TimeInterval) {
        self.keepWarm = keepWarm
        if modelURL != self.modelURL {
            self.modelURL = modelURL
            unloadNow()
        } else if model != nil, activeTranscriptions == 0 {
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
        let box = try await loadedModel()
        return try await runOnQueue { try box.model.transcribe(samples, options: options) }
    }

    /// Frees the model immediately, unless a transcription is running.
    public func unloadNow() {
        cancelScheduledUnload()
        guard activeTranscriptions == 0 else { return }
        loadTask?.cancel()
        loadTask = nil
        if let box = model {
            model = nil
            // Free on the inference queue so whisper_free never races a load.
            queue.async { withExtendedLifetime(box) {} }
        }
        state = .unloaded
    }

    // MARK: - Private

    private func loadedModel() async throws -> SpeechModelBox {
        if let model { return model }
        if let loadTask { return try await loadTask.value }

        let url = modelURL
        let loader = self.loader
        state = .loading
        let task = Task { () throws -> SpeechModelBox in
            try await self.runOnQueue { SpeechModelBox(try loader(url)) }
        }
        loadTask = task
        do {
            let box = try await task.value
            // A configure()/unloadNow() during loading replaced loadTask; drop the stale result.
            guard loadTask == task else { throw CancellationError() }
            loadTask = nil
            model = box
            state = .loaded
            return box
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

    private func runOnQueue<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try work() })
            }
        }
    }
}

/// Lets a non-Sendable model cross into the inference queue. Safe because
/// `ModelLifecycle` only touches the model from that one serial queue.
final class SpeechModelBox: @unchecked Sendable {
    let model: SpeechModel
    init(_ model: SpeechModel) { self.model = model }
}
