import Foundation

/// The speech-recognition engine that runs a model.
public enum SpeechEngine: String, Sendable, CaseIterable {
    /// whisper.cpp with Metal. Builds everywhere.
    case whisper
    /// NVIDIA Parakeet TDT through FluidAudio (Core ML, Neural Engine). macOS only.
    case parakeet

    public var displayName: String {
        switch self {
        case .whisper: return "Whisper"
        case .parakeet: return "Parakeet"
        }
    }
}

/// A downloadable speech model offered in Settings.
///
/// Only multilingual models are listed. Whisper's `.en` variants can't
/// transcribe Portuguese, Ukrainian or German at all.
public struct CatalogModel: Hashable, Identifiable, Sendable {
    /// Stable identifier stored in settings, e.g. "large-v3-turbo".
    public let id: String
    public let engine: SpeechEngine
    public let displayName: String
    /// One-line trade-off description shown in the model picker.
    public let summary: String
    /// Whisper: file name on Hugging Face and on disk, e.g.
    /// "ggml-large-v3-turbo.bin". Unused for Parakeet, whose files
    /// FluidAudio manages.
    public let fileName: String
    /// Whisper: exact size in bytes, used to validate downloads.
    /// Parakeet: approximate download size, for display only.
    public let sizeBytes: Int64
    /// Whisper: lowercase hex SHA-256 of the file (Hugging Face LFS oid).
    /// Empty for Parakeet.
    public let sha256: String

    public init(
        id: String,
        engine: SpeechEngine = .whisper,
        displayName: String,
        summary: String,
        fileName: String,
        sizeBytes: Int64,
        sha256: String
    ) {
        self.id = id
        self.engine = engine
        self.displayName = displayName
        self.summary = summary
        self.fileName = fileName
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
    }

    public var downloadURL: URL {
        CatalogModel.baseDownloadURL.appendingPathComponent(fileName)
    }

    /// Human-readable size, e.g. "1.6 GB". Approximate ("~480 MB") for
    /// Parakeet.
    public var formattedSize: String {
        let size = ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
        return engine == .whisper ? size : "~\(size)"
    }
}

extension CatalogModel {
    /// Models are downloaded straight from the whisper.cpp maintainers'
    /// Hugging Face repo. Change this to point at a company-controlled
    /// mirror if one is ever set up; file names must stay the same.
    public static let baseDownloadURL = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main")!

    public static let largeV3Turbo = CatalogModel(
        id: "large-v3-turbo",
        displayName: "Large v3 Turbo",
        summary: "Best accuracy, especially for non-English. Recommended.",
        fileName: "ggml-large-v3-turbo.bin",
        sizeBytes: 1_624_555_275,
        sha256: "1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69"
    )

    public static let largeV3TurboQ5 = CatalogModel(
        id: "large-v3-turbo-q5_0",
        displayName: "Large v3 Turbo (compact)",
        summary: "Quantized Turbo: about a third of the size, slightly lower accuracy.",
        fileName: "ggml-large-v3-turbo-q5_0.bin",
        sizeBytes: 574_041_195,
        sha256: "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"
    )

    public static let medium = CatalogModel(
        id: "medium",
        displayName: "Medium",
        summary: "Older mid-size model. Usually slower than Turbo, rarely better.",
        fileName: "ggml-medium.bin",
        sizeBytes: 1_533_763_059,
        sha256: "6c14d5adee5f86394037b4e4e8b59f1673b6cee10e3cf0b11bbdbee79c156208"
    )

    public static let small = CatalogModel(
        id: "small",
        displayName: "Small",
        summary: "Fast and light. Good for English, weaker for other languages.",
        fileName: "ggml-small.bin",
        sizeBytes: 487_601_967,
        sha256: "1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b"
    )

    public static let base = CatalogModel(
        id: "base",
        displayName: "Base",
        summary: "Fastest. Noticeably less accurate. Mostly for testing.",
        fileName: "ggml-base.bin",
        sizeBytes: 147_951_465,
        sha256: "60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe"
    )

    /// Parakeet TDT 0.6B v3 (NVIDIA), converted to Core ML by FluidAudio.
    public static let parakeetV3 = CatalogModel(
        id: "parakeet-tdt-0.6b-v3",
        engine: .parakeet,
        displayName: "Parakeet v3",
        summary: "Much faster, on the Neural Engine. Picks the language itself and can't be limited to EN/PT/UK/DE.",
        fileName: "",
        sizeBytes: 480_000_000,
        sha256: ""
    )

    /// Parakeet Ultra (moondream): a retrained v3, same languages and speed.
    public static let parakeetUltra = CatalogModel(
        id: "parakeet-ultra",
        engine: .parakeet,
        displayName: "Parakeet Ultra",
        summary: "Retrained Parakeet v3, reported more accurate at the same speed. Same language caveat.",
        fileName: "",
        sizeBytes: 630_000_000,
        sha256: ""
    )

    /// Every Whisper model, best first.
    public static let whisperModels: [CatalogModel] = [largeV3Turbo, largeV3TurboQ5, medium, small, base]

    /// Every model, best first per engine. Settings only shows the ones whose
    /// engine is available on this platform (see `ModelProviders`).
    public static let catalog: [CatalogModel] = whisperModels + [parakeetV3, parakeetUltra]

    public static let `default` = largeV3Turbo

    public static func withID(_ id: String) -> CatalogModel? {
        catalog.first { $0.id == id }
    }
}
