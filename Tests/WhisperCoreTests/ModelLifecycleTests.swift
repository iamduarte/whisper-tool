import XCTest
@testable import WhisperCore

final class ModelLifecycleTests: XCTestCase {
    private let turboURL = URL(fileURLWithPath: "/models/ggml-large-v3-turbo.bin")
    private let smallURL = URL(fileURLWithPath: "/models/ggml-small.bin")

    private func makeLifecycle(
        keepWarm: TimeInterval = 300,
        spy: LoaderSpy,
        sleeper: ManualSleeper
    ) -> ModelLifecycle {
        ModelLifecycle(modelURL: turboURL, keepWarm: keepWarm, sleeper: sleeper, loader: { try spy.load($0) })
    }

    func testDoesNotLoadUntilFirstUse() async {
        let spy = LoaderSpy()
        let lifecycle = makeLifecycle(spy: spy, sleeper: ManualSleeper())
        let state = await lifecycle.state
        XCTAssertEqual(state, .unloaded)
        XCTAssertEqual(spy.loadCount, 0)
    }

    func testLoadsLazilyAndReusesTheModel() async throws {
        let spy = LoaderSpy()
        let lifecycle = makeLifecycle(spy: spy, sleeper: ManualSleeper())

        let first = try await lifecycle.transcribe([0.1], options: .fixed("en"))
        let second = try await lifecycle.transcribe([0.1], options: .fixed("de"))

        XCTAssertEqual(first.text, "hello world")
        XCTAssertEqual(second.text, "hello world")
        XCTAssertEqual(second.language, "de")
        XCTAssertEqual(spy.loadCount, 1)
        XCTAssertEqual(spy.loadedURLs, [turboURL])
        let state = await lifecycle.state
        XCTAssertEqual(state, .loaded)
    }

    func testConcurrentPrewarmAndTranscribeShareOneLoad() async throws {
        let spy = LoaderSpy()
        let gate = DispatchSemaphore(value: 0)
        spy.gate = gate
        let lifecycle = makeLifecycle(spy: spy, sleeper: ManualSleeper())

        async let prewarm: Void = lifecycle.prewarm()
        async let text = lifecycle.transcribe([0.1], options: .fixed("en"))
        await eventually { await lifecycle.state == .loading }
        gate.signal()
        gate.signal() // in case of a (buggy) second load, don't hang

        _ = await prewarm
        let result = try await text
        XCTAssertEqual(result.text, "hello world")
        XCTAssertEqual(spy.loadCount, 1)
    }

    func testUnloadsAfterKeepWarmPeriod() async throws {
        let spy = LoaderSpy()
        let sleeper = ManualSleeper()
        let lifecycle = makeLifecycle(keepWarm: 300, spy: spy, sleeper: sleeper)

        _ = try await lifecycle.transcribe([0.1], options: .fixed("en"))
        await eventually { sleeper.pendingDurations == [300] }
        XCTAssertEqual(spy.liveModelCount, 1)

        sleeper.fireAll()
        await eventually { await lifecycle.state == .unloaded }
        await eventually { spy.liveModelCount == 0 }
    }

    func testUseDuringKeepWarmRestartsTheTimer() async throws {
        let spy = LoaderSpy()
        let sleeper = ManualSleeper()
        let lifecycle = makeLifecycle(spy: spy, sleeper: sleeper)

        _ = try await lifecycle.transcribe([0.1], options: .fixed("en"))
        await eventually { sleeper.pendingCount == 1 }
        _ = try await lifecycle.transcribe([0.1], options: .fixed("en"))
        // The old timer was cancelled and a single new one scheduled.
        await eventually { sleeper.pendingCount == 1 }
        XCTAssertEqual(spy.loadCount, 1)
    }

    func testReloadsAfterUnload() async throws {
        let spy = LoaderSpy()
        let sleeper = ManualSleeper()
        let lifecycle = makeLifecycle(spy: spy, sleeper: sleeper)

        _ = try await lifecycle.transcribe([0.1], options: .fixed("en"))
        await eventually { sleeper.pendingCount == 1 }
        sleeper.fireAll()
        await eventually { await lifecycle.state == .unloaded }

        _ = try await lifecycle.transcribe([0.1], options: .fixed("en"))
        XCTAssertEqual(spy.loadCount, 2)
    }

    func testZeroKeepWarmUnloadsRightAfterUse() async throws {
        let spy = LoaderSpy()
        let lifecycle = ModelLifecycle(modelURL: turboURL, keepWarm: 0, loader: { try spy.load($0) })
        _ = try await lifecycle.transcribe([0.1], options: .fixed("en"))
        await eventually { await lifecycle.state == .unloaded }
    }

    func testSwitchingModelUnloadsAndNextUseLoadsTheNewFile() async throws {
        let spy = LoaderSpy()
        let lifecycle = makeLifecycle(spy: spy, sleeper: ManualSleeper())

        _ = try await lifecycle.transcribe([0.1], options: .fixed("en"))
        await lifecycle.configure(modelURL: smallURL, keepWarm: 300)
        let state = await lifecycle.state
        XCTAssertEqual(state, .unloaded)
        await eventually { spy.liveModelCount == 0 }

        _ = try await lifecycle.transcribe([0.1], options: .fixed("en"))
        XCTAssertEqual(spy.loadedURLs, [turboURL, smallURL])
    }

