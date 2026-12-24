import Foundation

public enum RewriteScope: String, Sendable {
    case sentence
    case paragraph
}

public enum RewriteProvider: String, CaseIterable, Sendable {
    case auto
    case openAI
    case claudeCode

    public var label: String {
        switch self {
        case .auto: "Automatic"
        case .openAI: "ChatGPT (Sign in with ChatGPT)"
        case .claudeCode: "Claude Code"
        }
    }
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
    case noProviderConnected
    case claudeNotFound
    case emptyOutput
    case failed(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .noProviderConnected:
            "No AI account connected. Open Setup & Accounts from the D menu bar icon to sign in with ChatGPT or Claude."
        case .claudeNotFound:
            "Claude Code is not installed. Open Setup & Accounts from the D menu bar icon to connect Claude or ChatGPT."
        case .emptyOutput:
            "The AI returned an empty rewrite."
        case .failed(let message):
            "Rewrite failed: \(message)"
        case .cancelled:
            "Cancelled."
        }
    }
}

/// Handle for cancelling an in-flight rewrite (subprocess or HTTPS request).
public final class RewriteTask: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var urlTask: URLSessionTask?
    private var isCancelled = false

    func attach(_ process: Process) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if isCancelled { return false }
        self.process = process
        return true
    }

    func attach(_ task: URLSessionTask) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if isCancelled { return false }
        self.urlTask = task
        return true
    }

    public func cancel() {
        lock.lock()
        isCancelled = true
        let activeProc = process
        let activeURL = urlTask
        process = nil
        urlTask = nil
        lock.unlock()
        if let activeProc, activeProc.isRunning { activeProc.terminate() }
        activeURL?.cancel()
    }

    var cancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isCancelled
    }
}

public struct ClaudeStatus: Equatable, Sendable {
    public let installed: Bool
    public let loggedIn: Bool
    public let path: String?

    public init(installed: Bool, loggedIn: Bool, path: String?) {
        self.installed = installed
        self.loggedIn = loggedIn
        self.path = path
    }
}

