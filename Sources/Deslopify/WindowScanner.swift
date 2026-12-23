import AppKit
import ApplicationServices
import DeslopCore

struct ReadOnlyMark {
    let phrase: String
    let category: SlopCategory
    let certainty: Certainty
    let rects: [CGRect]
}

struct PassageFlag {
    let frame: CGRect
    let certainty: Certainty
    let displayText: String
    let searchQuery: String
}

struct WindowScan {
    let pid: pid_t
    let windowFrame: CGRect
    let marks: [ReadOnlyMark]
    let passages: [PassageFlag]
}

/// Scans visible read-only text in the frontmost window (Chrome, Slack, native apps) on a background queue.
///
/// Immediately hides highlights whenever the screen is in motion (scrolling, dragging, resizing, switching apps)
/// and only shows fresh highlights after motion settles and a clean scan finishes.
final class WindowScanner {
    var onScan: (WindowScan?) -> Void = { _ in }
    var onMotionChanged: (Bool) -> Void = { _ in }
    var isPausedForHover: () -> Bool = { false }
    var enabled = true {
        didSet {
            if !enabled {
                generation &+= 1
                settleTimer?.invalidate()
                settleTimer = nil
                isInMotion = false
                DispatchQueue.main.async { self.onScan(nil) }
            } else {
                scheduleScan(delay: 0.08)
            }
        }
    }
    var excludedFrame: CGRect?

    private let queue = DispatchQueue(label: "com.jcllobet.deslopify.windowscan", qos: .utility)
    private let highlighter = Highlighter.standard
    private let scorer = PassageScorer.standard
    private var idleTimer: Timer?
    private var settleTimer: Timer?
    private var globalScrollMonitor: Any?
    private var localScrollMonitor: Any?
    private var keyMonitor: Any?
    private var activePid: pid_t = 0
    private var activeBundle: String?
    private var generation: UInt64 = 0
    private var inFlight = false
    private var isInMotion = false
    private var matchCache: [String: [SlopMatch]] = [:]
    private var scoreCache: [String: PassageScorer.Result] = [:]

