import AppKit
import DeslopCore

/// Click-through squiggle layer, Grammarly-style `DeSl` corner widget, and floating rewrite card.
final class Overlay {
    var color: HighlightColor = .orange {
        didSet {
            view.color = color.nsColor
            readOnlyView.color = color.nsColor
            badgeView.color = color.nsColor
            card.accentColor = color
            view.needsDisplay = true
            readOnlyView.needsDisplay = true
            badgeView.needsDisplay = true
        }
    }

    var provider: RewriteProvider = .auto {
        didSet { card.provider = provider }
    }

    var model: ClaudeModel = .sonnet {
        didSet { card.model = model }
    }

    var onApplied: () -> Void = {} {
        didSet { card.onApplied = onApplied }
    }

    var onIgnored: () -> Void = {} {
        didSet { card.onIgnored = onIgnored }
    }

    var isCardVisible: Bool { card.isVisible }

    func rewriteSelection(element: AXUIElement?, text: String, range: NSRange?, anchor: CGRect) {
        hideTimer?.invalidate()
        hideTimer = nil
        card.showSelectionRewrite(element: element, text: text, selectionRange: range, anchor: anchor)
    }

    func setMotionHidden(_ hidden: Bool) {
        guard hidden else { return }
        hideTimer?.invalidate()
        hideTimer = nil
        readOnlyScan = nil
        readOnlyWindow.orderOut(nil)
        squiggleWindow.orderOut(nil)
        badgeWindow.orderOut(nil)
        if card.isVisible, !card.isPinned { card.hide() }
    }

    private let readOnlyWindow = FloatingPanel(interactive: false)
    private let readOnlyView = ReadOnlyOverlayView()
    private let squiggleWindow = FloatingPanel(interactive: false)
    private let view = SquiggleView()
    private let badgeWindow = FloatingPanel(interactive: true)
    private let badgeView = BadgeView()
    private let card = SuggestionCard()

    private var reading: Reading?
    private var readOnlyScan: WindowScan?
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var keyMonitor: Any?
    private var hideTimer: Timer?

    init() {
        readOnlyWindow.contentView = readOnlyView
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

    func showReadOnly(_ scan: WindowScan?) {
        self.readOnlyScan = scan
        guard let scan, !scan.marks.isEmpty || !scan.passages.isEmpty else {
            readOnlyWindow.orderOut(nil)
            if card.isReadOnly { card.hide() }
            return
        }
        if card.isReadOnly, !card.matchesReadOnlyPid(scan.pid) {
            card.hide()
        }
        let wasHidden = !readOnlyWindow.isVisible
        let frame = ScreenSpace.appKit(scan.windowFrame)
        if readOnlyWindow.frame != frame { readOnlyWindow.setFrame(frame, display: false) }
        readOnlyView.origin = frame.origin
        readOnlyView.color = color.nsColor
        readOnlyView.scan = scan
        readOnlyView.needsDisplay = true
        if wasHidden {
            readOnlyWindow.alphaValue = 0
            readOnlyWindow.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.08
                readOnlyWindow.animator().alphaValue = 1
            }
        } else {
            readOnlyWindow.alphaValue = 1
            readOnlyWindow.orderFrontRegardless()
        }
        if squiggleWindow.isVisible { squiggleWindow.orderFrontRegardless() }
        if badgeWindow.isVisible { badgeWindow.orderFrontRegardless() }
        if !card.isPinned { hover() }
    }

