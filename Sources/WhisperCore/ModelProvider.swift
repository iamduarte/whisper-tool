import Foundation

/// A speech model loaded into memory and ready to transcribe. Implementations
/// serialize their own work, so callers may call `transcribe` from any task.
/// Dropping the last reference frees the model.
public protocol LoadedSpeechModel: AnyObject, Sendable {
    /// Transcribes 16 kHz mono Float32 samples.
    func transcribe(_ samples: [Float], options: TranscriptionOptions) async throws -> Transcription
}

/// Installs, removes and loads the models of one engine.
public protocol ModelProvider: Sendable {
    var engine: SpeechEngine { get }
    func isInstalled(_ model: CatalogModel) -> Bool
    func download(_ model: CatalogModel, progress: @escaping @Sendable (DownloadProgress) -> Void) async throws
    func delete(_ model: CatalogModel) throws
    func load(_ model: CatalogModel) async throws -> LoadedSpeechModel
}

public enum ModelProviderError: Error, Equatable, LocalizedError {
    case engineUnavailable(SpeechEngine)

    public var errorDescription: String? {
        switch self {
        case .engineUnavailable(let engine):
            return "\(engine.displayName) models aren't available in this build."
        }
    }
}

/// The engines available in this build, keyed by engine. Routes each catalog
/// model to its engine's provider.
public struct ModelProviders: Sendable {
    private let providers: [SpeechEngine: ModelProvider]

    public init(_ providers: [ModelProvider]) {
        var byEngine: [SpeechEngine: ModelProvider] = [:]
        for provider in providers { byEngine[provider.engine] = provider }
        self.providers = byEngine
    }

    /// Catalog models whose engine is available, in catalog order.
    public var availableModels: [CatalogModel] {
        CatalogModel.catalog.filter { providers[$0.engine] != nil }
    }

    public func supports(_ model: CatalogModel) -> Bool {
        providers[model.engine] != nil
    }

    public func isInstalled(_ model: CatalogModel) -> Bool {
        providers[model.engine]?.isInstalled(model) ?? false
    }

    public func installedModels() -> [CatalogModel] {
        availableModels.filter(isInstalled)
    }

    public func download(_ model: CatalogModel, progress: @escaping @Sendable (DownloadProgress) -> Void = { _ in }) async throws {
        try await provider(for: model).download(model, progress: progress)
    }

    public func delete(_ model: CatalogModel) throws {
        try provider(for: model).delete(model)
    }

    public func load(_ model: CatalogModel) async throws -> LoadedSpeechModel {
        try await provider(for: model).load(model)
    }

    private func provider(for model: CatalogModel) throws -> ModelProvider {
        guard let provider = providers[model.engine] else {
            throw ModelProviderError.engineUnavailable(model.engine)
        }
        return provider
    }
}

// MARK: - Whisper

/// Whisper models: ggml files in a `ModelStore`, run by whisper.cpp.
public struct WhisperModelProvider: ModelProvider {
    public let store: ModelStore
    private let downloader: ModelDownloader
    private let useGPU: Bool

    public var engine: SpeechEngine { .whisper }

    public init(store: ModelStore = ModelStore(), useGPU: Bool = true) {
        self.store = store
        self.downloader = ModelDownloader(store: store)
        self.useGPU = useGPU
    }

    public func isInstalled(_ model: CatalogModel) -> Bool {
        store.isDownloaded(model)
    }

    public func download(_ model: CatalogModel, progress: @escaping @Sendable (DownloadProgress) -> Void) async throws {
        try await downloader.download(model, progress: progress)
    }

    public func delete(_ model: CatalogModel) throws {
        try store.delete(model)
    }

    public func load(_ model: CatalogModel) async throws -> LoadedSpeechModel {
        try await WhisperRunner.load(modelURL: store.url(for: model), useGPU: useGPU)
    }
}

/// Runs a `WhisperSpeechModel` on its own serial queue. whisper.cpp blocks
/// for seconds while loading and transcribing, so this keeps that work off
/// Swift's cooperative thread pool, one call at a time.
public final class WhisperRunner: LoadedSpeechModel, @unchecked Sendable {
    public let model: WhisperSpeechModel
    private let queue: DispatchQueue

    private init(model: WhisperSpeechModel, queue: DispatchQueue) {
        self.model = model
        self.queue = queue
    }

    public static func load(
        modelURL: URL,
        useGPU: Bool = true,
        threads: Int = WhisperSpeechModel.defaultThreadCount
    ) async throws -> WhisperRunner {
        let queue = DispatchQueue(label: "whisper-tool.whisper", qos: .userInitiated)
        let model = try await run(on: queue) {
            try WhisperSpeechModel(modelURL: modelURL, useGPU: useGPU, threads: threads)
        }
        return WhisperRunner(model: model, queue: queue)
    }

    public func transcribe(_ samples: [Float], options: TranscriptionOptions) async throws -> Transcription {
        let model = self.model
        return try await Self.run(on: queue) { try model.transcribe(samples, options: options) }
    }

    deinit {
        // Free whisper.cpp's memory on the model's queue, after any work
        // still queued there.
        let model = self.model
        queue.async { withExtendedLifetime(model) {} }
    }

    private static func run<T>(on queue: DispatchQueue, _ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }
}
