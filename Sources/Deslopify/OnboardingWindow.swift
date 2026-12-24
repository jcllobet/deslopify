import AppKit
import ApplicationServices
import DeslopCore

/// Clean first-run setup and account connection window for non-technical users.
///
/// Supports:
/// - Live Accessibility permission status check.
/// - Official OpenAI "Sign in with ChatGPT" native PKCE OAuth (no CLI, no API key).
/// - One-click Claude Code setup (installs official binary if needed + browser sign-in).
final class OnboardingWindow: NSObject, NSWindowDelegate {
    var accentColor: HighlightColor = .orange
    var activeProvider: RewriteProvider = .auto
    var claudeModel: ClaudeModel = .sonnet
    var chromeExtensionConnected: () -> Bool = { false }
    var onProviderChanged: (RewriteProvider) -> Void = { _ in }
    var onFinished: () -> Void = {}

    private var window: NSWindow?
    private let root = NSView()
    private var axTimer: Timer?
    private var claudeState = ClaudeStatus(installed: false, loggedIn: false, path: nil)
    private var sandboxText = "Hi Sarah, I hope this email finds you well. In today's fast-paced world, it's not just a feature, it's a game-changer for our team. Let that sink in."
    private var sandboxView: NSTextView?
    private var busyMessage: String?
    private var statusMessage: String?
    private var statusIsError = false

    private static let defaultSandbox = "Hi Sarah, I hope this email finds you well. In today's fast-paced world, it's not just a feature, it's a game-changer for our team. Let that sink in."

    func show() {
        if window == nil {
            let win = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 520, height: 560),
                styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            win.title = "Deslopify Setup"
            win.titlebarAppearsTransparent = true
            win.titleVisibility = .hidden
            win.isMovableByWindowBackground = true
            win.delegate = self
            win.contentView = root
            win.center()
            self.window = win
        }

