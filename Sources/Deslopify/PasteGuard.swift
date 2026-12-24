import AppKit
import ApplicationServices
import DeslopCore

/// Watches clipboard copies from AI tools (Claude, Codex, pi, T3 Code) and warns when you are about
/// to send the unedited copy-paste into Slack or Messages.
final class PasteGuard {
    struct Target {
        let appKey: String
        let appLabel: String
        let contextKey: String?
        let contextLabel: String?
    }

    private struct CopiedAI {
        let id: Int
        let text: String
        let source: String
        let copiedAt: Date
        var allowedOnce = false
    }

    private enum BannerState {
        case hidden
        case warning(copied: CopiedAI, target: Target, match: PasteMatch, element: AXUIElement, draft: String, frame: CGRect)
        case rewriting(copied: CopiedAI, target: Target, element: AXUIElement, draft: String, frame: CGRect, task: RewriteTask)
        case suggestion(copied: CopiedAI, target: Target, element: AXUIElement, draft: String, result: RewriteSuggestion, remaining: Int, status: String?, frame: CGRect)
        case error(copied: CopiedAI, target: Target, element: AXUIElement, draft: String, message: String, frame: CGRect)
    }

    private static let mutedKey = "pasteGuardMutedKeys"
    private static let mutedLabelsKey = "pasteGuardMutedLabels"
    private static let clipExpirySeconds: TimeInterval = 20 * 60

