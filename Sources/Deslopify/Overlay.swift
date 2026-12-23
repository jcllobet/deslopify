import AppKit
import DeslopCore

/// Click-through squiggle layer, clickable Grammarly-style badge, and floating rewrite card.
final class Overlay {
    var color: HighlightColor = .orange {
        didSet {
            view.color = color.nsColor
            badgeView.color = color.nsColor
            card.accentColor = color
            view.needsDisplay = true
            badgeView.needsDisplay = true
        }
    }

    var model: ClaudeModel = .sonnet {
        didSet { card.model = model }
    }

    var onApplied: () -> Void = {} {
        didSet { card.onApplied = onApplied }
    }

    private let squiggleWindow = FloatingPanel(interactive: false)
    private let view = SquiggleView()
    private let badgeWindow = FloatingPanel(interactive: true)
    private let badgeView = BadgeView()
    private let card = SuggestionCard()

    private var reading: Reading?
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var keyMonitor: Any?
    private var hideTimer: Timer?

    init() {
        squiggleWindow.contentView = view
        badgeWindow.contentView = badgeView
        badgeView.onClick = { [weak self] in self?.openFromBadge() }
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
            self?.hover()
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] event in
            self?.hover()
            return event
        }
        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            if event.keyCode == 53, self?.card.isVisible == true {
                self?.card.hide()
            }
        }
    }

    func show(_ reading: Reading?) {
        self.reading = reading
        guard let reading, reading.phraseCount > 0 || isStrong(reading.passage) else {
            squiggleWindow.orderOut(nil)
            badgeWindow.orderOut(nil)
            if card.isVisible {
                if let reading, card.isPinned, card.matchesElement(reading.element) { return }
                card.hide()
            }
            return
        }

        if card.isVisible, !card.matchesElement(reading.element) {
            card.hide()
        }

        let frame = ScreenSpace.appKit(reading.frame.insetBy(dx: -4, dy: -6))
        if squiggleWindow.frame != frame { squiggleWindow.setFrame(frame, display: false) }
        view.origin = frame.origin
        view.color = color.nsColor
        view.reading = reading
        view.needsDisplay = true
        squiggleWindow.orderFrontRegardless()

        updateBadge(reading: reading, overlayFrame: frame)
        if !card.isPinned { hover() }
    }

    private func updateBadge(reading: Reading, overlayFrame: CGRect) {
        let strong = isStrong(reading.passage)
        let count = reading.phraseCount
        let label = !strong ? "\(count)" : count > 0 ? "\(count) · AI-style" : "AI-style"
        badgeView.label = label
        badgeView.strong = strong
        badgeView.color = color.nsColor
        badgeView.clickable = reading.isEditable
        let size = badgeView.preferredSize
        let badgeFrame = CGRect(
            x: overlayFrame.maxX - size.width - 6,
            y: overlayFrame.minY + 4,
            width: size.width,
            height: size.height
        )
        badgeWindow.ignoresMouseEvents = !reading.isEditable
        if badgeWindow.frame != badgeFrame { badgeWindow.setFrame(badgeFrame, display: false) }
        badgeView.needsDisplay = true
        badgeWindow.orderFrontRegardless()
    }

    private func openFromBadge() {
        guard let reading, reading.isEditable else { return }
        hideTimer?.invalidate()
        card.showPreview(reading: reading, mark: reading.marks.first, anchor: badgeWindow.frame)
    }

    private func hover() {
        guard !card.isPinned else { return }
        guard let reading else {
            scheduleHide()
            return
        }
        let mouse = NSEvent.mouseLocation
        if card.isVisible, card.frame.insetBy(dx: -10, dy: -10).contains(mouse) {
            hideTimer?.invalidate()
            return
        }
        if !badgeWindow.ignoresMouseEvents, badgeWindow.frame.insetBy(dx: -4, dy: -4).contains(mouse) {
            hideTimer?.invalidate()
            return
        }
        for mark in reading.marks {
            for rect in mark.rects {
                let appRect = ScreenSpace.appKit(rect)
                if appRect.insetBy(dx: -2, dy: -4).contains(mouse) {
                    hideTimer?.invalidate()
                    card.showPreview(reading: reading, mark: mark, anchor: appRect)
                    return
                }
            }
        }
        if card.isVisible { scheduleHide() }
    }

    private func scheduleHide() {
        guard hideTimer == nil else { return }
        hideTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.hideTimer = nil
            guard !self.card.isPinned else { return }
            let mouse = NSEvent.mouseLocation
            if self.card.isVisible, !self.card.frame.insetBy(dx: -10, dy: -10).contains(mouse) {
                self.card.hide()
            }
        }
    }

    func isStrong(_ passage: PassageScorer.Result) -> Bool {
        if case .scored(_, true) = passage { return true }
        return false
    }
}

final class SquiggleView: NSView {
    var reading: Reading?
    var origin: CGPoint = .zero
    var color: NSColor = HighlightColor.orange.nsColor

    override func draw(_ dirtyRect: NSRect) {
        guard let reading else { return }
        color.setStroke()
        for mark in reading.marks {
            for rect in mark.rects {
                let local = ScreenSpace.appKit(rect).offsetBy(dx: -origin.x, dy: -origin.y)
                squiggle(from: local.minX, to: local.maxX, y: local.minY - 1).stroke()
            }
        }
    }

    private func squiggle(from start: CGFloat, to end: CGFloat, y: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        path.lineWidth = 1.5
        let step: CGFloat = 3
        var x = start
        var up = true
        path.move(to: CGPoint(x: x, y: y))
        while x < end {
            x = min(x + step, end)
            path.line(to: CGPoint(x: x, y: up ? y + 1.5 : y - 1.5))
            up.toggle()
        }
        return path
    }
}

final class BadgeView: NSView {
    var label = ""
    var strong = false
    var clickable = false
    var color: NSColor = HighlightColor.orange.nsColor
    var onClick: () -> Void = {}

    private var attributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.white]
    }

    var preferredSize: CGSize {
        let textSize = (label as NSString).size(withAttributes: attributes)
        return CGSize(width: ceil(textSize.width) + 12, height: ceil(textSize.height) + 6)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        if clickable { addCursorRect(bounds, cursor: .pointingHand) }
    }

    override func mouseDown(with event: NSEvent) {
        if clickable { onClick() }
    }

    override func draw(_ dirtyRect: NSRect) {
        color.withAlphaComponent(strong ? 0.96 : 0.86).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        let textSize = (label as NSString).size(withAttributes: attributes)
        let origin = CGPoint(x: (bounds.width - textSize.width) / 2, y: (bounds.height - textSize.height) / 2)
        (label as NSString).draw(at: origin, withAttributes: attributes)
    }
}