        refreshClaudeStatusAsync()
        render()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)

        axTimer?.invalidate()
        axTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self, self.window?.isVisible == true else { return }
            let curAX = AXIsProcessTrusted()
            let curChrome = self.chromeExtensionConnected()
            if curAX != self.lastRenderedAX || curChrome != self.lastRenderedChrome {
                self.render()
            }
        }
    }

    private var lastRenderedAX = false
    private var lastRenderedChrome = false

    func windowWillClose(_ notification: Notification) {
        axTimer?.invalidate()
        axTimer = nil
        OpenAIOAuth.shared.cancelPendingSignIn()
    }

    private func refreshClaudeStatusAsync() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let status = Humanizer.claudeStatus()
            DispatchQueue.main.async {
                guard let self else { return }
                self.claudeState = status
                if self.window?.isVisible == true { self.render() }
            }
        }
    }

    private func render() {
        if let current = sandboxView?.string, !current.isEmpty { sandboxText = current }
        root.subviews.forEach { $0.removeFromSuperview() }
        lastRenderedAX = AXIsProcessTrusted()
        lastRenderedChrome = chromeExtensionConnected()

        let bg = NSView()
        bg.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(bg)
        NSLayoutConstraint.activate([
            bg.topAnchor.constraint(equalTo: root.topAnchor),
            bg.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            bg.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bg.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        ])

        let stack = verticalStack(spacing: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        bg.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: bg.topAnchor, constant: 34),
            stack.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 26),
            stack.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -26),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bg.bottomAnchor, constant: -22),
        ])

        // Header
        let header = horizontalStack(spacing: 12)
        let mark = BrandMarkView(diameter: 38)
        mark.color = accentColor.nsColor
        header.addArrangedSubview(mark)

        let titleStack = verticalStack(spacing: 2)
        titleStack.addArrangedSubview(label("Welcome to Deslopify", size: 20, weight: .bold, color: Palette.primaryText))
        titleStack.addArrangedSubview(label("Detection runs 100% locally. Connect your account for rewrites.", size: 12.5, weight: .regular, color: Palette.secondaryText))
        header.addArrangedSubview(titleStack)
        stack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Step 1: Accessibility
        let axTrusted = AXIsProcessTrusted()
        let axCard = sectionCard(
            title: "1. Accessibility access",
            badge: axTrusted ? "Granted" : "Required",
            badgeColor: axTrusted ? Palette.cleanGreen : accentColor.nsColor,
            subtitle: axTrusted
                ? "Deslopify can underline slop in Slack, Messages, Notes, and other Mac apps."
                : "Needed so Deslopify can highlight text in Slack, Messages, and native Mac apps.",
            buttons: axTrusted ? [] : [
                PillButton(title: "Open Accessibility Settings", style: .primary(accentColor)) {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                }
            ]
        )
        stack.addArrangedSubview(axCard)
        axCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Step 2: Sign in with ChatGPT (Direct OAuth)
        let openAIAccount = OpenAIOAuth.shared.account
        let openAIActive = activeProvider == .openAI || (activeProvider == .auto && openAIAccount != nil)
        let openAISub: String
        if let acc = openAIAccount {
            let who = acc.email ?? "ChatGPT account"
            let modelNote = acc.selectedModel.map { " · \($0)" } ?? ""
            openAISub = "Signed in as \(who)\(modelNote). Draws directly from your ChatGPT plan."
        } else {
            openAISub = "Direct browser sign-in — no CLI or API key needed. Draws from your ChatGPT Go, Plus, Pro, or Business plan."
        }
        var openAIButtons: [NSView] = []
        if openAIAccount != nil {
            if !openAIActive {
                openAIButtons.append(PillButton(title: "Use ChatGPT", style: .primary(accentColor)) { [weak self] in
                    self?.selectProvider(.openAI)
                })
            }
            openAIButtons.append(PillButton(title: "Sign out", style: .ghost) { [weak self] in
                OpenAIOAuth.shared.signOut()
                self?.statusMessage = "Signed out of ChatGPT."
                self?.statusIsError = false
                self?.render()
            })
        } else {
            openAIButtons.append(PillButton(title: "Sign in with ChatGPT", style: .primary(accentColor)) { [weak self] in
                self?.startOpenAISignIn()
            })
        }
        let openAICard = sectionCard(
            title: "2a. Sign in with ChatGPT (Direct OAuth)",
            badge: openAIAccount != nil ? (openAIActive ? "Active" : "Connected") : "Recommended",
            badgeColor: openAIAccount != nil ? Palette.cleanGreen : accentColor.nsColor,
            subtitle: openAISub,
            buttons: openAIButtons
        )
        stack.addArrangedSubview(openAICard)
        openAICard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Step 2b: Claude Code
        let claudeActive = activeProvider == .claudeCode || (activeProvider == .auto && openAIAccount == nil && claudeState.loggedIn)
        let claudeSub: String
        if claudeState.loggedIn {
            claudeSub = "Claude Code is connected and uses your Claude Pro/Max subscription."
        } else if claudeState.installed {
            claudeSub = "Claude Code is installed. Click below to sign in via your browser."
        } else {
            claudeSub = "Installs the official Claude helper and opens browser sign-in to use your Claude Pro/Max plan."
        }
        var claudeButtons: [NSView] = []
        if claudeState.loggedIn {
            if !claudeActive {
                claudeButtons.append(PillButton(title: "Use Claude", style: .primary(accentColor)) { [weak self] in
                    self?.selectProvider(.claudeCode)
                })
            }
        } else {
            claudeButtons.append(PillButton(title: "Connect Claude", style: openAIAccount == nil ? .primary(accentColor) : .ghost) { [weak self] in
                self?.startClaudeConnect()
            })
        }
        let claudeCard = sectionCard(
            title: "2b. Connect Claude (Claude Code)",
            badge: claudeState.loggedIn ? (claudeActive ? "Active" : "Connected") : "Optional",
            badgeColor: claudeState.loggedIn ? Palette.cleanGreen : Palette.secondaryText,
            subtitle: claudeSub,
            buttons: claudeButtons
        )
        stack.addArrangedSubview(claudeCard)
        claudeCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Step 3: Chrome Extension
        let chromeConnected = lastRenderedChrome
        let chromeCard = sectionCard(
            title: "3. Chrome extension (120fps reading)",
            badge: chromeConnected ? "Connected" : "Optional",
            badgeColor: chromeConnected ? Palette.cleanGreen : Palette.secondaryText,
            subtitle: chromeConnected
                ? "Connected — Chrome uses native 120fps highlights and auto-pauses the Mac overlay in Chrome."
                : "Load chrome-extension/ unpacked in chrome://extensions for lag-free scrolling on X, LinkedIn, and Gmail.",
            buttons: chromeConnected ? [] : [
                PillButton(title: "Reveal extension folder", style: .ghost) { [weak self] in
                    self?.revealChromeExtension()
                },
                PillButton(title: "Open Chrome", style: .ghost) {
                    if let url = URL(string: "chrome://extensions") {
                        NSWorkspace.shared.open(url)
                    }
                },
            ]
        )
        stack.addArrangedSubview(chromeCard)
        chromeCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Step 4: Try-It Sandbox
        let sandboxCard = buildSandboxCard(canRewrite: openAIAccount != nil || claudeState.loggedIn)
        stack.addArrangedSubview(sandboxCard)
        sandboxCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Busy / status feedback line
        if let busy = busyMessage {
            let row = horizontalStack(spacing: 8)
            let spin = NSProgressIndicator()
            spin.style = .spinning
            spin.controlSize = .small
            spin.startAnimation(nil)
            row.addArrangedSubview(spin)
            row.addArrangedSubview(label(busy, size: 12, weight: .medium, color: Palette.secondaryText))
            stack.addArrangedSubview(row)
        } else if let status = statusMessage {
            stack.addArrangedSubview(label(status, size: 12, weight: .medium, color: statusIsError ? .systemRed : Palette.cleanGreen))
        }

        // Footer row
        let footer = horizontalStack(spacing: 10)
        footer.addArrangedSubview(label("Shortcut: ⌘⇧D de-slopifies selected text in any app", size: 11.5, weight: .regular, color: Palette.secondaryText))
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        footer.addArrangedSubview(spacer)
        footer.addArrangedSubview(PillButton(title: "Done", style: .primary(accentColor)) { [weak self] in
            self?.finish()
        })
        stack.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        bg.layoutSubtreeIfNeeded()
        let desiredHeight = min(820, max(640, stack.fittingSize.height + 56))
        if let win = window, abs(win.frame.height - desiredHeight) > 8 {
            var f = win.frame
            f.origin.y -= (desiredHeight - f.height)
            f.size.height = desiredHeight
            win.setFrame(f, display: true, animate: true)
        }
    }

    private func buildSandboxCard(canRewrite: Bool) -> NSView {
        let slopCount = Highlighter.standard.ranges(in: sandboxText).count
        let badge = slopCount == 0 ? "Clean" : "\(slopCount) slop cue\(slopCount == 1 ? "" : "s")"
        let badgeColor = slopCount == 0 ? Palette.cleanGreen : accentColor.nsColor

        let box = CardSurfaceView()
        box.translatesAutoresizingMaskIntoConstraints = false
        let inner = verticalStack(spacing: 8)
        inner.translatesAutoresizingMaskIntoConstraints = false

        let row = horizontalStack(spacing: 8)
        row.addArrangedSubview(label("4. Try De-slopify right here", size: 13.5, weight: .semibold, color: Palette.primaryText))
        row.addArrangedSubview(StatusTagView(text: badge, tint: badgeColor))
        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(sp)
        inner.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true

        let container = SuggestionBoxView(barColor: badgeColor)
        container.heightAnchor.constraint(equalToConstant: 72).isActive = true
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 3),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: container.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        let tv = NSTextView(frame: CGRect(x: 0, y: 0, width: 420, height: 72))
        tv.isEditable = true
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.font = .systemFont(ofSize: 12.5)
        tv.textColor = Palette.primaryText
        tv.textContainerInset = NSSize(width: 8, height: 8)
        tv.string = sandboxText
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        scroll.documentView = tv
        sandboxView = tv

        inner.addArrangedSubview(container)
        container.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true

        let btns = horizontalStack(spacing: 8)
        if canRewrite {
            btns.addArrangedSubview(PillButton(title: "De-slopify now", style: .primary(accentColor)) { [weak self] in
                self?.runSandboxRewrite()
            })
        } else {
            btns.addArrangedSubview(label("Connect ChatGPT or Claude above to test live rewrites.", size: 11.5, weight: .regular, color: Palette.secondaryText))
        }
        if sandboxText != Self.defaultSandbox {
            btns.addArrangedSubview(PillButton(title: "Reset sample", style: .ghost) { [weak self] in
                self?.sandboxText = Self.defaultSandbox
                self?.sandboxView?.string = Self.defaultSandbox
                self?.statusMessage = nil
                self?.render()
            })
        }
        inner.addArrangedSubview(btns)

        box.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: box.topAnchor, constant: 13),
            inner.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -13),
            inner.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 15),
            inner.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -15),
        ])
        return box
    }

    private func revealChromeExtension() {
        let fm = FileManager.default
        let candidates = [
            Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("chrome-extension"),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Code/deslopify/chrome-extension"),
        ]
        if let found = candidates.first(where: { fm.fileExists(atPath: $0.path) }) {
            NSWorkspace.shared.activateFileViewerSelecting([found])
        } else {
            statusMessage = "Locate the chrome-extension folder from your Deslopify download."
            statusIsError = false
            render()
        }
    }

    private func runSandboxRewrite() {
        let current = (sandboxView?.string ?? sandboxText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !current.isEmpty else { return }
        sandboxText = current
        busyMessage = "De-slopifying with Humanizer…"
        statusMessage = nil
        render()
        let ns = current as NSString
        let phrases = Highlighter.standard.ranges(in: current).map { ns.substring(with: $0) }
        Humanizer.standard.rewrite(
            text: current,
            scope: .paragraph,
            flaggedPhrases: phrases,
            provider: activeProvider,
            model: claudeModel,
            deliverOn: .main
        ) { [weak self] result in
            guard let self else { return }
            self.busyMessage = nil
            switch result {
            case .success(let suggestion):
                self.sandboxText = suggestion.text
                self.sandboxView?.string = suggestion.text
                self.statusMessage = suggestion.reason.map { "✓ \($0)" } ?? "✓ Rewritten cleanly."
                self.statusIsError = false
            case .failure(let err):
                self.statusMessage = err.localizedDescription
                self.statusIsError = true
            }
            self.render()
        }
    }

    private func selectProvider(_ provider: RewriteProvider) {
        activeProvider = provider
        onProviderChanged(provider)
        statusMessage = "Switched rewrite engine to \(provider.label)."
        statusIsError = false
        render()
    }

    private func startOpenAISignIn() {
        busyMessage = "Complete Sign in with ChatGPT in your browser…"
        statusMessage = nil
        render()
        OpenAIOAuth.shared.signIn(openBrowser: { url in
            NSWorkspace.shared.open(url)
        }) { [weak self] result in
            guard let self else { return }
            self.busyMessage = nil
            switch result {
            case .success(let acc):
                self.activeProvider = .openAI
                self.onProviderChanged(.openAI)
                self.statusMessage = "Connected to ChatGPT\(acc.email.map { " (\($0))" } ?? ""). Ready to rewrite."
                self.statusIsError = false
            case .failure(let err):
                self.statusMessage = err.localizedDescription
                self.statusIsError = true
            }
            self.render()
        }
    }

    private func startClaudeConnect() {
        busyMessage = "Checking Claude Code…"
        statusMessage = nil
        render()
        Humanizer.connectClaude(onProgress: { [weak self] msg in
            self?.busyMessage = msg
            self?.render()
        }) { [weak self] result in
            guard let self else { return }
            self.busyMessage = nil
            switch result {
            case .success(let st):
                self.claudeState = st
                self.activeProvider = .claudeCode
                self.onProviderChanged(.claudeCode)
                self.statusMessage = "Connected to Claude Code. Ready to rewrite."
                self.statusIsError = false
            case .failure(let err):
                self.statusMessage = err.localizedDescription
                self.statusIsError = true
            }
            self.render()
        }
    }

    private func finish() {
        UserDefaults.standard.set(true, forKey: "completedOnboarding")
        window?.close()
        onFinished()
    }

    private func sectionCard(title: String, badge: String, badgeColor: NSColor, subtitle: String, buttons: [NSView]) -> NSView {
        let box = CardSurfaceView()
        box.translatesAutoresizingMaskIntoConstraints = false
        let inner = verticalStack(spacing: 8)
        inner.translatesAutoresizingMaskIntoConstraints = false

        let row = horizontalStack(spacing: 8)
        row.addArrangedSubview(label(title, size: 13.5, weight: .semibold, color: Palette.primaryText))
        row.addArrangedSubview(StatusTagView(text: badge, tint: badgeColor))
        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(sp)
        inner.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true

        inner.addArrangedSubview(label(subtitle, size: 12, weight: .regular, color: Palette.secondaryText))

        if !buttons.isEmpty {
            let btnRow = horizontalStack(spacing: 8)
            buttons.forEach(btnRow.addArrangedSubview)
            inner.addArrangedSubview(btnRow)
        }

        box.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: box.topAnchor, constant: 13),
            inner.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -13),
            inner.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 15),
            inner.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -15),
        ])
        return box
    }

    private func label(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.isSelectable = false
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    private func verticalStack(spacing: CGFloat) -> NSStackView {
        let s = NSStackView()
        s.orientation = .vertical
        s.alignment = .leading
        s.spacing = spacing
        return s
    }

    private func horizontalStack(spacing: CGFloat) -> NSStackView {
        let s = NSStackView()
        s.orientation = .horizontal
        s.alignment = .centerY
        s.spacing = spacing
        return s
    }
}
