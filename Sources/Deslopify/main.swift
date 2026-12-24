import AppKit
import ApplicationServices
import DeslopCore
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private static let colorKey = "highlightColor"
    private static let providerKey = "rewriteProvider"
    private static let modelKey = "rewriteModel"
    private static let readOnlyKey = "scanReadingView"
    private static let pasteGuardKey = "warnRawAIPaste"

    private let tracker = FocusTracker()
    private let scanner = WindowScanner()
    private let pasteGuard = PasteGuard()
    private let bridge = LocalBridge()
    private let onboarding = OnboardingWindow()
    private let hotkey = GlobalHotkey()
    private var overlay: Overlay?
    private var status: NSStatusItem!
    private var latest: Reading?
    private var latestScan: WindowScan?
    private var chromeExtensionActive = false
    private var lastLog = ""
    private let logging = CommandLine.arguments.contains("--log")

    private var scanReadingView: Bool {
        get {
            UserDefaults.standard.object(forKey: Self.readOnlyKey) as? Bool ?? true
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.readOnlyKey)
            scanner.enabled = tracker.enabled && newValue
        }
    }

    private var warnRawAIPaste: Bool {
        get {
            UserDefaults.standard.object(forKey: Self.pasteGuardKey) as? Bool ?? true
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.pasteGuardKey)
            pasteGuard.enabled = tracker.enabled && newValue
        }
    }

    private var highlightColor: HighlightColor {
        get {
            UserDefaults.standard.string(forKey: Self.colorKey).flatMap(HighlightColor.init(rawValue:)) ?? .orange
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.colorKey)
            overlay?.color = newValue
            pasteGuard.accentColor = newValue
        }
    }

    private var rewriteProvider: RewriteProvider {
        get {
            UserDefaults.standard.string(forKey: Self.providerKey).flatMap(RewriteProvider.init(rawValue:)) ?? .auto
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.providerKey)
            overlay?.provider = newValue
            pasteGuard.provider = newValue
            onboarding.activeProvider = newValue
        }
    }

    private var rewriteModel: ClaudeModel {
        get {
            UserDefaults.standard.string(forKey: Self.modelKey).flatMap(ClaudeModel.init(rawValue:)) ?? .sonnet
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.modelKey)
            overlay?.model = newValue
            pasteGuard.model = newValue
            onboarding.claudeModel = newValue
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.global(qos: .userInitiated).async {
            _ = Highlighter.standard
            _ = PassageScorer.standard
        }
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.image = BrandLogo.menuBarImage()
        status.button?.toolTip = "Deslopify"
        let menu = NSMenu()
        menu.delegate = self
        status.menu = menu
        onboarding.accentColor = highlightColor
        onboarding.activeProvider = rewriteProvider
        onboarding.claudeModel = rewriteModel
        onboarding.chromeExtensionConnected = { [weak self] in self?.chromeExtensionActive ?? false }
        onboarding.onProviderChanged = { [weak self] provider in
            self?.rewriteProvider = provider
        }

        let showSetup = CommandLine.arguments.contains("--setup")
            || !UserDefaults.standard.bool(forKey: "completedOnboarding")
        if showSetup {
            onboarding.show()
        }

        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: !showSetup] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options) else {
            waitForTrust()
            return
        }
        begin()
    }

    private func waitForTrust() {
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            guard AXIsProcessTrusted() else { return }
            timer.invalidate()
            self?.begin()
        }
    }

    private func begin() {
        let overlay = Overlay()
        overlay.color = highlightColor
        overlay.provider = rewriteProvider
        overlay.model = rewriteModel
        overlay.onApplied = { [weak self] in self?.tracker.refresh() }
        overlay.onIgnored = { [weak self] in
            self?.tracker.invalidateCache()
            self?.scanner.invalidateCache()
        }
        self.overlay = overlay
        tracker.onReading = { [weak self] reading in
            guard let self else { return }
            self.latest = reading
            self.scanner.excludedFrame = reading?.isEditable == true ? reading?.frame : nil
            overlay.show(reading)
            self.pasteGuard.evaluate(reading: reading)
            self.log(reading)
        }
        tracker.onWindowMoved = { [weak self] in
            self?.scanner.notifyMotion(settleDelay: 0.25)
        }
        scanner.onMotionChanged = { [weak self] moving in
            self?.tracker.pausedForMotion = moving
            overlay.setMotionHidden(moving)
        }
        scanner.isPausedForHover = { overlay.isCardVisible }
        scanner.onScan = { [weak self] scan in
            self?.latestScan = scan
            overlay.showReadOnly(scan)
            self?.logScan(scan)
        }
        scanner.enabled = tracker.enabled && scanReadingView
        pasteGuard.accentColor = highlightColor
        pasteGuard.provider = rewriteProvider
        pasteGuard.model = rewriteModel
        pasteGuard.enabled = tracker.enabled && warnRawAIPaste
        pasteGuard.onApplied = { [weak self] in self?.tracker.refresh() }
        bridge.providerPicker = { [weak self] in self?.rewriteProvider ?? .auto }
        bridge.modelProvider = { [weak self] in self?.rewriteModel ?? .sonnet }
        bridge.onIgnoredChanged = { [weak self] in
            self?.tracker.invalidateCache()
            self?.scanner.invalidateCache()
        }
        bridge.onExtensionStateChanged = { [weak self] active in
            guard let self else { return }
            self.chromeExtensionActive = active
            self.tracker.skipChromium = active
            self.scanner.skipChromium = active
        }
        hotkey.onTrigger = { [weak self] in self?.triggerSelectionRewrite() }
        hotkey.register()
        bridge.start()
        tracker.start()
        scanner.start()
        pasteGuard.start()
    }

    private func triggerSelectionRewrite() {
        let mouse = NSEvent.mouseLocation
        let defaultAnchor = CGRect(x: mouse.x, y: mouse.y, width: 1, height: 1)

        if let element = AXUIElement.systemWide.element(kAXFocusedUIElementAttribute),
           let selected = element.string(kAXSelectedTextAttribute),
           !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let selRange = unpack(element.value(kAXSelectedTextRangeAttribute), CFRange.self, .cfRange)
                .map { NSRange(location: $0.location, length: $0.length) }
            let anchor = selRange.flatMap { element.bounds(for: $0) }.map(ScreenSpace.appKit)
                ?? element.frame.map(ScreenSpace.appKit)
                ?? defaultAnchor
            overlay?.rewriteSelection(element: element, text: selected, range: selRange, anchor: anchor)
            return
        }

        // Fallback for apps that don't expose AXSelectedText: read current clipboard if substantial.
        if let clip = NSPasteboard.general.string(forType: .string),
           !clip.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            overlay?.rewriteSelection(element: nil, text: clip, range: nil, anchor: defaultAnchor)
        }
    }

    private func log(_ reading: Reading?) {
        guard logging else { return }
        let app = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
        let line = reading.map { r in
            "\(app) editable=\(r.isEditable) phrases=\(r.phraseCount) passage=\(r.passage) marks=" + r.marks.map { "\($0.phrase)@\($0.rects.map { "\(Int($0.minX)),\(Int($0.minY)),\(Int($0.width))x\(Int($0.height))" })" }.joined(separator: " | ")
        } ?? "\(app) none"
        if line != lastLog {
            lastLog = line
            FileHandle.standardError.write((line + "\n").data(using: .utf8)!)
        }
    }

    private func logScan(_ scan: WindowScan?) {
        guard logging, let scan, !scan.marks.isEmpty || !scan.passages.isEmpty else { return }
        let summary = "scan pid=\(scan.pid) marks=\(scan.marks.count) passages=\(scan.passages.count) " +
            scan.marks.prefix(6).map(\.phrase).joined(separator: " | ")
        if summary != lastLog {
            lastLog = summary
            FileHandle.standardError.write((summary + "\n").data(using: .utf8)!)
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let trusted = AXIsProcessTrusted()
        if !trusted {
            menu.addItem(withTitle: "Grant Accessibility access…", action: #selector(openAccessibility), keyEquivalent: "").target = self
        }
        let toggle = menu.addItem(withTitle: "Underline slop", action: #selector(toggle), keyEquivalent: "")
        toggle.target = self
        toggle.state = tracker.enabled ? .on : .off
        let readOnly = menu.addItem(withTitle: "Scan reading view (X, Slack, web)", action: #selector(toggleReadingView), keyEquivalent: "")
        readOnly.target = self
        readOnly.state = scanReadingView ? .on : .off
        let paste = menu.addItem(withTitle: "Warn on raw AI paste (Slack, Mail, Messages…)", action: #selector(togglePasteGuard), keyEquivalent: "")
        paste.target = self
        paste.state = warnRawAIPaste ? .on : .off
        menu.addItem(.separator())

        if let latest {
            menu.addItem(withTitle: "\(latest.phraseCount) slop phrase\(latest.phraseCount == 1 ? "" : "s") in focused field", action: nil, keyEquivalent: "")
            menu.addItem(withTitle: passageText(latest.passage), action: nil, keyEquivalent: "")
        } else {
            menu.addItem(withTitle: trusted ? "Focus a text field to edit & rewrite" : "Waiting for Accessibility access", action: nil, keyEquivalent: "")
        }
        if scanReadingView, let scan = latestScan, !scan.marks.isEmpty || !scan.passages.isEmpty {
            let parts = [
                scan.marks.isEmpty ? nil : "\(scan.marks.count) phrase\(scan.marks.count == 1 ? "" : "s")",
                scan.passages.isEmpty ? nil : "\(scan.passages.count) AI-style passage\(scan.passages.count == 1 ? "" : "s")",
            ].compactMap { $0 }.joined(separator: ", ")
            menu.addItem(withTitle: "Reading view: \(parts)", action: nil, keyEquivalent: "")
        }
        if chromeExtensionActive {
            menu.addItem(withTitle: "Chrome: handled by extension", action: nil, keyEquivalent: "")
        }
        menu.addItem(.separator())

        let colorItem = menu.addItem(withTitle: "Highlight color", action: nil, keyEquivalent: "")
        let colorMenu = NSMenu()
        for option in HighlightColor.allCases {
            let item = colorMenu.addItem(withTitle: option.label, action: #selector(selectColor(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = option.rawValue
            item.state = option == highlightColor ? .on : .off
        }
        colorItem.submenu = colorMenu

        let providerItem = menu.addItem(withTitle: "Rewrite account", action: nil, keyEquivalent: "")
        let providerMenu = NSMenu()
        for option in RewriteProvider.allCases {
            let item = providerMenu.addItem(withTitle: option.label, action: #selector(selectProvider(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = option.rawValue
            item.state = option == rewriteProvider ? .on : .off
        }
        providerMenu.addItem(.separator())
        providerMenu.addItem(withTitle: "Setup & Accounts…", action: #selector(openSetup), keyEquivalent: "").target = self
        providerItem.submenu = providerMenu

        let modelItem = menu.addItem(withTitle: "Claude model", action: nil, keyEquivalent: "")
        let modelMenu = NSMenu()
        for option in ClaudeModel.allCases {
            let item = modelMenu.addItem(withTitle: option.label, action: #selector(selectModel(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = option.rawValue
            item.state = option == rewriteModel ? .on : .off
        }
        modelItem.submenu = modelMenu

        let muted = pasteGuard.mutedEntries
        if !muted.isEmpty {
            let mutedItem = menu.addItem(withTitle: "Muted paste targets", action: nil, keyEquivalent: "")
            let mutedMenu = NSMenu()
            for entry in muted {
                let item = mutedMenu.addItem(withTitle: "Unmute \(entry.label)", action: #selector(unmutePasteTarget(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = entry.key
            }
            mutedMenu.addItem(.separator())
            mutedMenu.addItem(withTitle: "Reset all muted targets", action: #selector(resetPasteMutes), keyEquivalent: "").target = self
            mutedItem.submenu = mutedMenu
        }

        let ignored = IgnoreList.shared.phrases
        if !ignored.isEmpty {
            let igItem = menu.addItem(withTitle: "Ignored phrases (\(ignored.count))", action: nil, keyEquivalent: "")
            let igMenu = NSMenu()
            for phrase in ignored.prefix(20) {
                let item = igMenu.addItem(withTitle: "Remove “\(phrase)”", action: #selector(unignorePhrase(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = phrase
            }
            igMenu.addItem(.separator())
            igMenu.addItem(withTitle: "Clear all ignored phrases", action: #selector(clearIgnoredPhrases), keyEquivalent: "").target = self
            igItem.submenu = igMenu
        }

        let hotkeyItem = menu.addItem(withTitle: "De-slopify selection (⌘⇧D)", action: #selector(triggerHotkeyFromMenu), keyEquivalent: "")
        hotkeyItem.target = self

        menu.addItem(.separator())
        menu.addItem(withTitle: "Setup & Accounts…", action: #selector(openSetup), keyEquivalent: "").target = self
        let login = menu.addItem(withTitle: "Open at login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(withTitle: "About Deslopify", action: #selector(about), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    private func passageText(_ result: PassageScorer.Result) -> String {
        switch result {
        case .tooShort(let words): "Passage check needs 45+ words (\(words) now)"
        case .unavailable: "Passage check unavailable"
        case .scored(_, true): "Passage: strong AI-style signal"
        case .scored(_, false): "Passage: no strong AI-style signal"
        }
    }

    @objc private func toggle() {
        tracker.enabled.toggle()
        scanner.enabled = tracker.enabled && scanReadingView
        pasteGuard.enabled = tracker.enabled && warnRawAIPaste
    }

    @objc private func toggleReadingView() {
        scanReadingView.toggle()
    }

    @objc private func togglePasteGuard() {
        warnRawAIPaste.toggle()
    }

    @objc private func unmutePasteTarget(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        pasteGuard.unmute(key: key)
    }

    @objc private func resetPasteMutes() {
        pasteGuard.resetAllMutes()
    }

    @objc private func unignorePhrase(_ sender: NSMenuItem) {
        guard let phrase = sender.representedObject as? String else { return }
        IgnoreList.shared.remove(phrase)
        tracker.invalidateCache()
        scanner.invalidateCache()
    }

    @objc private func clearIgnoredPhrases() {
        IgnoreList.shared.clearAll()
        tracker.invalidateCache()
        scanner.invalidateCache()
    }

    @objc private func triggerHotkeyFromMenu() {
        triggerSelectionRewrite()
    }

    @objc private func selectColor(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let color = HighlightColor(rawValue: raw) else { return }
        highlightColor = color
    }

    @objc private func selectProvider(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let provider = RewriteProvider(rawValue: raw) else { return }
        rewriteProvider = provider
    }

    @objc private func openSetup() {
        onboarding.accentColor = highlightColor
        onboarding.activeProvider = rewriteProvider
        onboarding.claudeModel = rewriteModel
        onboarding.show()
    }

    @objc private func selectModel(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let model = ClaudeModel(rawValue: raw) else { return }
        rewriteModel = model
    }

    @objc private func openAccessibility() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "Could not change Open at login: \(error.localizedDescription). Add Deslopify in System Settings › General › Login Items."
            alert.runModal()
        }
    }

    @objc private func about() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: NSAttributedString(string: "Phrase rules from Slop Sans by Context.dev.\nPassage scorer distilled from DualDet-v3-9B. Powered by EcoGPT — https://ecogpt.com\nRewrite guidance from Humanizer by Siqi Chen (MIT) via your local Claude Code CLI.\nA flag is a style cue, never proof of authorship."),
        ])
    }
}

if let iconIndex = CommandLine.arguments.firstIndex(of: "--write-iconset"),
   iconIndex + 1 < CommandLine.arguments.count {
    let dir = URL(fileURLWithPath: CommandLine.arguments[iconIndex + 1])
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    for (name, px) in [
        ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
        ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
        ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
        ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
        ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
    ] {
        try! BrandLogo.writeIconPNG(size: px, to: dir.appendingPathComponent(name))
    }
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
