import Foundation

public struct PasteMatch: Equatable, Sendable {
    public let diffPercent: Int
    public let isUnedited: Bool
}

/// Compares a clipboard item copied from an AI tool against text currently in a messaging composer
/// to tell whether the user edited it meaningfully before sending.
public enum PasteDiff {
    public static let minimumCharacters = 25
    public static let minimumWords = 4
    public static let editThresholdPercent = 15

    public static func normalize(_ text: String) -> String {
        let unified = text
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "“", with: "\"")
            .replacingOccurrences(of: "”", with: "\"")
        return unified
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .lowercased()
    }

    public static func isSubstantial(_ text: String) -> Bool {
        let norm = normalize(text)
        guard norm.count >= minimumCharacters else { return false }
        return norm.split(separator: " ").count >= minimumWords
    }

    /// Returns a `PasteMatch` if `draft` appears to contain `copied` with minimal or no edits, or `nil` otherwise.
    public static func evaluate(copied: String, draft: String) -> PasteMatch? {
        let copiedNorm = normalize(copied)
        let draftNorm = normalize(draft)
        guard copiedNorm.count >= minimumCharacters, draftNorm.count >= minimumCharacters else { return nil }

        if draftNorm == copiedNorm {
            return PasteMatch(diffPercent: 0, isUnedited: true)
        }

        if draftNorm.contains(copiedNorm) {
            let ratio = Double(copiedNorm.count) / Double(draftNorm.count)
            let diff = Int(((1.0 - ratio) * 100.0).rounded())
            if ratio >= 0.70 {
                return PasteMatch(diffPercent: diff, isUnedited: true)
            }
        }

        let a = Array(copiedNorm.split(separator: " ").prefix(150))
        let b = Array(draftNorm.split(separator: " ").prefix(150))
        guard a.count >= minimumWords, b.count >= minimumWords else { return nil }

        let common = lcsLength(a, b)
        let denom = max(a.count, b.count)
        let preserved = Double(common) / Double(denom)
        let diff = Int(((1.0 - preserved) * 100.0).rounded())
        guard diff < editThresholdPercent else { return nil }
        return PasteMatch(diffPercent: diff, isUnedited: true)
    }

    private static func lcsLength(_ a: [Substring], _ b: [Substring]) -> Int {
        let n = b.count
        var prev = [Int](repeating: 0, count: n + 1)
        var curr = [Int](repeating: 0, count: n + 1)
        for wordA in a {
            for j in 1...n {
                if wordA == b[j - 1] {
                    curr[j] = prev[j - 1] + 1
                } else {
                    curr[j] = max(prev[j], curr[j - 1])
                }
            }
            swap(&prev, &curr)
        }
        return prev[n]
    }
}
