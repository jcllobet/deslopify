import Foundation

/// The Slop Sans default document score: a character n-gram linear model distilled from DualDet-v3-9B
/// by EcoGPT. It scores the first 160 words and needs at least 45 words.
///
/// Packs 1–6 byte ASCII n-grams into `UInt64` keys for allocation-free scoring.
public struct PassageScorer: Sendable {
    public enum Result: Equatable, Sendable {
        case tooShort(words: Int)
        case unavailable
        case scored(score: Int, strongSignal: Bool)
    }

    let weights: [UInt64: Int]
    let threshold: Int
    let longest: Int

    public static let standard: PassageScorer = {
        let url = Bundle.module.resourceURL!.appendingPathComponent("Resources/rank.json")
        return PassageScorer(json: try! Data(contentsOf: url))
    }()

    init(json: Data) {
        struct Model: Decodable { let threshold: Int; let weights: [String: Int] }
        let model = try! JSONDecoder().decode(Model.self, from: json)
        var packed: [UInt64: Int] = [:]
        packed.reserveCapacity(model.weights.count)
        var maxLen = 0
        for (token, value) in model.weights {
            var key: UInt64 = 0
            var len = 0
            for byte in token.utf8 {
                key = (key << 8) | UInt64(byte)
                len += 1
            }
            if len > 0 && len <= 8 {
                packed[key] = value
                if len > maxLen { maxLen = len }
            }
        }
        weights = packed
        threshold = model.threshold
        longest = maxLen
    }

    /// Single-pass port of `cleanPassage` producing `" " + cleaned + " "` as ASCII bytes plus word counts.
    static func cleanBytes(_ input: String) -> (bytes: [UInt8], rawWords: Int, cleanedWords: Int) {
        var rawWords = 0
        var inWord = false
        var bytes: [UInt8] = [0x20]
        bytes.reserveCapacity(min(input.utf8.count + 2, 1200))
        var inDigits = false
        var needSpace = false

        @inline(__always)
        func emitSpace() {
            inDigits = false
            if bytes.last != 0x20 { bytes.append(0x20) }
        }

        for scalar in input.unicodeScalars {
            if scalar.properties.isWhitespace {
                if inWord {
                    inWord = false
                    if rawWords < 160 { needSpace = true }
                }
                continue
            }
            if !inWord {
                rawWords += 1
                inWord = true
                if rawWords > 160 { continue }
                if needSpace {
                    emitSpace()
                    needSpace = false
                }
            }
            if rawWords > 160 { continue }

            let v = scalar.value
            if v == 0x2019 {
                inDigits = false
                bytes.append(0x27)
            } else if v >= 0x30 && v <= 0x39 {
                if !inDigits {
                    bytes.append(0x30)
                    inDigits = true
                }
            } else if (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A)
                        || v == 0x2C || v == 0x2E || v == 0x27 || v == 0x3F
                        || v == 0x21 || v == 0x3A || v == 0x3B || v == 0x2D {
                inDigits = false
                bytes.append(UInt8(v))
            } else {
                emitSpace()
            }
        }

        if bytes.last != 0x20 { bytes.append(0x20) }
        var cleanedWords = 0
        var prevSpace = true
        for b in bytes {
            let isSpace = b == 0x20
            if !isSpace && prevSpace { cleanedWords += 1 }
            prevSpace = isSpace
        }
        return (bytes, rawWords, cleanedWords)
    }

    public func score(_ input: String) -> Result {
        let (bytes, rawWords, cleanedWords) = PassageScorer.cleanBytes(input)
        if rawWords < 45 { return .tooShort(words: rawWords) }
        let cleanedLength = max(0, bytes.count - 2)
        if cleanedLength > 8000 || cleanedWords < 40 { return .unavailable }
        var total = 0
        let count = bytes.count
        for start in 0..<count {
            var key: UInt64 = 0
            let limit = min(start + longest, count)
            for end in start..<limit {
                key = (key << 8) | UInt64(bytes[end])
                if let w = weights[key] { total += w }
            }
        }
        return .scored(score: total, strongSignal: total >= threshold)
    }
}
