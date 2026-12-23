import AppKit
import DeslopCore

enum HighlightColor: String, CaseIterable {
    case orange
    case red
    case amber
    case purple
    case blue

    var label: String { rawValue.capitalized }

    var nsColor: NSColor {
        switch self {
        case .orange: NSColor(srgbRed: 0.96, green: 0.48, blue: 0.08, alpha: 1)
        case .red: NSColor(srgbRed: 0.98, green: 0.17, blue: 0.25, alpha: 1)
        case .amber: NSColor(srgbRed: 0.90, green: 0.65, blue: 0.06, alpha: 1)
        case .purple: NSColor(srgbRed: 0.60, green: 0.34, blue: 0.92, alpha: 1)
        case .blue: NSColor(srgbRed: 0.18, green: 0.52, blue: 0.96, alpha: 1)
        }
    }
}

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

/// Grammarly-style non-activating popover that shows a flagged phrase and proposes Humanizer rewrites
/// via the user's Claude Code CLI when the focused element is editable.
final class SuggestionCard: NSObject {
    private enum State {
        case hidden
        case preview(reading: Reading, mark: Mark?, anchor: CGRect)
        case loading(target: RewriteTarget, anchor: CGRect, task: RewriteTask)
        case ready(target: RewriteTarget, suggestion: String, remainingSlop: Int, status: String?, anchor: CGRect)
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
    var model: ClaudeModel = .sonnet
    var onApplied: () -> Void = {}

    private let panel = FloatingPanel(interactive: true)
    private let effect = NSVisualEffectView()
    private var state: State = .hidden

    var isVisible: Bool {
        if case .hidden = state { return false }
        return true
    }

    var isPinned: Bool {
        switch state {
        case .loading, .ready, .failed: return true
        case .hidden, .preview: return false
        }
    }

    var frame: CGRect { panel.frame }

