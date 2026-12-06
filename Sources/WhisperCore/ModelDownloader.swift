import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

public struct DownloadProgress: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case downloading
        case verifying
    }

    public var phase: Phase
    public var bytesReceived: Int64
    public var totalBytes: Int64

    public init(phase: Phase, bytesReceived: Int64, totalBytes: Int64) {
        self.phase = phase
        self.bytesReceived = bytesReceived
        self.totalBytes = totalBytes
    }

    public var fraction: Double {
        totalBytes > 0 ? min(1, Double(bytesReceived) / Double(totalBytes)) : 0
    }
}

public enum ModelDownloadError: Error, Equatable, LocalizedError {
    case httpStatus(Int)
    case sizeMismatch(expected: Int64, actual: Int64)
    case checksumMismatch

    public var errorDescription: String? {
        switch self {
        case .httpStatus(let code): return "The model server responded with HTTP \(code)."
        case .sizeMismatch(let expected, let actual):
            return "The download was incomplete (\(actual) of \(expected) bytes). Please try again."
        case .checksumMismatch: return "The downloaded model failed its integrity check. Please try again."
        }
    }
}

/// Fetches a URL to a local temporary file. Abstracted so tests don't hit the network.
public protocol DownloadTransport: Sendable {
    /// Downloads `url` and returns the path of a temporary file the caller
    /// now owns. Calls `progress(received, expectedTotal)` as data arrives.
    func download(from url: URL, progress: @escaping @Sendable (Int64, Int64?) -> Void) async throws -> URL
}

/// Downloads catalog models into a `ModelStore`, validates them, and
/// moves them into place atomically.
public struct ModelDownloader: Sendable {
    public let store: ModelStore
    private let transport: DownloadTransport

    public init(store: ModelStore, transport: DownloadTransport = URLSessionDownloadTransport()) {
        self.store = store
        self.transport = transport
    }

    /// Downloads `model` unless it's already present. Supports task cancellation.
    public func download(
        _ model: CatalogModel,
        progress: @escaping @Sendable (DownloadProgress) -> Void = { _ in }
    ) async throws {
        if store.isDownloaded(model) { return }
        try store.ensureDirectoryExists()

        let total = model.sizeBytes
        let tempURL = try await transport.download(from: model.downloadURL) { received, _ in
            progress(DownloadProgress(phase: .downloading, bytesReceived: received, totalBytes: total))
        }
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try Task.checkCancellation()

        let actual = store.fileSize(at: tempURL) ?? 0
        guard actual == total else {
            throw ModelDownloadError.sizeMismatch(expected: total, actual: actual)
        }

        progress(DownloadProgress(phase: .verifying, bytesReceived: total, totalBytes: total))
        if let digest = try Self.sha256Hex(of: tempURL), digest != model.sha256 {
            throw ModelDownloadError.checksumMismatch
        }
        try Task.checkCancellation()

        let destination = store.url(for: model)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: tempURL, to: destination)
    }

    /// SHA-256 of a file as lowercase hex, streamed in chunks so a 1.6 GB
    /// model never sits in memory. Returns nil where CryptoKit isn't
    /// available (Linux dev builds), which then rely on the size check.
    static func sha256Hex(of url: URL) throws -> String? {
        #if canImport(CryptoKit)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try autoreleasepool { try handle.read(upToCount: 8 * 1024 * 1024) }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        #else
        return nil
        #endif
    }
}

/// Real network transport built on a delegate-based URLSession download
/// task, which streams to disk and reports progress on macOS and Linux.
public final class URLSessionDownloadTransport: NSObject, DownloadTransport, @unchecked Sendable {
    public override init() {}

    public func download(from url: URL, progress: @escaping @Sendable (Int64, Int64?) -> Void) async throws -> URL {
        let delegate = DownloadDelegate(progress: progress)
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: url)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.continuation = continuation
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }
}

private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let progress: @Sendable (Int64, Int64?) -> Void
    private let lock = NSLock()
    private var _continuation: CheckedContinuation<URL, Error>?
    private var finishedFile: URL?

    var continuation: CheckedContinuation<URL, Error>? {
        get { lock.lock(); defer { lock.unlock() }; return _continuation }
        set { lock.lock(); _continuation = newValue; lock.unlock() }
    }

    init(progress: @escaping @Sendable (Int64, Int64?) -> Void) {
        self.progress = progress
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        progress(totalBytesWritten, totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // URLSession deletes `location` when this returns, so move it now.
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            finish(.failure(ModelDownloadError.httpStatus(http.statusCode)))
            return
        }
        let keep = FileManager.default.temporaryDirectory
            .appendingPathComponent("whisper-tool-\(UUID().uuidString).download")
        do {
            try FileManager.default.moveItem(at: location, to: keep)
            lock.lock(); finishedFile = keep; lock.unlock()
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(.failure(error))
            return
        }
        lock.lock(); let file = finishedFile; lock.unlock()
        if let file {
            finish(.success(file))
        } else {
            finish(.failure(URLError(.cannotCreateFile)))
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        lock.lock()
        let c = _continuation
        _continuation = nil
        lock.unlock()
        c?.resume(with: result)
    }
}
