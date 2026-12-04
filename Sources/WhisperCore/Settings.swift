import Foundation

/// How the hotkey drives recording.
public enum RecordingMode: String, Codable, CaseIterable, Sendable {
    /// Hold the key to record; release to transcribe.
    case pushToTalk
    /// Press once to start, press again to stop and transcribe.
    case toggle

    public var displayName: String {
        switch self {
        case .pushToTalk: return "Push to talk (hold)"
        case .toggle: return "Toggle (press to start/stop)"
        }
    }
}

/// Everything the user can configure. Persisted as one JSON blob.
///
/// Decoding is lenient: a missing or unknown key falls back to the default,
/// so settings written by an older or newer build never reset the rest.
public struct AppSettings: Codable, Equatable, Sendable {
    public var hotkey: HotkeyTrigger = .rightCommand
    public var recordingMode: RecordingMode = .pushToTalk
    /// Whisper language code, e.g. "en". Manual selection, no auto-detect (see design doc).
    public var languageCode: String = Language.english.code
    public var modelID: String = WhisperModel.default.id
    /// How long the model stays in memory after the last dictation. 0 unloads right away.
    public var keepModelWarmMinutes: Int = 5
    /// Put whatever was on the clipboard back after pasting the transcript.
    public var restoreClipboard: Bool = true
    public var playSounds: Bool = true
    public var showRecordingHUD: Bool = true

    public static let keepWarmRange = 0...60

    public init() {}

    public var language: Language {
        Language.withCode(languageCode) ?? .english
    }

    public var model: WhisperModel {
        WhisperModel.withID(modelID) ?? .default
    }

    public var keepModelWarmSeconds: TimeInterval {
        TimeInterval(keepModelWarmMinutes.clamped(to: Self.keepWarmRange) * 60)
    }

    private enum CodingKeys: String, CodingKey {
        case hotkey, recordingMode, languageCode, modelID, keepModelWarmMinutes
        case restoreClipboard, playSounds, showRecordingHUD
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        hotkey = (try? c.decodeIfPresent(HotkeyTrigger.self, forKey: .hotkey)) ?? d.hotkey
        recordingMode = (try? c.decodeIfPresent(RecordingMode.self, forKey: .recordingMode)) ?? d.recordingMode
        languageCode = (try? c.decodeIfPresent(String.self, forKey: .languageCode)) ?? d.languageCode
        modelID = (try? c.decodeIfPresent(String.self, forKey: .modelID)) ?? d.modelID
        keepModelWarmMinutes = ((try? c.decodeIfPresent(Int.self, forKey: .keepModelWarmMinutes)) ?? d.keepModelWarmMinutes)
            .clamped(to: Self.keepWarmRange)
        restoreClipboard = (try? c.decodeIfPresent(Bool.self, forKey: .restoreClipboard)) ?? d.restoreClipboard
        playSounds = (try? c.decodeIfPresent(Bool.self, forKey: .playSounds)) ?? d.playSounds
        showRecordingHUD = (try? c.decodeIfPresent(Bool.self, forKey: .showRecordingHUD)) ?? d.showRecordingHUD
    }
}

/// Loads and saves `AppSettings`.
public protocol SettingsStore: AnyObject {
    func load() -> AppSettings
    func save(_ settings: AppSettings)
}

/// Stores settings as JSON under a single `UserDefaults` key.
public final class UserDefaultsSettingsStore: SettingsStore {
    public static let defaultKey = "settings.v1"

    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = UserDefaultsSettingsStore.defaultKey) {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> AppSettings {
        guard let data = defaults.data(forKey: key),
              let settings = try? JSONDecoder().decode(AppSettings.self, from: data)
        else { return AppSettings() }
        return settings
    }

    public func save(_ settings: AppSettings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: key)
    }
}

/// Keeps settings in memory only. For tests and previews.
public final class InMemorySettingsStore: SettingsStore {
    public private(set) var settings: AppSettings

    public init(_ settings: AppSettings = AppSettings()) {
        self.settings = settings
    }

    public func load() -> AppSettings { settings }
    public func save(_ settings: AppSettings) { self.settings = settings }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
