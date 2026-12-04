import XCTest
@testable import WhisperCore

final class AppSettingsTests: XCTestCase {
    func testDefaultsMatchTheDesignDoc() {
        let s = AppSettings()
        XCTAssertEqual(s.recordingMode, .pushToTalk)
        XCTAssertEqual(s.language, .english)
        XCTAssertEqual(s.model, .largeV3Turbo)
        XCTAssertEqual(s.keepModelWarmSeconds, 300)
    }

    func testRoundTripsThroughJSON() throws {
        var s = AppSettings()
        s.hotkey = .fn
        s.recordingMode = .toggle
        s.languageCode = "uk"
        s.modelID = WhisperModel.small.id
        s.keepModelWarmMinutes = 15
        s.restoreClipboard = false
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(decoded, s)
    }

    func testMissingAndUnknownKeysFallBackToDefaults() throws {
        let json = #"{"languageCode":"de","hotkey":"someFutureKey","brandNewSetting":true}"#
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        XCTAssertEqual(s.languageCode, "de")
        XCTAssertEqual(s.hotkey, AppSettings().hotkey)
        XCTAssertEqual(s.modelID, AppSettings().modelID)
    }

    func testKeepWarmIsClamped() throws {
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"keepModelWarmMinutes":9999}"#.utf8))
        XCTAssertEqual(s.keepModelWarmMinutes, 60)
        var t = AppSettings()
        t.keepModelWarmMinutes = -5
        XCTAssertEqual(t.keepModelWarmSeconds, 0)
    }

    func testUnknownModelOrLanguageFallsBack() {
        var s = AppSettings()
        s.modelID = "gone"
        s.languageCode = "xx"
        XCTAssertEqual(s.model, .default)
        XCTAssertEqual(s.language, .english)
    }

    func testUserDefaultsStoreRoundTrip() {
        let suite = "whisper-tool-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsSettingsStore(defaults: defaults)

        XCTAssertEqual(store.load(), AppSettings(), "empty store gives defaults")
        var s = AppSettings()
        s.languageCode = "pt"
        store.save(s)
        XCTAssertEqual(UserDefaultsSettingsStore(defaults: defaults).load().languageCode, "pt")
    }

    func testCorruptStoredSettingsGiveDefaults() {
        let suite = "whisper-tool-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("not json".utf8), forKey: UserDefaultsSettingsStore.defaultKey)
        XCTAssertEqual(UserDefaultsSettingsStore(defaults: defaults).load(), AppSettings())
    }
}

final class CatalogTests: XCTestCase {
    func testCatalogIsMultilingualOnly() {
        for model in WhisperModel.catalog {
            XCTAssertFalse(model.fileName.contains(".en"), "\(model.id) is English-only")
        }
    }

    func testCatalogIDsAndFilesAreUnique() {
        XCTAssertEqual(Set(WhisperModel.catalog.map(\.id)).count, WhisperModel.catalog.count)
        XCTAssertEqual(Set(WhisperModel.catalog.map(\.fileName)).count, WhisperModel.catalog.count)
    }

    func testDefaultIsLargeV3TurboAndListedFirst() {
        XCTAssertEqual(WhisperModel.default.id, "large-v3-turbo")
        XCTAssertEqual(WhisperModel.catalog.first, .default)
    }

    func testCatalogMetadataLooksValid() {
        for model in WhisperModel.catalog {
            XCTAssertEqual(model.sha256.count, 64)
            XCTAssertTrue(model.sha256.allSatisfy { $0.isHexDigit && !$0.isUppercase })
            XCTAssertGreaterThan(model.sizeBytes, 50_000_000)
            XCTAssertEqual(model.downloadURL.absoluteString,
                           "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/\(model.fileName)")
        }
    }

    func testRequiredLanguagesAreFeaturedFirstAndSupported() {
        XCTAssertEqual(Array(Language.all.prefix(4)).map(\.code), ["en", "pt", "uk", "de"])
        for language in Language.featured {
            XCTAssertTrue(language.isSupportedByWhisper, language.code)
        }
    }

    func testLanguageListComesFromWhisperAndHasNoDuplicates() {
        XCTAssertGreaterThan(Language.all.count, 90)
        XCTAssertEqual(Set(Language.all.map(\.code)).count, Language.all.count)
        XCTAssertEqual(Language.withCode("fr")?.name, "French")
        XCTAssertNil(Language.withCode("xx"))
    }
}

final class ModelStoreAndDownloaderTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("wt-tests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private let model = WhisperModel(
        id: "fake", displayName: "Fake", summary: "", fileName: "ggml-fake.bin",
        sizeBytes: 1_000,
        // Never verified: these tests either fail earlier or skip the download.
        sha256: String(repeating: "0", count: 64)
    )

    func testIsDownloadedRequiresExactSize() throws {
        let store = ModelStore(directory: directory)
        XCTAssertFalse(store.isDownloaded(model))
        try store.ensureDirectoryExists()
        try Data(count: 10).write(to: store.url(for: model))
        XCTAssertFalse(store.isDownloaded(model), "partial file doesn't count")
        try Data(count: 1_000).write(to: store.url(for: model))
        XCTAssertTrue(store.isDownloaded(model))
        try store.delete(model)
        XCTAssertFalse(store.isDownloaded(model))
    }

    func testDownloadMovesValidatedFileIntoPlace() async throws {
        let store = ModelStore(directory: directory)
        let transport = FakeTransport(payload: Data(repeating: 0x2A, count: 1_000))
        let validModel = WhisperModel(id: model.id, displayName: "", summary: "", fileName: model.fileName,
                                      sizeBytes: 1_000, sha256: Self.sha256Of1000x2A)
        let progress = ProgressLog()

        try await ModelDownloader(store: store, transport: transport).download(validModel) { progress.append($0) }

        XCTAssertTrue(store.isDownloaded(validModel))
        XCTAssertEqual(transport.requestedURLs, [validModel.downloadURL])
        XCTAssertEqual(progress.entries.first?.phase, .downloading)
        XCTAssertEqual(progress.entries.last?.phase, .verifying)
    }

    func testTruncatedDownloadIsRejectedAndNotInstalled() async throws {
        let store = ModelStore(directory: directory)
        let transport = FakeTransport(payload: Data(count: 999))
        do {
            try await ModelDownloader(store: store, transport: transport).download(model)
            XCTFail("expected size mismatch")
        } catch {
            XCTAssertEqual(error as? ModelDownloadError, .sizeMismatch(expected: 1_000, actual: 999))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url(for: model).path))
    }

    func testAlreadyDownloadedModelIsNotFetchedAgain() async throws {
        let store = ModelStore(directory: directory)
        try store.ensureDirectoryExists()
        try Data(count: 1_000).write(to: store.url(for: model))
        let transport = FakeTransport(payload: Data())
        try await ModelDownloader(store: store, transport: transport).download(model)
        XCTAssertTrue(transport.requestedURLs.isEmpty)
    }

    #if canImport(CryptoKit)
    func testChecksumMismatchIsRejected() async throws {
        let store = ModelStore(directory: directory)
        let transport = FakeTransport(payload: Data(repeating: 0x01, count: 1_000))
        let validModel = WhisperModel(id: model.id, displayName: "", summary: "", fileName: model.fileName,
                                      sizeBytes: 1_000, sha256: Self.sha256Of1000x2A)
        do {
            try await ModelDownloader(store: store, transport: transport).download(validModel)
            XCTFail("expected checksum mismatch")
        } catch {
            XCTAssertEqual(error as? ModelDownloadError, .checksumMismatch)
        }
        XCTAssertFalse(store.isDownloaded(validModel))
    }
    #endif

    /// `head -c 1000 /dev/zero | tr '\0' '*' | sha256sum`
    static let sha256Of1000x2A = "86f88b283dd6aa52d173fcbed559fda6cafc29b4b631597ca1ab0580764b162a"
}

private final class FakeTransport: DownloadTransport, @unchecked Sendable {
    let payload: Data
    private let lock = NSLock()
    private var _requested: [URL] = []
    var requestedURLs: [URL] { lock.lock(); defer { lock.unlock() }; return _requested }

    init(payload: Data) { self.payload = payload }

    func download(from url: URL, progress: @escaping @Sendable (Int64, Int64?) -> Void) async throws -> URL {
        lock.lock(); _requested.append(url); lock.unlock()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("wt-fake-\(UUID().uuidString)")
        try payload.write(to: file)
        progress(Int64(payload.count / 2), Int64(payload.count))
        progress(Int64(payload.count), Int64(payload.count))
        return file
    }
}

private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _entries: [DownloadProgress] = []
    var entries: [DownloadProgress] { lock.lock(); defer { lock.unlock() }; return _entries }
    func append(_ p: DownloadProgress) { lock.lock(); _entries.append(p); lock.unlock() }
}
