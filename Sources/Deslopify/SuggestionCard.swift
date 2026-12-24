import AppKit
import DeslopCore

final class FloatingPanel: NSPanel {
    init(interactive: Bool) {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = interactive
        ignoresMouseEvents = !interactive
        becomesKeyOnlyIfNeeded = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class CardSurfaceView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12)
        Palette.cardBackground.setFill()
        path.fill()
        Palette.cardBorder.setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

final class PhraseChipView: NSView {
    private let accent: NSColor

    init(phrase: String, accent: NSColor) {
        self.accent = accent
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let label = NSTextField(wrappingLabelWithString: phrase)
        label.font = .systemFont(ofSize: 13.5, weight: .medium)
        label.textColor = Palette.primaryText
        label.isSelectable = false
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds
        let bg = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
        accent.withAlphaComponent(0.11).setFill()
        bg.fill()

        let bar = NSBezierPath(roundedRect: CGRect(x: 0, y: 0, width: 3, height: rect.height), xRadius: 1.5, yRadius: 1.5)
        accent.setFill()
        bar.fill()
    }
}

final class StatusTagView: NSView {
    private let text: String
    private let tint: NSColor

    init(text: String, tint: NSColor) {
        self.text = text
        self.tint = tint
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let size = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 10.5, weight: .semibold)])
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: ceil(size.width) + 14),
            heightAnchor.constraint(equalToConstant: 20),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5)
        tint.withAlphaComponent(0.14).setFill()
        path.fill()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold),
            .foregroundColor: tint,
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(at: CGPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attrs)
    }
}

final class SuggestionBoxView: NSView {
    private let barColor: NSColor

    init(barColor: NSColor) {
        self.barColor = barColor
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8)
        Palette.surfaceMuted.setFill()
        path.fill()
        let bar = NSBezierPath(roundedRect: CGRect(x: 0, y: 0, width: 3, height: bounds.height), xRadius: 1.5, yRadius: 1.5)
        barColor.setFill()
        bar.fill()
    }
}

/// Grammarly-style minimalistic non-activating popover showing flagged phrases and Humanizer rewrites.
final class SuggestionCard: NSObject {
    struct ReadOnlyInfo {
        let pid: pid_t
        let category: String
        let certainty: Certainty
        let phrase: String
        let searchQuery: String
        let blockClichéCount: Int
        let passageScore: Int?
        let expanded: Bool
    }

    private enum State {
        case hidden
        case preview(reading: Reading, mark: Mark?, anchor: CGRect)
        case readOnly(info: ReadOnlyInfo, anchor: CGRect)
        case loading(target: RewriteTarget, anchor: CGRect, task: RewriteTask)
        case ready(target: RewriteTarget, suggestion: RewriteSuggestion, remainingSlop: Int, status: String?, anchor: CGRect)
        case failed(target: RewriteTarget, message: String, anchor: CGRect)
    }

    private struct RewriteTarget {
        let reading: Reading
        let scope: RewriteScope
        let range: NSRange
        let original: String
        let context: String?
        let phrases: [String]
    }

    var accentColor: HighlightColor = .orange { didSet { rebuildIfVisible() } }
    var provider: RewriteProvider = .auto
    var model: ClaudeModel = .sonnet
    var onApplied: () -> Void = {}
    var onIgnored: () -> Void = {}

    private let panel = FloatingPanel(interactive: true)
    private let surface = CardSurfaceView()
    private var state: State = .hidden

    var isVisible: Bool {
        if case .hidden = state { return false }
        return true
    }

    var isPinned: Bool {
        switch state {
        case .loading, .ready, .failed: return true
        case .readOnly(let info, _): return info.expanded
        case .hidden, .preview: return false
        }
    }

    var isReadOnly: Bool {
        if case .readOnly = state { return true }
        return false
    }

    func matchesReadOnlyPid(_ pid: pid_t) -> Bool {
        if case .readOnly(let info, _) = state { return info.pid == pid }
        return false
    }

    var frame: CGRect { panel.frame }

    override init() {
        super.init()
        panel.contentView = surface
    }

    func showPreview(reading: Reading, mark: Mark?, anchor: CGRect) {
        if case .preview(let currentReading, let currentMark, let currentAnchor) = state,
           currentReading.text == reading.text,
           currentReading.isEditable == reading.isEditable,
           currentMark?.range == mark?.range,
           currentAnchor.equalTo(anchor) {
            return
        }
        state = .preview(reading: reading, mark: mark, anchor: anchor)
        render()
    }

