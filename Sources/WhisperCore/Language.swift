import CWhisper

/// A spoken language Whisper can transcribe, identified by its Whisper code
/// (ISO 639-1 in almost all cases, e.g. "en", "pt", "uk", "de").
public struct Language: Hashable, Codable, Identifiable, Sendable {
    public let code: String
    public let name: String

    public var id: String { code }

    public init(code: String, name: String) {
        self.code = code
        self.name = name
    }
}

extension Language {
    public static let english = Language(code: "en", name: "English")
    public static let portuguese = Language(code: "pt", name: "Portuguese")
    public static let ukrainian = Language(code: "uk", name: "Ukrainian")
    public static let german = Language(code: "de", name: "German")

    /// Languages pinned to the top of every picker, in this order. Auto
    /// mode picks among these.
    public static let featured: [Language] = [.english, .portuguese, .ukrainian, .german]

    /// Detect the language, restricted to `featured`. Not a Whisper code.
    public static let auto = Language(code: "auto", name: "Auto (English, Portuguese, Ukrainian, German)")

    /// Short name for menus.
    public var shortName: String {
        self == .auto ? "Auto" : name
    }

    /// Every language the linked whisper.cpp build knows about, read from the
    /// library itself so the list can never drift from what the model accepts.
    /// Featured languages come first, the rest alphabetically by name.
    public static let all: [Language] = {
        let featuredCodes = Set(featured.map(\.code))
        var others: [Language] = []
        for id in 0...whisper_lang_max_id() {
            guard let codePtr = whisper_lang_str(id), let namePtr = whisper_lang_str_full(id) else { continue }
            let code = String(cString: codePtr)
            guard !featuredCodes.contains(code) else { continue }
            others.append(Language(code: code, name: String(cString: namePtr).capitalized))
        }
        others.sort { $0.name < $1.name }
        return featured + others
    }()

    /// Looks a language up by Whisper code, e.g. `Language.withCode("pt")`,
    /// or "auto" for `Language.auto`.
    public static func withCode(_ code: String) -> Language? {
        code == auto.code ? auto : all.first { $0.code == code }
    }

    /// True when whisper.cpp accepts this code.
    public var isSupportedByWhisper: Bool {
        whisper_lang_id(code) >= 0
    }
}
