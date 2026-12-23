import AppKit
import DeslopCore

/// A click-through window over the focused text element that draws squiggles and a phrase-count badge.
final class Overlay {
    static let red = NSColor(srgbRed: 0.98, green: 0.17, blue: 0.25, alpha: 1)

    private let window = Overlay.panel()
    private let view = SquiggleView()
    private let tip = Tooltip()
    private var reading: Reading?
    private var mouseMonitor: Any?

    init() {
        window.contentView = view
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in self?.hover() }
    }

    static func panel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        return panel
    }

    func show(_ reading: Reading?) {
        self.reading = reading
        guard let reading, reading.phraseCount > 0 || isStrong(reading.passage) else {
            window.orderOut(nil)
            tip.hide()
            return
        }
        let frame = ScreenSpace.appKit(reading.frame.insetBy(dx: -4, dy: -6))
        if window.frame != frame { window.setFrame(frame, display: false) }
        view.origin = frame.origin
        view.reading = reading
        view.needsDisplay = true
        window.orderFrontRegardless()
        hover()
    }

    private func hover() {
        guard let reading else { return tip.hide() }
        let mouse = NSEvent.mouseLocation
        for mark in reading.marks {
            for rect in mark.rects where ScreenSpace.appKit(rect).insetBy(dx: -2, dy: -4).contains(mouse) {
                return tip.show("Slop phrase: “\(mark.phrase)”", near: ScreenSpace.appKit(rect))
            }
        }
        tip.hide()
    }

    func isStrong(_ passage: PassageScorer.Result) -> Bool {
        if case .scored(_, true) = passage { return true }
        return false
    }
}

final class SquiggleView: NSView {
    var reading: Reading?
    var origin: CGPoint = .zero

    override func draw(_ dirtyRect: NSRect) {
        guard let reading else { return }
        Overlay.red.setStroke()
        for mark in reading.marks {
            for rect in mark.rects {
                let local = ScreenSpace.appKit(rect).offsetBy(dx: -origin.x, dy: -origin.y)
                squiggle(from: local.minX, to: local.maxX, y: local.minY - 1).stroke()
            }
        }
        drawBadge(reading)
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

    private func drawBadge(_ reading: Reading) {
        let strong: Bool
        if case .scored(_, true) = reading.passage { strong = true } else { strong = false }
        let count = reading.phraseCount
        let label = !strong ? "\(count)" : count > 0 ? "\(count) · AI-style" : "AI-style"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.white,
        ]
        let size = (label as NSString).size(withAttributes: attributes)
        let badge = CGRect(x: bounds.maxX - size.width - 14, y: 2, width: size.width + 10, height: size.height + 4)
        Overlay.red.withAlphaComponent(strong ? 0.95 : 0.8).setFill()
        NSBezierPath(roundedRect: badge, xRadius: badge.height / 2, yRadius: badge.height / 2).fill()
        (label as NSString).draw(at: CGPoint(x: badge.minX + 5, y: badge.minY + 2), withAttributes: attributes)
    }
}

final class Tooltip {
    private let window = Overlay.panel()
    private let field = NSTextField(labelWithString: "")

    init() {
        field.font = .systemFont(ofSize: 12)
        field.textColor = .white
        field.drawsBackground = true
        field.backgroundColor = NSColor(white: 0.12, alpha: 0.95)
        field.wantsLayer = true
        field.layer?.cornerRadius = 5
        window.contentView = field
    }

    func show(_ text: String, near rect: CGRect) {
        field.stringValue = "  \(text)  "
        let size = field.fittingSize
        window.setFrame(CGRect(x: rect.minX, y: rect.minY - size.height - 8, width: size.width, height: size.height + 4), display: true)
        window.orderFrontRegardless()
    }

    func hide() { window.orderOut(nil) }
}
