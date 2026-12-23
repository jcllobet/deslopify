import Foundation

/// The phrase data that Slop Sans compiles into its font, loaded from the bundled resource files.
public struct Lexicon: Sendable {
    public let words: Set<String>
    public let learned: Set<String>
    public let cues: [String]

    public static let standard = Lexicon(directory: Bundle.module.resourceURL!.appendingPathComponent("Resources"))

    public static let slopSansCues = [
        "here's the thing",
        "the best part?",
        "the best part",
        "read that again",
        "buckle up",
        "let's dive in",
        "the good news",
        "the bad news",
        "let that sink in",
        "here's the catch",
        "the bottom line",
        "the key takeaway",
        "the takeaway",
        "think again",
        "picture this",
        "imagine this",
        "full stop",
    ]

    /// Loads `mined.txt`, `cues.txt`, `phrases.txt` and `training.txt` from `directory`.
    /// Crashes when a file is missing, because the app cannot work without its bundled data.
    public init(directory: URL) {
        func lines(_ name: String) -> [String] {
            let text = try! String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
            return text.components(separatedBy: "\n").filter { !$0.isEmpty }
        }
        var words = Set(lines("mined.txt") + lines("cues.txt"))
        for line in lines("phrases.txt") {
            words.formUnion(Lexicon.expand(line))
        }
        let training = try! String(contentsOf: directory.appendingPathComponent("training.txt"), encoding: .utf8)
        let learnedSet = Set(Lexicon.learnedPairs(training))
        words.formUnion(learnedSet)
        words.subtract(Lexicon.slopSansCues)
        self.words = words
        self.learned = learnedSet.subtracting(Lexicon.slopSansCues)
        self.cues = Lexicon.slopSansCues
    }

    /// Expands a template such as `{play|plays} a {vital|key} role` into every combination.
    static func expand(_ line: String) -> [String] {
        let parts = line.split(omittingEmptySubsequences: false) { $0 == "{" || $0 == "}" }
        var results = [""]
        for part in parts {
            let options = part.split(separator: "|", omittingEmptySubsequences: false)
            results = results.flatMap { prefix in options.map { prefix + $0 } }
        }
        return results
    }

    /// Ports the Naive Bayes word-pair scorer from Slop Sans `build.py`: blank-line separated blocks of
    /// `label left right` rows, add-one smoothing, and pairs whose summed log odds reach 1.1.
    static func learnedPairs(_ training: String) -> [String] {
        var pairs: [String] = []
        let blocks = training.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n\n")
        for block in blocks {
            let rows = block.split(separator: "\n").map { $0.split(separator: " ").map(String.init) }
            let labels = rows.map { $0[0] }
            func weights(_ values: [String]) -> [(String, Double)] {
                var counts: [String: Int] = [:]
                for (label, value) in zip(labels, values) { counts[label + "\u{0}" + value, default: 0] += 1 }
                let size = Set(values).count
                func probability(_ label: String, _ token: String) -> Double {
                    Double(counts[label + "\u{0}" + token, default: 0] + 1)
                        / Double(labels.filter { $0 == label }.count + size)
                }
                var seen = Set<String>()
                return values.compactMap { value in
                    guard seen.insert(value).inserted else { return nil }
                    return (value, log(probability("+", value) / probability("-", value)))
                }
            }
            let left = weights(rows.map { $0[1] })
            let right = weights(rows.map { $0[2] })
            for (a, x) in left {
                for (b, y) in right where x + y >= 1.1 {
                    pairs.append(a + " " + b)
                }
            }
        }
        return pairs
    }
}
