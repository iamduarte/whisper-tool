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
        let model = try WhisperSpeechModel(modelURL: Fixtures.testModel)
        let audio = try WAVFile.read(contentsOf: Fixtures.jfkWAV)

        let text = try model.transcribe(AudioProcessing.prepareForWhisper(audio), options: .greedy("en")).text

        let normalized = text.lowercased()
        XCTAssertTrue(normalized.contains("ask not what your country can do for you"), text)
        XCTAssertFalse(text.hasPrefix(" "), "output is trimmed")
    }

    func testTranscribesResampledAudio() throws {
        // The app records at 48 kHz, so check the resampling path gives the
        // same recognition as native 16 kHz input.
        try requireFixtures()
        let model = try WhisperSpeechModel(modelURL: Fixtures.testModel)
        let audio16k = try WAVFile.read(contentsOf: Fixtures.jfkWAV)
        let audio48k = CapturedAudio(samples: AudioProcessing.resample(audio16k.samples, from: 16_000, to: 48_000),
                                     sampleRate: 48_000)

        let text = try model.transcribe(AudioProcessing.prepareForWhisper(audio48k), options: .greedy("en")).text
        XCTAssertTrue(text.lowercased().contains("your country"), text)
    }

    func testVeryShortInputDoesNotFail() throws {
        try requireFixtures()
        let model = try WhisperSpeechModel(modelURL: Fixtures.testModel)
        XCTAssertNoThrow(try model.transcribe([Float](repeating: 0, count: 1_600), options: .greedy("en")))
    }

    func testRejectsUnknownLanguage() throws {
        try requireFixtures()
        let model = try WhisperSpeechModel(modelURL: Fixtures.testModel)
        XCTAssertThrowsError(try model.transcribe([0], options: .fixed("xx"))) {
            XCTAssertEqual($0 as? WhisperError, .unsupportedLanguage("xx"))
        }
    }

    func testAutoDetectsEnglish() throws {
        try requireFixtures()
        let model = try WhisperSpeechModel(modelURL: Fixtures.testModel)
        let audio = try WAVFile.read(contentsOf: Fixtures.jfkWAV)
        let options = TranscriptionOptions(language: .detect(among: ["en", "pt", "uk", "de"]), strategy: .greedy)

        let result = try model.transcribe(AudioProcessing.prepareForWhisper(audio), options: options)

        XCTAssertEqual(result.language, "en")
        XCTAssertTrue(result.text.lowercased().contains("your country"), result.text)
    }

    func testDetectionOnlyPicksFromTheCandidates() throws {
        // English speech, but English isn't allowed: the pick must still be
        // one of the candidates, never Whisper's overall favourite.
        try requireFixtures()
        let model = try WhisperSpeechModel(modelURL: Fixtures.testModel)
        let audio = try WAVFile.read(contentsOf: Fixtures.jfkWAV)
        let options = TranscriptionOptions(language: .detect(among: ["uk", "de"]), strategy: .greedy)

        let result = try model.transcribe(AudioProcessing.prepareForWhisper(audio), options: options)

        XCTAssertTrue(["uk", "de"].contains(result.language), result.language)
    }

    func testReducedAudioContextStillTranscribes() throws {
        try requireFixtures()
        let model = try WhisperSpeechModel(modelURL: Fixtures.testModel)
        let audio = try WAVFile.read(contentsOf: Fixtures.jfkWAV)
        // 11 s clip: 12 s of context = 600 units of 20 ms.
        let options = TranscriptionOptions(language: .fixed("en"), strategy: .greedy, audioContext: 600)

        let text = try model.transcribe(AudioProcessing.prepareForWhisper(audio), options: options).text

        XCTAssertTrue(text.lowercased().contains("country"), text)
    }

    func testReportsTimings() throws {
        try requireFixtures()
        let model = try WhisperSpeechModel(modelURL: Fixtures.testModel)
        let audio = try WAVFile.read(contentsOf: Fixtures.jfkWAV)
        model.resetTimings()
        _ = try model.transcribe(AudioProcessing.prepareForWhisper(audio), options: .greedy("en"))
        let timings = try XCTUnwrap(model.timings())
        XCTAssertGreaterThan(timings.encodeMilliseconds, 0)
        XCTAssertGreaterThan(timings.decodeMilliseconds, 0)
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
        let lifecycle = ModelLifecycle(model: .base, keepWarm: 0) { _ in
            try await WhisperRunner.load(modelURL: Fixtures.testModel)
        }
        let audio = try WAVFile.read(contentsOf: Fixtures.jfkWAV)
        let text = try await lifecycle.transcribe(audio.samples, options: .greedy("en")).text
        XCTAssertTrue(text.lowercased().contains("country"), text)
        await eventually { await lifecycle.state == .unloaded }
    }
}

private extension TranscriptionOptions {
    static func greedy(_ code: String) -> TranscriptionOptions {
        TranscriptionOptions(language: .fixed(code), strategy: .greedy)
    }
}
