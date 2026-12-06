// wt-bench: transcribe a WAV file and report timings.
//
//   swift run -c release wt-bench [options] <file.wav>
//   swift run -c release wt-bench --compare <folder> [--models a,b] [options]
//
// Options:
//   --model <id|path>   Catalog id (e.g. large-v3-turbo, small, or on macOS
//                       parakeet-tdt-0.6b-v3, parakeet-ultra), installed where
//                       the app keeps it, or a path to a ggml .bin file.
//                       Default: large-v3-turbo.
//   --language <code>   Whisper language code, or "auto" to detect among
//                       English, Portuguese, Ukrainian and German. Default: auto.
//   --greedy            Greedy decoding instead of beam search (5 beams).
//   --audio-ctx <n>     Encoder context in 20 ms units (1500 = 30 s, the
//                       default). "fit" sizes it to the clip.
//   --cpu               Disable the GPU (Metal).
//   --runs <n>          Transcribe n times to see warm timings. Default: 3.
//   --download          Download the catalog model first if it's missing.
//
// Compare mode:
//   --compare <folder>  Transcribe every .wav in the folder (e.g. recordings
//                       saved by the app) with each model, and report the
//                       word error rate where <clip>.ref.txt exists.
//   --models <a,b,...>  Catalog ids or ggml .bin paths. Default: large-v3-turbo,
//                       plus parakeet-ultra on macOS.

import Foundation
import SpeechEngines
import WhisperCore

struct Options {
    var model = CatalogModel.default.id
    var language = Language.auto.code
    var greedy = false
    /// nil: Whisper default. -1: fit to the clip.
    var audioContext: Int?
    var useGPU = true
    var runs = 3
    var download = false
    var file: String?
    var compareFolder: String?
    var models: [String]?
}

func usage() -> Never {
    let ids = CatalogModel.catalog.map(\.id).joined(separator: ", ")
    fputs("""
    usage: wt-bench [--model <id|path>] [--language <code|auto>] [--greedy] [--audio-ctx <n|fit>] [--cpu] [--runs <n>] [--download] <file.wav>
           wt-bench --compare <folder> [--models <id,id,...>] [--language <code|auto>] [--greedy] [--cpu] [--download]
    catalog models: \(ids)

    """, stderr)
    exit(2)
}

func parse(_ args: [String]) -> Options {
    var o = Options()
    var it = args.makeIterator()
    func value() -> String {
        guard let v = it.next() else { usage() }
        return v
    }
    while let arg = it.next() {
        switch arg {
        case "--model": o.model = value()
        case "--language": o.language = value()
        case "--greedy": o.greedy = true
        case "--audio-ctx":
            let v = value()
            if v == "fit" {
                o.audioContext = -1
            } else {
                guard let n = Int(v), n > 0 else { usage() }
                o.audioContext = n
            }
        case "--cpu": o.useGPU = false
        case "--runs":
            guard let runs = Int(value()) else { usage() }
            o.runs = runs
        case "--download": o.download = true
        case "--compare": o.compareFolder = value()
        case "--models":
            o.models = value().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        case "-h", "--help": usage()
        default:
            if arg.hasPrefix("-") || o.file != nil { usage() }
            o.file = arg
        }
    }
    if (o.file == nil) == (o.compareFolder == nil) { usage() }
    return o
}

func seconds(since start: DispatchTime) -> Double {
    Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e9
}

/// Encoder context covering the clip plus a little headroom, in 20 ms
/// units, capped at Whisper's 1500 (30 s).
func fittedAudioContext(seconds: Double) -> Int {
    min(1500, Int((seconds + 1) * 50))
}

func fmt(_ value: Double, _ digits: Int = 2) -> String {
    String(format: "%.\(digits)f", value)
}

