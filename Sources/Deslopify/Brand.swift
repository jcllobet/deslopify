import AppKit

enum HighlightColor: String, CaseIterable {
    case orange
    case red
    case amber
    case purple
    case blue

    var label: String { rawValue.capitalized }

    var nsColor: NSColor {
        switch self {
        case .orange: NSColor(srgbRed: 0.95, green: 0.45, blue: 0.05, alpha: 1)
        case .red: NSColor(srgbRed: 0.94, green: 0.22, blue: 0.26, alpha: 1)
        case .amber: NSColor(srgbRed: 0.88, green: 0.62, blue: 0.04, alpha: 1)
        case .purple: NSColor(srgbRed: 0.56, green: 0.32, blue: 0.92, alpha: 1)
        case .blue: NSColor(srgbRed: 0.16, green: 0.50, blue: 0.96, alpha: 1)
        }
    }

    var hoverColor: NSColor {
        nsColor.blended(withFraction: 0.14, of: .black) ?? nsColor
    }
}

enum Palette {
    static let cardBackground = adaptive(
        light: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.98),
        dark: NSColor(srgbRed: 0.12, green: 0.125, blue: 0.14, alpha: 0.98)
    )
    static let cardBorder = adaptive(
        light: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.09),
        dark: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.12)
    )
    static let surfaceMuted = adaptive(
        light: NSColor(srgbRed: 0.965, green: 0.97, blue: 0.978, alpha: 1),
        dark: NSColor(srgbRed: 0.165, green: 0.17, blue: 0.19, alpha: 1)
    )
    static let ghostHover = adaptive(
        light: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.05),
        dark: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.08)
    )
    static let ghostBorder = adaptive(
        light: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.13),
        dark: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.16)
    )
    static let primaryText = adaptive(
        light: NSColor(srgbRed: 0.11, green: 0.12, blue: 0.14, alpha: 1),
        dark: NSColor(srgbRed: 0.95, green: 0.955, blue: 0.97, alpha: 1)
    )
    static let secondaryText = adaptive(
        light: NSColor(srgbRed: 0.42, green: 0.45, blue: 0.50, alpha: 1),
        dark: NSColor(srgbRed: 0.62, green: 0.65, blue: 0.70, alpha: 1)
    )
    static let cleanGreen = adaptive(
        light: NSColor(srgbRed: 0.08, green: 0.58, blue: 0.36, alpha: 1),
        dark: NSColor(srgbRed: 0.24, green: 0.80, blue: 0.52, alpha: 1)
    )

    private static func adaptive(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }
}

enum BrandLogo {
    /// Draws the circular orange `DeSl` emblem inside `rect`.
    static func drawEmblem(in rect: CGRect, color: NSColor, squircle: Bool = false) {
        let path = squircle
            ? NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.height * 0.225)
            : NSBezierPath(ovalIn: rect)
        let top = color.blended(withFraction: 0.10, of: .white) ?? color
        let bottom = color.blended(withFraction: 0.12, of: .black) ?? color
        if let gradient = NSGradient(starting: top, ending: bottom) {
            gradient.draw(in: path, angle: -90)
        } else {
            color.setFill()
            path.fill()
        }

