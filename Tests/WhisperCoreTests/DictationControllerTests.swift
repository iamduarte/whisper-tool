import XCTest
@testable import WhisperCore

@MainActor
final class DictationControllerTests: XCTestCase {
    private var recorder: FakeRecorder!
    private var transcriber: FakeTranscriber!
    private var inserter: FakeInserter!
    private var sleeper: ManualSleeper!
    private var settings: AppSettings!
    private var modelAvailable = true
    private var states: [DictationState] = []
    private var outcomes: [DictationOutcome] = []

    override func setUp() async throws {
        recorder = FakeRecorder()
        transcriber = FakeTranscriber()
        inserter = FakeInserter()
        sleeper = ManualSleeper()
        settings = AppSettings()
        modelAvailable = true
        states = []
        outcomes = []
    }

    private func makeController() -> DictationController {
        let controller = DictationController(
            recorder: recorder,
            transcriber: transcriber,
            inserter: inserter,
            settings: { [unowned self] in self.settings },
            isModelAvailable: { [unowned self] in self.modelAvailable },
            sleeper: sleeper
        )
        controller.onStateChange = { [unowned self] in self.states.append($0) }
        controller.onOutcome = { [unowned self] in self.outcomes.append($0) }
        return controller
    }

    private func finishPipeline(_ controller: DictationController) async {
        await controller.pipelineTask?.value
    }

    // MARK: Push to talk

    func testPushToTalkRecordsTranscribesAndInserts() async {
        settings.languageCode = "pt"
        let controller = makeController()

        controller.handle(.pressed)
        XCTAssertEqual(controller.state, .recording)
        XCTAssertTrue(recorder.isRecording)

        controller.handle(.released)
        XCTAssertEqual(controller.state, .transcribing)
        await finishPipeline(controller)

        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(states, [.recording, .transcribing, .idle])
        XCTAssertEqual(outcomes, [.inserted("Hello world.")])
        XCTAssertEqual(inserter.inserted, ["Hello world."])
        XCTAssertEqual(transcriber.requests.count, 1)
        XCTAssertEqual(transcriber.requests.first?.options, TranscriptionOptions(language: .fixed("pt"), strategy: .accurate))
        // 1 s of 48 kHz audio arrives resampled to 16 kHz.
        XCTAssertEqual(transcriber.requests.first?.sampleCount, 16_000)
    }

    func testAutoLanguageDetectsAmongTheFeaturedLanguages() async {
        settings.languageCode = Language.auto.code
        let controller = makeController()
        controller.handle(.pressed)
        controller.handle(.released)
        await finishPipeline(controller)

        XCTAssertEqual(transcriber.requests.first?.options.language, .detect(among: ["en", "pt", "uk", "de"]))
        XCTAssertEqual(outcomes, [.inserted("Hello world.")])
    }

    func testFastDecodingUsesGreedySearch() async {
        settings.decoding = .fast
        let controller = makeController()
        controller.handle(.pressed)
        controller.handle(.released)
        await finishPipeline(controller)

        XCTAssertEqual(transcriber.requests.first?.options.strategy, .greedy)
    }

    func testPressStartsPrewarmingTheModel() async {
        let controller = makeController()
        controller.handle(.pressed)
        await eventually { self.transcriber.prewarmCount == 1 }
    }

    func testReleaseWithoutPressIsIgnored() {
        let controller = makeController()
        controller.handle(.released)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(recorder.startCount, 0)
        XCTAssertTrue(outcomes.isEmpty)
    }

    func testSecondPressWhileRecordingInPushToTalkIsIgnored() {
        let controller = makeController()
        controller.handle(.pressed)
        controller.handle(.pressed)
        XCTAssertEqual(controller.state, .recording)
        XCTAssertEqual(recorder.startCount, 1)
        XCTAssertEqual(recorder.stopCount, 0)
    }

    // MARK: Toggle

    func testToggleModeStartsOnFirstPressAndStopsOnSecond() async {
        settings.recordingMode = .toggle
        let controller = makeController()

        controller.handle(.pressed)
        controller.handle(.released)
        XCTAssertEqual(controller.state, .recording, "release must not stop a toggle recording")

        controller.handle(.pressed)
        XCTAssertEqual(controller.state, .transcribing)
        controller.handle(.released)
        await finishPipeline(controller)
        XCTAssertEqual(outcomes, [.inserted("Hello world.")])
    }