/// Rewrites a sentence or paragraph using the bundled Humanizer skill via either:
/// - OpenAI's official "Sign in with ChatGPT" direct OAuth 2.0 Responses API (zero CLI), or
/// - The user's local Claude Code CLI (`claude -p`).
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
        // Fallback: check login shell PATH (covers nvm, fnm, mise, volta installs)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
        proc.arguments = ["-lc", "command -v claude"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        if (try? proc.run()) != nil {
            let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            proc.waitUntilExit()
            if !out.isEmpty, fm.isExecutableFile(atPath: out) { return out }
        }
        return nil
    }

    public static func claudeStatus() -> ClaudeStatus {
        guard let path = locateClaude() else {
            return ClaudeStatus(installed: false, loggedIn: false, path: nil)
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = ["auth", "status"]
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "CLAUDECODE")
        proc.environment = env
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        guard (try? proc.run()) != nil else {
            return ClaudeStatus(installed: true, loggedIn: false, path: path)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        if let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let logged = json["loggedIn"] as? Bool {
            return ClaudeStatus(installed: true, loggedIn: logged, path: path)
        }
        return ClaudeStatus(installed: true, loggedIn: proc.terminationStatus == 0, path: path)
    }

    /// One-click helper for non-devs: installs official standalone Claude Code if missing, then launches
    /// `claude auth login` so the user authorizes in their browser without touching Terminal.
    public static func connectClaude(
        onProgress: @escaping (String) -> Void,
        completion: @escaping (Result<ClaudeStatus, HumanizerError>) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            let report: (String) -> Void = { msg in DispatchQueue.main.async { onProgress(msg) } }
            let finish: (Result<ClaudeStatus, HumanizerError>) -> Void = { res in DispatchQueue.main.async { completion(res) } }
            var path = locateClaude()
            if path == nil {
                report("Installing official Claude helper…")
                let install = Process()
                install.executableURL = URL(fileURLWithPath: "/bin/zsh")
                install.arguments = ["-lc", "curl -fsSL https://claude.ai/install.sh | bash"]
                let errPipe = Pipe()
                install.standardOutput = FileHandle.nullDevice
                install.standardError = errPipe
                do {
                    try install.run()
                    install.waitUntilExit()
                    guard install.terminationStatus == 0 else {
                        let msg = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                        finish(.failure(.failed(msg.isEmpty ? "Installer exited with \(install.terminationStatus)" : msg)))
                        return
                    }
                    path = locateClaude()
                } catch {
                    finish(.failure(.failed(error.localizedDescription)))
                    return
                }
            }
            guard let claudePath = path else {
                finish(.failure(.claudeNotFound))
                return
            }
            let current = claudeStatus()
            if current.loggedIn {
                finish(.success(current))
                return
            }
            report("Complete sign-in in your browser…")
            let login = Process()
            login.executableURL = URL(fileURLWithPath: claudePath)
            login.arguments = ["auth", "login"]
            var env = ProcessInfo.processInfo.environment
            env.removeValue(forKey: "CLAUDECODE")
            login.environment = env
            let errPipe = Pipe()
            login.standardOutput = FileHandle.nullDevice
            login.standardError = errPipe
            do {
                try login.run()
                login.waitUntilExit()
            } catch {
                finish(.failure(.failed(error.localizedDescription)))
                return
            }
            let after = claudeStatus()
            if after.loggedIn {
                finish(.success(after))
            } else {
                let err = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                finish(.failure(.failed(err.isEmpty ? "Sign-in did not finish." : err)))
            }
        }
    }

    /// Runs a rewrite asynchronously using the chosen provider (`auto` prefers signed-in OpenAI OAuth or Claude Code).
    @discardableResult
    public func rewrite(
        text: String,
        scope: RewriteScope,
        flaggedPhrases: [String],
        surroundingContext: String? = nil,
        provider: RewriteProvider = .auto,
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
                provider: provider,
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

    private func resolveProvider(_ requested: RewriteProvider) -> RewriteProvider? {
        switch requested {
        case .openAI:
            return OpenAIOAuth.shared.isSignedIn ? .openAI : nil
        case .claudeCode:
            return Humanizer.locateClaude() != nil ? .claudeCode : nil
        case .auto:
            if OpenAIOAuth.shared.isSignedIn { return .openAI }
            if Humanizer.locateClaude() != nil { return .claudeCode }
            return nil
        }
    }

    private func runWithVerification(
        text: String,
        scope: RewriteScope,
        flaggedPhrases: [String],
        surroundingContext: String?,
        provider: RewriteProvider,
        model: ClaudeModel,
        task: RewriteTask
    ) -> Result<RewriteSuggestion, HumanizerError> {
        guard let activeProvider = resolveProvider(provider) else {
            return .failure(.noProviderConnected)
        }
        let firstPrompt = buildPrompt(
            text: text,
            scope: scope,
            flaggedPhrases: flaggedPhrases,
            surroundingContext: surroundingContext,
            previousAttempt: nil,
            remainingIssues: []
        )
        let first = runOnce(prompt: firstPrompt, scope: scope, provider: activeProvider, model: model, task: task)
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
        let second = runOnce(prompt: retryPrompt, scope: scope, provider: activeProvider, model: model, task: task)
        if case .success(let refined) = second {
            return .success(refined)
        }
        return .success(suggestion)
    }

    private func extraInstruction(scope: RewriteScope) -> String {
        """
        Apply the full Humanizer skill above to rewrite ONLY the text inside <draft> in a natural, non-AI-slop way.

        How to rewrite:
        - Follow the Humanizer guide faithfully: keep the writer's real voice, register, meaning, claims, names, dates, numbers, and requests intact.
        - Remove ALL AI writing tells from the guide — not just the flagged phrases — including inflated significance, promotional/hype adjectives, forced rule-of-three lists, superficial -ing participle clauses, em-dash overuse, throat-clearing openers, negative-parallelism contrasts ("not just X, it's Y" / "stop X, start Y"), and dramatic one-line closers ("Let that sink in.", "Read that again.").
        - Never swap one cliché for another (for example, drop "I hope this email finds you well" completely instead of changing it to "I hope you're doing well").
        - Vary sentence length naturally and use direct, everyday verbs so it reads like a sharp human wrote it from scratch.
        - NEVER refuse, NEVER ask follow-up questions, NEVER add commentary outside the tags, and NEVER return <draft> unchanged. Even for a short or cliché-heavy draft, distill it into the cleanest plain-English statement of its point.
        - Respond in this exact format and nothing else:
          <reason>3 to 8 words naming the main AI tells removed</reason>
          <rewrite>the rewritten \(scope.rawValue) as plain text</rewrite>
        """
    }

    private func runOnce(
        prompt: String,
        scope: RewriteScope,
        provider: RewriteProvider,
        model: ClaudeModel,
        task: RewriteTask
    ) -> Result<RewriteSuggestion, HumanizerError> {
        switch provider {
        case .openAI:
            return runOpenAI(prompt: prompt, scope: scope, task: task)
        case .claudeCode, .auto:
            return runClaudeCode(prompt: prompt, scope: scope, model: model, task: task)
        }
    }

    private func runOpenAI(prompt: String, scope: RewriteScope, task: RewriteTask) -> Result<RewriteSuggestion, HumanizerError> {
        let skill = (try? String(contentsOf: skillURL, encoding: .utf8)) ?? ""
        let instructions = skill + "\n\n" + extraInstruction(scope: scope)
        switch OpenAIOAuth.shared.completeStreaming(instructions: instructions, prompt: prompt, task: task) {
        case .success(let raw):
            if task.cancelled { return .failure(.cancelled) }
            guard let parsed = parseResponse(raw) else { return .failure(.emptyOutput) }
            return .success(parsed)
        case .failure(let err):
            return task.cancelled ? .failure(.cancelled) : .failure(.failed(err.localizedDescription))
        }
    }

    private func runClaudeCode(
        prompt: String,
        scope: RewriteScope,
        model: ClaudeModel,
        task: RewriteTask
    ) -> Result<RewriteSuggestion, HumanizerError> {
        guard let claudePath = Humanizer.locateClaude() else { return .failure(.claudeNotFound) }
        guard !task.cancelled else { return .failure(.cancelled) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: claudePath)
        process.arguments = [
            "-p",
            "--restricted",
            "--strict-mcp-config",
            "--tools", "",
            "--no-session-persistence",
            "--effort", "low",
            "--model", model.rawValue,
            "--system-prompt-file", skillURL.path,
            "--append-system-prompt", extraInstruction(scope: scope),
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
            let raw = err.isEmpty ? (out.isEmpty ? "exit \(process.terminationStatus)" : out) : err
            return .failure(.failed(friendlyError(raw)))
        }

        guard let parsed = parseResponse(String(decoding: outData, as: UTF8.self)) else {
            return .failure(.emptyOutput)
        }
        return .success(parsed)
    }

    private func friendlyError(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.contains("not logged in") || lower.contains("authentication") || lower.contains("unauthorized") || lower.contains("login") {
            return "Claude Code is not signed in. Open Setup & Accounts from the D menu to sign in."
        }
        if lower.contains("rate limit") || lower.contains("quota") || lower.contains("overloaded") || lower.contains("429") {
            return "Rate limit reached on Claude. Switch to ChatGPT or Haiku in the D menu and retry."
        }
        if lower.contains("offline") || lower.contains("enotfound") || lower.contains("could not resolve") || lower.contains("network") {
            return "No internet connection — connect and retry."
        }
        return String(raw.prefix(180))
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
        parts.append("Rewrite the \(scope.rawValue) inside <draft> in a natural, non-AI-slop way using the Humanizer skill.")
        let uniquePhrases = Array(Set(flaggedPhrases)).sorted()
        if !uniquePhrases.isEmpty {
            parts.append("Specifically flagged AI clichés to eliminate: " + uniquePhrases.map { "\"\($0)\"" }.joined(separator: ", "))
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
