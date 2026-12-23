# Deslopify

A macOS menu bar app that underlines AI clichés ("slop") in any text field, Grammarly-style.

It reads the focused text field through the Accessibility API and draws red squiggles in a click-through overlay. Hover a squiggle to see the phrase. A badge shows the phrase count, and it shows **AI-style** when a passage of 45+ words gets a strong signal. Everything runs locally. No text leaves the Mac.

The phrase rules and passage scorer come from [Slop Sans](https://github.com/context-dot-dev/slopsans). Deslopify reproduces the font's matching in Swift, so it works in every app and font. See [NOTICE.md](NOTICE.md). A flag is a style cue, never proof of authorship.

## Build and run

Requires macOS 14+ and Xcode command-line tools (Swift 6).

```sh
./scripts/build-app.sh          # builds and signs dist/Deslopify.app
open dist/Deslopify.app
```

On first launch, macOS asks for Accessibility access. Turn on **Deslopify** in System Settings › Privacy & Security › Accessibility. The app starts as soon as access is granted. The build signs with your first "Apple Development" identity so the grant survives rebuilds. Set `DESLOPIFY_SIGN_IDENTITY` to override it.

The menu bar item (text icon with an x) turns underlining on and off, shows the counts for the focused field, and has **Open at login**.

## CLI

```sh
swift build --product deslop
echo "Let that sink in. We delve into the intricacies of innovation." | .build/debug/deslop
# [Let that sink in]. We [delve into the intricacies of innovation].
.build/debug/deslop --score < draft.txt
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