    // MARK: Discards

    func testTapShorterThanMinimumIsDiscardedWithoutTranscribing() {
        recorder.audioToReturn = TestAudio.tone(seconds: 0.1)
        let controller = makeController()
        controller.handle(.pressed)
        controller.handle(.released)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(outcomes, [.discardedTooShort])
        XCTAssertTrue(transcriber.requests.isEmpty)
    }

    func testSilentRecordingIsNotSentToWhisper() async {
        recorder.audioToReturn = TestAudio.silence(seconds: 2)
        let controller = makeController()
        controller.handle(.pressed)
        controller.handle(.released)
        await finishPipeline(controller)
        XCTAssertEqual(outcomes, [.discardedSilent])
        XCTAssertTrue(transcriber.requests.isEmpty)
        XCTAssertTrue(inserter.inserted.isEmpty)
    }

    func testEmptyTranscriptIsNotInserted() async {
        transcriber.result = .success("  [BLANK_AUDIO]  ")
        let controller = makeController()
        controller.handle(.pressed)
        controller.handle(.released)
        await finishPipeline(controller)
        XCTAssertEqual(outcomes, [.discardedEmpty])
        XCTAssertTrue(inserter.inserted.isEmpty)
    }

    func testChordCancelsRecordingAndDiscardsAudio() {
        let controller = makeController()
        controller.handle(.pressed)
        controller.handle(.cancelled)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(recorder.stopCount, 1)
        XCTAssertFalse(recorder.isRecording)
        XCTAssertEqual(outcomes, [.cancelled])
        XCTAssertTrue(transcriber.requests.isEmpty)
    }

    // MARK: Failures

    func testMissingModelDoesNotStartRecording() {
        modelAvailable = false
        let controller = makeController()
        controller.handle(.pressed)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(recorder.startCount, 0)
        XCTAssertEqual(outcomes, [.modelMissing])
    }

    func testRecorderFailureIsReported() {
        recorder.startError = TestError("Microphone access denied")
        let controller = makeController()
        controller.handle(.pressed)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(outcomes, [.failed("Microphone access denied")])
    }

    func testTranscriptionFailureReturnsToIdle() async {
        transcriber.result = .failure(TestError("model exploded"))
        let controller = makeController()
        controller.handle(.pressed)
        controller.handle(.released)
        await finishPipeline(controller)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(outcomes, [.failed("model exploded")])
    }

    func testInsertionFailureIsReported() async {
        inserter.error = TestError("no accessibility permission")
        let controller = makeController()
        controller.handle(.pressed)
        controller.handle(.released)
        await finishPipeline(controller)
        XCTAssertEqual(outcomes, [.failed("no accessibility permission")])
    }

    // MARK: Busy and limits

    func testPressWhileTranscribingIsIgnored() async {
        let controller = makeController()
        controller.handle(.pressed)
        controller.handle(.released)
        XCTAssertEqual(controller.state, .transcribing)

        controller.handle(.pressed)
        XCTAssertEqual(recorder.startCount, 1, "no new recording while busy")
        await finishPipeline(controller)
        XCTAssertEqual(controller.state, .idle)
    }

    func testRecordingAutoStopsAtMaximumDuration() async {
        let controller = makeController()
        controller.handle(.pressed)
        await eventually { self.sleeper.pendingDurations.contains(controller.maximumDuration) }

        sleeper.fireAll()
        await eventually { controller.state != .recording }
        await finishPipeline(controller)
        XCTAssertEqual(outcomes, [.inserted("Hello world.")])
    }

    func testMaxDurationTimerIsCancelledWhenRecordingEnds() async {
        let controller = makeController()
        controller.handle(.pressed)
        await eventually { self.sleeper.pendingCount == 1 }
        controller.handle(.released)
        await eventually { self.sleeper.pendingCount == 0 }
        await finishPipeline(controller)
        XCTAssertEqual(outcomes.count, 1)
    }

    func testCanDictateAgainAfterFinishing() async {
        let controller = makeController()
        for _ in 0..<2 {
            controller.handle(.pressed)
            controller.handle(.released)
            await finishPipeline(controller)
        }
        XCTAssertEqual(inserter.inserted.count, 2)
        XCTAssertEqual(recorder.startCount, 2)
    }
}
