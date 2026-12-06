import XCTest
@testable import WhisperCore

final class RecordingArchiveTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("wt-archive-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func dictation() -> ProcessedDictation {
        ProcessedDictation(
            audio: TestAudio.tone(seconds: 0.5, sampleRate: 48_000),
            transcription: Transcription(text: " Olá, tudo bem? ", language: "pt"),
            outcome: .inserted("Olá, tudo bem?"),
            transcriptionSeconds: 0.42,
            options: TranscriptionOptions(language: .detect(among: ["en", "pt"]), strategy: .accurate)
        )
    }

    func testSavesAudioTranscriptAndMetadata() throws {
        let archive = RecordingArchive(directory: directory)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let metadata = RecordingArchive.metadata(for: dictation(), model: .parakeetUltra, date: date)

        let wav = try archive.save(dictation().audio, metadata: metadata)

        let audio = try WAVFile.read(contentsOf: wav)
        XCTAssertEqual(audio.sampleRate, 48_000, "kept at the microphone's rate")
        XCTAssertEqual(audio.duration, 0.5, accuracy: 0.001)
        let text = try String(contentsOf: wav.deletingPathExtension().appendingPathExtension("txt"), encoding: .utf8)
        XCTAssertEqual(text, "Olá, tudo bem?\n")

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let json = try Data(contentsOf: wav.deletingPathExtension().appendingPathExtension("json"))
        let saved = try decoder.decode(RecordingArchive.Metadata.self, from: json)
        XCTAssertEqual(saved, metadata)
        XCTAssertEqual(saved.modelID, "parakeet-ultra")
        XCTAssertEqual(saved.engine, "parakeet")
        XCTAssertEqual(saved.languageSetting, "auto")
        XCTAssertEqual(saved.language, "pt")
        XCTAssertEqual(saved.decoding, "beam5")
        XCTAssertEqual(saved.outcome, "inserted")
    }

    func testListsClipsWithOptionalReferences() throws {
        let archive = RecordingArchive(directory: directory)
        let first = try archive.save(dictation().audio, metadata: RecordingArchive.metadata(
            for: dictation(), model: .largeV3Turbo, date: Date(timeIntervalSince1970: 1_800_000_000)))
        let second = try archive.save(dictation().audio, metadata: RecordingArchive.metadata(
            for: dictation(), model: .largeV3Turbo, date: Date(timeIntervalSince1970: 1_800_000_060)))
        try Data("Olá, tudo bem?\n".utf8).write(to: first.deletingPathExtension().appendingPathExtension("ref.txt"))

        let clips = try RecordingArchive.clips(in: directory)

        XCTAssertEqual(clips.map(\.audioURL.lastPathComponent), [first.lastPathComponent, second.lastPathComponent])
        XCTAssertEqual(clips.first?.reference, "Olá, tudo bem?")
        XCTAssertNil(clips.last?.reference)
    }
}

final class WordErrorRateTests: XCTestCase {
    func testPerfectMatchIgnoresCaseAndPunctuation() {
        let r = WordErrorRate.compute(reference: "Olá, tudo bem?", hypothesis: "olá tudo bem.")
        XCTAssertEqual(r, .init(errors: 0, referenceWords: 3))
    }

    func testCountsSubstitutionsDeletionsAndInsertions() {
        // "the cat sat" vs "a cat sat down": 1 substitution + 1 insertion.
        let r = WordErrorRate.compute(reference: "the cat sat", hypothesis: "a cat sat down")
        XCTAssertEqual(r.errors, 2)
        XCTAssertEqual(r.rate, 2.0 / 3.0, accuracy: 1e-9)
        XCTAssertEqual(WordErrorRate.compute(reference: "one two three", hypothesis: "one three").errors, 1)
    }

    func testAccentsMatter() {
        // Portuguese: "é" (is) and "e" (and) are different words.
        XCTAssertEqual(WordErrorRate.compute(reference: "isto é bom", hypothesis: "isto e bom").errors, 1)
    }

    func testKeepsApostrophesAndHyphensInsideWords() {
        XCTAssertEqual(WordErrorRate.words("Don't say \"bem-vindo\"!"), ["don't", "say", "bem-vindo"])
    }

    func testEmptyCases() {
        XCTAssertEqual(WordErrorRate.compute(reference: "", hypothesis: "").rate, 0)
        XCTAssertEqual(WordErrorRate.compute(reference: "", hypothesis: "noise").rate, 1)
        XCTAssertEqual(WordErrorRate.compute(reference: "hello there", hypothesis: "").errors, 2)
        XCTAssertEqual(WordErrorRate.Result(errors: 1, referenceWords: 4) + .init(errors: 2, referenceWords: 6),
                       .init(errors: 3, referenceWords: 10))
    }
}
