import XCTest
@testable import WhisperCore

final class TranscriptCleanerTests: XCTestCase {
    func testJoinsSegmentsAndTrimsWhitespace() {
        XCTAssertEqual(TranscriptCleaner.clean(segments: [" Hello there.", " How are you?"]), "Hello there. How are you?")
    }

    func testRemovesBracketedAnnotations() {
        XCTAssertEqual(TranscriptCleaner.clean(" [BLANK_AUDIO]"), "")
        XCTAssertEqual(TranscriptCleaner.clean("[Music] Olá a todos [ Silence ]"), "Olá a todos")
    }

    func testDropsTranscriptThatIsOnlyANonSpeechTag() {
        XCTAssertEqual(TranscriptCleaner.clean(" (music)"), "")
        XCTAssertEqual(TranscriptCleaner.clean("*laughs*"), "")
    }

    func testKeepsParenthesesInsideRealSpeech() {
        XCTAssertEqual(TranscriptCleaner.clean("Call me (after five) please."), "Call me (after five) please.")
    }

    func testKeepsNonLatinTextAndPunctuation() {
        XCTAssertEqual(TranscriptCleaner.clean(" Привіт, як справи?"), "Привіт, як справи?")
        XCTAssertEqual(TranscriptCleaner.clean(" Grüß Gott!  Wie geht's?"), "Grüß Gott! Wie geht's?")
    }
}

final class AudioProcessingTests: XCTestCase {
    func testDownmixAveragesChannels() {
        XCTAssertEqual(AudioProcessing.downmix(interleaved: [1, 0, 0.5, 0.5, -1, 1], channels: 2), [0.5, 0.5, 0])
        XCTAssertEqual(AudioProcessing.downmix(interleaved: [0.1, 0.2], channels: 1), [0.1, 0.2])
    }

    func testResampleProducesExpectedLength() {
        XCTAssertEqual(AudioProcessing.resample([Float](repeating: 0.1, count: 48_000), from: 48_000).count, 16_000)
        XCTAssertEqual(AudioProcessing.resample([Float](repeating: 0.1, count: 44_100), from: 44_100).count, 16_000)
        XCTAssertEqual(AudioProcessing.resample([Float](repeating: 0.1, count: 8_000), from: 8_000).count, 16_000)
    }

    func testResampleAtTargetRateIsIdentity() {
        let samples: [Float] = [0.1, -0.2, 0.3]
        XCTAssertEqual(AudioProcessing.resample(samples, from: 16_000), samples)
    }

    func testResampleHandlesEmptyAndInvalidInput() {
        XCTAssertEqual(AudioProcessing.resample([], from: 48_000), [])
        XCTAssertEqual(AudioProcessing.resample([0.5], from: 0), [])
    }

    func testResamplePreservesAToneInTheSpeechBand() {
        // A 440 Hz tone at 48 kHz should still be a 440 Hz tone at 16 kHz.
        let tone = TestAudio.tone(seconds: 1, sampleRate: 48_000, frequency: 440, amplitude: 0.5)
        let out = AudioProcessing.resample(tone.samples, from: 48_000)
        XCTAssertEqual(Double(zeroCrossings(out)), 880, accuracy: 4)
        // Amplitude survives the anti-alias filter (440 Hz is far below cutoff).
        XCTAssertEqual(AudioProcessing.peak(out), 0.5, accuracy: 0.02)
    }

    /// Output level relative to input level, in dB, ignoring the edges.
    private func gainDB(frequency: Double, from sourceRate: Double, to targetRate: Double = 16_000) -> Double {
        let tone = TestAudio.tone(seconds: 0.5, sampleRate: sourceRate, frequency: frequency, amplitude: 0.5)
        let out = AudioProcessing.resample(tone.samples, from: sourceRate, to: targetRate)
        let edge = Int(targetRate * 0.02)
        let level = AudioProcessing.rms(out[edge..<(out.count - edge)])
        let original = AudioProcessing.rms(tone.samples[...])
        return 20 * log10(Double(max(level, 1e-12) / original))
    }

    func testResampleAttenuatesContentAboveNewNyquist() {
        // 9-12 kHz can't exist at 16 kHz sampling. It must be removed, not
        // folded down onto 4-7 kHz where consonants are.
        XCTAssertLessThan(gainDB(frequency: 9_000, from: 48_000), -60)
        XCTAssertLessThan(gainDB(frequency: 12_000, from: 48_000), -60)
        XCTAssertLessThan(gainDB(frequency: 10_000, from: 44_100), -60)
    }

