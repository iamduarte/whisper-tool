#if canImport(FluidAudio)
import FluidAudio
import Foundation
import WhisperCore

// FluidAudio and WhisperCore both define `Language` and `DownloadProgress`.
// This file uses `WhisperCore.` for ours and the aliases in
// FluidAudioNames.swift for FluidAudio's.

public enum ParakeetError: Error, LocalizedError {
    case unknownModel(String)

    public var errorDescription: String? {
        switch self {
        case .unknownModel(let id): return "\(id) isn't a Parakeet model."
        }
    }
}

/// Parakeet TDT models through FluidAudio. FluidAudio downloads them from
/// Hugging Face into its own folder (~/Library/Application Support/FluidAudio/
/// Models), compiles them for this Mac on download, and runs them on the
/// Neural Engine.
public struct ParakeetModelProvider: ModelProvider {
    public var engine: SpeechEngine { .parakeet }

    public init() {}

    static func version(for model: CatalogModel) throws -> AsrModelVersion {
        switch model.id {
        case CatalogModel.parakeetV3.id: return .v3
        case CatalogModel.parakeetUltra.id: return .ultra
        default: throw ParakeetError.unknownModel(model.id)
        }
    }

    static func directory(for version: AsrModelVersion) -> URL {
        AsrModels.defaultCacheDirectory(for: version)
    }

    public func isInstalled(_ model: CatalogModel) -> Bool {
        guard let version = try? Self.version(for: model) else { return false }
        return AsrModels.modelsExist(at: Self.directory(for: version), version: version)
    }

    public func download(
        _ model: CatalogModel,
        progress: @escaping @Sendable (WhisperCore.DownloadProgress) -> Void
    ) async throws {
        let version = try Self.version(for: model)
        let total = model.sizeBytes
        try await AsrModels.download(version: version, progressHandler: { (p: FluidDownloadProgress) in
            let phase: WhisperCore.DownloadProgress.Phase
            switch p.phase {
            case .compiling: phase = .verifying
            default: phase = .downloading
            }
            let received = Int64(max(0, min(1, p.fractionCompleted)) * Double(total))
            progress(WhisperCore.DownloadProgress(phase: phase, bytesReceived: received, totalBytes: total))
        })
    }

    public func delete(_ model: CatalogModel) throws {
        let directory = Self.directory(for: try Self.version(for: model))
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    public func load(_ model: CatalogModel) async throws -> LoadedSpeechModel {
        let version = try Self.version(for: model)
        let models = try await AsrModels.load(from: Self.directory(for: version), version: version)
        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        return ParakeetRunner(manager: manager)
    }
}

/// A loaded Parakeet model. `AsrManager` is an actor, so calls are serialized.
final class ParakeetRunner: LoadedSpeechModel, @unchecked Sendable {
    private let manager: AsrManager

    /// FluidAudio rejects clips under 0.3 s. Pad short clips to 1 s, as
    /// for Whisper.
    private static let minimumSamples = Int(AudioProcessing.whisperSampleRate)

    init(manager: AsrManager) {
        self.manager = manager
    }

    func transcribe(_ samples: [Float], options: TranscriptionOptions) async throws -> Transcription {
        var input = samples
        if input.count < Self.minimumSamples {
            input.append(contentsOf: repeatElement(0, count: Self.minimumSamples - input.count))
        }

        // Parakeet picks the language itself. A fixed language can only be
        // passed as a hint that restricts the alphabet (Latin vs Cyrillic).
        // Decoding strategy and audio context don't apply.
        let hint: FluidLanguage?
        let reported: String
        switch options.language {
        case .fixed(let code):
            hint = FluidLanguage(rawValue: code)
            reported = code
        case .detect:
            hint = nil
            reported = "auto"
        }

        var decoderState = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let result = try await manager.transcribe(input, decoderState: &decoderState, language: hint)
        return Transcription(text: TranscriptCleaner.clean(result.text), language: reported)
    }

    deinit {
        let manager = self.manager
        Task { await manager.cleanup() }
    }
}
#endif
