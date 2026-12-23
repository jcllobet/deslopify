import Foundation

public enum SlopCategory: String, Sendable {
    case contrast = "Contrast cliché"
    case signatureCue = "Signature cue"
    case cliché = "AI cliché"
    case learnedPair = "AI word pair"
}

public enum Certainty: String, Sendable {
    case veryHigh = "Very high"
    case high = "High"
    case moderate = "Moderate"
}

public struct SlopMatch: Equatable, Sendable {
    public let range: NSRange
    public let category: SlopCategory
}

/// Finds slop phrases with the same rules and precedence as the Slop Sans `calt` feature.
///
/// The font runs two passes over the text. The first pass marks cue phrases and gap templates such as
/// "it's not just X, it's Y". The second pass marks dictionary phrases on unmarked text, longest phrase
/// first, and only at word boundaries. Matching is case-insensitive, treats `’` as `'`, and works on
/// UTF-16 code units so that ranges map directly to `NSString` and Accessibility ranges.
public struct Highlighter: Sendable {
    struct Pattern: Sendable {
        let prefix: [UInt16]
        let gaps: ClosedRange<Int>?
        let suffix: [UInt16]
        let category: SlopCategory
    }

    struct DictWord: Sendable {
        let units: [UInt16]
        let category: SlopCategory
    }

    let guards: [[UInt16]: [[UInt16]]]
    let patterns: [UInt16: [Pattern]]
    let dictionary: [UInt16: [DictWord]]

    public static let standard = Highlighter(lexicon: .standard)

    /// HarfBuzz matches at most 64 glyphs in one contextual rule, so the font never marks longer phrases.
    static let maxContextLength = 64

    public init(lexicon: Lexicon) {
        let key = { (s: String) in s.utf16.map { Highlighter.canonical($0)! } }
        var guards: [[UInt16]: [[UInt16]]] = [:]
        for cue in lexicon.cues where cue.last!.isLetter {
            guards[[key(cue)[0]], default: []].append(key(cue))
        }
        var ordered: [Pattern] = lexicon.cues.map { Pattern(prefix: key($0), gaps: nil, suffix: [], category: .signatureCue) }
        for (prefix, suffix) in [
            ("it's", "it's"), ("it is", "it is"), ("is", "it is"),
            ("it's", "it is"), ("it is", "it's"), ("is", "it's"),
        ] {
            for separator in [", ", ". ", " — "] {
                ordered.append(Pattern(prefix: key(prefix + " not just "), gaps: 1...32, suffix: key(separator + suffix), category: .contrast))
            }
        }
        for (prefix, suffix) in [
            ("you don't need more ", ", you need"),
            ("that's where ", " comes into play"),
            ("this is where ", " comes into play"),
            ("where ", " comes into play"),
            ("stop ", ", start"),
            ("stop ", " and start"),
            ("it's not about ", ", it's about"),
            ("it's not about ", ". it's about"),
            ("this isn't ", ", it's"),
            ("it's not ", ", it's"),
            ("it's not ", ". it's"),
        ] {
            ordered.append(Pattern(prefix: key(prefix), gaps: 2...28, suffix: key(suffix), category: .contrast))
        }
        self.guards = guards
        self.patterns = Dictionary(grouping: ordered) { $0.prefix[0] }
        let words = lexicon.words
            .map { word -> DictWord in
                let units = key(word)
                let category: SlopCategory = lexicon.learned.contains(word) ? .learnedPair : .cliché
                return DictWord(units: units, category: category)
            }
            .filter { $0.units.count <= Highlighter.maxContextLength }
            .sorted { $0.units.count != $1.units.count ? $0.units.count > $1.units.count : $0.units.lexicographicallyPrecedes($1.units) }
        self.dictionary = Dictionary(grouping: words) { $0.units[0] }
    }