    func testChangingOnlyKeepWarmKeepsTheModelLoaded() async throws {
        let spy = LoaderSpy()
        let sleeper = ManualSleeper()
        let lifecycle = makeLifecycle(spy: spy, sleeper: sleeper)

        _ = try await lifecycle.transcribe([0.1], options: .fixed("en"))
        await lifecycle.configure(modelURL: turboURL, keepWarm: 60)
        let state = await lifecycle.state
        XCTAssertEqual(state, .loaded)
        await eventually { sleeper.pendingDurations == [60] }
    }

    func testLoadFailureIsThrownAndRetriedNextTime() async throws {
        let spy = LoaderSpy()
        spy.failure = WhisperError.modelLoadFailed(path: "x")
        let lifecycle = makeLifecycle(spy: spy, sleeper: ManualSleeper())

        do {
            _ = try await lifecycle.transcribe([0.1], options: .fixed("en"))
            XCTFail("expected failure")
        } catch {
            XCTAssertEqual(error as? WhisperError, .modelLoadFailed(path: "x"))
        }
        let state = await lifecycle.state
        XCTAssertEqual(state, .unloaded)

        spy.failure = nil
        _ = try await lifecycle.transcribe([0.1], options: .fixed("en"))
        XCTAssertEqual(spy.loadCount, 2)
    }

    func testPrewarmSwallowsLoadErrors() async {
        let spy = LoaderSpy()
        spy.failure = TestError("missing")
        let lifecycle = makeLifecycle(spy: spy, sleeper: ManualSleeper())
        await lifecycle.prewarm()
        let state = await lifecycle.state
        XCTAssertEqual(state, .unloaded)
    }

    // MARK: Preloading and "Always"

    func testPrewarmLoadsAheadOfUseAndStartsTheKeepWarmTimer() async throws {
        let spy = LoaderSpy()
        let sleeper = ManualSleeper()
        let lifecycle = makeLifecycle(keepWarm: 300, spy: spy, sleeper: sleeper)

        await lifecycle.prewarm()
        let state = await lifecycle.state
        XCTAssertEqual(state, .loaded)
        await eventually { sleeper.pendingDurations == [300] }

        _ = try await lifecycle.transcribe([0.1], options: .fixed("en"))
        XCTAssertEqual(spy.loadCount, 1, "the preloaded model is reused")
    }

    func testAlwaysNeverSchedulesAnUnload() async throws {
        let spy = LoaderSpy()
        let sleeper = ManualSleeper()
        let lifecycle = makeLifecycle(keepWarm: .infinity, spy: spy, sleeper: sleeper)

        await lifecycle.prewarm()
        _ = try await lifecycle.transcribe([0.1], options: .fixed("en"))

        XCTAssertEqual(sleeper.pendingCount, 0)
        let state = await lifecycle.state
        XCTAssertEqual(state, .loaded)
        XCTAssertEqual(spy.liveModelCount, 1)
    }

    func testSwitchingToAlwaysCancelsAPendingUnload() async throws {
        let spy = LoaderSpy()
        let sleeper = ManualSleeper()
        let lifecycle = makeLifecycle(keepWarm: 300, spy: spy, sleeper: sleeper)

        _ = try await lifecycle.transcribe([0.1], options: .fixed("en"))
        await eventually { sleeper.pendingCount == 1 }
        await lifecycle.configure(modelURL: turboURL, keepWarm: .infinity)

        await eventually { sleeper.pendingCount == 0 }
        let state = await lifecycle.state
        XCTAssertEqual(state, .loaded)
    }

    func testSwitchingFromAlwaysToATimeoutSchedulesAnUnload() async throws {
        let spy = LoaderSpy()
        let sleeper = ManualSleeper()
        let lifecycle = makeLifecycle(keepWarm: .infinity, spy: spy, sleeper: sleeper)

        await lifecycle.prewarm()
        await lifecycle.configure(modelURL: turboURL, keepWarm: 60)

        await eventually { sleeper.pendingDurations == [60] }
    }

    func testPassesOptionsThroughToTheModel() async throws {
        let spy = LoaderSpy()
        let lifecycle = makeLifecycle(spy: spy, sleeper: ManualSleeper())
        let options = TranscriptionOptions(language: .detect(among: ["pt", "de"]), strategy: .greedy)

        let result = try await lifecycle.transcribe([0.1], options: options)

        XCTAssertEqual(result.language, "pt")
        XCTAssertEqual(spy.lastModel?.calls.map(\.options), [options])
    }

    func testStateHandlerSeesTransitions() async throws {
        let spy = LoaderSpy()
        let sleeper = ManualSleeper()
        let lifecycle = makeLifecycle(spy: spy, sleeper: sleeper)
        let recorded = StateRecorder()
        await lifecycle.setStateHandler { recorded.append($0) }

        _ = try await lifecycle.transcribe([0.1], options: .fixed("en"))
        await eventually { sleeper.pendingCount == 1 }
        sleeper.fireAll()
        await eventually { recorded.states == [.loading, .loaded, .unloaded] }
    }
}

private final class StateRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _states: [ModelLifecycle.State] = []
    var states: [ModelLifecycle.State] { lock.lock(); defer { lock.unlock() }; return _states }
    func append(_ s: ModelLifecycle.State) { lock.lock(); _states.append(s); lock.unlock() }
}
