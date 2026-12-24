import AppKit
import ApplicationServices
import DeslopCore

struct Mark {
    let phrase: String
    let range: NSRange
    let rects: [CGRect]
}

struct Reading {
    let element: AXUIElement
    let text: String
    let isEditable: Bool
    let frame: CGRect
    let marks: [Mark]
    let phraseCount: Int
    let passage: PassageScorer.Result
}

/// Follows the focused text element in the frontmost app and reports where its slop phrases are drawn.
///
/// Refreshes on Accessibility notifications and on a short timer, because scrolling posts no notification.
/// All Accessibility calls run on the main thread with a short messaging timeout, so a hung app delays
/// a refresh by at most that timeout.
final class FocusTracker {
    var onReading: (Reading?) -> Void = { _ in }
    var onWindowMoved: () -> Void = {}
    var enabled = true { didSet { refresh() } }
    var skipChromium = false { didSet { refresh() } }
    var pausedForMotion = false {
        didSet {
            if pausedForMotion {
                onReading(nil)
            } else {
                refresh()
            }
        }
    }

    private let highlighter = Highlighter.standard
    private let scorer = PassageScorer.standard
    private var observer: AXObserver?
    private var observedPid: pid_t?
    private var timer: Timer?
    private var cachedText = ""
    private var cachedRanges: [NSRange] = []
    private var cachedPassage = PassageScorer.Result.tooShort(words: 0)
    private var cachedElement: AXUIElement?
    private var geometry: TextGeometry?

    private static let textRoles: Set<String> = [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole, "AXSearchField"]
    private static let chromiumBundles: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.canary", "com.brave.Browser", "com.microsoft.edgemac",
        "company.thebrowser.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
    ]
    private static let maxTextLength = 200_000
    private static let maxMarks = 300

    func start() {
        AXUIElementSetMessagingTimeout(AXUIElement.systemWide, 0.25)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.watch(app)
        }
        if let app = NSWorkspace.shared.frontmostApplication { watch(app) }
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in self?.refresh() }
    }

    private func watch(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard pid != getpid(), pid != observedPid else { return refresh() }
        if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode) }
        observer = nil
        observedPid = pid
        let element = AXUIElementCreateApplication(pid)
        element.set("AXManualAccessibility", kCFBooleanTrue)
        if FocusTracker.chromiumBundles.contains(app.bundleIdentifier ?? "") {
            element.set("AXEnhancedUserInterface", kCFBooleanTrue)
        }
        var created: AXObserver?
        let callback: AXObserverCallback = { _, _, notification, refcon in
            let tracker = Unmanaged<FocusTracker>.fromOpaque(refcon!).takeUnretainedValue()
            let name = notification as String
            if name == kAXWindowMovedNotification || name == kAXWindowResizedNotification {
                tracker.onWindowMoved()
            }
            tracker.refresh()
        }
        guard AXObserverCreate(pid, callback, &created) == .success, let created else { return refresh() }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for name in [kAXFocusedUIElementChangedNotification, kAXValueChangedNotification, kAXSelectedTextChangedNotification,
                     kAXWindowMovedNotification, kAXWindowResizedNotification] {
            AXObserverAddNotification(created, element, name as CFString, refcon)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .defaultMode)
        observer = created
        refresh()
    }

    func invalidateCache() {
        cachedText = ""
        cachedRanges = []
        geometry = nil
        refresh()
    }

    func refresh() {
        onReading(enabled && !pausedForMotion ? read() : nil)
    }

    private func read() -> Reading? {
        if skipChromium,
           let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
           FocusTracker.chromiumBundles.contains(bundle) {
            return nil
        }
        guard let element = AXUIElement.systemWide.element(kAXFocusedUIElementAttribute),
              element.pid != getpid(),
              let role = element.string(kAXRoleAttribute),
              let editable = Optional(element.isEditable),
              FocusTracker.textRoles.contains(role) || editable,
              element.string(kAXSubroleAttribute) != kAXSecureTextFieldSubrole,
              let text = element.string(kAXValueAttribute),
              text.utf16.count <= FocusTracker.maxTextLength,
              let frame = element.frame else { return nil }
        if text != cachedText {
            cachedText = text
            let ns = text as NSString
            cachedRanges = highlighter.ranges(in: text).filter { !IgnoreList.shared.contains(ns.substring(with: $0)) }
            cachedPassage = scorer.score(text)
            geometry = nil
        }
        if cachedElement.map({ !CFEqual($0, element) }) ?? true {
            cachedElement = element
            geometry = nil
        }
        if geometry == nil, let first = cachedRanges.first {
            geometry = TextGeometry(element: element, text: text, probe: NSRange(location: first.location, length: 1))
        }
        guard let geometry else {
            return Reading(element: element, text: text, isEditable: editable, frame: frame, marks: [], phraseCount: 0, passage: cachedPassage)
        }
        let nsText = text as NSString
        let visible = element.visibleRange
        let candidates = cachedRanges.filter { range in
            visible.map { NSIntersectionRange($0, range).length > 0 } ?? true
        }.prefix(FocusTracker.maxMarks)
        let clip = frame.insetBy(dx: -2, dy: -4)
        let marks = candidates.map { range in
            Mark(phrase: nsText.substring(with: range),
                 range: range,
                 rects: lineRects(geometry, range, nsText).compactMap { rect in
                     let clipped = rect.intersection(clip)
                     return clipped.isNull || clipped.width < 1 ? nil : clipped
                 })
        }
        return Reading(element: element, text: text, isEditable: editable, frame: frame, marks: marks, phraseCount: cachedRanges.count, passage: cachedPassage)
    }

    /// Splits a phrase into one rect per visual line. A whole-range rect spans every line it touches.
    private func lineRects(_ geometry: TextGeometry, _ range: NSRange, _ text: NSString) -> [CGRect] {
        if let whole = geometry.bounds(for: range),
           let first = geometry.bounds(for: NSRange(location: range.location, length: 1)),
           whole.height <= first.height * 1.5 {
            return [whole]
        }
        var lines: [CGRect] = []
        text.enumerateSubstrings(in: range, options: .byWords) { _, wordRange, _, _ in
            guard let rect = geometry.bounds(for: wordRange) else { return }
            if let last = lines.last, abs(last.midY - rect.midY) < last.height / 2 {
                lines[lines.count - 1] = last.union(rect)
            } else {
                lines.append(rect)
            }
        }
        return lines
    }
}
