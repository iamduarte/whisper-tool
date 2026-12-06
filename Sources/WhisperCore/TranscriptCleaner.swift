import Foundation

/// Turns Whisper's raw segment texts into the string that gets pasted.
///
/// The design doc sets literal Whisper output as the quality bar, so this
/// only removes things that are never speech: non-speech tags such as
/// "[BLANK_AUDIO]" or "(music)", and leftover whitespace.
public enum TranscriptCleaner {
    public static func clean(segments: [String]) -> String {
        clean(segments.joined())
    }

    public static func clean(_ raw: String) -> String {
        var text = raw

        // Bracketed tags are always annotations: [BLANK_AUDIO], [Music], [ Silence ].
        text = text.replacingOccurrences(of: #"\[[^\]]*\]"#, with: " ", options: .regularExpression)

        // Parenthesized or starred text is only dropped when it's the whole
        // remaining transcript, e.g. "(music)" or "*laughs*". In the middle
        // of real speech it may be what was meant.
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.range(of: #"^(\([^)]*\)|\*[^*]*\*)$"#, options: .regularExpression) != nil {
            return ""
        }

        // Collapse runs of whitespace that Whisper leaves between segments.
        text = text.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #" *\n *"#, with: "\n", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
