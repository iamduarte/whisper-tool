import Foundation
import SpeechEngines
import WhisperCore

/// `wt-bench --compare`: runs several models over the same clips and scores
/// them against hand-corrected references.
enum Compare {
    /// A model to compare: a catalog model, or a ggml file given by path.
    struct Contender {
        var name: String
        var catalogModel: CatalogModel?
        var path: URL?
    }

    struct ClipResult {
        var text: String
        var seconds: Double
        var wer: WordErrorRate.Result?
    }

    static func run(_ options: Options, folder: URL, providers: ModelProviders) async throws {
        let models = try resolveModels(options, providers: providers)
        let clips = try RecordingArchive.clips(in: folder)
        guard !clips.isEmpty else {
            print("No .wav files in \(folder.path)")
            return
        }
        let audio = try clips.map { clip -> (samples: [Float], seconds: Double) in
            let samples = AudioProcessing.prepareForWhisper(try WAVFile.read(contentsOf: clip.audioURL))
            return (samples, Double(samples.count) / AudioProcessing.whisperSampleRate)
        }
        let withReference = clips.filter { $0.reference != nil }.count
        print("\(clips.count) clips (\(fmt(audio.map(\.seconds).reduce(0, +), 1)) s of audio), \(withReference) with a .ref.txt")
        print("language: \(options.language == Language.auto.code ? "auto" : options.language), decoding: \(options.greedy ? "greedy" : "beam search x5")")

        // results[model][clip]
        var results: [[ClipResult]] = []
        var loadTimes: [Double] = []
        for model in models {
            if let catalogModel = model.catalogModel, options.download, !providers.isInstalled(catalogModel) {
                try await Bench.download(catalogModel, with: providers)
            }
            print("\nloading \(model.name)…")
            let start = DispatchTime.now()
            let loaded: LoadedSpeechModel
            if let catalogModel = model.catalogModel {
                loaded = try await providers.load(catalogModel)
            } else {
                loaded = try await WhisperRunner.load(modelURL: model.path!, useGPU: options.useGPU)
            }
            loadTimes.append(seconds(since: start))

            // One untimed pass so the first clip isn't charged for warm-up
            // (Metal shader compilation, Core ML caches).
            _ = try await loaded.transcribe(audio[0].samples, options: Bench.transcriptionOptions(options, audioSeconds: audio[0].seconds))

            var perClip: [ClipResult] = []
            for (index, clip) in clips.enumerated() {
                let clipStart = DispatchTime.now()
                let transcription = try await loaded.transcribe(
                    audio[index].samples,
                    options: Bench.transcriptionOptions(options, audioSeconds: audio[index].seconds))
                let text = TranscriptCleaner.clean(transcription.text)
                let wer = clip.reference.map { WordErrorRate.compute(reference: $0, hypothesis: text) }
                perClip.append(ClipResult(text: text, seconds: seconds(since: clipStart), wer: wer))
                fputs("  \(index + 1)/\(clips.count)\r", stderr)
            }
            results.append(perClip)
        }

        let width = max(models.map(\.name.count).max() ?? 0, 5)
        func pad(_ s: String) -> String { s.padding(toLength: width, withPad: " ", startingAt: 0) }

        print("")
        for (index, clip) in clips.enumerated() {
            print("── \(clip.name)  (\(fmt(audio[index].seconds, 1)) s)")
            if let reference = clip.reference { print("   \(pad("ref"))  \(String(repeating: " ", count: 20))\(reference)") }
            for (m, model) in models.enumerated() {
                let r = results[m][index]
                let wer = r.wer.map { "WER " + percent($0.rate) } ?? "         "
                print("   \(pad(model.name))  \(fmt(r.seconds)) s  \(wer)  \(r.text)")
            }
        }

        print("\n\(pad("model"))  load     avg time  speed      WER (all clips with a reference)")
        let totalAudio = audio.map(\.seconds).reduce(0, +)
        for (m, model) in models.enumerated() {
            let times = results[m].map(\.seconds)
            let total = times.reduce(0, +)
            let wer = results[m].compactMap(\.wer).reduce(WordErrorRate.Result.zero, +)
            let werText = wer.referenceWords > 0
                ? "\(percent(wer.rate))  (\(wer.errors) errors / \(wer.referenceWords) words)"
                : "no references"
            print("\(pad(model.name))  \(fmt(loadTimes[m], 1)) s    \(fmt(total / Double(times.count))) s    \(fmt(totalAudio / total, 1))x rt    \(werText)")
        }
        if withReference == 0 {
            print("\nTo score accuracy, copy <clip>.txt to <clip>.ref.txt and fix it to what was said.")
        }
    }

    static func resolveModels(_ options: Options, providers: ModelProviders) throws -> [Contender] {
        let ids = options.models ?? defaultModelIDs(providers)
        return try ids.map { id in
            guard let model = CatalogModel.withID(id) else {
                let url = URL(fileURLWithPath: id)
                guard FileManager.default.fileExists(atPath: url.path) else { throw CompareError.unknownModel(id) }
                return Contender(name: url.deletingPathExtension().lastPathComponent, path: url)
            }
            guard providers.supports(model) else {
                throw ModelProviderError.engineUnavailable(model.engine)
            }
            guard options.download || providers.isInstalled(model) else {
                throw CompareError.notInstalled(id)
            }
            return Contender(name: model.id, catalogModel: model)
        }
    }

    static func defaultModelIDs(_ providers: ModelProviders) -> [String] {
        [CatalogModel.default, .parakeetUltra].filter(providers.supports).map(\.id)
    }

    static func percent(_ rate: Double) -> String {
        String(format: "%5.1f%%", rate * 100)
    }
}

enum CompareError: Error, LocalizedError {
    case unknownModel(String)
    case notInstalled(String)

    var errorDescription: String? {
        switch self {
        case .unknownModel(let id):
            let ids = CatalogModel.catalog.map(\.id).joined(separator: ", ")
            return "\"\(id)\" is neither a catalog model nor a file. Catalog models: \(ids)"
        case .notInstalled(let id):
            return "\(id) isn't installed. Download it in the app, or add --download."
        }
    }
}
