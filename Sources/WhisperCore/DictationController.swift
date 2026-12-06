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

/// One dictation that reached the transcription step, for saving test clips.
public struct ProcessedDictation: Sendable {
    /// What the microphone captured, at its own sample rate (including the
    /// release tail).
    public var audio: CapturedAudio
    /// What the model returned, before cleanup. Nil if it was silent or failed.
    public var transcription: Transcription?
    public var outcome: DictationOutcome
    /// Time spent in the model, in seconds. 0 if it never ran.
    public var transcriptionSeconds: TimeInterval
    public var options: TranscriptionOptions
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
    /// Called after each dictation that got past the too-short check.
    public var onProcessed: (@MainActor (ProcessedDictation) -> Void)?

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
    /// Recording continues this long after the key is released, so the last
    /// word isn't clipped by letting go a little early.
    public let releaseTail: TimeInterval

    private var maxDurationTask: Task<Void, Never>?
    private var tailTask: Task<Void, Never>?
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
        releaseTail: TimeInterval = 0.2,
        sleeper: Sleeper = TaskSleeper()
    ) {
        self.recorder = recorder
        self.transcriber = transcriber
        self.inserter = inserter
        self.settings = settings
        self.isModelAvailable = isModelAvailable
        self.minimumDuration = minimumDuration
        self.maximumDuration = maximumDuration
        self.releaseTail = max(0, releaseTail)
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
        tailTask?.cancel()
        tailTask = nil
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

    /// Key released (or pressed again in toggle mode): keep recording for
    /// `releaseTail`, then stop and transcribe. State stays `.recording`
    /// during the tail, so a shortcut chord can still cancel.
    private func finishRecording() {
        guard state == .recording, tailTask == nil else { return }
        maxDurationTask?.cancel()
        guard releaseTail > 0 else {
            stopAndTranscribe(tail: 0)
            return
        }
        let sleeper = self.sleeper
        let tail = releaseTail
        tailTask = Task { [weak self] in
            do { try await sleeper.sleep(seconds: tail) } catch { return }
            guard !Task.isCancelled, let self, self.state == .recording else { return }
            self.tailTask = nil
            self.stopAndTranscribe(tail: tail)
        }
    }

    private func stopAndTranscribe(tail: TimeInterval) {
        let audio = recorder.stop()

        // The tail doesn't count towards the accidental-tap threshold.
        guard audio.duration - tail >= minimumDuration else {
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
            var transcription: Transcription?
            var modelSeconds: TimeInterval = 0
            do {
                let samples = await Task.detached(priority: .userInitiated) {
                    AudioProcessing.prepareForWhisper(audio)
                }.value
                if AudioProcessing.isSilent(samples) {
                    outcome = .discardedSilent
                } else {
                    let started = Date()
                    let result = try await transcriber.transcribe(samples, options: options)
                    modelSeconds = Date().timeIntervalSince(started)
                    transcription = result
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
            self.onProcessed?(ProcessedDictation(
                audio: audio,
                transcription: transcription,
                outcome: outcome,
                transcriptionSeconds: modelSeconds,
                options: options
            ))
        }
    }
}