    private static let chromiumBundles: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.canary", "com.brave.Browser", "com.microsoft.edgemac",
        "company.thebrowser.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
    ]
    private static let skippedRoles: Set<String> = [
        kAXMenuBarRole, kAXMenuRole, kAXToolbarRole, kAXTabGroupRole, kAXScrollBarRole,
        kAXImageRole, kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXPopUpButtonRole,
        kAXSliderRole, kAXIncrementorRole, kAXColorWellRole, kAXProgressIndicatorRole,
        kAXBusyIndicatorRole, kAXSheetRole, kAXDrawerRole, "AXMenuButton", "AXRelevanceIndicator",
    ]
    private static let scrollKeyCodes: Set<UInt16> = [115, 116, 119, 121, 125, 126]
    private static let maxNodes = 4000
    private static let maxDuration: TimeInterval = 0.40
    private static let maxMarks = 80
    private static let maxCacheEntries = 400

    func start() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.activate(app)
        }
        globalScrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.scrollWheel]) { [weak self] event in
            self?.handleScroll(event)
        }
        localScrollMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { [weak self] event in
            self?.handleScroll(event)
            return event
        }
        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, self.excludedFrame == nil, Self.scrollKeyCodes.contains(event.keyCode) else { return }
            self.notifyMotion(settleDelay: 0.28)
        }
        if let app = NSWorkspace.shared.frontmostApplication { activate(app) }
        idleTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            guard let self, !self.isInMotion, !self.isPausedForHover() else { return }
            self.triggerScan()
        }
    }

    /// Immediately clears stale highlights and waits `settleDelay` after the last motion event before re-scanning.
    func notifyMotion(settleDelay: TimeInterval = 0.28) {
        let wasMoving = isInMotion
        isInMotion = true
        generation &+= 1
        onScan(nil)
        if !wasMoving { onMotionChanged(true) }
        scheduleScan(delay: settleDelay)
    }

    private func handleScroll(_ event: NSEvent) {
        guard enabled || excludedFrame != nil else { return }
        let momentum = event.momentumPhase
        let phase = event.phase
        if momentum == .ended || momentum == .cancelled {
            notifyMotion(settleDelay: 0.10)
        } else if phase == .ended || phase == .cancelled {
            notifyMotion(settleDelay: 0.22)
        } else {
            notifyMotion(settleDelay: 0.30)
        }
    }

    private func activate(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard pid != getpid() else { return }
        if pid != activePid {
            activePid = pid
            activeBundle = app.bundleIdentifier
            notifyMotion(settleDelay: 0.12)
        } else {
            scheduleScan(delay: 0.10)
        }
    }

    private func scheduleScan(delay: TimeInterval) {
        settleTimer?.invalidate()
        settleTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.settleTimer = nil
            let wasMoving = self.isInMotion
            self.isInMotion = false
            if wasMoving { self.onMotionChanged(false) }
            self.triggerScan()
        }
    }

    func triggerScan() {
        guard enabled, activePid != 0, !inFlight, !isInMotion else { return }
        inFlight = true
        let pid = activePid
        let bundle = activeBundle
        let gen = generation
        let excluded = excludedFrame

        queue.async { [weak self] in
            guard let self else { return }
            let result = self.performScan(pid: pid, bundleId: bundle, excludedFrame: excluded)
            DispatchQueue.main.async {
                self.inFlight = false
                guard self.enabled, !self.isInMotion, self.generation == gen else { return }
                self.onScan(result)
            }
        }
    }

    private struct Leaf {
        let element: AXUIElement
        let text: String
        let frame: CGRect
    }

    private struct Segment {
        let element: AXUIElement
        let start: Int
        let length: Int
    }

    private struct ProseBlock {
        var text = ""
        var segments: [Segment] = []
        var frame: CGRect = .null
    }

    private func performScan(pid: pid_t, bundleId: String?, excludedFrame: CGRect?) -> WindowScan? {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.2)
        axApp.set("AXManualAccessibility", kCFBooleanTrue)
        if let bundleId, Self.chromiumBundles.contains(bundleId) {
            axApp.set("AXEnhancedUserInterface", kCFBooleanTrue)
        }

        guard let window = axApp.element(kAXFocusedWindowAttribute)
                ?? (axApp.value(kAXWindowsAttribute) as? [AXUIElement])?.first,
              let windowFrame = window.frame,
              windowFrame.width > 100, windowFrame.height > 100 else {
            return nil
        }

        let contentFrame = CGRect(
            x: windowFrame.minX,
            y: windowFrame.minY + 32,
            width: windowFrame.width,
            height: max(0, windowFrame.height - 32)
        )
        let deadline = Date().addingTimeInterval(Self.maxDuration)
        var visited = 0
        var leaves: [Leaf] = []

        func walk(_ element: AXUIElement) {
            visited += 1
            if visited > Self.maxNodes || Date() > deadline { return }
            guard let role = element.string(kAXRoleAttribute) else { return }
            if Self.skippedRoles.contains(role) { return }

            if role == kAXStaticTextRole {
                guard let value = element.string(kAXValueAttribute),
                      !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let frame = element.frame,
                      frame.width >= 2, frame.height >= 6,
                      frame.intersects(contentFrame) else { return }
                if let excludedFrame, excludedFrame.insetBy(dx: -4, dy: -4).contains(CGPoint(x: frame.midX, y: frame.midY)) {
                    return
                }
                leaves.append(Leaf(element: element, text: value, frame: frame))
                return
            }

            if (role == kAXTextAreaRole || role == kAXTextFieldRole), element.isEditable {
                return
            }

            if let frame = element.frame, frame.width > 0, frame.height > 0, !frame.intersects(contentFrame) {
                return
            }

            for child in element.value(kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                walk(child)
                if visited > Self.maxNodes || Date() > deadline { return }
            }
        }

        walk(window)
        guard !leaves.isEmpty else {
            return WindowScan(pid: pid, windowFrame: windowFrame, marks: [], passages: [])
        }

        let blocks = groupBlocks(leaves)
        var marks: [ReadOnlyMark] = []
        var passages: [PassageFlag] = []
        var seenRectKeys = Set<String>()

        for block in blocks {
            if Date() > deadline { break }
            let matches = cachedMatches(for: block.text)
            let passageResult = cachedPassageScore(for: block.text)
            let passageScore: Int?
            if case .scored(let s, true) = passageResult { passageScore = s } else { passageScore = nil }
            let ns = block.text as NSString
            var firstPhrase: String?

            if !matches.isEmpty {
                for match in matches {
                    if marks.count >= Self.maxMarks || Date() > deadline { break }
                    let rects = measureRects(range: match.range, text: ns, segments: block.segments, clip: contentFrame)
                    let unique = rects.filter { rect in
                        let key = "\(Int(rect.minX / 2)),\(Int(rect.minY / 2)),\(Int(rect.width / 4))"
                        return seenRectKeys.insert(key).inserted
                    }
                    if !unique.isEmpty {
                        let phrase = ns.substring(with: match.range)
                        if firstPhrase == nil { firstPhrase = phrase }
                        let certainty = phraseCertainty(
                            category: match.category,
                            blockClichéCount: matches.count,
                            passageFlagged: passageScore != nil
                        )
                        marks.append(ReadOnlyMark(phrase: phrase, category: match.category, certainty: certainty, rects: unique))
                    }
                }
            }
            if let score = passageScore, block.frame.width >= 180, block.frame.height >= 36 {
                let clipped = block.frame.intersection(contentFrame)
                if !clipped.isNull, clipped.height >= 30 {
                    let excerpt = openingExcerpt(of: block.text, maxWords: 7)
                    let query = firstPhrase ?? excerpt
                    let display = firstPhrase ?? "\(excerpt)…"
                    passages.append(PassageFlag(
                        frame: clipped,
                        certainty: passageCertainty(score: score),
                        displayText: display,
                        searchQuery: query
                    ))
                }
            }
        }

        return WindowScan(pid: pid, windowFrame: windowFrame, marks: marks, passages: passages)
    }

    /// Groups consecutive static-text leaves that visually belong to the same paragraph or post.
    private func groupBlocks(_ leaves: [Leaf]) -> [ProseBlock] {
        var blocks: [ProseBlock] = []
        var current: ProseBlock?
        var lastLeaf: Leaf?

        func flush() {
            if let block = current, !block.text.isEmpty { blocks.append(block) }
            current = nil
            lastLeaf = nil
        }

        for leaf in leaves {
            if let prev = lastLeaf, let active = current {
                let verticalGap = leaf.frame.minY - prev.frame.maxY
                let sameLine = abs(leaf.frame.midY - prev.frame.midY) < max(leaf.frame.height, prev.frame.height) * 0.75
                let nextLine = verticalGap >= -6 && verticalGap <= max(prev.frame.height * 1.4, 24)
                let horizontalNear = leaf.frame.maxX >= active.frame.minX - 60 && leaf.frame.minX <= active.frame.maxX + 60
                let inlineContinuation = sameLine && leaf.frame.minX >= prev.frame.minX - 10 && (leaf.frame.minX - prev.frame.maxX) <= 60

                if !(inlineContinuation || (nextLine && horizontalNear)) {
                    flush()
                }
            }

            if current == nil {
                var block = ProseBlock()
                block.text = leaf.text
                block.segments = [Segment(element: leaf.element, start: 0, length: (leaf.text as NSString).length)]
                block.frame = leaf.frame
                current = block
            } else {
                var block = current!
                let needsSpace = needsSeparator(previous: block.text, next: leaf.text)
                if needsSpace { block.text += " " }
                let start = (block.text as NSString).length
                block.text += leaf.text
                block.segments.append(Segment(element: leaf.element, start: start, length: (leaf.text as NSString).length))
                block.frame = block.frame.union(leaf.frame)
                current = block
            }
            lastLeaf = leaf
        }
        flush()
        return blocks
    }

    private func needsSeparator(previous: String, next: String) -> Bool {
        guard let last = previous.last, let first = next.first else { return false }
        if last.isWhitespace || first.isWhitespace { return false }
        if ",.;:!?)]}’'".contains(first) { return false }
        if "([{\"'".contains(last) { return false }
        return true
    }

    private func measureRects(range: NSRange, text: NSString, segments: [Segment], clip: CGRect) -> [CGRect] {
        var rects: [CGRect] = []
        for segment in segments {
            let segRange = NSRange(location: segment.start, length: segment.length)
            let overlap = NSIntersectionRange(range, segRange)
            guard overlap.length > 0 else { continue }
            let local = NSRange(location: overlap.location - segment.start, length: overlap.length)
            if let whole = segment.element.bounds(for: local),
               let first = segment.element.bounds(for: NSRange(location: local.location, length: 1)),
               whole.height <= first.height * 1.5 {
                appendClipped(whole, clip: clip, to: &rects)
                continue
            }
            let localText = text.substring(with: segRange) as NSString
            var lines: [CGRect] = []
            localText.enumerateSubstrings(in: local, options: .byWords) { _, wordRange, _, _ in
                guard let rect = segment.element.bounds(for: wordRange) else { return }
                if let last = lines.last, abs(last.midY - rect.midY) < last.height / 2 {
                    lines[lines.count - 1] = last.union(rect)
                } else {
                    lines.append(rect)
                }
            }
            for line in lines { appendClipped(line, clip: clip, to: &rects) }
        }
        return mergeSameLine(rects)
    }

    private func appendClipped(_ rect: CGRect, clip: CGRect, to rects: inout [CGRect]) {
        let clipped = rect.intersection(clip)
        if !clipped.isNull, clipped.width >= 2, clipped.height >= 4 {
            rects.append(clipped)
        }
    }

    private func mergeSameLine(_ rects: [CGRect]) -> [CGRect] {
        var merged: [CGRect] = []
        for rect in rects {
            if let last = merged.last,
               abs(last.midY - rect.midY) < last.height * 0.5,
               rect.minX - last.maxX <= 10, rect.minX >= last.minX {
                merged[merged.count - 1] = last.union(rect)
            } else {
                merged.append(rect)
            }
        }
        return merged
    }

    private func phraseCertainty(category: SlopCategory, blockClichéCount: Int, passageFlagged: Bool) -> Certainty {
        let boosted = passageFlagged || blockClichéCount >= 3
        switch category {
        case .contrast, .signatureCue:
            return .veryHigh
        case .cliché:
            return boosted ? .veryHigh : .high
        case .learnedPair:
            return boosted ? .high : .moderate
        }
    }

    private func passageCertainty(score: Int) -> Certainty {
        if score >= 3000 { return .veryHigh }
        if score >= 2000 { return .high }
        return .moderate
    }

    private func openingExcerpt(of text: String, maxWords: Int) -> String {
        text.split(whereSeparator: \.isWhitespace).prefix(maxWords).joined(separator: " ")
    }

    private func cachedMatches(for text: String) -> [SlopMatch] {
        if let hit = matchCache[text] { return hit }
        if matchCache.count >= Self.maxCacheEntries { matchCache.removeAll(keepingCapacity: true) }
        let matches = highlighter.matches(in: text)
        matchCache[text] = matches
        return matches
    }

    private func cachedPassageScore(for text: String) -> PassageScorer.Result {
        if let hit = scoreCache[text] { return hit }
        if scoreCache.count >= Self.maxCacheEntries { scoreCache.removeAll(keepingCapacity: true) }
        let result = scorer.score(text)
        scoreCache[text] = result
        return result
    }
}