    static func canonical(_ unit: UInt16) -> UInt16? {
        switch unit {
        case 0x41...0x5A: return unit + 0x20
        case 0x61...0x7A, 0x20, 0x2C, 0x2E, 0x2D, 0x3F, 0x21, 0x3A, 0x30...0x39, 0x2014, 0x27: return unit
        case 0x2019: return 0x27
        default: return nil
        }
    }

    static func isLetter(_ unit: UInt16) -> Bool {
        (0x41...0x5A).contains(unit) || (0x61...0x7A).contains(unit)
    }

    static func isGap(_ key: UInt16?) -> Bool {
        guard let key else { return false }
        return (0x61...0x7A).contains(key) || key == 0x20 || key == 0x2D || key == 0x27
    }

    /// Returns the marked spans as UTF-16 ranges in ascending order. Adjacent marked spans are merged.
    public func ranges(in text: String) -> [NSRange] {
        matches(in: text).map(\.range)
    }

    /// Returns the marked spans along with the dominant rule category for each span.
    public func matches(in text: String) -> [SlopMatch] {
        let units = Array(text.utf16)
        let keys = units.map(Highlighter.canonical)
        let letter = units.map(Highlighter.isLetter)
        var marked = [SlopCategory?](repeating: nil, count: units.count)

        func matches(_ sequence: [UInt16], at start: Int) -> Bool {
            guard start + sequence.count <= keys.count else { return false }
            for (offset, unit) in sequence.enumerated() where keys[start + offset] != unit || marked[start + offset] != nil {
                return false
            }
            return true
        }
        func letterAt(_ index: Int) -> Bool { index < letter.count && letter[index] }

        func contrastStep(_ i: Int) -> Int {
            guard let first = keys[i] else { return 1 }
            if i > 0 && letter[i - 1] && letter[i] { return 1 }
            for cue in guards[[first]] ?? [] where matches(cue, at: i) {
                let after = i + cue.count
                if after + 1 < keys.count && keys[after] == 0x20 && letter[after + 1] { return 1 }
            }
            for pattern in patterns[first] ?? [] where matches(pattern.prefix, at: i) {
                let gapStart = i + pattern.prefix.count
                let lengths = pattern.gaps ?? 0...0
                for length in lengths {
                    guard gapStart + length <= keys.count else { break }
                    if length > 0 && !Highlighter.isGap(keys[gapStart + length - 1]) { break }
                    guard matches(pattern.suffix, at: gapStart + length) else { continue }
                    let end = gapStart + length + pattern.suffix.count
                    if letterAt(end) { return end - i }
                    for index in i..<end { marked[index] = pattern.category }
                    return end - i
                }
            }
            return 1
        }

        func dictionaryStep(_ i: Int) -> Int {
            guard marked[i] == nil, let first = keys[i], let words = dictionary[first] else { return 1 }
            if i > 0 && letter[i - 1] { return 1 }
            for word in words where matches(word.units, at: i) {
                let end = i + word.units.count
                if letterAt(end) { return word.units.count }
                for index in i..<end { marked[index] = word.category }
                return word.units.count
            }
            return 1
        }

        var i = 0
        while i < keys.count { i += contrastStep(i) }
        i = 0
        while i < keys.count { i += dictionaryStep(i) }

        var result: [SlopMatch] = []
        var start: Int?
        var dominant: SlopCategory = .cliché
        func priority(_ c: SlopCategory) -> Int {
            switch c {
            case .contrast: 4
            case .signatureCue: 3
            case .cliché: 2
            case .learnedPair: 1
            }
        }
        for index in 0...marked.count {
            let cat = index < marked.count ? marked[index] : nil
            if let cat {
                if start == nil {
                    start = index
                    dominant = cat
                } else if priority(cat) > priority(dominant) {
                    dominant = cat
                }
            } else if let s = start {
                result.append(SlopMatch(range: NSRange(location: s, length: index - s), category: dominant))
                start = nil
            }
        }
        return result
    }
}
