import AppKit
import ApplicationServices
import DeslopCore
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let tracker = FocusTracker()
    private var overlay: Overlay?
    private var status: NSStatusItem!
    private var latest: Reading?
    private var lastLog = ""
    private let logging = CommandLine.arguments.contains("--log")

    func applicationDidFinishLaunching(_ notification: Notification) {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.image = NSImage(systemSymbolName: "text.badge.xmark", accessibilityDescription: "Deslopify")
        let menu = NSMenu()
        menu.delegate = self
        status.menu = menu
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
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
        self.overlay = overlay
        tracker.onReading = { [weak self] reading in
            self?.latest = reading
            overlay.show(reading)
            self?.log(reading)
        }
        tracker.start()
    }

    private func log(_ reading: Reading?) {
        guard logging else { return }
        let app = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
        let line = reading.map { r in
            "\(app) phrases=\(r.phraseCount) passage=\(r.passage) marks=" + r.marks.map { "\($0.phrase)@\($0.rects.map { "\(Int($0.minX)),\(Int($0.minY)),\(Int($0.width))x\(Int($0.height))" })" }.joined(separator: " | ")
        } ?? "\(app) none"
        if line != lastLog {
            lastLog = line
            FileHandle.standardError.write((line + "\n").data(using: .utf8)!)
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
        menu.addItem(.separator())
        if let latest {
            menu.addItem(withTitle: "\(latest.phraseCount) slop phrase\(latest.phraseCount == 1 ? "" : "s") in this field", action: nil, keyEquivalent: "")
            menu.addItem(withTitle: passageText(latest.passage), action: nil, keyEquivalent: "")
        } else {
            menu.addItem(withTitle: trusted ? "Focus a text field to check it" : "Waiting for Accessibility access", action: nil, keyEquivalent: "")
        }
        menu.addItem(.separator())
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

    @objc private func toggle() { tracker.enabled.toggle() }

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
            .credits: NSAttributedString(string: "Phrase rules from Slop Sans by Context.dev.\nPassage scorer distilled from DualDet-v3-9B. Powered by EcoGPT — https://ecogpt.com\nA flag is a style cue, never proof of authorship."),
        ])
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