    func testResampleKeepsTheSpeechBandFlat() {
        // Consonant energy at 4-7 kHz must survive at (almost) full level.
        for frequency in [300.0, 1_000, 4_000, 6_000, 7_000] {
            XCTAssertEqual(gainDB(frequency: frequency, from: 48_000), 0, accuracy: 0.5, "\(frequency) Hz from 48 kHz")
            XCTAssertEqual(gainDB(frequency: frequency, from: 44_100), 0, accuracy: 0.5, "\(frequency) Hz from 44.1 kHz")
        }
        XCTAssertEqual(gainDB(frequency: 1_000, from: 24_000), 0, accuracy: 0.5, "AirPods-style 24 kHz")
    }

    func testUpsamplingKeepsTheSignal() {
        XCTAssertEqual(gainDB(frequency: 1_000, from: 8_000), 0, accuracy: 0.5)
    }

    func testSilenceDetection() {
        XCTAssertTrue(AudioProcessing.isSilent([Float](repeating: 0.001, count: 100)))
        XCTAssertTrue(AudioProcessing.isSilent([]))
        XCTAssertFalse(AudioProcessing.isSilent([0, 0, 0.2, 0]))
    }

    func testCapturedAudioDuration() {
        XCTAssertEqual(TestAudio.tone(seconds: 1.5).duration, 1.5, accuracy: 0.001)
        XCTAssertEqual(CapturedAudio(samples: [1], sampleRate: 0).duration, 0)
    }

    private func zeroCrossings(_ s: [Float]) -> Int {
        zip(s, s.dropFirst()).filter { ($0 < 0) != ($1 < 0) }.count
    }
}

final class WAVFileTests: XCTestCase {
    func testRoundTripsPCM16() throws {
        let samples: [Float] = [0, 0.5, -0.5, 1, -1]
        let audio = try WAVFile.parse(WAVFile.encodePCM16(samples, sampleRate: 16_000))
        XCTAssertEqual(audio.sampleRate, 16_000)
        XCTAssertEqual(audio.samples.count, samples.count)
        for (a, b) in zip(audio.samples, samples) {
            XCTAssertEqual(a, b, accuracy: 0.0001)
        }
    }

    func testDownmixesStereoFloat() throws {
        // Build a 2-channel 32-bit float WAV by hand.
        var data = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        let frames: [Float] = [1, 0, 0.5, 0.5]
        data.append(contentsOf: Array("RIFF".utf8)); u32(36 + 16)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); u32(16)
        u16(3); u16(2); u32(44_100); u32(44_100 * 8); u16(8); u16(32)
        data.append(contentsOf: Array("data".utf8)); u32(16)
        frames.forEach { u32($0.bitPattern) }

        let audio = try WAVFile.parse(data)
        XCTAssertEqual(audio.sampleRate, 44_100)
        XCTAssertEqual(audio.samples, [0.5, 0.5])
    }

    func testRejectsNonWAV() {
        XCTAssertThrowsError(try WAVFile.parse(Data("hello world, not a wav".utf8))) {
            XCTAssertEqual($0 as? WAVFile.ReadError, .notRIFFWAVE)
        }
    }

    func testReadsTheJFKSampleShippedWithWhisperCpp() throws {
        let url = Fixtures.jfkWAV
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.path), "whisper.cpp submodule not checked out")
        let audio = try WAVFile.read(contentsOf: url)
        XCTAssertEqual(audio.sampleRate, 16_000)
        XCTAssertEqual(audio.duration, 11, accuracy: 0.1)
    }
}

enum Fixtures {
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // WhisperCoreTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // repo root

    static let jfkWAV = repoRoot.appendingPathComponent("vendor/whisper.cpp/samples/jfk.wav")

    /// Small multilingual model for integration tests, fetched by
    /// scripts/fetch-test-model.sh (or WHISPER_TEST_MODEL=/path/to/model.bin).
    static var testModel: URL {
        if let override = ProcessInfo.processInfo.environment["WHISPER_TEST_MODEL"] {
            return URL(fileURLWithPath: override)
        }
        return repoRoot.appendingPathComponent("models/ggml-tiny.bin")
    }
}
