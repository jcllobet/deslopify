import Foundation

public enum RewriteScope: String, Sendable {
    case sentence
    case paragraph
}

public enum ClaudeModel: String, CaseIterable, Sendable {
    case sonnet
    case haiku
    case opus

    public var label: String {
        switch self {
        case .sonnet: "Claude Sonnet"
        case .haiku: "Claude Haiku (faster)"
        case .opus: "Claude Opus"
        }
    }
}

public struct RewriteSuggestion: Equatable, Sendable {
    public let text: String
    public let reason: String?

    public init(text: String, reason: String? = nil) {
        self.text = text
        self.reason = reason
    }
}

public enum HumanizerError: LocalizedError, Sendable {
    case claudeNotFound
    case emptyOutput
    case failed(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .claudeNotFound:
            "Claude Code CLI not found. Install claude or set DESLOPIFY_CLAUDE_PATH."
        case .emptyOutput:
            "Claude returned an empty rewrite."
        case .failed(let message):
            "Claude rewrite failed: \(message)"
        case .cancelled:
            "Cancelled."
        }
    }
}

/// Handle for cancelling an in-flight Claude Code rewrite subprocess.
public final class RewriteTask: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var isCancelled = false

    func attach(_ process: Process) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if isCancelled { return false }
        self.process = process
        return true
    }

    public func cancel() {
        lock.lock()
        isCancelled = true
        let active = process
        process = nil
        lock.unlock()
        if let active, active.isRunning { active.terminate() }
    }

    var cancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isCancelled
    }
}

/// Rewrites a sentence or paragraph using the bundled Humanizer skill through the user's Claude Code CLI.
public struct Humanizer: Sendable {
    public static let standard = Humanizer(
        skillURL: Bundle.module.resourceURL!.appendingPathComponent("Resources/Humanizer.md")
    )

    private let skillURL: URL

    public init(skillURL: URL) {
        self.skillURL = skillURL
    }

    public static func locateClaude() -> String? {
        let fm = FileManager.default
        if let override = ProcessInfo.processInfo.environment["DESLOPIFY_CLAUDE_PATH"], fm.isExecutableFile(atPath: override) {
            return override
        }
        let home = fm.homeDirectoryForCurrentUser.path
        let candidates = [
            "\(home)/.local/bin/claude",
            "\(home)/.claude/local/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
        ]
        if let found = candidates.first(where: { fm.isExecutableFile(atPath: $0) }) { return found }
        for dir in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
            let path = "\(dir)/claude"
            if fm.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    /// Runs `claude -p` asynchronously and invokes `completion` on `queue` (or a background queue if nil).
    @discardableResult
    public func rewrite(
        text: String,
        scope: RewriteScope,
        flaggedPhrases: [String],
        surroundingContext: String? = nil,
        model: ClaudeModel = .sonnet,
        deliverOn queue: DispatchQueue? = nil,
        completion: @escaping (Result<RewriteSuggestion, HumanizerError>) -> Void
    ) -> RewriteTask {
        let task = RewriteTask()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = self.runWithVerification(
                text: text,
                scope: scope,
                flaggedPhrases: flaggedPhrases,
                surroundingContext: surroundingContext,
                model: model,
                task: task
            )
            if let queue {
                queue.async { completion(result) }
            } else {
                completion(result)
            }
        }
        return task
    }

    /// Runs up to two passes: if the first rewrite leaves slop phrases behind or echoes the input
    /// unchanged, automatically runs one targeted cleanup pass.
    private func runWithVerification(
        text: String,
        scope: RewriteScope,
        flaggedPhrases: [String],
        surroundingContext: String?,
        model: ClaudeModel,
        task: RewriteTask
    ) -> Result<RewriteSuggestion, HumanizerError> {
        let firstPrompt = buildPrompt(
            text: text,
            scope: scope,
            flaggedPhrases: flaggedPhrases,
            surroundingContext: surroundingContext,
            previousAttempt: nil,
            remainingIssues: []
        )
        let first = runOnce(prompt: firstPrompt, scope: scope, model: model, task: task)
        guard case .success(let suggestion) = first else { return first }

        let unchanged = normalize(suggestion.text) == normalize(text)
        let remaining = detectedPhrases(in: suggestion.text)
        if !unchanged && remaining.isEmpty {
            return .success(suggestion)
        }

        let retryPrompt = buildPrompt(
            text: text,
            scope: scope,
            flaggedPhrases: flaggedPhrases,
            surroundingContext: surroundingContext,
            previousAttempt: suggestion.text,
            remainingIssues: remaining
        )
        let second = runOnce(prompt: retryPrompt, scope: scope, model: model, task: task)
        if case .success(let refined) = second {
            return .success(refined)
        }
        return .success(suggestion)
    }

