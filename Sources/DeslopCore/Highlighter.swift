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
/// Pass 1 marks cue phrases and contrast templates such as "it's not just X, it's Y".
/// Pass 2 matches dictionary phrases via a precompiled prefix trie on unmarked text, longest phrase
/// first, and only at word boundaries. Works on UTF-16 code units for direct `NSRange` / AX mapping.
public struct Highlighter: Sendable {
    struct Pattern: Sendable {
        let prefix: [UInt16]
        let gaps: ClosedRange<Int>?
        let suffix: [UInt16]
        let category: SlopCategory
    }

    struct TrieNode: Sendable {
        var children: [UInt16: Int] = [:]
        var category: SlopCategory?
    }

    let guards: [[UInt16]: [[UInt16]]]
    let patterns: [UInt16: [Pattern]]
    let trie: [TrieNode]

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

        var nodes: [TrieNode] = [TrieNode()]
        nodes.reserveCapacity(lexicon.words.count * 4)
        for word in lexicon.words {
            let units = key(word)
            guard units.count <= Highlighter.maxContextLength else { continue }
            var current = 0
            for unit in units {
                if let next = nodes[current].children[unit] {
                    current = next
                } else {
                    let next = nodes.count
                    nodes.append(TrieNode())
                    nodes[current].children[unit] = next
                    current = next
                }
            }
            nodes[current].category = lexicon.learned.contains(word) ? .learnedPair : .cliché
        }
        self.trie = nodes
    }

    @inline(__always)
    static func canonical(_ unit: UInt16) -> UInt16? {
        switch unit {
        case 0x41...0x5A: return unit + 0x20
        case 0x61...0x7A, 0x20, 0x2C, 0x2E, 0x2D, 0x3F, 0x21, 0x3A, 0x30...0x39, 0x2014, 0x27: return unit
        case 0x2019: return 0x27
        default: return nil
        }
    }

    @inline(__always)
    static func isLetter(_ unit: UInt16) -> Bool {
        (0x41...0x5A).contains(unit) || (0x61...0x7A).contains(unit)
    }

    @inline(__always)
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
        let count = units.count
        guard count > 0 else { return [] }
        let keys = units.map(Highlighter.canonical)
        let letter = units.map(Highlighter.isLetter)
        var marked = [SlopCategory?](repeating: nil, count: count)

        func matchesSeq(_ sequence: [UInt16], at start: Int) -> Bool {
            guard start + sequence.count <= count else { return false }
            for (offset, unit) in sequence.enumerated() where keys[start + offset] != unit || marked[start + offset] != nil {
                return false
            }
            return true
        }
        @inline(__always)
        func letterAt(_ index: Int) -> Bool { index < count && letter[index] }

        func contrastStep(_ i: Int) -> Int {
            guard let first = keys[i] else { return 1 }
            if i > 0 && letter[i - 1] && letter[i] { return 1 }
            if let cueGuards = guards[[first]] {
                for cue in cueGuards where matchesSeq(cue, at: i) {
                    let after = i + cue.count
                    if after + 1 < count && keys[after] == 0x20 && letter[after + 1] { return 1 }
                }
            }
            if let pats = patterns[first] {
                for pattern in pats where matchesSeq(pattern.prefix, at: i) {
                    let gapStart = i + pattern.prefix.count
                    let lengths = pattern.gaps ?? 0...0
                    for length in lengths {
                        guard gapStart + length <= count else { break }
                        if length > 0 && !Highlighter.isGap(keys[gapStart + length - 1]) { break }
                        guard matchesSeq(pattern.suffix, at: gapStart + length) else { continue }
                        let end = gapStart + length + pattern.suffix.count
                        if letterAt(end) { return end - i }
                        for index in i..<end { marked[index] = pattern.category }
                        return end - i
                    }
                }
            }
            return 1
        }

        func dictionaryStep(_ i: Int) -> Int {
            guard marked[i] == nil, let first = keys[i], var node = trie[0].children[first] else { return 1 }
            if i > 0 && letter[i - 1] { return 1 }
            var longestLen = 0
            var longestCat: SlopCategory?
            if let cat = trie[node].category {
                longestLen = 1
                longestCat = cat
            }
            var pos = i + 1
            while pos < count, marked[pos] == nil, let unit = keys[pos], let next = trie[node].children[unit] {
                node = next
                pos += 1
                if let cat = trie[node].category {
                    longestLen = pos - i
                    longestCat = cat
                }
            }
            guard longestLen > 0, let cat = longestCat else { return 1 }
            let end = i + longestLen
            if letterAt(end) { return longestLen }
            for index in i..<end { marked[index] = cat }
            return longestLen
        }

        var i = 0
        while i < count { i += contrastStep(i) }
        i = 0
        while i < count { i += dictionaryStep(i) }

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
        for index in 0...count {
            let cat = index < count ? marked[index] : nil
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
