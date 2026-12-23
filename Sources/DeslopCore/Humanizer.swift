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
        completion: @escaping (Result<String, HumanizerError>) -> Void
    ) -> RewriteTask {
        let task = RewriteTask()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = self.runSync(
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

    private func runSync(
        text: String,
        scope: RewriteScope,
        flaggedPhrases: [String],
        surroundingContext: String?,
        model: ClaudeModel,
        task: RewriteTask
    ) -> Result<String, HumanizerError> {
        guard let claudePath = Humanizer.locateClaude() else { return .failure(.claudeNotFound) }
        guard !task.cancelled else { return .failure(.cancelled) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: claudePath)
        let extraInstruction = """
        You are acting as an inline writing assistant inside a macOS text editor.
        Rewrite ONLY the text inside <draft> using the Humanizer rules above.
        Propose a cleaner, more natural structure that eliminates the flagged AI clichés while preserving the writer's exact meaning, intent, tone, and facts.
        Drop empty filler openers such as "I hope this email finds you well" or "I hope you're doing well" instead of swapping in another stock greeting.
        Output ONLY the rewritten \(scope.rawValue) as plain text: no preamble, no explanation, no bullet list, no surrounding quotation marks, no markdown code fences, and no XML tags.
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

        let prompt = buildPrompt(text: text, scope: scope, flaggedPhrases: flaggedPhrases, surroundingContext: surroundingContext)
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

        let cleaned = cleanOutput(String(decoding: outData, as: UTF8.self))
        return cleaned.isEmpty ? .failure(.emptyOutput) : .success(cleaned)
    }

    private func buildPrompt(text: String, scope: RewriteScope, flaggedPhrases: [String], surroundingContext: String?) -> String {
        var parts: [String] = []
        parts.append("Rewrite the \(scope.rawValue) inside <draft> so it reads naturally and drops AI slop.")
        let uniquePhrases = Array(Set(flaggedPhrases)).sorted()
        if !uniquePhrases.isEmpty {
            parts.append("Flagged phrases to rework or remove: " + uniquePhrases.map { "\"\($0)\"" }.joined(separator: ", "))
        }
        if let context = surroundingContext, context != text, !context.isEmpty {
            parts.append("Surrounding paragraph for tone and flow only (do not include it in your output):\n<context>\n\(context)\n</context>")
        }
        parts.append("<draft>\n\(text)\n</draft>")
        return parts.joined(separator: "\n\n")
    }

    private func cleanOutput(_ raw: String) -> String {
        var result = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.hasPrefix("```") {
            let lines = result.split(separator: "\n", omittingEmptySubsequences: false)
            if lines.count >= 2, lines.last?.trimmingCharacters(in: .whitespaces) == "```" {
                result = lines.dropFirst().dropLast().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        if result.hasPrefix("<draft>") && result.hasSuffix("</draft>") {
            result = String(result.dropFirst(7).dropLast(8)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return result
    }
}
