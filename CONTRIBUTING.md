# Contributing to Deslopify

Thanks for helping keep human writing human.

## Quick ways to contribute

1. **Suggest an AI slop phrase** — open a [Phrase Suggestion](.github/ISSUE_TEMPLATE/slop-phrase.yml) issue with a real example from X, LinkedIn, Slack, or an article.
2. **Report an app quirk** — macOS Accessibility varies by app; if squiggles drift or miss a field in a specific app, run `dist/Deslopify.app/Contents/MacOS/Deslopify --log` and share the relevant line in a bug report.
3. **Improve detection or UX** — fork the repo and open a pull request.

## Local development

```sh
# Build & sign the macOS app (uses your first Apple Development cert so Accessibility stays granted)
./scripts/build-app.sh
open dist/Deslopify.app

# Build the CLI
swift build --product deslop
echo "Let that sink in." | .build/debug/deslop

# Rebuild Chrome extension data after changing Sources/DeslopCore/Resources/*
python3 scripts/build-extension.py
```

### Parity checks

If you modify `Sources/DeslopCore/Highlighter.swift`, `PassageScore.swift`, or `chrome-extension/detector.js`, make sure both Swift (`deslop`) and JS (`detector.js`) stay in sync and preserve word-boundary matching.

## Pull request guidelines

- Keep changes focused and minimal.
- Do not bundle external dependencies when native macOS / browser APIs already solve the problem.
- Preserve attribution in `NOTICE.md`, `EcoGPT-LICENSE.txt`, and `Humanizer-LICENSE.txt`.
