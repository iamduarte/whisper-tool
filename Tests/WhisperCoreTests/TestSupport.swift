import Foundation
import XCTest
@testable import WhisperCore

// MARK: - Time

/// A `Sleeper` that only wakes when the test says so.
final class ManualSleeper: Sleeper, @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [UUID: (seconds: TimeInterval, continuation: CheckedContinuation<Void, Error>)] = [:]

    var pendingCount: Int {
        lock.lock(); defer { lock.unlock() }
        return waiters.count
    }

    var pendingDurations: [TimeInterval] {
        lock.lock(); defer { lock.unlock() }
        return waiters.values.map(\.seconds)
    }

    func sleep(seconds: TimeInterval) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock()
                    c.resume(throwing: CancellationError())
                    return
                }
                waiters[id] = (seconds, c)
                lock.unlock()
            }
        } onCancel: {
            lock.lock()
            let waiter = waiters.removeValue(forKey: id)
            lock.unlock()
            waiter?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Wakes every sleeper, as if their time had elapsed.
    func fireAll() {
        lock.lock()
        let pending = waiters.values.map(\.continuation)
        waiters.removeAll()
        lock.unlock()
        pending.forEach { $0.resume() }
    }
}

/// Polls `condition` until it holds, failing the test after `timeout`.
func eventually(
    timeout: TimeInterval = 2,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ condition: @escaping () async -> Bool
) async {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return }
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
    XCTFail("condition not met within \(timeout)s", file: file, line: line)
}

// MARK: - Audio

enum TestAudio {
    /// A tone loud enough to count as speech for the silence check.
    static func tone(seconds: Double, sampleRate: Double = 48_000, frequency: Double = 440, amplitude: Float = 0.3) -> CapturedAudio {
        let count = Int(seconds * sampleRate)
        let samples = (0..<count).map { i in
            amplitude * Float(sin(2 * Double.pi * frequency * Double(i) / sampleRate))
        }
        return CapturedAudio(samples: samples, sampleRate: sampleRate)
    }

    static func silence(seconds: Double, sampleRate: Double = 48_000) -> CapturedAudio {
        CapturedAudio(samples: [Float](repeating: 0, count: Int(seconds * sampleRate)), sampleRate: sampleRate)
    }
}

struct TestError: Error, LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// MARK: - Speech model fakes

extension TranscriptionOptions {
    /// Accurate decoding in a fixed language.
    static func fixed(_ code: String) -> TranscriptionOptions {
        TranscriptionOptions(language: .fixed(code))
    }
}

extension LanguageMode {
    /// The language a fake model "transcribes" in: the fixed code, or the
    /// first candidate when detecting.
    var fakeResult: String {
        switch self {
        case .fixed(let code): return code
        case .detect(let candidates): return candidates.first ?? "en"
        }
    }
}

final class FakeSpeechModel: LoadedSpeechModel, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [(sampleCount: Int, options: TranscriptionOptions)] = []
    var calls: [(sampleCount: Int, options: TranscriptionOptions)] { lock.withLock { _calls } }

    func transcribe(_ samples: [Float], options: TranscriptionOptions) async throws -> Transcription {
        lock.withLock { _calls.append((samples.count, options)) }
        return Transcription(text: "hello world", language: options.language.fakeResult)
    }
}

/// Counts loads and hands out fresh fake models, optionally failing or blocking.
final class LoaderSpy: @unchecked Sendable {
    private let lock = NSLock()
    private var _loadCount = 0
    private var _loadedModels: [CatalogModel] = []
    private var _models: [WeakModel] = []
    var failure: Error?
    /// When set, loads wait on this semaphore before returning.
    var gate: DispatchSemaphore?

    struct WeakModel { weak var model: FakeSpeechModel? }

    var loadCount: Int { lock.lock(); defer { lock.unlock() }; return _loadCount }
    var loadedModels: [CatalogModel] { lock.withLock { _loadedModels } }
    /// The most recently loaded model, if still alive.
    var lastModel: FakeSpeechModel? { lock.withLock { _models.last?.model } }
    /// Models handed out that are still alive (i.e. not unloaded).
    var liveModelCount: Int { lock.lock(); defer { lock.unlock() }; return _models.filter { $0.model != nil }.count }

    func load(_ model: CatalogModel) throws -> LoadedSpeechModel {
        gate?.wait()
        lock.lock(); defer { lock.unlock() }
        _loadCount += 1
        _loadedModels.append(model)
        if let failure { throw failure }
        let loaded = FakeSpeechModel()
        _models.append(WeakModel(model: loaded))
        return loaded
    }
}

// MARK: - Dictation fakes

final class FakeRecorder: AudioRecording {
    var audioToReturn = TestAudio.tone(seconds: 1)
    var startError: Error?
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var isRecording = false

    func start() throws {
        if let startError { throw startError }
        startCount += 1
        isRecording = true
    }

    func stop() -> CapturedAudio {
        stopCount += 1
        isRecording = false
        return audioToReturn
    }
}

final class FakeTranscriber: Transcribing, @unchecked Sendable {
    private let lock = NSLock()
    private var _result: Result<String, Error> = .success("Hello world.")
    private var _prewarmCount = 0
    private var _requests: [(sampleCount: Int, options: TranscriptionOptions)] = []

    var result: Result<String, Error> {
        get { lock.lock(); defer { lock.unlock() }; return _result }
        set { lock.lock(); _result = newValue; lock.unlock() }
    }
    var prewarmCount: Int { lock.lock(); defer { lock.unlock() }; return _prewarmCount }
    var requests: [(sampleCount: Int, options: TranscriptionOptions)] { lock.withLock { _requests } }

    func prewarm() async {
        lock.withLock { _prewarmCount += 1 }
    }

    func transcribe(_ samples: [Float], options: TranscriptionOptions) async throws -> Transcription {
        let r = lock.withLock {
            _requests.append((samples.count, options))
            return _result
        }
        return Transcription(text: try r.get(), language: options.language.fakeResult)
    }
}

final class FakeInserter: TextInserting {
    private(set) var inserted: [String] = []
    var error: Error?

    func insert(_ text: String) async throws {
        if let error { throw error }
        inserted.append(text)
    }
}