    func showReadOnly(_ info: ReadOnlyInfo, anchor: CGRect) {
        if !info.expanded, case .readOnly(let cur, let a) = state,
           cur.pid == info.pid, cur.category == info.category, cur.certainty == info.certainty, cur.phrase == info.phrase,
           abs(a.minX - anchor.minX) < 4, abs(a.minY - anchor.minY) < 4 {
            return
        }
        state = .readOnly(info: info, anchor: anchor)
        render()
    }

    func matchesElement(_ element: AXUIElement) -> Bool {
        switch state {
        case .hidden, .readOnly: return false
        case .preview(let r, _, _): return CFEqual(r.element, element)
        case .loading(let t, _, _), .ready(let t, _, _, _, _), .failed(let t, _, _):
            return CFEqual(t.reading.element, element)
        }
    }

    func hide() {
        if case .loading(_, _, let task) = state { task.cancel() }
        state = .hidden
        panel.orderOut(nil)
    }

    private func rebuildIfVisible() {
        guard isVisible else { return }
        render()
    }

    /// Starts a direct rewrite on arbitrary selected text (triggered by the ⌘⇧D global hotkey).
    func showSelectionRewrite(element: AXUIElement?, text: String, selectionRange: NSRange?, anchor: CGRect) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let ns = trimmed as NSString
        let phrases = Highlighter.standard.ranges(in: trimmed).map { ns.substring(with: $0) }
        let fullText = element?.string(kAXValueAttribute) ?? trimmed
        let range = selectionRange ?? (fullText as NSString).range(of: trimmed)
        let reading = Reading(
            element: element ?? AXUIElement.systemWide,
            text: fullText,
            isEditable: element?.isEditable ?? false,
            frame: anchor,
            marks: [],
            phraseCount: phrases.count,
            passage: .tooShort(words: 0)
        )
        let scope: RewriteScope = trimmed.contains("\n") || trimmed.split(whereSeparator: \.isWhitespace).count > 24 ? .paragraph : .sentence
        let target = RewriteTarget(
            reading: reading,
            scope: scope,
            range: range.location == NSNotFound ? NSRange(location: 0, length: (fullText as NSString).length) : range,
            original: trimmed,
            context: nil,
            phrases: phrases
        )
        runRewrite(target: target, anchor: anchor)
    }

    private func startRewrite(scope: RewriteScope) {
        let reading: Reading
        let mark: Mark?
        let anchor: CGRect
        switch state {
        case .preview(let r, let m, let a):
            reading = r; mark = m; anchor = a
        case .ready(let t, _, _, _, let a), .failed(let t, _, let a):
            runRewrite(target: t, anchor: a)
            return
        default:
            return
        }

        guard reading.isEditable else { return }
        let ns = reading.text as NSString
        let seedRange = mark?.range ?? reading.marks.first?.range ?? NSRange(location: 0, length: ns.length)
        let paragraphRange = TextScope.paragraphRange(in: reading.text, around: seedRange)
        let targetRange = scope == .sentence
            ? TextScope.sentenceRange(in: reading.text, around: seedRange)
            : paragraphRange
        guard targetRange.length > 0 else { return }

        let original = ns.substring(with: targetRange)
        let context = scope == .sentence ? ns.substring(with: paragraphRange) : nil
        let phrases = Highlighter.standard.ranges(in: original).map { (original as NSString).substring(with: $0) }
        let target = RewriteTarget(
            reading: reading,
            scope: scope,
            range: targetRange,
            original: original,
            context: context,
            phrases: phrases
        )
        runRewrite(target: target, anchor: anchor)
    }

    private func runRewrite(target: RewriteTarget, anchor: CGRect) {
        if case .loading(_, _, let old) = state { old.cancel() }
        let original = target.original
        let range = target.range
        let task = Humanizer.standard.rewrite(
            text: original,
            scope: target.scope,
            flaggedPhrases: target.phrases,
            surroundingContext: target.context,
            provider: provider,
            model: model,
            deliverOn: .main
        ) { [weak self] result in
            guard let self, case .loading(let activeTarget, let activeAnchor, _) = self.state,
                  activeTarget.original == original, activeTarget.range == range else { return }
            switch result {
            case .success(let suggestion):
                let remaining = Highlighter.standard.ranges(in: suggestion.text).count
                self.state = .ready(target: activeTarget, suggestion: suggestion, remainingSlop: remaining, status: nil, anchor: activeAnchor)
                self.render()
            case .failure(.cancelled):
                break
            case .failure(let error):
                self.state = .failed(target: activeTarget, message: error.localizedDescription, anchor: activeAnchor)
                self.render()
            }
        }
        state = .loading(target: target, anchor: anchor, task: task)
        render()
    }

    private func retryRewrite() {
        switch state {
        case .ready(let t, _, _, _, let a), .failed(let t, _, let a):
            runRewrite(target: t, anchor: a)
        default:
            break
        }
    }

    private func applyReplacement() {
        guard case .ready(let target, let suggestion, let remaining, _, let anchor) = state else { return }
        switch target.reading.element.replace(range: target.range, expectedOriginal: target.original, with: suggestion.text) {
        case .replaced:
            hide()
            onApplied()
        case .staleText:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(suggestion.text, forType: .string)
            state = .ready(target: target, suggestion: suggestion, remainingSlop: remaining, status: "Original text changed — copied to clipboard.", anchor: anchor)
            render()
        case .copiedFallback:
            state = .ready(target: target, suggestion: suggestion, remainingSlop: remaining, status: "Copied — press ⌘V to paste into this app.", anchor: anchor)
            render()
        }
    }

    private func copySuggestion() {
        guard case .ready(let target, let suggestion, let remaining, _, let anchor) = state else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(suggestion.text, forType: .string)
        state = .ready(target: target, suggestion: suggestion, remainingSlop: remaining, status: "Copied to clipboard.", anchor: anchor)
        render()
    }

    private func render() {
        surface.subviews.forEach { $0.removeFromSuperview() }
        let anchor: CGRect
        let width: CGFloat
        let content: NSView

        switch state {
        case .hidden:
            panel.orderOut(nil)
            return
        case .preview(let reading, let mark, let a):
            anchor = a
            width = reading.isEditable ? 332 : 272
            content = buildPreviewView(reading: reading, mark: mark)
        case .readOnly(let info, let a):
            anchor = a
            width = info.expanded ? 386 : 336
            content = buildReadOnlyView(info: info, anchor: a)
        case .loading(let target, let a, _):
            anchor = a
            width = 356
            content = buildLoadingView(target: target)
        case .ready(let target, let suggestion, let remaining, let status, let a):
            anchor = a
            width = 404
            content = buildReadyView(target: target, suggestion: suggestion, remaining: remaining, status: status)
        case .failed(_, let message, let a):
            anchor = a
            width = 356
            content = buildErrorView(message: message)
        }

        content.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: surface.topAnchor, constant: 14),
            content.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -14),
            content.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -16),
            content.widthAnchor.constraint(equalToConstant: width - 32),
        ])
        surface.layoutSubtreeIfNeeded()
        surface.needsDisplay = true
        let height = max(60, surface.fittingSize.height)
        positionPanel(size: CGSize(width: width, height: height), anchor: anchor)
        panel.invalidateShadow()
        panel.orderFrontRegardless()
    }

    private func positionPanel(size: CGSize, anchor: CGRect) {
        let screenFrame = NSScreen.screens.first(where: { $0.frame.intersects(anchor) })?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        var x = anchor.minX
        if x + size.width > screenFrame.maxX - 8 { x = screenFrame.maxX - size.width - 8 }
        if x < screenFrame.minX + 8 { x = screenFrame.minX + 8 }
        var y = anchor.minY - size.height - 8
        if y < screenFrame.minY + 8 { y = anchor.maxY + 8 }
        if y + size.height > screenFrame.maxY - 8 { y = screenFrame.maxY - size.height - 8 }
        panel.setFrame(CGRect(origin: CGPoint(x: x, y: y), size: size), display: true)
    }

    private func buildReadOnlyView(info: ReadOnlyInfo, anchor: CGRect) -> NSView {
        let stack = verticalStack(spacing: 11)
        let tagColor: NSColor = switch info.certainty {
        case .veryHigh: accentColor.nsColor
        case .high: accentColor.nsColor.withAlphaComponent(0.85)
        case .moderate: Palette.secondaryText
        }
        let header = headerRow(title: info.category, badge: info.certainty.rawValue, badgeColor: tagColor, closable: true)
        stack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let chip = PhraseChipView(phrase: info.phrase, accent: accentColor.nsColor)
        stack.addArrangedSubview(chip)
        chip.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let xQuery = trimForXSearch(info.searchQuery, category: info.category)

        if info.expanded {
            let (pattern, desc, meta) = ruleExplanation(info)
            let box = SuggestionBoxView(barColor: accentColor.nsColor.withAlphaComponent(0.5))
            let inner = verticalStack(spacing: 5)
            inner.translatesAutoresizingMaskIntoConstraints = false
            inner.addArrangedSubview(wrappingLabel(pattern, size: 12, weight: .semibold, color: Palette.primaryText))
            inner.addArrangedSubview(wrappingLabel(desc, size: 11.5, weight: .regular, color: Palette.secondaryText))
            inner.addArrangedSubview(wrappingLabel(meta, size: 11, weight: .regular, color: Palette.secondaryText))

            let links = horizontalStack(spacing: 12)
            links.addArrangedSubview(linkButton("Slop Sans rules ↗", url: "https://slopsans.vercel.app/benchmarks/"))
            links.addArrangedSubview(linkButton("Humanizer guide ↗", url: "https://github.com/blader/humanizer/blob/main/SKILL.md"))
            inner.addArrangedSubview(links)

            box.addSubview(inner)
            NSLayoutConstraint.activate([
                inner.topAnchor.constraint(equalTo: box.topAnchor, constant: 9),
                inner.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -9),
                inner.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 12),
                inner.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
            ])
            stack.addArrangedSubview(box)
            box.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

            let buttons = horizontalStack(spacing: 8)
            buttons.addArrangedSubview(PillButton(title: "See similar X posts", style: .primary(accentColor)) { [weak self] in
                self?.openXSearch(query: xQuery)
            })
            stack.addArrangedSubview(buttons)
        } else {
            let buttons = horizontalStack(spacing: 8)
            buttons.addArrangedSubview(PillButton(title: "Why is this slop?", style: .primary(accentColor)) { [weak self] in
                let expanded = ReadOnlyInfo(
                    pid: info.pid, category: info.category, certainty: info.certainty,
                    phrase: info.phrase, searchQuery: info.searchQuery,
                    blockClichéCount: info.blockClichéCount, passageScore: info.passageScore, expanded: true
                )
                self?.showReadOnly(expanded, anchor: anchor)
            })
            buttons.addArrangedSubview(PillButton(title: "See similar X posts", style: .ghost) { [weak self] in
                self?.openXSearch(query: xQuery)
            })
            if info.category != "AI-style passage" {
                buttons.addArrangedSubview(PillButton(title: "Ignore", style: .ghost) { [weak self] in
                    IgnoreList.shared.add(info.phrase)
                    self?.hide()
                    self?.onIgnored()
                })
            }
            stack.addArrangedSubview(buttons)
        }
        return stack
    }

    private func linkButton(_ title: String, url: String) -> NSView {
        let button = PillButton(title: title, style: .ghost) { [weak self] in
            guard let target = URL(string: url) else { return }
            self?.hide()
            NSWorkspace.shared.open(target)
        }
        return button
    }

    private func trimForXSearch(_ phrase: String, category: String) -> String {
        let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'“”‘’.,:;!?—-"))
        let clean = phrase.trimmingCharacters(in: trimSet)
        let lower = clean.lowercased()
        if category == SlopCategory.contrast.rawValue {
            if lower.contains("comes into play") { return "comes into play" }
            if lower.contains("not about") { return "it's not about" }
            if lower.contains("not just") { return "it's not just" }
            if lower.contains("you don't need more") { return "you don't need more" }
        }
        let words = clean.split(whereSeparator: \.isWhitespace).map(String.init)
        if words.count <= 4 { return words.joined(separator: " ") }
        let leadFiller: Set<String> = ["in", "the", "a", "an", "of", "to", "for", "by", "with", "today's", "we'll", "this"]
        var start = 0
        while start < words.count - 3 && leadFiller.contains(words[start].lowercased()) { start += 1 }
        return words[start..<min(start + 4, words.count)].joined(separator: " ")
    }

    private func ruleExplanation(_ info: ReadOnlyInfo) -> (String, String, String) {
        let lower = info.phrase.lowercased()
        let pattern: String
        let desc: String
        switch info.category {
        case SlopCategory.contrast.rawValue:
            if lower.contains("stop ") && lower.contains("start") {
                pattern = "Negative parallelism (\"Stop X, start Y\")"
            } else if lower.contains("comes into play") {
                pattern = "Formulaic pivot (\"where X comes into play\")"
            } else {
                pattern = "Negative parallelism (\"Not just X, it's Y\")"
            }
            desc = "LLMs lean heavily on punchy binary contrasts to sound authoritative."
        case SlopCategory.signatureCue.rawValue:
            pattern = "Staged hook / mic-drop closer"
            desc = "Dramatic opener or one-line closer heavily overrepresented in AI posts."
        case SlopCategory.learnedPair.rawValue:
            pattern = "High-odds AI word pair"
            desc = "Adverb–verb or adjective–noun pairing flagged by Slop Sans' Naive Bayes scorer."
        case "AI-style passage":
            pattern = "Character n-gram passage signal"
            desc = "Overall phrasing rhythm tripped the EcoGPT DualDet-v3-9B distilled scorer."
        default:
            pattern = "Stock AI phrasing"
            desc = "Overrepresented phrase mined from paired human vs. AI writing corpora."
        }
        var parts: [String] = []
        if info.blockClichéCount > 0 {
            parts.append("\(info.blockClichéCount) cliché\(info.blockClichéCount == 1 ? "" : "s") in this post")
        }
        if let score = info.passageScore {
            parts.append("score \(score) (cutoff 1,292)")
        }
        parts.append("Style cue, not proof of authorship")
        return (pattern, desc, parts.joined(separator: " · "))
    }

    private func openXSearch(query: String) {
        let quoted = "\"\(query)\""
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+#")
        guard let encoded = quoted.addingPercentEncoding(withAllowedCharacters: allowed),
              let url = URL(string: "https://x.com/search?q=\(encoded)&f=live") else { return }
        hide()
        NSWorkspace.shared.open(url)
    }

    private func buildPreviewView(reading: Reading, mark: Mark?) -> NSView {
        let stack = verticalStack(spacing: 12)
        let title = mark != nil ? "Clarity · AI cliché" : "Tone · AI-style"
        let header = headerRow(title: title, badge: nil, badgeColor: nil, closable: reading.isEditable)
        stack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        if let mark {
            let chip = PhraseChipView(phrase: mark.phrase, accent: accentColor.nsColor)
            stack.addArrangedSubview(chip)
            chip.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        } else {
            let msg = "\(reading.phraseCount) slop phrase\(reading.phraseCount == 1 ? "" : "s") detected in this field."
            stack.addArrangedSubview(wrappingLabel(msg, size: 13, weight: .regular, color: Palette.primaryText))
        }

        if reading.isEditable {
            let ns = reading.text as NSString
            let seed = mark?.range ?? reading.marks.first?.range ?? NSRange(location: 0, length: ns.length)
            let sentenceRange = TextScope.sentenceRange(in: reading.text, around: seed)
            let paragraphRange = TextScope.paragraphRange(in: reading.text, around: seed)
            let buttons = horizontalStack(spacing: 8)
            if mark != nil && sentenceRange != paragraphRange {
                buttons.addArrangedSubview(PillButton(title: "De-slopify sentence", style: .primary(accentColor)) { [weak self] in
                    self?.startRewrite(scope: .sentence)
                })
                buttons.addArrangedSubview(PillButton(title: "Entire paragraph", style: .ghost) { [weak self] in
                    self?.startRewrite(scope: .paragraph)
                })
            } else {
                let label = sentenceRange == paragraphRange ? "De-slopify sentence" : "De-slopify paragraph"
                buttons.addArrangedSubview(PillButton(title: label, style: .primary(accentColor)) { [weak self] in
                    self?.startRewrite(scope: .paragraph)
                })
            }
            if let mark {
                buttons.addArrangedSubview(PillButton(title: "Ignore", style: .ghost) { [weak self] in
                    IgnoreList.shared.add(mark.phrase)
                    self?.hide()
                    self?.onIgnored()
                })
            }
            stack.addArrangedSubview(buttons)
        } else {
            stack.addArrangedSubview(wrappingLabel("Read-only text", size: 11, weight: .regular, color: Palette.secondaryText))
        }
        return stack
    }

    private func buildLoadingView(target: RewriteTarget) -> NSView {
        let stack = verticalStack(spacing: 12)
        let engineBadge: String = switch provider {
        case .openAI: "ChatGPT"
        case .claudeCode: model.rawValue.capitalized
        case .auto: OpenAIOAuth.shared.isSignedIn ? "ChatGPT" : model.rawValue.capitalized
        }
        let header = headerRow(
            title: "Rewriting \(target.scope.rawValue)…",
            badge: engineBadge,
            badgeColor: Palette.secondaryText,
            closable: true
        )
        stack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let row = horizontalStack(spacing: 10)
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.startAnimation(nil)
        row.addArrangedSubview(spinner)
        let snippet = target.original.count > 100 ? String(target.original.prefix(100)) + "…" : target.original
        row.addArrangedSubview(wrappingLabel(snippet, size: 12.5, weight: .regular, color: Palette.secondaryText))
        stack.addArrangedSubview(row)

        let buttons = horizontalStack(spacing: 8)
        buttons.addArrangedSubview(PillButton(title: "Cancel", style: .ghost) { [weak self] in self?.hide() })
        stack.addArrangedSubview(buttons)
        return stack
    }

    private func buildReadyView(target: RewriteTarget, suggestion: RewriteSuggestion, remaining: Int, status: String?) -> NSView {
        let stack = verticalStack(spacing: 10)
        let badgeText = remaining == 0 ? "Clean" : "\(remaining) cue\(remaining == 1 ? "" : "s") left"
        let badgeColor = remaining == 0 ? Palette.cleanGreen : accentColor.nsColor
        let header = headerRow(title: "Suggested \(target.scope.rawValue)", badge: badgeText, badgeColor: badgeColor, closable: true)
        stack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        if let reason = suggestion.reason {
            stack.addArrangedSubview(wrappingLabel(reason, size: 12, weight: .regular, color: Palette.secondaryText))
        }

        let box = suggestionBox(suggestion.text, barColor: badgeColor, width: 372, maxHeight: 190)
        stack.addArrangedSubview(box)
        box.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let buttons = horizontalStack(spacing: 8)
        buttons.addArrangedSubview(PillButton(title: "Accept", style: .primary(accentColor)) { [weak self] in
            self?.applyReplacement()
        })
        buttons.addArrangedSubview(PillButton(title: "Copy", style: .ghost) { [weak self] in
            self?.copySuggestion()
        })
        buttons.addArrangedSubview(PillButton(title: "Retry", style: .ghost) { [weak self] in
            self?.retryRewrite()
        })
        stack.addArrangedSubview(buttons)

        if let status {
            stack.addArrangedSubview(wrappingLabel(status, size: 11.5, weight: .medium, color: Palette.secondaryText))
        }
        return stack
    }

    private func buildErrorView(message: String) -> NSView {
        let stack = verticalStack(spacing: 12)
        let header = headerRow(title: "Could not rewrite", badge: nil, badgeColor: nil, closable: true)
        stack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        stack.addArrangedSubview(wrappingLabel(message, size: 12.5, weight: .regular, color: Palette.secondaryText))
        let buttons = horizontalStack(spacing: 8)
        buttons.addArrangedSubview(PillButton(title: "Retry", style: .primary(accentColor)) { [weak self] in
            self?.retryRewrite()
        })
        buttons.addArrangedSubview(PillButton(title: "Dismiss", style: .ghost) { [weak self] in
            self?.hide()
        })
        stack.addArrangedSubview(buttons)
        return stack
    }

    private func headerRow(title: String, badge: String?, badgeColor: NSColor?, closable: Bool) -> NSView {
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

        if closable {
            row.addArrangedSubview(PillButton(title: "×", style: .icon) { [weak self] in self?.hide() })
        }
        return row
    }

    private func suggestionBox(_ text: String, barColor: NSColor, width: CGFloat, maxHeight: CGFloat) -> NSView {
        let font = NSFont.systemFont(ofSize: 13.5, weight: .regular)
        let measured = (text as NSString).boundingRect(
            with: CGSize(width: width - 26, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        ).height
        let boxHeight = min(maxHeight, max(42, ceil(measured) + 20))

        let container = SuggestionBoxView(barColor: barColor)
        container.heightAnchor.constraint(equalToConstant: boxHeight).isActive = true

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = measured + 20 > maxHeight
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(scroll)

        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 3),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: container.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])

        let textView = NSTextView(frame: CGRect(x: 0, y: 0, width: width - 3, height: boxHeight))
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.font = font
        textView.textColor = Palette.primaryText
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.string = text
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        scroll.documentView = textView
        return container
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
