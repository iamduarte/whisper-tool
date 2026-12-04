import Foundation
import CWhisper

/// A loaded speech-recognition model. Calls are blocking and must not run
/// concurrently on the same instance. `ModelLifecycle` guarantees that.
public protocol SpeechModel: AnyObject {
    /// Transcribes 16 kHz mono Float32 samples. `language` is a Whisper code like "en".
    func transcribe(_ samples: [Float], language: String) throws -> String
}

public enum WhisperError: Error, Equatable, LocalizedError {
    case modelFileMissing(path: String)
    case modelLoadFailed(path: String)
    case unsupportedLanguage(String)
    case transcriptionFailed(code: Int32)

    public var errorDescription: String? {
        switch self {
        case .modelFileMissing(let path): return "Model file not found at \(path). Download it from Settings."
        case .modelLoadFailed(let path): return "Couldn't load the speech model at \(path). The file may be corrupt. Try downloading it again."
        case .unsupportedLanguage(let code): return "Whisper doesn't support the language code \"\(code)\"."
        case .transcriptionFailed(let code): return "Transcription failed (whisper.cpp error \(code))."
        }
    }
}

/// Decoding settings for whisper.cpp.
public struct DecodingOptions: Sendable, Equatable {
    public enum Strategy: Sendable, Equatable {
        case greedy
        case beamSearch(beamSize: Int)
    }

    public var strategy: Strategy
    public var threads: Int

    public init(strategy: Strategy = .beamSearch(beamSize: 5), threads: Int = DecodingOptions.defaultThreadCount) {
        self.strategy = strategy
        self.threads = threads
    }

    /// With Metal doing the heavy lifting, a few CPU threads are enough.
    /// More threads mostly add scheduling overhead.
    public static var defaultThreadCount: Int {
        max(1, min(8, ProcessInfo.processInfo.activeProcessorCount - 2))
    }

    /// Beam search with 5 beams, the same default as whisper.cpp's own CLI.
    /// Turbo's decoder is small, so the accuracy gain costs little time.
    public static let `default` = DecodingOptions()
}

/// whisper.cpp context wrapper. One instance holds one model in memory
/// (on the GPU on Apple Silicon). Freed on deinit.
public final class WhisperSpeechModel: SpeechModel, @unchecked Sendable {
    private let context: OpaquePointer
    public let options: DecodingOptions

    /// Shortest input passed to whisper.cpp. Very short clips are padded
    /// with silence, which Whisper handles better than sub-second input.
    static let minimumSamples = Int(AudioProcessing.whisperSampleRate) // 1 second

    public init(modelURL: URL, useGPU: Bool = true, options: DecodingOptions = .default) throws {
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
        self.options = options
    }

    deinit {
        whisper_free(context)
    }

    public func transcribe(_ samples: [Float], language: String) throws -> String {
        guard whisper_lang_id(language) >= 0 else {
            throw WhisperError.unsupportedLanguage(language)
        }

        var params: whisper_full_params
        switch options.strategy {
        case .greedy:
            params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        case .beamSearch(let beamSize):
            params = whisper_full_default_params(WHISPER_SAMPLING_BEAM_SEARCH)
            params.beam_search.beam_size = Int32(beamSize)
        }
        params.n_threads = Int32(options.threads)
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

        var input = samples
        if input.count < Self.minimumSamples {
            input.append(contentsOf: repeatElement(0, count: Self.minimumSamples - input.count))
        }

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
        return TranscriptCleaner.clean(segments: segments)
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