    override init() {
        super.init()
        effect.material = .popover
        effect.blendingMode = .withinWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 10
        effect.layer?.borderWidth = 1
        effect.layer?.borderColor = NSColor.separatorColor.cgColor
        panel.contentView = effect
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

    func matchesElement(_ element: AXUIElement) -> Bool {
        switch state {
        case .hidden: return false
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

    private func startRewrite(scope: RewriteScope) {
        let reading: Reading
        let mark: Mark?
        let anchor: CGRect
        switch state {
        case .preview(let r, let m, let a):
            reading = r; mark = m; anchor = a
        case .ready(let t, _, _, _, let a):
            reading = t.reading; mark = nil; anchor = a
            runRewrite(target: t, anchor: a)
            return
        case .failed(let t, _, let a):
            reading = t.reading; mark = nil; anchor = a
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
            model: model,
            deliverOn: .main
        ) { [weak self] result in
            guard let self, case .loading(let activeTarget, let activeAnchor, _) = self.state,
                  activeTarget.original == original, activeTarget.range == range else { return }
            switch result {
            case .success(let suggestion):
                let remaining = Highlighter.standard.ranges(in: suggestion).count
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

    @objc private func rewriteSentence() { startRewrite(scope: .sentence) }
    @objc private func rewriteParagraph() { startRewrite(scope: .paragraph) }

    @objc private func retryRewrite() {
        switch state {
        case .ready(let t, _, _, _, let a), .failed(let t, _, let a):
            runRewrite(target: t, anchor: a)
        default:
            break
        }
    }

    @objc private func applyReplacement() {
        guard case .ready(let target, let suggestion, let remaining, _, let anchor) = state else { return }
        switch target.reading.element.replace(range: target.range, expectedOriginal: target.original, with: suggestion) {
        case .replaced:
            hide()
            onApplied()
        case .staleText:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(suggestion, forType: .string)
            state = .ready(target: target, suggestion: suggestion, remainingSlop: remaining, status: "Original text changed — copied to clipboard.", anchor: anchor)
            render()
        case .copiedFallback:
            state = .ready(target: target, suggestion: suggestion, remainingSlop: remaining, status: "Copied — press ⌘V to paste into this app.", anchor: anchor)
            render()
        }
    }

    @objc private func copySuggestion() {
        guard case .ready(let target, let suggestion, let remaining, _, let anchor) = state else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(suggestion, forType: .string)
        state = .ready(target: target, suggestion: suggestion, remainingSlop: remaining, status: "Copied to clipboard.", anchor: anchor)
        render()
    }

    @objc private func dismissCard() { hide() }

    private func render() {
        effect.subviews.forEach { $0.removeFromSuperview() }
        let anchor: CGRect
        let width: CGFloat
        let content: NSView

        switch state {
        case .hidden:
            panel.orderOut(nil)
            return
        case .preview(let reading, let mark, let a):
            anchor = a
            width = reading.isEditable ? 336 : 270
            content = buildPreviewView(reading: reading, mark: mark)
        case .loading(let target, let a, _):
            anchor = a
            width = 360
            content = buildLoadingView(target: target)
        case .ready(let target, let suggestion, let remaining, let status, let a):
            anchor = a
            width = 410
            content = buildReadyView(target: target, suggestion: suggestion, remaining: remaining, status: status)
        case .failed(_, let message, let a):
            anchor = a
            width = 360
            content = buildErrorView(message: message)
        }

        content.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: effect.topAnchor, constant: 12),
            content.bottomAnchor.constraint(equalTo: effect.bottomAnchor, constant: -12),
            content.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 14),
            content.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -14),
            content.widthAnchor.constraint(equalToConstant: width - 28),
        ])
        effect.layoutSubtreeIfNeeded()
        let height = max(56, effect.fittingSize.height)
        positionPanel(size: CGSize(width: width, height: height), anchor: anchor)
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

    private func buildPreviewView(reading: Reading, mark: Mark?) -> NSView {
        let stack = verticalStack(spacing: 8)
        let title = mark != nil ? "Slop phrase" : "AI-style signal"
        stack.addArrangedSubview(headerRow(title: title, badge: nil, badgeColor: nil, closable: reading.isEditable))

        let bodyText: String
        if let mark {
            bodyText = "“\(mark.phrase)”"
        } else {
            bodyText = "\(reading.phraseCount) slop phrase\(reading.phraseCount == 1 ? "" : "s") in this field."
        }
        let body = wrappingLabel(bodyText, size: 13, weight: .medium, color: .labelColor)
        stack.addArrangedSubview(body)

        if reading.isEditable {
            let ns = reading.text as NSString
            let seed = mark?.range ?? reading.marks.first?.range ?? NSRange(location: 0, length: ns.length)
            let sentenceRange = TextScope.sentenceRange(in: reading.text, around: seed)
            let paragraphRange = TextScope.paragraphRange(in: reading.text, around: seed)
            let buttons = horizontalStack(spacing: 8)
            if mark != nil && sentenceRange != paragraphRange {
                buttons.addArrangedSubview(actionButton("De-slopify sentence", action: #selector(rewriteSentence), primary: true))
                buttons.addArrangedSubview(actionButton("Paragraph", action: #selector(rewriteParagraph), primary: false))
            } else {
                let label = sentenceRange == paragraphRange ? "De-slopify sentence" : "De-slopify paragraph"
                buttons.addArrangedSubview(actionButton(label, action: #selector(rewriteParagraph), primary: true))
            }
            stack.addArrangedSubview(buttons)
        } else {
            stack.addArrangedSubview(wrappingLabel("Read-only text — rewrites are only offered in editable fields.", size: 11, weight: .regular, color: .secondaryLabelColor))
        }
        return stack
    }

    private func buildLoadingView(target: RewriteTarget) -> NSView {
        let stack = verticalStack(spacing: 8)
        stack.addArrangedSubview(headerRow(
            title: "De-slopifying \(target.scope.rawValue)…",
            badge: model.rawValue.capitalized,
            badgeColor: .secondaryLabelColor,
            closable: true
        ))

        let row = horizontalStack(spacing: 8)
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.startAnimation(nil)
        row.addArrangedSubview(spinner)
        let snippet = target.original.count > 110 ? String(target.original.prefix(110)) + "…" : target.original
        row.addArrangedSubview(wrappingLabel(snippet, size: 12, weight: .regular, color: .secondaryLabelColor))
        stack.addArrangedSubview(row)

        let buttons = horizontalStack(spacing: 8)
        buttons.addArrangedSubview(actionButton("Cancel", action: #selector(dismissCard), primary: false))
        stack.addArrangedSubview(buttons)
        return stack
    }

    private func buildReadyView(target: RewriteTarget, suggestion: String, remaining: Int, status: String?) -> NSView {
        let stack = verticalStack(spacing: 10)
        let badgeText = remaining == 0 ? "Clean" : "\(remaining) cue\(remaining == 1 ? "" : "s") left"
        let badgeColor: NSColor = remaining == 0 ? .systemGreen : accentColor.nsColor
        stack.addArrangedSubview(headerRow(title: "Suggested \(target.scope.rawValue)", badge: badgeText, badgeColor: badgeColor, closable: true))

        let textBox = scrollTextBox(suggestion, maxHeight: 190)
        stack.addArrangedSubview(textBox)

        let buttons = horizontalStack(spacing: 8)
        buttons.addArrangedSubview(actionButton("Replace", action: #selector(applyReplacement), primary: true))
        buttons.addArrangedSubview(actionButton("Copy", action: #selector(copySuggestion), primary: false))
        buttons.addArrangedSubview(actionButton("Retry", action: #selector(retryRewrite), primary: false))
        stack.addArrangedSubview(buttons)

        if let status {
            stack.addArrangedSubview(wrappingLabel(status, size: 11, weight: .medium, color: .secondaryLabelColor))
        }
        return stack
    }

    private func buildErrorView(message: String) -> NSView {
        let stack = verticalStack(spacing: 8)
        stack.addArrangedSubview(headerRow(title: "Could not rewrite", badge: nil, badgeColor: nil, closable: true))
        stack.addArrangedSubview(wrappingLabel(message, size: 12, weight: .regular, color: .secondaryLabelColor))
        let buttons = horizontalStack(spacing: 8)
        buttons.addArrangedSubview(actionButton("Retry", action: #selector(retryRewrite), primary: true))
        buttons.addArrangedSubview(actionButton("Dismiss", action: #selector(dismissCard), primary: false))
        stack.addArrangedSubview(buttons)
        return stack
    }

    private func headerRow(title: String, badge: String?, badgeColor: NSColor?, closable: Bool) -> NSView {
        let row = horizontalStack(spacing: 6)
        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.backgroundColor = accentColor.nsColor.cgColor
        dot.layer?.cornerRadius = 4
        dot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 8), dot.heightAnchor.constraint(equalToConstant: 8)])
        row.addArrangedSubview(dot)

        let titleField = NSTextField(labelWithString: title)
        titleField.font = .systemFont(ofSize: 12, weight: .semibold)
        titleField.textColor = .labelColor
        row.addArrangedSubview(titleField)

        if let badge, let badgeColor {
            let pill = NSTextField(labelWithString: " \(badge) ")
            pill.font = .systemFont(ofSize: 10, weight: .semibold)
            pill.textColor = badgeColor
            pill.drawsBackground = true
            pill.backgroundColor = badgeColor.withAlphaComponent(0.14)
            pill.wantsLayer = true
            pill.layer?.cornerRadius = 4
            row.addArrangedSubview(pill)
        }

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(spacer)

        if closable {
            let close = NSButton(title: "×", target: self, action: #selector(dismissCard))
            close.isBordered = false
            close.font = .systemFont(ofSize: 15, weight: .medium)
            close.contentTintColor = .secondaryLabelColor
            row.addArrangedSubview(close)
        }
        return row
    }

    private func scrollTextBox(_ text: String, maxHeight: CGFloat) -> NSView {
        let width: CGFloat = 382
        let font = NSFont.systemFont(ofSize: 13)
        let measured = (text as NSString).boundingRect(
            with: CGSize(width: width - 20, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        ).height
        let boxHeight = min(maxHeight, max(36, ceil(measured) + 16))

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = measured + 16 > maxHeight
        scroll.drawsBackground = true
        scroll.backgroundColor = NSColor.textBackgroundColor.withAlphaComponent(0.65)
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 6
        scroll.layer?.borderWidth = 1
        scroll.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.6).cgColor
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(equalToConstant: boxHeight).isActive = true

        let textView = NSTextView(frame: CGRect(x: 0, y: 0, width: width, height: boxHeight))
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.font = font
        textView.textColor = .labelColor
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.string = text
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        scroll.documentView = textView
        return scroll
    }

    private func wrappingLabel(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.isSelectable = false
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    private func actionButton(_ title: String, action: Selector, primary: Bool) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .small
        if primary { button.bezelColor = accentColor.nsColor }
        return button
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
