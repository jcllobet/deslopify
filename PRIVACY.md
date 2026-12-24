# Deslopify Privacy Policy

Last updated: December 2026

Deslopify is built to run locally on your device with zero tracking and zero central servers.

## What data is processed — and where

1. **Slop detection (100% on-device):**
   - Both the Deslopify macOS app and the Deslopify Chrome extension run phrase matching and passage scoring entirely locally inside your browser and on your Mac.
   - Page content, emails, messages, and drafts are **never** sent to Deslopify servers (there are no Deslopify servers).

2. **Clipboard Paste Guard (100% in-memory on your Mac):**
   - When enabled, the macOS app compares clipboard copies from AI tools against editable composers in memory only to warn before you send unedited AI text.
   - Clipboard contents are never written to disk, logged, or transmitted over the network.

3. **AI Rewrites (explicit user click only):**
   - Text is sent off-device **only** when you explicitly click **De-slopify** (or press **`⌘⇧D`**).
   - If you signed in with **ChatGPT**, the selected sentence or paragraph is sent directly from your Mac to OpenAI (`https://api.openai.com/v1/responses` with `store: false`) using your own OAuth token stored in macOS Keychain.
   - If you connected **Claude**, the selected sentence or paragraph is sent directly through your local Claude Code CLI (`claude -p --no-session-persistence`) using your own Claude account.

4. **Localhost handoff (`127.0.0.1:47821`):**
   - The Chrome extension communicates strictly with `127.0.0.1:47821` on your own machine to pause the macOS Accessibility overlay inside Chrome, sync your personal ignored phrases, and trigger local rewrites. Nothing leaves loopback.

5. **Settings & ignored phrases:**
   - Preferences (enabled state, highlight color, ignored phrases, muted paste targets) are stored locally in `chrome.storage.local` (Chrome) and macOS `UserDefaults` / Keychain.

## Data collection, analytics, and third-party sharing

- Deslopify collects **no** personal data, analytics, telemetry, or crash reports.
- Deslopify does **not** sell, rent, or transfer user data to third parties.

## Contact

Questions or issues: open an issue at https://github.com/jcllobet/deslopify/issues.
