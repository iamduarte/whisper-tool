import Foundation

/// Word error rate: (substitutions + deletions + insertions) / reference
/// words, the standard speech-recognition accuracy measure. Lower is better.
public enum WordErrorRate {
    public struct Result: Equatable, Sendable {
        /// Edits needed to turn the hypothesis into the reference.
        public var errors: Int
        public var referenceWords: Int

        public var rate: Double {
            referenceWords > 0 ? Double(errors) / Double(referenceWords) : (errors > 0 ? 1 : 0)
        }

        public static func + (a: Result, b: Result) -> Result {
            Result(errors: a.errors + b.errors, referenceWords: a.referenceWords + b.referenceWords)
        }

        public static let zero = Result(errors: 0, referenceWords: 0)
    }

    public static func compute(reference: String, hypothesis: String) -> Result {
        let ref = words(reference)
        let hyp = words(hypothesis)
        return Result(errors: editDistance(ref, hyp), referenceWords: ref.count)
    }

    /// Lowercased words with punctuation removed. Accents are kept: "é" and
    /// "e" are different words in Portuguese. Apostrophes and hyphens inside
    /// words are kept ("don't", "bem-vindo").
    static func words(_ text: String) -> [String] {
        text.lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map { word in
                String(word.unicodeScalars.filter { scalar in
                    !CharacterSet.punctuationCharacters.contains(scalar) || scalar == "'" || scalar == "’" || scalar == "-"
                })
                .trimmingCharacters(in: CharacterSet(charactersIn: "'’-"))
            }
            .filter { !$0.isEmpty }
    }

    /// Levenshtein distance over words.
    static func editDistance(_ a: [String], _ b: [String]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }
}
