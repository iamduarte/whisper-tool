import Foundation

/// Captures microphone audio between `start()` and `stop()`.
public protocol AudioRecording: AnyObject {
    func start() throws
    /// Stops capture and returns everything recorded since `start()`.
    func stop() -> CapturedAudio
}

/// Puts text into whatever app currently has keyboard focus.
public protocol TextInserting: AnyObject {
    func insert(_ text: String) async throws
}

public enum DictationState: Equatable, Sendable {
    case idle
    case recording
    case transcribing
}

/// What happened to one dictation. Drives sounds and HUD messages.
public enum DictationOutcome: Equatable, Sendable {
    case inserted(String)
    /// Released before `minimumDuration`: an accidental tap.
    case discardedTooShort
    /// Nothing above the silence threshold was recorded.
    case discardedSilent
    /// Whisper returned nothing usable.
    case discardedEmpty
    /// The hotkey was used in a shortcut, so the recording was thrown away.
    case cancelled
    /// The selected model isn't downloaded yet.
    case modelMissing
    case failed(String)
}

/// The dictation state machine: hotkey events in, text pasted out.
///
/// Platform-independent. The macOS app supplies the recorder, inserter and
/// hotkey monitor; tests supply fakes.
@MainActor
public final class DictationController {
    public private(set) var state: DictationState = .idle {
        didSet { if state != oldValue { onStateChange?(state) } }
    }

    public var onStateChange: (@MainActor (DictationState) -> Void)?
    public var onOutcome: (@MainActor (DictationOutcome) -> Void)?

    private let recorder: AudioRecording
    private let transcriber: Transcribing
    private let inserter: TextInserting
    private let settings: @MainActor () -> AppSettings
    private let isModelAvailable: @MainActor () -> Bool
    private let sleeper: Sleeper

    /// Shorter presses are treated as accidental taps.
    public let minimumDuration: TimeInterval
    /// Recording auto-stops after this long, in case a key release was missed.
    public let maximumDuration: TimeInterval

    private var maxDurationTask: Task<Void, Never>?
    /// The running transcribe-and-insert step. Internal so tests can await it.
    private(set) var pipelineTask: Task<Void, Never>?

    public init(
        recorder: AudioRecording,
        transcriber: Transcribing,
        inserter: TextInserting,
        settings: @escaping @MainActor () -> AppSettings,
        isModelAvailable: @escaping @MainActor () -> Bool,
        minimumDuration: TimeInterval = 0.3,
        maximumDuration: TimeInterval = 5 * 60,
        sleeper: Sleeper = TaskSleeper()
    ) {
        self.recorder = recorder
        self.transcriber = transcriber
        self.inserter = inserter
        self.settings = settings
        self.isModelAvailable = isModelAvailable
        self.minimumDuration = minimumDuration
        self.maximumDuration = maximumDuration
        self.sleeper = sleeper
    }

    public func handle(_ event: HotkeyEvent) {
        let mode = settings().recordingMode
        switch (event, state) {
        case (.pressed, .idle):
            startRecording()
        case (.pressed, .recording) where mode == .toggle:
            finishRecording()
        case (.released, .recording) where mode == .pushToTalk:
            finishRecording()
        case (.cancelled, .recording):
            cancelRecording()
        default:
            // Presses during transcription, releases in toggle mode, etc.
            break
        }
    }

    /// Stops any recording in progress without transcribing it.
    public func cancelRecording() {
        guard state == .recording else { return }
        maxDurationTask?.cancel()
        _ = recorder.stop()
        state = .idle
        onOutcome?(.cancelled)
    }

    // MARK: - Private

    private func startRecording() {
        guard isModelAvailable() else {
            onOutcome?(.modelMissing)
            return
        }
        do {
            try recorder.start()
        } catch {
            onOutcome?(.failed(error.localizedDescription))
            return
        }
        state = .recording

        let transcriber = self.transcriber
        Task.detached(priority: .userInitiated) { await transcriber.prewarm() }

        let limit = maximumDuration
        let sleeper = self.sleeper
        maxDurationTask = Task { [weak self] in
            do { try await sleeper.sleep(seconds: limit) } catch { return }
            guard !Task.isCancelled, let self, self.state == .recording else { return }
            self.finishRecording()
        }
    }

    private func finishRecording() {
        guard state == .recording else { return }
        maxDurationTask?.cancel()
        let audio = recorder.stop()

        guard audio.duration >= minimumDuration else {
            state = .idle
            onOutcome?(.discardedTooShort)
            return
        }

        state = .transcribing
        let options = settings().transcriptionOptions
        let transcriber = self.transcriber
        let inserter = self.inserter

        pipelineTask = Task { [weak self] in
            let outcome: DictationOutcome
            do {
                let samples = await Task.detached(priority: .userInitiated) {
                    AudioProcessing.prepareForWhisper(audio)
                }.value
                if AudioProcessing.isSilent(samples) {
                    outcome = .discardedSilent
                } else {
                    let result = try await transcriber.transcribe(samples, options: options)
                    let text = TranscriptCleaner.clean(result.text)
                    if text.isEmpty {
                        outcome = .discardedEmpty
                    } else {
                        try await inserter.insert(text)
                        outcome = .inserted(text)
                    }
                }
            } catch {
                outcome = .failed(error.localizedDescription)
            }
            guard let self else { return }
            self.state = .idle
            self.onOutcome?(outcome)
        }
    }
}