    private static let aiBundleLabels: [String: String] = [
        "com.anthropic.claudefordesktop": "Claude",
        "com.anthropic.aibo.macOS": "Claude",
        "com.openai.codex": "Codex",
        "com.openai.chat": "ChatGPT",
        "com.t3tools.t3code": "T3 Code",
        "com.todesktop.230313mzl4w4u92": "Cursor",
    ]
    private static let terminalBundles: Set<String> = [
        "com.mitchellh.ghostty",
        "com.cmuxterm.app",
        "com.googlecode.iterm2",
        "com.apple.Terminal",
        "dev.warp.Warp-Stable",
        "net.kovidgoyal.kitty",
        "io.alacritty",
        "com.github.wez.wezterm",
    ]
    private static let browserBundles: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.canary", "com.brave.Browser",
        "com.microsoft.edgemac", "company.thebrowser.Browser", "com.apple.Safari",
    ]

    var enabled = true {
        didSet {
            if !enabled { hideBanner() }
        }
    }
    var accentColor: HighlightColor = .orange { didSet { renderIfVisible() } }
    var provider: RewriteProvider = .auto
    var model: ClaudeModel = .sonnet
    var onApplied: () -> Void = {}

    private let panel = FloatingPanel(interactive: true)
    private let surface = CardSurfaceView()
    private var timer: Timer?
    private var lastChangeCount: Int
    private var latestCopy: CopiedAI?
    private var sessionMuted = Set<String>()
    private var state: BannerState = .hidden

    var mutedEntries: [(key: String, label: String)] {
        let keys = UserDefaults.standard.stringArray(forKey: Self.mutedKey) ?? []
        let labels = UserDefaults.standard.dictionary(forKey: Self.mutedLabelsKey) as? [String: String] ?? [:]
        return keys.map { ($0, labels[$0] ?? $0) }
    }

    init() {
        lastChangeCount = NSPasteboard.general.changeCount
        panel.contentView = surface
    }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            self?.pollClipboardAndSlackWeb()
        }
    }

    func unmute(key: String) {
        var keys = UserDefaults.standard.stringArray(forKey: Self.mutedKey) ?? []
        keys.removeAll { $0 == key }
        UserDefaults.standard.set(keys, forKey: Self.mutedKey)
        var labels = UserDefaults.standard.dictionary(forKey: Self.mutedLabelsKey) as? [String: String] ?? [:]
        labels.removeValue(forKey: key)
        UserDefaults.standard.set(labels, forKey: Self.mutedLabelsKey)
    }

    func resetAllMutes() {
        sessionMuted.removeAll()
        UserDefaults.standard.removeObject(forKey: Self.mutedKey)
        UserDefaults.standard.removeObject(forKey: Self.mutedLabelsKey)
    }

    /// Called by FocusTracker whenever the focused editable field updates.
    func evaluate(reading: Reading?) {
        guard enabled else {
            hideBanner()
            return
        }
        guard let reading, reading.isEditable else {
            if !isPinnedRewrite { hideBanner() }
            return
        }
        guard let app = NSWorkspace.shared.frontmostApplication,
              let target = messagingTarget(for: app) else {
            if !isPinnedRewrite { hideBanner() }
            return
        }
        check(element: reading.element, draft: reading.text, frame: reading.frame, target: target)
    }

    private func pollClipboardAndSlackWeb() {
        let count = NSPasteboard.general.changeCount
        if count != lastChangeCount {
            lastChangeCount = count
            captureClipboardIfFromAI(changeCount: count)
        }
        guard enabled, latestCopy != nil else { return }
        guard let app = NSWorkspace.shared.frontmostApplication,
              let bundle = app.bundleIdentifier,
              Self.browserBundles.contains(bundle),
              let target = messagingTarget(for: app) else { return }
        if let element = AXUIElement.systemWide.element(kAXFocusedUIElementAttribute),
           element.isEditable,
           let text = element.string(kAXValueAttribute),
           let frame = element.frame {
            check(element: element, draft: text, frame: frame, target: target)
        } else if !isPinnedRewrite {
            hideBanner()
        }
    }

    private func captureClipboardIfFromAI(changeCount: Int) {
        guard let text = NSPasteboard.general.string(forType: .string),
              PasteDiff.isSubstantial(text),
              let app = NSWorkspace.shared.frontmostApplication,
              let source = detectAISource(for: app) else { return }
        latestCopy = CopiedAI(id: changeCount, text: text, source: source, copiedAt: Date(), allowedOnce: false)
    }

    private func detectAISource(for app: NSRunningApplication) -> String? {
        let bundle = app.bundleIdentifier ?? ""
        let name = app.localizedName ?? ""
        if let label = Self.aiBundleLabels[bundle] { return label }
        let lowerName = name.lowercased()
        if lowerName.contains("claude") { return "Claude" }
        if lowerName.contains("codex") { return "Codex" }
        if lowerName.contains("t3 code") || lowerName.contains("t3code") { return "T3 Code" }

        let title = focusedWindowTitle(for: app)?.lowercased() ?? ""
        if Self.browserBundles.contains(bundle) {
            if title.contains("claude") { return "Claude" }
            if title.contains("chatgpt") || title.contains("codex") { return "Codex" }
            if title.contains("t3") { return "T3 Code" }
            return nil
        }

        if Self.terminalBundles.contains(bundle) {
            if title.contains("claude") { return "Claude Code" }
            if title.contains("codex") { return "Codex" }
            if title.contains(" pi") || title.hasPrefix("pi ") || title == "pi" || title.contains("π") { return "pi" }
            if let child = detectTerminalAIAgent(terminalPid: app.processIdentifier) { return child }
        }
        return nil
    }

    /// Checks active process names inside a terminal only at copy time (`⌘C`) to catch `pi`, `claude`, or `codex`.
    private func detectTerminalAIAgent(terminalPid: pid_t) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-ax", "-o", "pid=,ppid=,comm="]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        var childrenByParent: [pid_t: [(pid_t, String)]] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard parts.count == 3, let pid = pid_t(parts[0]), let ppid = pid_t(parts[1]) else { continue }
            childrenByParent[ppid, default: []].append((pid, String(parts[2]).lowercased()))
        }

        var queue: [pid_t] = [terminalPid]
        var seen = Set<pid_t>([terminalPid])
        while !queue.isEmpty {
            let cur = queue.removeFirst()
            for (childPid, comm) in childrenByParent[cur] ?? [] {
                let base = (comm as NSString).lastPathComponent
                if base == "claude" || comm.contains("/claude") { return "Claude Code" }
                if base == "codex" || comm.contains("/codex") { return "Codex" }
                if base == "pi" || comm.contains("/pi") { return "pi" }
                if seen.insert(childPid).inserted { queue.append(childPid) }
            }
        }
        return nil
    }

    private func messagingTarget(for app: NSRunningApplication) -> Target? {
        let bundle = app.bundleIdentifier ?? ""
        let title = focusedWindowTitle(for: app) ?? ""

        if bundle == "com.tinyspeck.slackmacgap" {
            let context = parseSlackContext(title)
            return Target(
                appKey: bundle,
                appLabel: "Slack",
                contextKey: context.map { "\(bundle)::\($0.lowercased())" },
                contextLabel: context
            )
        }
        if bundle == "com.apple.MobileSMS" {
            let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let context = cleaned.isEmpty || cleaned == "Messages" ? nil : cleaned
            return Target(
                appKey: bundle,
                appLabel: "Messages",
                contextKey: context.map { "\(bundle)::\($0.lowercased())" },
                contextLabel: context
            )
        }
        if bundle == "com.apple.mail" {
            let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let context = cleaned.isEmpty || cleaned == "Mail" ? nil : cleaned
            return Target(
                appKey: bundle,
                appLabel: "Mail",
                contextKey: context.map { "\(bundle)::\($0.lowercased())" },
                contextLabel: context
            )
        }
        if bundle == "net.whatsapp.WhatsApp" || bundle == "desktop.WhatsApp" {
            return Target(appKey: "whatsapp", appLabel: "WhatsApp", contextKey: nil, contextLabel: nil)
        }
        if bundle == "ru.keepcoder.Telegram" {
            return Target(appKey: bundle, appLabel: "Telegram", contextKey: nil, contextLabel: nil)
        }
        if bundle == "com.hnc.Discord" {
            let context = title.components(separatedBy: " - ").first?.trimmingCharacters(in: .whitespacesAndNewlines)
            return Target(
                appKey: bundle,
                appLabel: "Discord",
                contextKey: context.flatMap { $0.isEmpty || $0 == "Discord" ? nil : "\(bundle)::\($0.lowercased())" },
                contextLabel: context == "Discord" ? nil : context
            )
        }
        if Self.browserBundles.contains(bundle) {
            if title.localizedCaseInsensitiveContains("slack") {
                let context = parseSlackContext(title)
                return Target(
                    appKey: "slack.web",
                    appLabel: "Slack",
                    contextKey: context.map { "slack.web::\($0.lowercased())" },
                    contextLabel: context
                )
            }
            if title.localizedCaseInsensitiveContains("gmail") {
                return Target(appKey: "gmail.web", appLabel: "Gmail", contextKey: nil, contextLabel: nil)
            }
            if title.localizedCaseInsensitiveContains("linkedin") {
                return Target(appKey: "linkedin.web", appLabel: "LinkedIn", contextKey: nil, contextLabel: nil)
            }
        }
        return nil
    }

    private func parseSlackContext(_ title: String) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "Slack" else { return nil }
        let first = trimmed.components(separatedBy: " - ").first ?? trimmed
        let cleaned = first
            .replacingOccurrences(of: " (Channel)", with: "")
            .replacingOccurrences(of: " (DM)", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty || cleaned == "Slack" ? nil : cleaned
    }

    private func focusedWindowTitle(for app: NSRunningApplication) -> String? {
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 0.12)
        guard let win = axApp.element(kAXFocusedWindowAttribute)
                ?? (axApp.value(kAXWindowsAttribute) as? [AXUIElement])?.first else { return nil }
        return win.string(kAXTitleAttribute)
    }

    private func check(element: AXUIElement, draft: String, frame: CGRect, target: Target) {
        guard let copied = latestCopy,
              !copied.allowedOnce,
              Date().timeIntervalSince(copied.copiedAt) < Self.clipExpirySeconds else {
            if !isPinnedRewrite { hideBanner() }
            return
        }
        if isMuted(target) {
            if !isPinnedRewrite { hideBanner() }
            return
        }
        guard let match = PasteDiff.evaluate(copied: copied.text, draft: draft), match.isUnedited else {
            if !isPinnedRewrite { hideBanner() }
            return
        }
        if isPinnedRewrite { return }

        if case .warning(let curCopy, let curTarget, let curMatch, _, let curDraft, let curFrame) = state,
           curCopy.id == copied.id, curTarget.appKey == target.appKey, curTarget.contextKey == target.contextKey,
           curMatch == match, curDraft == draft, abs(curFrame.minY - frame.minY) < 4 {
            return
        }
        state = .warning(copied: copied, target: target, match: match, element: element, draft: draft, frame: frame)
        render()
    }

    private func isMuted(_ target: Target) -> Bool {
        if sessionMuted.contains(target.appKey) { return true }
        if let ctx = target.contextKey, sessionMuted.contains(ctx) { return true }
        let persistent = Set(UserDefaults.standard.stringArray(forKey: Self.mutedKey) ?? [])
        if persistent.contains(target.appKey) { return true }
        if let ctx = target.contextKey, persistent.contains(ctx) { return true }
        return false
    }

    private func mutePersistently(key: String, label: String) {
        var keys = UserDefaults.standard.stringArray(forKey: Self.mutedKey) ?? []
        if !keys.contains(key) { keys.append(key) }
        UserDefaults.standard.set(keys, forKey: Self.mutedKey)
        var labels = UserDefaults.standard.dictionary(forKey: Self.mutedLabelsKey) as? [String: String] ?? [:]
        labels[key] = label
        UserDefaults.standard.set(labels, forKey: Self.mutedLabelsKey)
    }

    private var isPinnedRewrite: Bool {
        switch state {
        case .rewriting, .suggestion, .error: return true
        case .hidden, .warning: return false
        }
    }

    private func hideBanner() {
        if case .rewriting(_, _, _, _, _, let task) = state { task.cancel() }
        state = .hidden
        panel.orderOut(nil)
    }

    private func renderIfVisible() {
        if case .hidden = state { return }
        render()
    }

    private func startDeslopify(copied: CopiedAI, target: Target, element: AXUIElement, draft: String, frame: CGRect) {
        let ns = draft as NSString
        let phrases = Highlighter.standard.ranges(in: draft).map { ns.substring(with: $0) }
        let task = Humanizer.standard.rewrite(
            text: draft,
            scope: .paragraph,
            flaggedPhrases: phrases,
            surroundingContext: nil,
            provider: provider,
            model: model,
            deliverOn: .main
        ) { [weak self] result in
            guard let self, case .rewriting(let activeCopy, let activeTarget, let activeEl, let activeDraft, let activeFrame, _) = self.state,
                  activeCopy.id == copied.id else { return }
            switch result {
            case .success(let suggestion):
                let remaining = Highlighter.standard.ranges(in: suggestion.text).count
                self.state = .suggestion(copied: activeCopy, target: activeTarget, element: activeEl, draft: activeDraft, result: suggestion, remaining: remaining, status: nil, frame: activeFrame)
                self.render()
            case .failure(.cancelled):
                break
            case .failure(let error):
                self.state = .error(copied: activeCopy, target: activeTarget, element: activeEl, draft: activeDraft, message: error.localizedDescription, frame: activeFrame)
                self.render()
            }
        }
        state = .rewriting(copied: copied, target: target, element: element, draft: draft, frame: frame, task: task)
        render()
    }

    private func render() {
        surface.subviews.forEach { $0.removeFromSuperview() }
        let anchorAX: CGRect
        let width: CGFloat
        let content: NSView

        switch state {
        case .hidden:
            panel.orderOut(nil)
            return
        case .warning(let copied, let target, let match, let element, let draft, let frame):
            anchorAX = frame
            width = 416
            content = buildWarningView(copied: copied, target: target, match: match, element: element, draft: draft, frame: frame)
        case .rewriting(let copied, _, _, let draft, let frame, _):
            anchorAX = frame
            width = 380
            content = buildLoadingView(source: copied.source, draft: draft)
        case .suggestion(let copied, let target, let element, let draft, let result, let remaining, let status, let frame):
            anchorAX = frame
            width = 416
            content = buildSuggestionView(copied: copied, target: target, element: element, draft: draft, result: result, remaining: remaining, status: status, frame: frame)
        case .error(let copied, let target, let element, let draft, let message, let frame):
            anchorAX = frame
            width = 380
            content = buildErrorView(copied: copied, target: target, element: element, draft: draft, message: message, frame: frame)
        }

        content.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: surface.topAnchor, constant: 13),
            content.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -13),
            content.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 15),
            content.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -15),
            content.widthAnchor.constraint(equalToConstant: width - 30),
        ])
        surface.layoutSubtreeIfNeeded()
        surface.needsDisplay = true
        let height = max(72, surface.fittingSize.height)
        positionAboveComposer(size: CGSize(width: width, height: height), composerAX: anchorAX)
        panel.invalidateShadow()
        panel.orderFrontRegardless()
    }

    private func positionAboveComposer(size: CGSize, composerAX: CGRect) {
        let composer = ScreenSpace.appKit(composerAX)
        let screenFrame = NSScreen.screens.first(where: { $0.frame.intersects(composer) })?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        var x = composer.minX
        if x + size.width > screenFrame.maxX - 10 { x = screenFrame.maxX - size.width - 10 }
        if x < screenFrame.minX + 10 { x = screenFrame.minX + 10 }
        var y = composer.maxY + 10
        if y + size.height > screenFrame.maxY - 10 { y = composer.minY - size.height - 10 }
        if y < screenFrame.minY + 10 { y = screenFrame.minY + 10 }
        panel.setFrame(CGRect(origin: CGPoint(x: x, y: y), size: size), display: true)
    }

    private func buildWarningView(copied: CopiedAI, target: Target, match: PasteMatch, element: AXUIElement, draft: String, frame: CGRect) -> NSView {
        let stack = verticalStack(spacing: 10)
        let diffTag = match.diffPercent == 0 ? "Unedited" : "\(match.diffPercent)% edited"
        let header = headerRow(title: "Copied from \(copied.source)", badge: diffTag, badgeColor: accentColor.nsColor)
        stack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let whereText = target.contextLabel.map { "\(target.appLabel) (\($0))" } ?? target.appLabel
        let desc = wrappingLabel(
            "You're about to send raw text from \(copied.source) into \(whereText) with no real edits.",
            size: 12.5, weight: .regular, color: Palette.primaryText
        )
        stack.addArrangedSubview(desc)

        let row1 = horizontalStack(spacing: 8)
        row1.addArrangedSubview(PillButton(title: "De-slopify first", style: .primary(accentColor)) { [weak self] in
            self?.startDeslopify(copied: copied, target: target, element: element, draft: draft, frame: frame)
        })
        row1.addArrangedSubview(PillButton(title: "Allow once", style: .ghost) { [weak self] in
            if self?.latestCopy?.id == copied.id { self?.latestCopy?.allowedOnce = true }
            self?.hideBanner()
        })
        row1.addArrangedSubview(PillButton(title: "This session", style: .ghost) { [weak self] in
            self?.sessionMuted.insert(target.contextKey ?? target.appKey)
            self?.hideBanner()
        })
        stack.addArrangedSubview(row1)

        let row2 = horizontalStack(spacing: 6)
        let muteLabel = NSTextField(labelWithString: "Never ask for:")
        muteLabel.font = .systemFont(ofSize: 11, weight: .regular)
        muteLabel.textColor = Palette.secondaryText
        row2.addArrangedSubview(muteLabel)
        if let ctxKey = target.contextKey, let ctxLabel = target.contextLabel {
            let short = ctxLabel.count > 18 ? String(ctxLabel.prefix(18)) + "…" : ctxLabel
            row2.addArrangedSubview(PillButton(title: short, style: .ghost) { [weak self] in
                self?.mutePersistently(key: ctxKey, label: "\(target.appLabel) · \(ctxLabel)")
                self?.hideBanner()
            })
        }
        row2.addArrangedSubview(PillButton(title: target.appLabel, style: .ghost) { [weak self] in
            self?.mutePersistently(key: target.appKey, label: target.appLabel)
            self?.hideBanner()
        })
        stack.addArrangedSubview(row2)
        return stack
    }

    private func buildLoadingView(source: String, draft: String) -> NSView {
        let stack = verticalStack(spacing: 10)
        let header = headerRow(title: "De-slopifying \(source) paste…", badge: model.rawValue.capitalized, badgeColor: Palette.secondaryText)
        stack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let row = horizontalStack(spacing: 10)
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.startAnimation(nil)
        row.addArrangedSubview(spinner)
        let snippet = draft.count > 95 ? String(draft.prefix(95)) + "…" : draft
        row.addArrangedSubview(wrappingLabel(snippet, size: 12, weight: .regular, color: Palette.secondaryText))
        stack.addArrangedSubview(row)

        stack.addArrangedSubview(PillButton(title: "Cancel", style: .ghost) { [weak self] in self?.hideBanner() })
        return stack
    }

    private func buildSuggestionView(copied: CopiedAI, target: Target, element: AXUIElement, draft: String, result: RewriteSuggestion, remaining: Int, status: String?, frame: CGRect) -> NSView {
        let stack = verticalStack(spacing: 10)
        let badgeText = remaining == 0 ? "Clean" : "\(remaining) cue\(remaining == 1 ? "" : "s") left"
        let badgeColor = remaining == 0 ? Palette.cleanGreen : accentColor.nsColor
        let header = headerRow(title: "Humanized draft", badge: badgeText, badgeColor: badgeColor)
        stack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        if let reason = result.reason {
            stack.addArrangedSubview(wrappingLabel(reason, size: 11.5, weight: .regular, color: Palette.secondaryText))
        }

        let box = SuggestionBoxView(barColor: badgeColor)
        let label = wrappingLabel(result.text, size: 13, weight: .regular, color: Palette.primaryText)
        label.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: box.topAnchor, constant: 9),
            label.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -9),
            label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
        ])
        stack.addArrangedSubview(box)
        box.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let buttons = horizontalStack(spacing: 8)
        buttons.addArrangedSubview(PillButton(title: "Accept", style: .primary(accentColor)) { [weak self] in
            guard let self else { return }
            let range = NSRange(location: 0, length: (draft as NSString).length)
            switch element.replace(range: range, expectedOriginal: draft, with: result.text) {
            case .replaced:
                if self.latestCopy?.id == copied.id { self.latestCopy?.allowedOnce = true }
                self.hideBanner()
                self.onApplied()
            case .staleText, .copiedFallback:
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(result.text, forType: .string)
                self.lastChangeCount = NSPasteboard.general.changeCount
                if self.latestCopy?.id == copied.id { self.latestCopy?.allowedOnce = true }
                self.state = .suggestion(copied: copied, target: target, element: element, draft: draft, result: result, remaining: remaining, status: "Copied — press ⌘V to replace in \(target.appLabel).", frame: frame)
                self.render()
            }
        })
        buttons.addArrangedSubview(PillButton(title: "Copy", style: .ghost) { [weak self] in
            guard let self else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(result.text, forType: .string)
            self.lastChangeCount = NSPasteboard.general.changeCount
            self.state = .suggestion(copied: copied, target: target, element: element, draft: draft, result: result, remaining: remaining, status: "Copied to clipboard.", frame: frame)
            self.render()
        })
        buttons.addArrangedSubview(PillButton(title: "Retry", style: .ghost) { [weak self] in
            self?.startDeslopify(copied: copied, target: target, element: element, draft: draft, frame: frame)
        })
        stack.addArrangedSubview(buttons)

        if let status {
            stack.addArrangedSubview(wrappingLabel(status, size: 11.5, weight: .medium, color: Palette.secondaryText))
        }
        return stack
    }

    private func buildErrorView(copied: CopiedAI, target: Target, element: AXUIElement, draft: String, message: String, frame: CGRect) -> NSView {
        let stack = verticalStack(spacing: 10)
        let header = headerRow(title: "Could not rewrite", badge: nil, badgeColor: nil)
        stack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        stack.addArrangedSubview(wrappingLabel(message, size: 12, weight: .regular, color: Palette.secondaryText))
        let buttons = horizontalStack(spacing: 8)
        buttons.addArrangedSubview(PillButton(title: "Retry", style: .primary(accentColor)) { [weak self] in
            self?.startDeslopify(copied: copied, target: target, element: element, draft: draft, frame: frame)
        })
        buttons.addArrangedSubview(PillButton(title: "Dismiss", style: .ghost) { [weak self] in self?.hideBanner() })
        stack.addArrangedSubview(buttons)
        return stack
    }

    private func headerRow(title: String, badge: String?, badgeColor: NSColor?) -> NSView {
        let row = horizontalStack(spacing: 8)
        let mark = BrandMarkView(diameter: 22)
        mark.color = accentColor.nsColor
        row.addArrangedSubview(mark)

        let titleField = NSTextField(labelWithString: title)
        titleField.font = .systemFont(ofSize: 12, weight: .semibold)
        titleField.textColor = Palette.secondaryText
        row.addArrangedSubview(titleField)

        if let badge, let badgeColor {
            row.addArrangedSubview(StatusTagView(text: badge, tint: badgeColor))
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(spacer)
        row.addArrangedSubview(PillButton(title: "×", style: .icon) { [weak self] in self?.hideBanner() })
        return row
    }

    private func wrappingLabel(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.isSelectable = false
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    private func verticalStack(spacing: CGFloat) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        return stack
    }

    private func horizontalStack(spacing: CGFloat) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = spacing
        return stack
    }
}