        let fontSize = rect.height * (squircle ? 0.33 : 0.34)
        let baseFont = NSFont.systemFont(ofSize: fontSize, weight: .heavy)
        let rounded = baseFont.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: fontSize) } ?? baseFont
        let attributes: [NSAttributedString.Key: Any] = [
            .font: rounded,
            .foregroundColor: NSColor.white,
            .kern: -fontSize * 0.04,
        ]
        let label = "DeSl" as NSString
        let size = label.size(withAttributes: attributes)
        let yOffset = squircle ? rect.height * 0.04 : 0
        let textOrigin = CGPoint(
            x: rect.midX - size.width / 2,
            y: rect.midY - size.height / 2 + yOffset
        )
        label.draw(at: textOrigin, withAttributes: attributes)

        if squircle {
            let wave = NSBezierPath()
            wave.lineWidth = max(1.5, rect.height * 0.032)
            wave.lineCapStyle = .round
            NSColor.white.withAlphaComponent(0.92).setStroke()
            let startX = rect.minX + rect.width * 0.23
            let endX = rect.maxX - rect.width * 0.23
            let baseY = rect.minY + rect.height * 0.25
            let amplitude = rect.height * 0.028
            let period = (endX - startX) / 3.0
            wave.move(to: CGPoint(x: startX, y: baseY))
            var x = startX
            var up = true
            while x < endX - 0.5 {
                let next = min(x + period / 2, endX)
                let mid = (x + next) / 2
                wave.curve(
                    to: CGPoint(x: next, y: baseY),
                    controlPoint1: CGPoint(x: mid, y: baseY + (up ? amplitude : -amplitude)),
                    controlPoint2: CGPoint(x: mid, y: baseY + (up ? amplitude : -amplitude))
                )
                x = next
                up.toggle()
            }
            wave.stroke()
        }
    }

    /// Template menu bar icon with crisp `DeSl` pill outline so it blends natively with macOS menu bar items.
    static func menuBarImage() -> NSImage {
        let size = NSSize(width: 34, height: 18)
        let image = NSImage(size: size, flipped: false) { bounds in
            let pill = bounds.insetBy(dx: 0.75, dy: 1.5)
            let path = NSBezierPath(roundedRect: pill, xRadius: 5, yRadius: 5)
            path.lineWidth = 1.25
            NSColor.black.setStroke()
            path.stroke()

            let font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
            let rounded = font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 9.5) } ?? font
            let attrs: [NSAttributedString.Key: Any] = [
                .font: rounded,
                .foregroundColor: NSColor.black,
                .kern: -0.3,
            ]
            let text = "DeSl" as NSString
            let textSize = text.size(withAttributes: attrs)
            text.draw(
                at: CGPoint(x: bounds.midX - textSize.width / 2, y: bounds.midY - textSize.height / 2 + 0.25),
                withAttributes: attrs
            )
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Writes a PNG app icon at `pixelSize` to `url`.
    static func writeIconPNG(size pixelSize: Int, to url: URL) throws {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelSize,
            pixelsHigh: pixelSize,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        rep.size = NSSize(width: pixelSize, height: pixelSize)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let inset = CGFloat(pixelSize) * 0.08
        let rect = CGRect(x: inset, y: inset, width: CGFloat(pixelSize) - inset * 2, height: CGFloat(pixelSize) - inset * 2)
        drawEmblem(in: rect, color: HighlightColor.orange.nsColor, squircle: true)
        NSGraphicsContext.restoreGraphicsState()
        let data = rep.representation(using: .png, properties: [:])!
        try data.write(to: url)
    }
}

final class BrandMarkView: NSView {
    var color: NSColor = HighlightColor.orange.nsColor { didSet { needsDisplay = true } }
    private let diameter: CGFloat

    init(diameter: CGFloat = 24) {
        self.diameter = diameter
        super.init(frame: CGRect(x: 0, y: 0, width: diameter, height: diameter))
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: diameter),
            heightAnchor.constraint(equalToConstant: diameter),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        BrandLogo.drawEmblem(in: bounds, color: color, squircle: false)
    }
}

/// Minimalist Grammarly-style rounded button that fires on first click inside non-activating panels.
final class PillButton: NSView {
    enum Style {
        case primary(HighlightColor)
        case ghost
        case icon
    }

    private let title: String
    private let style: Style
    private let action: () -> Void
    private var hovered = false { didSet { needsDisplay = true } }
    private var pressed = false { didSet { needsDisplay = true } }

    init(title: String, style: Style, action: @escaping () -> Void) {
        self.title = title
        self.style = style
        self.action = action
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let size = intrinsicContentSize
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size.width),
            heightAnchor.constraint(equalToConstant: size.height),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    private var font: NSFont {
        switch style {
        case .icon: .systemFont(ofSize: 15, weight: .regular)
        case .primary: .systemFont(ofSize: 12, weight: .semibold)
        case .ghost: .systemFont(ofSize: 12, weight: .medium)
        }
    }

    override var intrinsicContentSize: NSSize {
        switch style {
        case .icon:
            return NSSize(width: 24, height: 24)
        case .primary, .ghost:
            let textSize = (title as NSString).size(withAttributes: [.font: font])
            return NSSize(width: ceil(textSize.width) + 24, height: 28)
        }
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
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false; pressed = false }
    override func mouseDown(with event: NSEvent) { pressed = true }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        if inside { action() }
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius: CGFloat = switch style {
        case .icon: 6
        case .primary, .ghost: 7
        }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        let textColor: NSColor

        switch style {
        case .primary(let accent):
            let fill = pressed ? accent.hoverColor : (hovered ? accent.hoverColor : accent.nsColor)
            fill.setFill()
            path.fill()
            textColor = .white
        case .ghost:
            if hovered || pressed {
                Palette.ghostHover.setFill()
                path.fill()
            }
            Palette.ghostBorder.setStroke()
            path.lineWidth = 1
            path.stroke()
            textColor = Palette.primaryText
        case .icon:
            if hovered || pressed {
                Palette.ghostHover.setFill()
                path.fill()
            }
            textColor = hovered ? Palette.primaryText : Palette.secondaryText
        }

        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
        let textSize = (title as NSString).size(withAttributes: attributes)
        let yAdjust: CGFloat = if case .icon = style { 1 } else { 0 }
        (title as NSString).draw(
            at: CGPoint(x: (bounds.width - textSize.width) / 2, y: (bounds.height - textSize.height) / 2 + yAdjust),
            withAttributes: attributes
        )
    }
}
