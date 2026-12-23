# Deslopify

A macOS menu bar app that underlines AI clichés ("slop") in any text field, Grammarly-style, and proposes humanized rewrites using your local Claude Code subscription.

It reads the focused text field through the Accessibility API and draws orange squiggles (configurable in the menu bar) in a click-through overlay. Hover a squiggle or click the badge in any editable field to see the flagged phrase and rewrite the sentence or paragraph with the [Humanizer](https://github.com/blader/humanizer) skill via `claude -p`, then replace it in place. Read-only text fields show the cue without rewrite buttons. Detection runs locally; rewrites run only when you click a button and go through your own Claude Code CLI.

The phrase rules and passage scorer come from [Slop Sans](https://github.com/context-dot-dev/slopsans). Deslopify reproduces the font's matching in Swift, so it works in every app and font. See [NOTICE.md](NOTICE.md). A flag is a style cue, never proof of authorship.

## Build and run

Requires macOS 14+ and Xcode command-line tools (Swift 6).

```sh
./scripts/build-app.sh          # builds and signs dist/Deslopify.app
open dist/Deslopify.app
```

On first launch, macOS asks for Accessibility access. Turn on **Deslopify** in System Settings › Privacy & Security › Accessibility. The app starts as soon as access is granted. The build signs with your first "Apple Development" identity so the grant survives rebuilds. Set `DESLOPIFY_SIGN_IDENTITY` to override it.

The menu bar item (**DeSl**) turns underlining on and off, toggles **Scan reading view (X, Slack, web)** for read-only highlighting in any app, lets you pick the **Highlight color** (Orange default, Red, Amber, Purple, Blue) and **Rewrite model** (Claude Sonnet default, Haiku, Opus), shows the counts for the focused field and reading view, and has **Open at login**.

## Chrome extension (optional, 120fps native browser highlighting)

For zero-lag scrolling on X, LinkedIn, Gmail, and web articles, load the companion Manifest V3 extension:

1. Build the data bundle (already included in the repo): `python3 scripts/build-extension.py`
2. Open `chrome://extensions` in Google Chrome and enable **Developer mode**.
3. Click **Load unpacked** and select `chrome-extension/`.
4. *(Optional)* To test local `file://` pages, open **Details** on Deslopify and turn on **Allow access to file URLs**.

When the Chrome extension is enabled, it heartbeats the running macOS app on `127.0.0.1:47821`:
- `Deslopify.app` automatically pauses its Accessibility overlay in Chrome so there is no double-highlighting, while continuing to cover Slack desktop and all native Mac apps.
- Turning the extension off in the Chrome toolbar immediately hands Chrome back to `Deslopify.app`.
- Editable Chrome fields (`<textarea>` and `contenteditable`) call `Deslopify.app` over loopback for Humanizer rewrites via your local Claude Code CLI and replace text natively in the DOM.

## CLI

```sh
swift build --product deslop
echo "Let that sink in. We delve into the intricacies of innovation." | .build/debug/deslop
# [Let that sink in]. We [delve into the intricacies of innovation].
.build/debug/deslop --score < draft.txt
.build/debug/deslop --rewrite < draft.txt
```

## How it works

- `Sources/DeslopCore/Highlighter.swift` runs the two Slop Sans `calt` passes: cue phrases and gap templates first, then the dictionary, longest match first at word boundaries. It caps phrases at 64 characters, as HarfBuzz does.
- `Sources/DeslopCore/PassageScore.swift` sums the character n-gram weights of the Slop Sans `ss03` document score.
- `Sources/Deslopify/FocusTracker.swift` follows the focused element. It refreshes on Accessibility notifications and on a 0.2 s timer for scrolling. It enables Accessibility trees in Electron apps (`AXManualAccessibility`) and Chromium browsers (`AXEnhancedUserInterface`).
- `Sources/Deslopify/TextGeometry.swift` measures phrase positions. When an editor such as a Chrome `contenteditable` cannot report `AXBoundsForRange`, it maps the text onto the `AXStaticText` children and measures inside them.

## Limits

- Password fields are skipped. Fields over 200,000 characters are skipped.
- Apps that expose no text through Accessibility (some games, terminals, custom-drawn editors) get no underlines.
- `AXEnhancedUserInterface` can slow window animations in Chromium browsers and window managers.