    private func runOnce(
        prompt: String,
        scope: RewriteScope,
        model: ClaudeModel,
        task: RewriteTask
    ) -> Result<RewriteSuggestion, HumanizerError> {
        guard let claudePath = Humanizer.locateClaude() else { return .failure(.claudeNotFound) }
        guard !task.cancelled else { return .failure(.cancelled) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: claudePath)
        let extraInstruction = """
        You are acting as a Grammarly-style inline de-slopify assistant inside a macOS app.
        Apply the Humanizer rules above to restructure and rewrite ONLY the text inside <draft>.

        Strict rules:
        - Restructure clunky or formulaic sentences so they sound like a sharp, direct human wrote them.
        - Cut throat-clearing openers ("In today's fast-paced world", "Here's the thing", "I hope this email finds you well"), not-X-but-Y contrasts, hype buzzwords ("game-changer", "cutting-edge", "pivotal", "seamless", "leverage", "unlock the full potential", "unwavering"), and mic-drop closers ("Let that sink in.", "Read that again.").
        - Never replace one stock cliché with another stock cliché (for example, do not replace "I hope this email finds you well" with "I hope you're doing well" — drop the empty filler completely).
        - Keep every real fact, name, date, number, request, and core intent intact.
        - NEVER refuse, NEVER ask follow-up questions, NEVER add commentary outside the tags, and NEVER return the draft unchanged. Even if the draft is mostly filler or a short test sentence, distill it into the cleanest plain-English statement of its literal point.
        - Respond in this exact format and nothing else:
          <reason>3 to 8 words naming what you improved</reason>
          <rewrite>the rewritten \(scope.rawValue) as plain text</rewrite>
        """
        process.arguments = [
            "-p",
            "--restricted",
            "--strict-mcp-config",
            "--tools", "",
            "--no-session-persistence",
            "--effort", "low",
            "--model", model.rawValue,
            "--system-prompt-file", skillURL.path,
            "--append-system-prompt", extraInstruction,
        ]

        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "CLAUDECODE")
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let extraPath = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        env["PATH"] = env["PATH"].map { "\($0):\(extraPath)" } ?? extraPath
        process.environment = env

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        guard task.attach(process) else { return .failure(.cancelled) }
        do {
            try process.run()
        } catch {
            return .failure(.failed(error.localizedDescription))
        }

        if let data = prompt.data(using: .utf8) {
            stdinPipe.fileHandleForWriting.write(data)
        }
        try? stdinPipe.fileHandleForWriting.close()

        let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        if task.cancelled { return .failure(.cancelled) }
        guard process.terminationStatus == 0 else {
            let err = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let out = String(decoding: outData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(.failed(err.isEmpty ? (out.isEmpty ? "exit \(process.terminationStatus)" : out) : err))
        }

        guard let parsed = parseResponse(String(decoding: outData, as: UTF8.self)) else {
            return .failure(.emptyOutput)
        }
        return .success(parsed)
    }

    private func buildPrompt(
        text: String,
        scope: RewriteScope,
        flaggedPhrases: [String],
        surroundingContext: String?,
        previousAttempt: String?,
        remainingIssues: [String]
    ) -> String {
        var parts: [String] = []
        parts.append("Rewrite the \(scope.rawValue) inside <draft> with cleaner, more natural human structure.")
        let uniquePhrases = Array(Set(flaggedPhrases)).sorted()
        if !uniquePhrases.isEmpty {
            parts.append("Flagged AI clichés to eliminate: " + uniquePhrases.map { "\"\($0)\"" }.joined(separator: ", "))
        }
        if let context = surroundingContext, context != text, !context.isEmpty {
            parts.append("Surrounding paragraph for tone and continuity only (do not include it in <rewrite>):\n<context>\n\(context)\n</context>")
        }
        if let previousAttempt {
            var feedback = "Your previous attempt was: \"\(previousAttempt)\"."
            if !remainingIssues.isEmpty {
                feedback += " It still contained flagged slop: " + remainingIssues.map { "\"\($0)\"" }.joined(separator: ", ") + "."
            } else {
                feedback += " It did not improve or change the original draft."
            }
            feedback += " Try again with simpler, direct phrasing and zero clichés."
            parts.append(feedback)
        }
        parts.append("<draft>\n\(text)\n</draft>")
        return parts.joined(separator: "\n\n")
    }

    private func parseResponse(_ raw: String) -> RewriteSuggestion? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let reason = extractTag("reason", from: trimmed)
        if let tagged = extractTag("rewrite", from: trimmed), !tagged.isEmpty {
            return RewriteSuggestion(text: tagged, reason: reason)
        }
        var fallback = trimmed
        if fallback.hasPrefix("```") {
            let lines = fallback.split(separator: "\n", omittingEmptySubsequences: false)
            if lines.count >= 2, lines.last?.trimmingCharacters(in: .whitespaces) == "```" {
                fallback = lines.dropFirst().dropLast().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return fallback.isEmpty ? nil : RewriteSuggestion(text: fallback, reason: reason)
    }

    private func extractTag(_ name: String, from text: String) -> String? {
        let open = "<\(name)>"
        let close = "</\(name)>"
        guard let start = text.range(of: open), let end = text.range(of: close, range: start.upperBound..<text.endIndex) else {
            return nil
        }
        let inner = text[start.upperBound..<end.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return inner.isEmpty ? nil : inner
    }

    private func detectedPhrases(in text: String) -> [String] {
        let ns = text as NSString
        return Highlighter.standard.ranges(in: text).map { ns.substring(with: $0) }
    }

    private func normalize(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }
}
