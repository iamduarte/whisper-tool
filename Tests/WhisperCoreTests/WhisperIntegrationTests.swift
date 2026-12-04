import XCTest
@testable import WhisperCore

/// Runs real whisper.cpp end to end. Skipped unless a model is present:
/// run scripts/fetch-test-model.sh once (downloads ggml-tiny.bin, 78 MB).
final class WhisperIntegrationTests: XCTestCase {
    private func requireFixtures() throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: Fixtures.testModel.path),
                          "No test model. Run scripts/fetch-test-model.sh")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: Fixtures.jfkWAV.path),
                          "whisper.cpp submodule not checked out")
    }

    func testTranscribesTheJFKSample() throws {
        try requireFixtures()
        let model = try WhisperSpeechModel(modelURL: Fixtures.testModel, options: DecodingOptions(strategy: .greedy))
        let audio = try WAVFile.read(contentsOf: Fixtures.jfkWAV)

        let text = try model.transcribe(AudioProcessing.prepareForWhisper(audio), language: "en")

        let normalized = text.lowercased()
        XCTAssertTrue(normalized.contains("ask not what your country can do for you"), text)
        XCTAssertFalse(text.hasPrefix(" "), "output is trimmed")
    }

    func testTranscribesResampledAudio() throws {
        // The app records at 48 kHz, so check the resampling path gives the
        // same recognition as native 16 kHz input.
        try requireFixtures()
        let model = try WhisperSpeechModel(modelURL: Fixtures.testModel, options: DecodingOptions(strategy: .greedy))
        let audio16k = try WAVFile.read(contentsOf: Fixtures.jfkWAV)
        let audio48k = CapturedAudio(samples: AudioProcessing.resample(audio16k.samples, from: 16_000, to: 48_000),
                                     sampleRate: 48_000)

        let text = try model.transcribe(AudioProcessing.prepareForWhisper(audio48k), language: "en")
        XCTAssertTrue(text.lowercased().contains("your country"), text)
    }

    func testVeryShortInputDoesNotFail() throws {
        try requireFixtures()
        let model = try WhisperSpeechModel(modelURL: Fixtures.testModel, options: DecodingOptions(strategy: .greedy))
        XCTAssertNoThrow(try model.transcribe([Float](repeating: 0, count: 1_600), language: "en"))
    }

    func testRejectsUnknownLanguage() throws {
        try requireFixtures()
        let model = try WhisperSpeechModel(modelURL: Fixtures.testModel)
        XCTAssertThrowsError(try model.transcribe([0], language: "xx")) {
            XCTAssertEqual($0 as? WhisperError, .unsupportedLanguage("xx"))
        }
    }

    func testMissingModelFileThrows() {
        XCTAssertThrowsError(try WhisperSpeechModel(modelURL: URL(fileURLWithPath: "/nope/ggml-x.bin"))) {
            XCTAssertEqual($0 as? WhisperError, .modelFileMissing(path: "/nope/ggml-x.bin"))
        }
    }

    func testCorruptModelFileThrows() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wt-corrupt-\(UUID().uuidString).bin")
        try Data("definitely not a ggml model".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertThrowsError(try WhisperSpeechModel(modelURL: url)) {
            XCTAssertEqual($0 as? WhisperError, .modelLoadFailed(path: url.path))
        }
    }

    func testLifecycleWithRealModel() async throws {
        try requireFixtures()
        let lifecycle = ModelLifecycle(modelURL: Fixtures.testModel, keepWarm: 0) { url in
            try WhisperSpeechModel(modelURL: url, options: DecodingOptions(strategy: .greedy))
        }
        let audio = try WAVFile.read(contentsOf: Fixtures.jfkWAV)
        let text = try await lifecycle.transcribe(audio.samples, language: "en")
        XCTAssertTrue(text.lowercased().contains("country"), text)
        await eventually { await lifecycle.state == .unloaded }
    }
}
