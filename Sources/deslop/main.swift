import DeslopCore
import Foundation

let arguments = CommandLine.arguments.dropFirst()
let scoreMode = arguments.contains("--score")
let words = arguments.filter { !$0.hasPrefix("--") }
let input = words.isEmpty
    ? String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
    : words.joined(separator: " ")

if scoreMode {
    switch PassageScorer.standard.score(input) {
    case .tooShort(let count): print("too short: \(count) words, need 45")
    case .unavailable: print("unavailable for this passage")
    case .scored(let score, let strong): print(strong ? "strong AI-style signal" : "no strong AI-style signal", "(score \(score))")
    }
    exit(0)
}

let highlighter = Highlighter.standard
for line in input.split(separator: "\n", omittingEmptySubsequences: false) {
    let text = String(line)
    let output = NSMutableString(string: text)
    for range in highlighter.ranges(in: text).reversed() {
        output.insert("]", at: NSMaxRange(range))
        output.insert("[", at: range.location)
    }
    print(output)
}
