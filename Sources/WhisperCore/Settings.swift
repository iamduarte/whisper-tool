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

/// Accuracy/speed trade-off for decoding.
public enum DecodingMode: String, Codable, CaseIterable, Sendable {
    /// Beam search with 5 beams.
    case accurate
    /// Greedy decoding.
    case fast

    public var displayName: String {
        switch self {
        case .accurate: return "Accurate"
        case .fast: return "Fast"
        }
    }

    public var strategy: DecodingStrategy {
        switch self {
        case .accurate: return .accurate
        case .fast: return .greedy
        }
    }
}

/// How long the model stays in memory after it was last used.
public enum KeepLoaded: Hashable, Sendable {
    /// 0 unloads right after each dictation.
    case minutes(Int)
    /// Load at launch and never unload.
    case always

    /// The choices offered in Settings.
    public static let choices: [KeepLoaded] = [
        .minutes(0), .minutes(1), .minutes(5), .minutes(15), .minutes(30), .minutes(60), .always,
    ]

    public var displayName: String {
        switch self {
        case .always: return "Always"
        case .minutes(0): return "Unload right away"
        case .minutes(1): return "1 minute"
        case .minutes(let m): return "\(m) minutes"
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
    /// Whisper language code, e.g. "en", or `Language.auto.code` to detect
    /// among the featured languages.
    public var languageCode: String = Language.auto.code
    public var modelID: String = CatalogModel.default.id
    public var decoding: DecodingMode = .accurate
    /// How long the model stays in memory after the last dictation. 0 unloads right away.
    /// Ignored while `keepModelAlwaysLoaded` is on.
    public var keepModelWarmMinutes: Int = 5
    /// Load the model at launch and never unload it.
    public var keepModelAlwaysLoaded: Bool = false
    /// Put whatever was on the clipboard back after pasting the transcript.
    public var restoreClipboard: Bool = true
    public var playSounds: Bool = true
    public var showRecordingHUD: Bool = true
    /// Keep each dictation's audio and transcript in `RecordingArchive`, to
    /// compare models on real speech with `wt-bench --compare`.
    public var saveRecordings: Bool = false

    public static let keepWarmRange = 0...60

    public init() {}

    public var language: Language {
        Language.withCode(languageCode) ?? .english
    }

    public var model: CatalogModel {
        CatalogModel.withID(modelID) ?? .default
    }

    /// Seconds to keep the model loaded after use; `.infinity` for Always.
    public var keepModelWarmSeconds: TimeInterval {
        keepModelAlwaysLoaded ? .infinity : TimeInterval(keepModelWarmMinutes.clamped(to: Self.keepWarmRange) * 60)
    }

    /// The keep-loaded setting as one value, for pickers.
    public var keepLoaded: KeepLoaded {
        get { keepModelAlwaysLoaded ? .always : .minutes(keepModelWarmMinutes) }
        set {
            switch newValue {
            case .always:
                keepModelAlwaysLoaded = true
            case .minutes(let m):
                keepModelAlwaysLoaded = false
                keepModelWarmMinutes = m.clamped(to: Self.keepWarmRange)
            }
        }
    }

    /// What to pass to the speech model for a dictation.
    public var transcriptionOptions: TranscriptionOptions {
        let mode: LanguageMode = languageCode == Language.auto.code
            ? .detect(among: Language.featured.map(\.code))
            : .fixed(language.code)
        return TranscriptionOptions(language: mode, strategy: decoding.strategy)
    }

    private enum CodingKeys: String, CodingKey {
        case hotkey, recordingMode, languageCode, modelID, decoding
        case keepModelWarmMinutes, keepModelAlwaysLoaded
        case restoreClipboard, playSounds, showRecordingHUD, saveRecordings
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        hotkey = (try? c.decodeIfPresent(HotkeyTrigger.self, forKey: .hotkey)) ?? d.hotkey
        recordingMode = (try? c.decodeIfPresent(RecordingMode.self, forKey: .recordingMode)) ?? d.recordingMode
        languageCode = (try? c.decodeIfPresent(String.self, forKey: .languageCode)) ?? d.languageCode
        modelID = (try? c.decodeIfPresent(String.self, forKey: .modelID)) ?? d.modelID
        decoding = (try? c.decodeIfPresent(DecodingMode.self, forKey: .decoding)) ?? d.decoding
        keepModelAlwaysLoaded = (try? c.decodeIfPresent(Bool.self, forKey: .keepModelAlwaysLoaded)) ?? d.keepModelAlwaysLoaded
        keepModelWarmMinutes = ((try? c.decodeIfPresent(Int.self, forKey: .keepModelWarmMinutes)) ?? d.keepModelWarmMinutes)
            .clamped(to: Self.keepWarmRange)
        restoreClipboard = (try? c.decodeIfPresent(Bool.self, forKey: .restoreClipboard)) ?? d.restoreClipboard
        playSounds = (try? c.decodeIfPresent(Bool.self, forKey: .playSounds)) ?? d.playSounds
        showRecordingHUD = (try? c.decodeIfPresent(Bool.self, forKey: .showRecordingHUD)) ?? d.showRecordingHUD
        saveRecordings = (try? c.decodeIfPresent(Bool.self, forKey: .saveRecordings)) ?? d.saveRecordings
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