    func show(_ reading: Reading?) {
        self.reading = reading
        guard let reading, reading.phraseCount > 0 || isStrong(reading.passage) else {
            squiggleWindow.orderOut(nil)
            badgeWindow.orderOut(nil)
            if card.isVisible, !card.isReadOnly {
                if let reading, card.isPinned, card.matchesElement(reading.element) { return }
                card.hide()
            }
            return
        }

        if card.isVisible, !card.isReadOnly, !card.matchesElement(reading.element) {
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
        let label = count > 0 ? "\(count)" : (strong ? "!" : "")
        badgeView.label = label
        badgeView.color = color.nsColor
        badgeView.clickable = reading.isEditable
        let size = badgeView.preferredSize
        let screenRight = NSScreen.screens.first(where: { $0.frame.intersects(overlayFrame) })?.visibleFrame.maxX ?? overlayFrame.maxX
        let outsideX = overlayFrame.maxX + 8
        let x = (overlayFrame.height < 48 && outsideX + size.width <= screenRight - 6)
            ? outsideX
            : overlayFrame.maxX - size.width - 10
        let y = overlayFrame.height < 48
            ? overlayFrame.midY - size.height / 2
            : overlayFrame.minY + 10
        let badgeFrame = CGRect(x: x, y: y, width: size.width, height: size.height)
        badgeWindow.ignoresMouseEvents = !reading.isEditable
        if badgeWindow.frame != badgeFrame { badgeWindow.setFrame(badgeFrame, display: false) }
        badgeView.needsDisplay = true
        badgeWindow.invalidateShadow()
        badgeWindow.orderFrontRegardless()
    }

    private func openFromBadge() {
        guard let reading, reading.isEditable else { return }
        hideTimer?.invalidate()
        hideTimer = nil
        card.showPreview(reading: reading, mark: reading.marks.first, anchor: badgeWindow.frame)
    }

    private func hover() {
        guard !card.isPinned else { return }
        let mouse = NSEvent.mouseLocation
        if card.isVisible, card.frame.insetBy(dx: -10, dy: -10).contains(mouse) {
            hideTimer?.invalidate()
            hideTimer = nil
            return
        }
        if !badgeWindow.ignoresMouseEvents, badgeWindow.isVisible, badgeWindow.frame.insetBy(dx: -4, dy: -4).contains(mouse) {
            hideTimer?.invalidate()
            hideTimer = nil
            return
        }
        if let reading {
            for mark in reading.marks {
                for rect in mark.rects {
                    let appRect = ScreenSpace.appKit(rect)
                    if appRect.insetBy(dx: -2, dy: -4).contains(mouse) {
                        hideTimer?.invalidate()
                        hideTimer = nil
                        card.showPreview(reading: reading, mark: mark, anchor: appRect)
                        return
                    }
                }
            }
        }
        if let scan = readOnlyScan {
            for mark in scan.marks {
                for rect in mark.rects {
                    let appRect = ScreenSpace.appKit(rect)
                    if appRect.insetBy(dx: -2, dy: -4).contains(mouse) {
                        hideTimer?.invalidate()
                        hideTimer = nil
                        card.showReadOnly(
                            SuggestionCard.ReadOnlyInfo(
                                pid: scan.pid,
                                category: mark.category.rawValue,
                                certainty: mark.certainty,
                                phrase: mark.phrase,
                                searchQuery: mark.phrase,
                                blockClichéCount: mark.blockClichéCount,
                                passageScore: mark.passageScore,
                                expanded: false
                            ),
                            anchor: appRect
                        )
                        return
                    }
                }
            }
            let overlayFrame = readOnlyWindow.frame
            for passage in scan.passages {
                let local = ScreenSpace.appKit(passage.frame).offsetBy(dx: -overlayFrame.origin.x, dy: -overlayFrame.origin.y)
                let orbLocal = ReadOnlyOverlayView.aiOrbRect(for: local, in: readOnlyView.bounds)
                let orbScreen = orbLocal.offsetBy(dx: overlayFrame.origin.x, dy: overlayFrame.origin.y)
                if orbScreen.insetBy(dx: -4, dy: -4).contains(mouse) {
                    hideTimer?.invalidate()
                    hideTimer = nil
                    card.showReadOnly(
                        SuggestionCard.ReadOnlyInfo(
                            pid: scan.pid,
                            category: "AI-style passage",
                            certainty: passage.certainty,
                            phrase: passage.displayText,
                            searchQuery: passage.searchQuery,
                            blockClichéCount: passage.blockClichéCount,
                            passageScore: passage.passageScore,
                            expanded: false
                        ),
                        anchor: orbScreen
                    )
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
                SquiggleView.squiggle(from: local.minX, to: local.maxX, y: local.minY - 1).stroke()
            }
        }
    }

    static func squiggle(from start: CGFloat, to end: CGFloat, y: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        path.lineWidth = 1.6
        path.lineCapStyle = .round
        let halfPeriod: CGFloat = 3.5
        let amplitude: CGFloat = 1.6
        var x = start
        var up = true
        path.move(to: CGPoint(x: x, y: y))
        while x < end - 0.5 {
            let next = min(x + halfPeriod, end)
            let mid = (x + next) / 2
            let dy = up ? amplitude : -amplitude
            path.curve(
                to: CGPoint(x: next, y: y),
                controlPoint1: CGPoint(x: mid, y: y + dy),
                controlPoint2: CGPoint(x: mid, y: y + dy)
            )
            x = next
            up.toggle()
        }
        return path
    }
}

/// Click-through read-only highlight layer for browsing Slack, X, Chrome, and native apps.
final class ReadOnlyOverlayView: NSView {
    var scan: WindowScan?
    var origin: CGPoint = .zero
    var color: NSColor = HighlightColor.orange.nsColor

    override func draw(_ dirtyRect: NSRect) {
        guard let scan else { return }

        for passage in scan.passages {
            let local = ScreenSpace.appKit(passage.frame).offsetBy(dx: -origin.x, dy: -origin.y)
            let bar = NSBezierPath(
                roundedRect: CGRect(x: max(2, local.minX - 10), y: local.minY, width: 2, height: local.height),
                xRadius: 1, yRadius: 1
            )
            color.withAlphaComponent(0.55).setFill()
            bar.fill()
            drawAIOrb(for: local)
        }

        for mark in scan.marks {
            for rect in mark.rects {
                let local = ScreenSpace.appKit(rect).offsetBy(dx: -origin.x, dy: -origin.y)
                let wash = NSBezierPath(roundedRect: local.insetBy(dx: -1.5, dy: -0.5), xRadius: 3, yRadius: 3)
                color.withAlphaComponent(0.15).setFill()
                wash.fill()
                color.setStroke()
                SquiggleView.squiggle(from: local.minX, to: local.maxX, y: local.minY - 1).stroke()
            }
        }
    }

    private func drawAIOrb(for local: CGRect) {
        let orb = Self.aiOrbRect(for: local, in: bounds)
        let ring = NSBezierPath(ovalIn: orb.insetBy(dx: -1.5, dy: -1.5))
        Palette.cardBackground.withAlphaComponent(0.92).setFill()
        ring.fill()
        Palette.cardBorder.setStroke()
        ring.lineWidth = 0.75
        ring.stroke()
        BrandLogo.drawEmblem(in: orb, color: color, squircle: false)
    }

    /// Places the quiet `D` orb in the right side margin outside the text (Grammarly-style),
    /// tucking neatly into the bottom-right only if the window has no right margin.
    static func aiOrbRect(for local: CGRect, in bounds: CGRect) -> CGRect {
        let diameter: CGFloat = 18
        let outsideX = local.maxX + 12
        let x: CGFloat
        if outsideX + diameter <= bounds.maxX - 8 {
            x = outsideX
        } else {
            x = min(bounds.maxX - diameter - 8, max(8, local.maxX - diameter))
        }
        let y = min(bounds.maxY - diameter - 4, max(4, local.minY + 2))
        return CGRect(x: x, y: y, width: diameter, height: diameter)
    }
}

/// Floating Grammarly-style capsule with the orange `DeSl` mark and issue counter.
final class BadgeView: NSView {
    var label = ""
    var clickable = false
    var color: NSColor = HighlightColor.orange.nsColor
    var onClick: () -> Void = {}

    private var hovered = false { didSet { needsDisplay = true } }

    private var attributes: [NSAttributedString.Key: Any] {
        [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold),
            .foregroundColor: Palette.primaryText,
        ]
    }

    var preferredSize: CGSize {
        let textSize = (label as NSString).size(withAttributes: attributes)
        return CGSize(width: 28 + ceil(textSize.width) + 10, height: 28)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if clickable { addCursorRect(bounds, cursor: .pointingHand) }
    }

    override func mouseEntered(with event: NSEvent) {
        if clickable { hovered = true }
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
    }

    override func mouseDown(with event: NSEvent) {
        if clickable { onClick() }
    }

    override func draw(_ dirtyRect: NSRect) {
        let pillRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let pill = NSBezierPath(roundedRect: pillRect, xRadius: pillRect.height / 2, yRadius: pillRect.height / 2)
        Palette.cardBackground.setFill()
        pill.fill()
        if hovered {
            Palette.ghostHover.setFill()
            pill.fill()
        }
        (hovered ? color.withAlphaComponent(0.55) : Palette.cardBorder).setStroke()
        pill.lineWidth = 1
        pill.stroke()

        let emblemRect = CGRect(x: 4, y: 4, width: 20, height: 20)
        BrandLogo.drawEmblem(in: emblemRect, color: color, squircle: false)

        let textSize = (label as NSString).size(withAttributes: attributes)
        let textOrigin = CGPoint(x: 28 + (bounds.width - 34 - textSize.width) / 2, y: (bounds.height - textSize.height) / 2)
        (label as NSString).draw(at: textOrigin, withAttributes: attributes)
    }
}
