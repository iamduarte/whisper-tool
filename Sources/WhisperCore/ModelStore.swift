import Foundation

/// Where Whisper model files live on disk and which ones are present.
/// (Parakeet models live in FluidAudio's own folder.)
public struct ModelStore: Sendable {
    public let directory: URL

    public init(directory: URL = ModelStore.defaultDirectory) {
        self.directory = directory
    }

    /// ~/Library/Application Support/WhisperTool/Models on macOS
    /// (~/.local/share/WhisperTool/Models on Linux).
    public static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("WhisperTool/Models", isDirectory: true)
    }

    public func url(for model: CatalogModel) -> URL {
        directory.appendingPathComponent(model.fileName)
    }

    /// True when the file exists and has exactly the expected size, so a
    /// half-finished download never counts as installed.
    public func isDownloaded(_ model: CatalogModel) -> Bool {
        model.engine == .whisper && fileSize(at: url(for: model)) == model.sizeBytes
    }

    public func downloadedModels() -> [CatalogModel] {
        CatalogModel.whisperModels.filter(isDownloaded)
    }

    public func delete(_ model: CatalogModel) throws {
        let url = url(for: model)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    func ensureDirectoryExists() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func fileSize(at url: URL) -> Int64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber
        else { return nil }
        return size.int64Value
    }
}
