import Foundation

/// The Slop Sans default document score: a character n-gram linear model distilled from DualDet-v3-9B
/// by EcoGPT. It scores the first 160 words and needs at least 45 words.
public struct PassageScorer: Sendable {
    public enum Result: Equatable, Sendable {
        case tooShort(words: Int)
        case unavailable
        case scored(score: Int, strongSignal: Bool)
    }

    let weights: [String: Int]
    let threshold: Int
    let longest: Int

    public static let standard: PassageScorer = {
        let url = Bundle.module.resourceURL!.appendingPathComponent("Resources/rank.json")
        return PassageScorer(json: try! Data(contentsOf: url))
    }()

    init(json: Data) {
        struct Model: Decodable { let threshold: Int; let weights: [String: Int] }
        let model = try! JSONDecoder().decode(Model.self, from: json)
        weights = model.weights
        threshold = model.threshold
        longest = model.weights.keys.map(\.count).max() ?? 0
    }

    /// Matches the editor's `cleanPassage`: first 160 words, digits to `0`, unsupported characters to spaces.
    static func clean(_ input: String) -> String {
        let words = input.split(whereSeparator: \.isWhitespace).prefix(160).joined(separator: " ")
        var text = words.replacingOccurrences(of: "’", with: "'")
        text = text.replacingOccurrences(of: "[0-9]+", with: "0", options: .regularExpression)
        text = text.replacingOccurrences(of: "[^a-zA-Z0 ,.'?!:;-]+", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: " +", with: " ", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespaces)
    }

    public func score(_ input: String) -> Result {
        let count = input.split(whereSeparator: \.isWhitespace).count
        if count < 45 { return .tooShort(words: count) }
        let text = PassageScorer.clean(input)
        if text.count > 8000 || text.split(separator: " ").count < 40 { return .unavailable }
        let characters = Array(" " + text + " ")
        var total = 0
        for start in characters.indices {
            for length in 1...longest where start + length <= characters.count {
                total += weights[String(characters[start..<start + length]), default: 0]
            }
        }
        return .scored(score: total, strongSignal: total >= threshold)
    }
}
