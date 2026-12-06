import Foundation

/// Saves dictations as test clips, for comparing models on real speech.
///
/// Each dictation becomes three files with the same timestamp name:
/// - `<name>.wav`: the microphone audio at its original sample rate
///   (16-bit), so later changes to resampling can be re-tested;
/// - `<name>.txt`: what was transcribed;
/// - `<name>.json`: model, language setting, timings and outcome.
///
/// To score models, copy `<name>.txt` to `<name>.ref.txt` and correct it to
/// what you actually said. `wt-bench --compare <folder>` then reports each
/// model's word error rate against the corrected references.
public struct RecordingArchive: Sendable {
    public let directory: URL

    public init(directory: URL = RecordingArchive.defaultDirectory) {
        self.directory = directory
    }

    /// ~/Library/Application Support/WhisperTool/Recordings on macOS.
    public static var defaultDirectory: URL {
        ModelStore.defaultDirectory
            .deletingLastPathComponent()
            .appendingPathComponent("Recordings", isDirectory: true)
    }

    public struct Metadata: Codable, Equatable, Sendable {
        public var date: Date
        public var modelID: String
        public var engine: String
        /// "auto" or a language code, as set in the app.
        public var languageSetting: String
        /// The language the model reported, if it ran.
        public var language: String?
        public var decoding: String
        public var outcome: String
        public var audioSeconds: Double
        public var transcriptionSeconds: Double
        public var text: String

        public init(
            date: Date, modelID: String, engine: String, languageSetting: String, language: String?,
            decoding: String, outcome: String, audioSeconds: Double, transcriptionSeconds: Double, text: String
        ) {
            self.date = date
            self.modelID = modelID
            self.engine = engine
            self.languageSetting = languageSetting
            self.language = language
            self.decoding = decoding
            self.outcome = outcome
            self.audioSeconds = audioSeconds
            self.transcriptionSeconds = transcriptionSeconds
            self.text = text
        }
    }

    /// Builds the metadata for a processed dictation.
    public static func metadata(for dictation: ProcessedDictation, model: CatalogModel, date: Date = Date()) -> Metadata {
        let languageSetting: String
        switch dictation.options.language {
        case .fixed(let code): languageSetting = code
        case .detect: languageSetting = "auto"
        }
        let decoding: String
        switch dictation.options.strategy {
        case .greedy: decoding = "greedy"
        case .beamSearch(let size): decoding = "beam\(size)"
        }
        return Metadata(
            date: date,
            modelID: model.id,
            engine: model.engine.rawValue,
            languageSetting: languageSetting,
            language: dictation.transcription?.language,
            decoding: decoding,
            outcome: outcomeName(dictation.outcome),
            audioSeconds: dictation.audio.duration,
            transcriptionSeconds: dictation.transcriptionSeconds,
            text: dictation.transcription.map { TranscriptCleaner.clean($0.text) } ?? ""
        )
    }

    /// Writes the clip and returns the URL of its .wav file.
    @discardableResult
    public func save(_ audio: CapturedAudio, metadata: Metadata) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let base = directory.appendingPathComponent(Self.fileName(for: metadata.date))
        let wav = base.appendingPathExtension("wav")
        try WAVFile.encodePCM16(audio.samples, sampleRate: Int(audio.sampleRate.rounded())).write(to: wav)
        try Data((metadata.text + "\n").utf8).write(to: base.appendingPathExtension("txt"))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(metadata).write(to: base.appendingPathExtension("json"))
        return wav
    }

    /// A saved clip and, if the user wrote one, its reference transcript.
    public struct Clip: Equatable, Sendable {
        public var audioURL: URL
        public var reference: String?
        public var name: String { audioURL.deletingPathExtension().lastPathComponent }
    }

    /// Every .wav in `directory`, oldest first, with `<name>.ref.txt` if present.
    public static func clips(in directory: URL) throws -> [Clip] {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        return files
            .filter { $0.pathExtension.lowercased() == "wav" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { wav in
                let refURL = wav.deletingPathExtension().appendingPathExtension("ref.txt")
                let reference = (try? String(contentsOf: refURL, encoding: .utf8))?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return Clip(audioURL: wav, reference: reference?.isEmpty == false ? reference : nil)
            }
    }

    /// "2026-12-06_14-03-22-123", sortable and unique per millisecond.
    static func fileName(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss-SSS"
        return formatter.string(from: date)
    }

    static func outcomeName(_ outcome: DictationOutcome) -> String {
        switch outcome {
        case .inserted: return "inserted"
        case .discardedTooShort: return "tooShort"
        case .discardedSilent: return "silent"
        case .discardedEmpty: return "empty"
        case .cancelled: return "cancelled"
        case .modelMissing: return "modelMissing"
        case .failed(let message): return "failed: \(message)"
        }
    }
}