@main
struct Bench {
    static func main() async {
        let options = parse(Array(CommandLine.arguments.dropFirst()))
        let store = ModelStore()
        let providers = Engines.providers(whisperStore: store, useGPU: options.useGPU)

        do {
            if let folder = options.compareFolder {
                try await Compare.run(options, folder: URL(fileURLWithPath: folder), providers: providers)
            } else if let catalogModel = CatalogModel.withID(options.model) {
                guard providers.supports(catalogModel) else {
                    throw ModelProviderError.engineUnavailable(catalogModel.engine)
                }
                if options.download && !providers.isInstalled(catalogModel) {
                    try await download(catalogModel, with: providers)
                }
                switch catalogModel.engine {
                case .whisper:
                    try runWhisper(options, modelURL: store.url(for: catalogModel))
                case .parakeet:
                    try await runOther(options, model: catalogModel, providers: providers)
                }
            } else {
                try runWhisper(options, modelURL: URL(fileURLWithPath: options.model))
            }
        } catch {
            fputs("error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    static func download(_ model: CatalogModel, with providers: ModelProviders) async throws {
        print("Downloading \(model.displayName) (\(model.formattedSize))")
        let reporter = ProgressPrinter()
        try await providers.download(model) { reporter.report($0) }
    }

    static func loadAudio(_ options: Options) throws -> (samples: [Float], seconds: Double, sourceRate: Double) {
        let audio = try WAVFile.read(contentsOf: URL(fileURLWithPath: options.file!))
        let samples = AudioProcessing.prepareForWhisper(audio)
        return (samples, Double(samples.count) / AudioProcessing.whisperSampleRate, audio.sampleRate)
    }

    static func transcriptionOptions(_ options: Options, audioSeconds: Double) -> TranscriptionOptions {
        let language: LanguageMode = options.language == Language.auto.code
            ? .detect(among: Language.featured.map(\.code))
            : .fixed(options.language)
        var transcription = TranscriptionOptions(language: language, strategy: options.greedy ? .greedy : .accurate)
        if let context = options.audioContext {
            transcription.audioContext = context < 0 ? fittedAudioContext(seconds: audioSeconds) : context
        }
        return transcription
    }

    /// whisper.cpp directly, to report its per-step timings.
    static func runWhisper(_ options: Options, modelURL: URL) throws {
        let audio = try loadAudio(options)
        let transcription = transcriptionOptions(options, audioSeconds: audio.seconds)

        let threads = WhisperSpeechModel.defaultThreadCount
        print("model:    \(modelURL.lastPathComponent)")
        print("audio:    \(fmt(audio.seconds)) s (source \(Int(audio.sourceRate)) Hz)")
        print("language: \(options.language == Language.auto.code ? "auto (en/pt/uk/de)" : options.language)")
        print("decoding: \(options.greedy ? "greedy" : "beam search x5"), \(threads) threads, \(options.useGPU ? "GPU" : "CPU only")")
        print("audioctx: \(transcription.audioContext == 0 ? "1500 (full 30 s)" : "\(transcription.audioContext)")")

        let loadStart = DispatchTime.now()
        let model = try WhisperSpeechModel(modelURL: modelURL, useGPU: options.useGPU, threads: threads)
        print("load:     \(fmt(seconds(since: loadStart))) s")

        var timings: [Double] = []
        for run in 1...max(1, options.runs) {
            model.resetTimings()
            let start = DispatchTime.now()
            let result = try model.transcribe(audio.samples, options: transcription)
            let elapsed = seconds(since: start)
            timings.append(elapsed)
            var line = "run \(run):    \(fmt(elapsed)) s  (\(fmt(elapsed / audio.seconds, 3))x realtime)"
            if let t = model.timings() {
                line += "  encoder \(fmt(t.encodeMilliseconds, 0)) ms/pass"
                line += ", decoder \(fmt(t.decodeMilliseconds, 1)) ms/step"
                if t.batchDecodeMilliseconds > 0 { line += ", batch \(fmt(t.batchDecodeMilliseconds, 1)) ms/step" }
            }
            print(line)
            if run == 1 {
                print("detected: \(result.language)")
                print("text:     \(result.text)")
            }
        }
        printWarmAverage(timings)
    }

    /// Any other engine (Parakeet), through the same path the app uses.
    static func runOther(_ options: Options, model: CatalogModel, providers: ModelProviders) async throws {
        let audio = try loadAudio(options)
        let transcription = transcriptionOptions(options, audioSeconds: audio.seconds)

        print("model:    \(model.displayName) (\(model.engine.displayName))")
        print("audio:    \(fmt(audio.seconds)) s (source \(Int(audio.sourceRate)) Hz)")
        print("language: \(options.language == Language.auto.code ? "auto (model decides)" : "\(options.language) (alphabet hint only)")")

        let loadStart = DispatchTime.now()
        let loaded = try await providers.load(model)
        print("load:     \(fmt(seconds(since: loadStart))) s")

        var timings: [Double] = []
        for run in 1...max(1, options.runs) {
            let start = DispatchTime.now()
            let result = try await loaded.transcribe(audio.samples, options: transcription)
            let elapsed = seconds(since: start)
            timings.append(elapsed)
            print("run \(run):    \(fmt(elapsed)) s  (\(fmt(elapsed / audio.seconds, 3))x realtime)")
            if run == 1 { print("text:     \(result.text)") }
        }
        printWarmAverage(timings)
    }

    static func printWarmAverage(_ timings: [Double]) {
        guard timings.count > 1 else { return }
        let warm = timings.dropFirst()
        print("warm avg: \(fmt(warm.reduce(0, +) / Double(warm.count))) s")
    }
}

/// Prints download progress once per whole percent.
final class ProgressPrinter: @unchecked Sendable {
    private let lock = NSLock()
    private var lastPercent = -1

    func report(_ p: DownloadProgress) {
        let percent = p.phase == .verifying ? 101 : Int(p.fraction * 100)
        lock.lock()
        defer { lock.unlock() }
        guard percent != lastPercent else { return }
        lastPercent = percent
        print(percent > 100 ? "  verifying…" : "  \(percent)%")
    }
}
