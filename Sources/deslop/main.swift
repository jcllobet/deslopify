import DeslopCore
import Foundation

let arguments = CommandLine.arguments.dropFirst()
let scoreMode = arguments.contains("--score")
let rewriteMode = arguments.contains("--rewrite")
let words = arguments.filter { !$0.hasPrefix("--") }
let input = words.isEmpty
    ? String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
    : words.joined(separator: " ")

if rewriteMode {
    let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
    let ns = trimmed as NSString
    let ranges = Highlighter.standard.ranges(in: trimmed)
    let phrases = ranges.map { ns.substring(with: $0) }
    let semaphore = DispatchSemaphore(value: 0)
    final class Box: @unchecked Sendable { var value: Result<RewriteSuggestion, HumanizerError>? }
    let box = Box()
    Humanizer.standard.rewrite(text: trimmed, scope: .paragraph, flaggedPhrases: phrases) { result in
        box.value = result
        semaphore.signal()
    }
    semaphore.wait()
    switch box.value! {
    case .success(let suggestion):
        print(suggestion.text)
        exit(0)
    case .failure(let error):
        FileHandle.standardError.write("\(error.localizedDescription)\n".data(using: .utf8)!)
        exit(1)
    }
}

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
