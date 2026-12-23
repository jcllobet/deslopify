import Foundation

/// Resolves the sentence or paragraph surrounding a UTF-16 phrase range.
public enum TextScope {
    /// Returns the union of sentences overlapping `phraseRange`, trimmed of trailing whitespace/newlines.
    public static func sentenceRange(in text: String, around phraseRange: NSRange) -> NSRange {
        let ns = text as NSString
        guard ns.length > 0 else { return NSRange(location: 0, length: 0) }
        let clamped = clamp(phraseRange, maxLength: ns.length)
        let paragraph = paragraphRange(in: text, around: clamped)
        var union: NSRange?
        ns.enumerateSubstrings(in: paragraph, options: [.bySentences, .substringNotRequired]) { _, range, _, _ in
            if NSIntersectionRange(range, clamped).length > 0 || (clamped.length == 0 && NSLocationInRange(clamped.location, range)) {
                union = union.map { NSUnionRange($0, range) } ?? range
            }
        }
        return trimTrailingWhitespace(union ?? paragraph, in: ns)
    }

    /// Returns the paragraph containing `phraseRange`, trimmed of trailing newline characters.
    public static func paragraphRange(in text: String, around phraseRange: NSRange) -> NSRange {
        let ns = text as NSString
        guard ns.length > 0 else { return NSRange(location: 0, length: 0) }
        let clamped = clamp(phraseRange, maxLength: ns.length)
        var range = ns.paragraphRange(for: clamped)
        while range.length > 0 {
            let last = ns.character(at: NSMaxRange(range) - 1)
            if last == 0x0A || last == 0x0D { range.length -= 1 } else { break }
        }
        return range
    }

    private static func clamp(_ range: NSRange, maxLength: Int) -> NSRange {
        let loc = max(0, min(range.location, maxLength))
        let len = max(0, min(range.length, maxLength - loc))
        return NSRange(location: loc, length: len)
    }

    private static func trimTrailingWhitespace(_ range: NSRange, in ns: NSString) -> NSRange {
        var r = range
        while r.length > 0 {
            let c = ns.character(at: NSMaxRange(r) - 1)
            if c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D { r.length -= 1 } else { break }
        }
        return r
    }
}
