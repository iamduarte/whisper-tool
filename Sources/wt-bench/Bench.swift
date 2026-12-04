// wt-bench: transcribe a WAV file and report timings.
//
//   swift run -c release wt-bench [options] <file.wav>
//
// Options:
//   --model <id|path>   Catalog id (e.g. large-v3-turbo, small) looked up in
//                       the app's model folder, or a path to a ggml .bin file.
//                       Default: large-v3-turbo.
//   --language <code>   Whisper language code. Default: en.
//   --greedy            Greedy decoding instead of beam search (5 beams).
//   --cpu               Disable the GPU (Metal).
//   --runs <n>          Transcribe n times to see warm timings. Default: 3.
//   --download          Download the catalog model first if it's missing.

import Foundation
import WhisperCore

struct Options {
    var model = WhisperModel.default.id
    var language = "en"
    var greedy = false
    var useGPU = true
    var runs = 3
    var download = false
    var file: String?
}

func usage() -> Never {
    let ids = WhisperModel.catalog.map(\.id).joined(separator: ", ")
    fputs("""
    usage: wt-bench [--model <id|path>] [--language <code>] [--greedy] [--cpu] [--runs <n>] [--download] <file.wav>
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
        case "--cpu": o.useGPU = false
        case "--runs":
            guard let runs = Int(value()) else { usage() }
            o.runs = runs
        case "--download": o.download = true
        case "-h", "--help": usage()
        default:
            if arg.hasPrefix("-") || o.file != nil { usage() }
            o.file = arg
        }
    }
    if o.file == nil { usage() }
    return o
}

func seconds(since start: DispatchTime) -> Double {
    Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e9
}

func fmt(_ value: Double, _ digits: Int = 2) -> String {
    String(format: "%.\(digits)f", value)
}

@main
struct Bench {
    static func main() async {
        let options = parse(Array(CommandLine.arguments.dropFirst()))
        let store = ModelStore()

        let modelURL: URL
        if let catalogModel = WhisperModel.withID(options.model) {
            if options.download && !store.isDownloaded(catalogModel) {
                await download(catalogModel, into: store)
            }
            modelURL = store.url(for: catalogModel)
        } else {
            modelURL = URL(fileURLWithPath: options.model)
        }

        do {
            try run(options, modelURL: modelURL)
        } catch {
            fputs("error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    static func download(_ model: WhisperModel, into store: ModelStore) async {
        print("Downloading \(model.fileName) (\(model.formattedSize)) to \(store.directory.path)")
        let reporter = ProgressPrinter()
        do {
            try await ModelDownloader(store: store).download(model) { reporter.report($0) }
        } catch {
            fputs("download failed: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    static func run(_ options: Options, modelURL: URL) throws {
        let audio = try WAVFile.read(contentsOf: URL(fileURLWithPath: options.file!))
        let samples = AudioProcessing.prepareForWhisper(audio)
        let audioSeconds = Double(samples.count) / AudioProcessing.whisperSampleRate

        let decoding = DecodingOptions(strategy: options.greedy ? .greedy : .beamSearch(beamSize: 5))
        print("model:    \(modelURL.lastPathComponent)")
        print("audio:    \(fmt(audioSeconds)) s (source \(Int(audio.sampleRate)) Hz)")
        print("decoding: \(options.greedy ? "greedy" : "beam search x5"), \(decoding.threads) threads, \(options.useGPU ? "GPU" : "CPU only")")

        let loadStart = DispatchTime.now()
        let model = try WhisperSpeechModel(modelURL: modelURL, useGPU: options.useGPU, options: decoding)
        print("load:     \(fmt(seconds(since: loadStart))) s")

        var timings: [Double] = []
        for run in 1...max(1, options.runs) {
            let start = DispatchTime.now()
            let text = try model.transcribe(samples, language: options.language)
            let elapsed = seconds(since: start)
            timings.append(elapsed)
            print("run \(run):    \(fmt(elapsed)) s  (\(fmt(elapsed / audioSeconds, 3))x realtime)")
            if run == 1 { print("text:     \(text)") }
        }
        if timings.count > 1 {
            let warm = timings.dropFirst()
            print("warm avg: \(fmt(warm.reduce(0, +) / Double(warm.count))) s")
        }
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
