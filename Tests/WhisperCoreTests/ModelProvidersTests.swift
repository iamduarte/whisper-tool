import XCTest
@testable import WhisperCore

final class ModelProvidersTests: XCTestCase {
    func testWithOnlyWhisperParakeetIsHiddenAndRefused() async {
        let providers = ModelProviders([FakeProvider(engine: .whisper)])

        XCTAssertEqual(providers.availableModels, CatalogModel.whisperModels)
        XCTAssertFalse(providers.supports(.parakeetV3))
        XCTAssertFalse(providers.isInstalled(.parakeetV3))
        do {
            _ = try await providers.load(.parakeetV3)
            XCTFail("expected engineUnavailable")
        } catch {
            XCTAssertEqual(error as? ModelProviderError, .engineUnavailable(.parakeet))
        }
    }

    func testRoutesEachModelToItsEngine() async throws {
        let whisper = FakeProvider(engine: .whisper, installed: [CatalogModel.small.id])
        let parakeet = FakeProvider(engine: .parakeet, installed: [CatalogModel.parakeetV3.id])
        let providers = ModelProviders([whisper, parakeet])

        XCTAssertEqual(providers.availableModels, CatalogModel.catalog)
        XCTAssertEqual(providers.installedModels(), [.small, .parakeetV3])

        _ = try await providers.load(.parakeetV3)
        try await providers.download(.base)
        try providers.delete(.parakeetUltra)

        XCTAssertEqual(parakeet.log, ["load parakeet-tdt-0.6b-v3", "delete parakeet-ultra"])
        XCTAssertEqual(whisper.log, ["download base"])
    }

    func testWhisperProviderUsesTheStore() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("wt-providers-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ModelStore(directory: directory)
        let provider = WhisperModelProvider(store: store)
        let tiny = CatalogModel(id: "t", displayName: "T", summary: "", fileName: "ggml-t.bin", sizeBytes: 4, sha256: "")

        XCTAssertFalse(provider.isInstalled(tiny))
        try store.ensureDirectoryExists()
        try Data(count: 4).write(to: store.url(for: tiny))
        XCTAssertTrue(provider.isInstalled(tiny))
        try provider.delete(tiny)
        XCTAssertFalse(provider.isInstalled(tiny))
    }
}

private final class FakeProvider: ModelProvider, @unchecked Sendable {
    let engine: SpeechEngine
    private let installed: Set<String>
    private let lock = NSLock()
    private var _log: [String] = []
    var log: [String] { lock.withLock { _log } }

    init(engine: SpeechEngine, installed: Set<String> = []) {
        self.engine = engine
        self.installed = installed
    }

    func isInstalled(_ model: CatalogModel) -> Bool { installed.contains(model.id) }

    func download(_ model: CatalogModel, progress: @escaping @Sendable (DownloadProgress) -> Void) async throws {
        lock.withLock { _log.append("download \(model.id)") }
    }

    func delete(_ model: CatalogModel) throws {
        lock.withLock { _log.append("delete \(model.id)") }
    }

    func load(_ model: CatalogModel) async throws -> LoadedSpeechModel {
        lock.withLock { _log.append("load \(model.id)") }
        return FakeSpeechModel()
    }
}
