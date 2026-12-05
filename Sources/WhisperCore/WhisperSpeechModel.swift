import Foundation
import CWhisper

/// Which language to transcribe in.
public enum LanguageMode: Sendable, Equatable {
    /// Always this Whisper language code, e.g. "pt".
    case fixed(String)
    /// Let Whisper pick, but only among these codes. Restricting the choice
    /// avoids classic short-clip mistakes such as Ukrainian heard as Russian
    /// or Portuguese as Spanish.
    case detect(among: [String])
}

/// How Whisper turns the audio into text.
public enum DecodingStrategy: Sendable, Equatable {
    /// Take the single most likely token each step.
    case greedy
    /// Keep `beamSize` candidate transcripts and return the best.
    case beamSearch(beamSize: Int)

    public static let accurate = DecodingStrategy.beamSearch(beamSize: 5)
}

/// Everything that can vary between two transcriptions with the same model.
public struct TranscriptionOptions: Sendable, Equatable {
    public var language: LanguageMode
    public var strategy: DecodingStrategy
    /// Encoder context to use, in units of 20 ms. 0 means Whisper's full
    /// 30-second window (1500). Smaller is faster but can cost accuracy.
    public var audioContext: Int

    public init(language: LanguageMode, strategy: DecodingStrategy = .accurate, audioContext: Int = 0) {
        self.language = language
        self.strategy = strategy
        self.audioContext = audioContext
    }
}

/// The text plus the language it was transcribed in (useful with `.detect`).
public struct Transcription: Sendable, Equatable {
    public var text: String
    public var language: String

    public init(text: String, language: String) {
        self.text = text
        self.language = language
    }
}

/// A loaded speech-recognition model. Calls are blocking and must not run
/// concurrently on the same instance. `ModelLifecycle` guarantees that.
public protocol SpeechModel: AnyObject {
    /// Transcribes 16 kHz mono Float32 samples.
    func transcribe(_ samples: [Float], options: TranscriptionOptions) throws -> Transcription
}

public enum WhisperError: Error, Equatable, LocalizedError {
    case modelFileMissing(path: String)
    case modelLoadFailed(path: String)
    case unsupportedLanguage(String)
    case languageDetectionFailed
    case transcriptionFailed(code: Int32)

    public var errorDescription: String? {
        switch self {
        case .modelFileMissing(let path): return "Model file not found at \(path). Download it from Settings."
        case .modelLoadFailed(let path): return "Couldn't load the speech model at \(path). The file may be corrupt. Try downloading it again."
        case .unsupportedLanguage(let code): return "Whisper doesn't support the language code \"\(code)\"."
        case .languageDetectionFailed: return "Couldn't detect the spoken language. Pick one in the menu."
        case .transcriptionFailed(let code): return "Transcription failed (whisper.cpp error \(code))."
        }
    }
}

/// Per-step timings of the last transcription, from whisper.cpp.
public struct WhisperTimings: Sendable, Equatable {
    /// Average time of one encoder pass (one per 30 s window, plus one for
    /// language detection).
    public var encodeMilliseconds: Double
    /// Average time of one decoder step.
    public var decodeMilliseconds: Double
    /// Average time of one batched decoder step (beam search).
    public var batchDecodeMilliseconds: Double
    /// Average time of one prompt-processing step.
    public var promptMilliseconds: Double
}

/// whisper.cpp context wrapper. One instance holds one model in memory
/// (on the GPU on Apple Silicon). Freed on deinit.
public final class WhisperSpeechModel: SpeechModel, @unchecked Sendable {
    private let context: OpaquePointer
    public let threads: Int

    /// Shortest input passed to whisper.cpp. Very short clips are padded
    /// with silence, which Whisper handles better than sub-second input.
    static let minimumSamples = Int(AudioProcessing.whisperSampleRate) // 1 second

    /// With Metal doing the heavy lifting, a few CPU threads are enough.
    /// More threads mostly add scheduling overhead.
    public static var defaultThreadCount: Int {
        max(1, min(8, ProcessInfo.processInfo.activeProcessorCount - 2))
    }

    public init(modelURL: URL, useGPU: Bool = true, threads: Int = WhisperSpeechModel.defaultThreadCount) throws {
        WhisperLogging.installOnce()
        let path = modelURL.path
        guard FileManager.default.fileExists(atPath: path) else {
            throw WhisperError.modelFileMissing(path: path)
        }
        var params = whisper_context_default_params()
        params.use_gpu = useGPU
        params.flash_attn = useGPU
        guard let ctx = whisper_init_from_file_with_params(path, params) else {
            throw WhisperError.modelLoadFailed(path: path)
        }
        self.context = ctx
        self.threads = max(1, threads)
    }

    deinit {
        whisper_free(context)
    }

