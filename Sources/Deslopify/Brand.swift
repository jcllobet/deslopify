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
    /// Draws the circular orange `D` emblem inside `rect`.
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

        let fontSize = rect.height * (squircle ? 0.52 : 0.60)
        let baseFont = NSFont.systemFont(ofSize: fontSize, weight: .bold)
        let rounded = baseFont.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: fontSize) } ?? baseFont
        let attributes: [NSAttributedString.Key: Any] = [
            .font: rounded,
            .foregroundColor: NSColor.white,
        ]
        let label = "D" as NSString
        let size = label.size(withAttributes: attributes)
        let yOffset = squircle ? rect.height * 0.08 : -rect.height * 0.01
        let textOrigin = CGPoint(
            x: rect.midX - size.width / 2 + rect.width * 0.02,
            y: rect.midY - size.height / 2 + yOffset
        )
        label.draw(at: textOrigin, withAttributes: attributes)

        if squircle {
            let wave = NSBezierPath()
            wave.lineWidth = max(1.5, rect.height * 0.036)
            wave.lineCapStyle = .round
            NSColor.white.withAlphaComponent(0.92).setStroke()
            let startX = rect.minX + rect.width * 0.26
            let endX = rect.maxX - rect.width * 0.26
            let baseY = rect.minY + rect.height * 0.21
            let amplitude = rect.height * 0.028
            let period = (endX - startX) / 2.5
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

    /// Minimal template menu bar icon: crisp circular `D` mark.
    static func menuBarImage() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { bounds in
            let circle = bounds.insetBy(dx: 1.25, dy: 1.25)
            let path = NSBezierPath(ovalIn: circle)
            path.lineWidth = 1.4
            NSColor.black.setStroke()
            path.stroke()

            let font = NSFont.systemFont(ofSize: 10.5, weight: .bold)
            let rounded = font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 10.5) } ?? font
            let attrs: [NSAttributedString.Key: Any] = [
                .font: rounded,
                .foregroundColor: NSColor.black,
            ]
            let text = "D" as NSString
            let textSize = text.size(withAttributes: attrs)
            text.draw(
                at: CGPoint(x: bounds.midX - textSize.width / 2 + 0.3, y: bounds.midY - textSize.height / 2 + 0.1),
                withAttributes: attrs
            )
            return true
        }
        image.isTemplate = true
        return image
    }

    static func drawOpenAILogo(in rect: CGRect, color: NSColor) {
        let cx = rect.midX
        let cy = rect.midY
        let r = min(rect.width, rect.height) * 0.44
        color.setStroke()
        let lineW = max(1.3, rect.width * 0.095)
        for i in 0..<6 {
            let angle = CGFloat(i) * (.pi / 3)
            let dx = cos(angle) * r * 0.50
            let dy = sin(angle) * r * 0.50
            let petal = NSBezierPath(ovalIn: CGRect(x: cx + dx - r * 0.44, y: cy + dy - r * 0.44, width: r * 0.88, height: r * 0.88))
            petal.lineWidth = lineW
            petal.stroke()
        }
    }

    static func drawClaudeLogo(in rect: CGRect, color: NSColor) {
        let cx = rect.midX
        let cy = rect.midY
        let outerR = min(rect.width, rect.height) * 0.46
        let innerR = outerR * 0.22
        let path = NSBezierPath()
        let rays = 12
        for i in 0..<rays {
            let angle = CGFloat(i) * (2 * .pi / CGFloat(rays)) + (.pi / 24)
            let len = (i % 2 == 0) ? outerR : outerR * 0.80
            path.move(to: CGPoint(x: cx + cos(angle) * innerR, y: cy + sin(angle) * innerR))
            path.line(to: CGPoint(x: cx + cos(angle) * len, y: cy + sin(angle) * len))
        }
        path.lineWidth = max(1.5, rect.width * 0.115)
        path.lineCapStyle = .round
        color.setStroke()
        path.stroke()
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

final class ProviderBadgeView: NSView {
    enum Brand { case openAI, claude }
    private let brand: Brand

    init(brand: Brand, size: CGFloat = 24) {
        self.brand = brand
        super.init(frame: CGRect(x: 0, y: 0, width: size, height: size))
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let bg = NSBezierPath(roundedRect: bounds, xRadius: bounds.width * 0.28, yRadius: bounds.height * 0.28)
        let iconRect = bounds.insetBy(dx: bounds.width * 0.18, dy: bounds.height * 0.18)
        switch brand {
        case .openAI:
            NSColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 1).setFill()
            bg.fill()
            BrandLogo.drawOpenAILogo(in: iconRect, color: .white)
        case .claude:
            NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1).setFill()
            bg.fill()
            BrandLogo.drawClaudeLogo(in: iconRect, color: .white)
        }
    }
}

/// Official-style branded sign-in button with vector OpenAI or Claude emblem.
final class ProviderSignInButton: NSView {
    enum Provider {
        case chatGPT
        case claude
    }

    private let provider: Provider
    private let action: () -> Void
    private var hovered = false { didSet { needsDisplay = true } }
    private var pressed = false { didSet { needsDisplay = true } }

    init(provider: Provider, action: @escaping () -> Void) {
        self.provider = provider
        self.action = action
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 40).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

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
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9)

        let title: String
        let bgColor: NSColor
        let fgColor: NSColor
        let borderColor: NSColor?

        switch provider {
        case .chatGPT:
            title = "Sign in with ChatGPT"
            if isDark {
                bgColor = pressed ? NSColor(white: 0.85, alpha: 1) : (hovered ? NSColor(white: 0.93, alpha: 1) : .white)
                fgColor = NSColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 1)
                borderColor = nil
            } else {
                bgColor = pressed ? NSColor(white: 0.22, alpha: 1) : (hovered ? NSColor(white: 0.15, alpha: 1) : NSColor(srgbRed: 0.07, green: 0.08, blue: 0.10, alpha: 1))
                fgColor = .white
                borderColor = nil
            }
        case .claude:
            title = "Continue with Claude"
            let base = NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)
            bgColor = pressed ? (base.blended(withFraction: 0.18, of: .black) ?? base)
                : (hovered ? (base.blended(withFraction: 0.10, of: .black) ?? base) : base)
            fgColor = .white
            borderColor = nil
        }

        bgColor.setFill()
        path.fill()
        if let borderColor {
            borderColor.setStroke()
            path.lineWidth = 1
            path.stroke()
        }

        let font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: fgColor]
        let textSize = (title as NSString).size(withAttributes: attrs)
        let iconSize: CGFloat = 18
        let gap: CGFloat = 9
        let totalW = iconSize + gap + textSize.width
        let startX = (bounds.width - totalW) / 2
        let iconRect = CGRect(x: startX, y: (bounds.height - iconSize) / 2, width: iconSize, height: iconSize)

        switch provider {
        case .chatGPT: BrandLogo.drawOpenAILogo(in: iconRect, color: fgColor)
        case .claude: BrandLogo.drawClaudeLogo(in: iconRect, color: fgColor)
        }
        (title as NSString).draw(
            at: CGPoint(x: startX + iconSize + gap, y: (bounds.height - textSize.height) / 2),
            withAttributes: attrs
        )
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
