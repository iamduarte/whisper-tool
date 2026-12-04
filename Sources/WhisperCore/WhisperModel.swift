import Foundation

/// A downloadable multilingual Whisper model in ggml format.
///
/// Only multilingual models are listed. The `.en` variants can't transcribe
/// Portuguese, Ukrainian or German at all.
public struct WhisperModel: Hashable, Identifiable, Sendable {
    /// Stable identifier stored in settings, e.g. "large-v3-turbo".
    public let id: String
    public let displayName: String
    /// One-line trade-off description shown in the model picker.
    public let summary: String
    /// File name on Hugging Face and on disk, e.g. "ggml-large-v3-turbo.bin".
    public let fileName: String
    /// Exact size in bytes, used to validate downloads.
    public let sizeBytes: Int64
    /// Lowercase hex SHA-256 of the file (Hugging Face LFS oid).
    public let sha256: String

    public var downloadURL: URL {
        WhisperModel.baseDownloadURL.appendingPathComponent(fileName)
    }

    /// Human-readable size, e.g. "1.6 GB".
    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }
}

extension WhisperModel {
    /// Models are downloaded straight from the whisper.cpp maintainers'
    /// Hugging Face repo. Change this to point at a company-controlled
    /// mirror if one is ever set up; file names must stay the same.
    public static let baseDownloadURL = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main")!

    public static let largeV3Turbo = WhisperModel(
        id: "large-v3-turbo",
        displayName: "Large v3 Turbo",
        summary: "Best accuracy, especially for non-English. Recommended.",
        fileName: "ggml-large-v3-turbo.bin",
        sizeBytes: 1_624_555_275,
        sha256: "1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69"
    )

    public static let largeV3TurboQ5 = WhisperModel(
        id: "large-v3-turbo-q5_0",
        displayName: "Large v3 Turbo (compact)",
        summary: "Quantized Turbo: about a third of the size, slightly lower accuracy.",
        fileName: "ggml-large-v3-turbo-q5_0.bin",
        sizeBytes: 574_041_195,
        sha256: "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"
    )

    public static let medium = WhisperModel(
        id: "medium",
        displayName: "Medium",
        summary: "Older mid-size model. Usually slower than Turbo, rarely better.",
        fileName: "ggml-medium.bin",
        sizeBytes: 1_533_763_059,
        sha256: "6c14d5adee5f86394037b4e4e8b59f1673b6cee10e3cf0b11bbdbee79c156208"
    )

    public static let small = WhisperModel(
        id: "small",
        displayName: "Small",
        summary: "Fast and light. Good for English, weaker for other languages.",
        fileName: "ggml-small.bin",
        sizeBytes: 487_601_967,
        sha256: "1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b"
    )

    public static let base = WhisperModel(
        id: "base",
        displayName: "Base",
        summary: "Fastest. Noticeably less accurate. Mostly for testing.",
        fileName: "ggml-base.bin",
        sizeBytes: 147_951_465,
        sha256: "60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe"
    )

    /// Every model offered in Settings, best first.
    public static let catalog: [WhisperModel] = [largeV3Turbo, largeV3TurboQ5, medium, small, base]

    public static let `default` = largeV3Turbo

    public static func withID(_ id: String) -> WhisperModel? {
        catalog.first { $0.id == id }
    }
}