    public func transcribe(_ samples: [Float], options: TranscriptionOptions) throws -> Transcription {
        var input = samples
        if input.count < Self.minimumSamples {
            input.append(contentsOf: repeatElement(0, count: Self.minimumSamples - input.count))
        }

        let language: String
        switch options.language {
        case .fixed(let code):
            guard whisper_lang_id(code) >= 0 else { throw WhisperError.unsupportedLanguage(code) }
            language = code
        case .detect(let candidates):
            language = try detectLanguage(input, among: candidates)
        }

        var params: whisper_full_params
        switch options.strategy {
        case .greedy:
            params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        case .beamSearch(let beamSize):
            params = whisper_full_default_params(WHISPER_SAMPLING_BEAM_SEARCH)
            params.beam_search.beam_size = Int32(max(1, beamSize))
        }
        params.n_threads = Int32(threads)
        params.translate = false
        params.no_context = true
        params.no_timestamps = true
        params.single_segment = false
        params.print_special = false
        params.print_progress = false
        params.print_realtime = false
        params.print_timestamps = false
        params.suppress_blank = true
        params.suppress_nst = true
        params.detect_language = false
        params.audio_ctx = Int32(max(0, options.audioContext))

        let result: Int32 = language.withCString { lang in
            params.language = lang
            return input.withUnsafeBufferPointer { buffer in
                whisper_full(context, params, buffer.baseAddress, Int32(buffer.count))
            }
        }
        guard result == 0 else {
            throw WhisperError.transcriptionFailed(code: result)
        }

        let count = whisper_full_n_segments(context)
        var segments: [String] = []
        segments.reserveCapacity(Int(count))
        for i in 0..<count {
            if let text = whisper_full_get_segment_text(context, i) {
                segments.append(String(cString: text))
            }
        }
        return Transcription(text: TranscriptCleaner.clean(segments: segments), language: language)
    }

    /// Scores every language on the first 30 s, then returns the most likely
    /// of `candidates`. Costs one extra encoder pass. With no usable
    /// candidates, Whisper's overall pick is returned.
    private func detectLanguage(_ samples: [Float], among candidates: [String]) throws -> String {
        let melResult = samples.withUnsafeBufferPointer { buffer in
            whisper_pcm_to_mel(context, buffer.baseAddress, Int32(buffer.count), Int32(threads))
        }
        guard melResult == 0 else { throw WhisperError.languageDetectionFailed }

        var probabilities = [Float](repeating: 0, count: Int(whisper_lang_max_id()) + 1)
        let top = whisper_lang_auto_detect(context, 0, Int32(threads), &probabilities)
        guard top >= 0 else { throw WhisperError.languageDetectionFailed }

        let scored = candidates.compactMap { code -> (code: String, p: Float)? in
            let id = Int(whisper_lang_id(code))
            guard id >= 0, id < probabilities.count else { return nil }
            return (code, probabilities[id])
        }
        if let best = scored.max(by: { $0.p < $1.p }) {
            return best.code
        }
        guard let fallback = whisper_lang_str(top) else { throw WhisperError.languageDetectionFailed }
        return String(cString: fallback)
    }

    /// Clears whisper.cpp's timing counters. Call before a transcription to
    /// read its timings afterwards with `timings()`.
    public func resetTimings() {
        whisper_reset_timings(context)
    }

    /// Averages since the last `resetTimings()`.
    public func timings() -> WhisperTimings? {
        // whisper_get_timings allocates with C++ `new` and has no matching
        // free function, so a tiny struct leaks per call. Only the benchmark
        // tool calls this.
        guard let t = whisper_get_timings(context) else { return nil }
        let v = t.pointee
        return WhisperTimings(
            encodeMilliseconds: Double(v.encode_ms),
            decodeMilliseconds: Double(v.decode_ms),
            batchDecodeMilliseconds: Double(v.batchd_ms),
            promptMilliseconds: Double(v.prompt_ms)
        )
    }
}

/// Routes whisper.cpp/ggml logging. Quiet by default: only warnings and
/// errors reach stderr. Set WHISPER_TOOL_VERBOSE=1 to see everything.
enum WhisperLogging {
    private static let install: Void = {
        let verbose = ProcessInfo.processInfo.environment["WHISPER_TOOL_VERBOSE"] == "1"
        if verbose {
            whisper_log_set(nil, nil) // whisper.cpp default: everything to stderr
        } else {
            whisper_log_set({ level, text, _ in
                guard level.rawValue >= GGML_LOG_LEVEL_WARN.rawValue,
                      level != GGML_LOG_LEVEL_CONT,
                      let text
                else { return }
                fputs(String(cString: text), stderr)
            }, nil)
        }
    }()

    static func installOnce() {
        _ = install
    }
}
