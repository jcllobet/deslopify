<p align="center">
  <img src="docs/assets/logo.png" width="84" height="84" alt="Deslopify logo" />
</p>

<h1 align="center">Deslopify</h1>

<p align="center">
  <strong>Grammarly for AI slop. Everywhere on your Mac.</strong><br />
  Spot AI clichés at 120fps in Chrome, catch unedited AI copy-pastes before you hit Send in Slack, and rewrite drafts in place using your own ChatGPT or Claude plan.
</p>

<p align="center">
  <a href="#install"><strong>Install</strong></a> ·
  <a href="#what-it-does">Features</a> ·
  <a href="#chrome-extension">Chrome Extension</a> ·
  <a href="#before--after">Before &amp; After</a> ·
  <a href="#privacy">Privacy</a> ·
  <a href="#cli">CLI</a>
</p>

<p align="center">
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-111318?style=flat-square" />
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6-f27405?style=flat-square" />
  <img alt="Chrome MV3" src="https://img.shields.io/badge/Chrome-MV3%20120fps-2980f5?style=flat-square" />
  <img alt="License MIT" src="https://img.shields.io/badge/License-MIT-16a34a?style=flat-square" />
</p>

<p align="center">
  <img src="docs/assets/demo.gif" width="840" alt="Deslopify demo showing 120fps Chrome slop highlights, Why is this slop explanation, Humanizer inline rewrites, and Slack raw AI paste guard" />
</p>

---

## Why Deslopify?

AI writing tells are everywhere — *"In today's fast-paced world"*, *"delve into the intricacies"*, *"it's not just X, it's Y"*, *"Let that sink in."* Most tools either make you paste into a separate web editor or charge $20/mo for a wrapper around models you already pay for.

Deslopify sits quietly in your macOS menu bar (`D`) and Chrome toolbar:

- **100% local detection** — runs the full [Slop Sans](https://github.com/context-dot-dev/slopsans) phrase engine and EcoGPT-distilled passage scorer on-device in microseconds.
- **Zero extra subscriptions or API keys** — sign in once with **ChatGPT (direct OAuth)** or **Claude**, and rewrites draw from your existing plan.
- **Works where you read and write** — X/Twitter, Slack, Messages, Mail, Gmail, LinkedIn, Notes, TextEdit, and any app via **`⌘⇧D`**.

---

## What it does

| Pillar | What you get |
|---|---|
| **120fps Reading Highlights** | Highlights AI clichés with a soft orange wash + wavy underline and marks AI-style passages (45+ words) with a quiet **`D`** side orb. Hover any highlight for an instant **Why is this slop?** breakdown, **See similar X posts**, or **Ignore**. |
| **In-Place Humanizer Rewrites** | In any editable field, click the bottom-right **`D`** pill (or press **`⌘⇧D`** on selected text in *any* Mac app) to rewrite the sentence or paragraph using the full [Humanizer](https://github.com/blader/humanizer) skill, then click **Accept** to replace it in place. |
| **Raw AI Copy-Paste Guard** | Tracks copies from **Claude, Codex/ChatGPT, T3 Code, Cursor, and `pi` / `claude` / `codex` terminals**. If you paste into **Slack, Messages, Mail, Gmail, WhatsApp, Telegram, Discord, or LinkedIn** without real edits (`< 15%` word diff), a non-blocking banner pops up right above the composer: **De-slopify first**, **Allow once**, **This session**, or **Never ask for this channel / app**. |
| **Auto Chrome ↔ Mac Handoff** | When the companion Chrome extension is active, `Deslopify.app` automatically pauses its Accessibility overlay in Chrome so Chrome renders at native 120fps via `CSS.highlights` with zero double-highlighting — while the Mac app keeps covering Slack desktop and native apps. |
| **Personal Ignore List** | Mute any phrase in one click. Synced automatically between the macOS app and Chrome extension. |

---

## Before & After

Real outputs from Deslopify's built-in Humanizer rewriter (each drops to **0 remaining slop cues**):

| Context | Before | After |
|---|---|---|
| **LinkedIn** | *In today's rapidly evolving digital landscape, leveraging cutting-edge AI tools plays a pivotal role in transforming how modern teams collaborate. Here's the thing: it's not just about working faster, it's about unlocking the full potential of human creativity. Let that sink in.* | *AI tools are changing how teams work together. They can help people move faster and try new ideas, and they give them more room to be creative.* |
| **Slack** | *Hi team, I hope this message finds you well! Let's do a deep dive into the nuances of our Q4 migration plan and explore potential synergies before Friday's launch.* | *Hi team, let's go through the details of our Q4 migration plan before Friday's launch and see where we can help each other.* |
| **Email** | *Hi Sarah, I hope this email finds you well. In today's fast-paced world, it's not just a feature, it's a game-changer for our team. Let that sink in.* | *Hi Sarah, this feature makes a real difference for our team.* |

---

## Install

Requires **macOS 14+** (Apple Silicon or Intel).

### Option A — Download release (recommended once published)
1. Download `Deslopify.dmg` from [Releases](../../releases), drag **Deslopify** to Applications, and open it.
2. Follow the 4-step **Welcome to Deslopify** setup window:
   - Grant **Accessibility** permission (turns green automatically once toggled).
   - Pick one account: **Sign in with ChatGPT** (native OAuth, no CLI needed) or **Continue with Claude** (or skip for local highlight-only mode).
   - *(Optional)* Load the Chrome extension.
   - Try a live rewrite in the built-in sandbox.

### Option B — Build from source (requires Xcode / Swift 6)

```sh
git clone https://github.com/jcllobet/deslopify.git
cd deslopify
./scripts/build-app.sh
open dist/Deslopify.app
```

To sign with your Developer ID certificate and package a distributable `.dmg`:

```sh
DESLOPIFY_RELEASE=1 ./scripts/build-app.sh
```

---

## Chrome extension

For zero-lag 120fps scrolling on X, LinkedIn, Gmail, Substack, and Slack web:

1. Open `chrome://extensions` in Google Chrome and enable **Developer mode**.
2. Click **Load unpacked** and select the **`chrome-extension`** folder inside this repo.
3. Click the orange **`D`** icon in Chrome's toolbar to toggle on/off or switch highlight colors.

*(Optional)* To rebuild `chrome-extension/data/slop-data.json` after editing phrase rules:

```sh
python3 scripts/build-extension.py
```

---

## CLI

Deslopify also ships a fast standalone CLI (`deslop`) using the exact same `DeslopCore` engine:

```sh
swift build -c release --product deslop
echo "Let that sink in. We delve into the intricacies of innovation." | .build/release/deslop
# [Let that sink in]. We [delve into the intricacies of innovation].

.build/release/deslop --score < draft.txt
.build/release/deslop --rewrite < draft.txt
```

---

## Privacy

- **Detection is 100% local:** Phrase matching (precompiled prefix trie) and passage scoring (packed `UInt64` n-gram weights) run entirely on your Mac and inside your browser. Zero telemetry, zero analytics, zero third-party backend.
- **Clipboard stays in memory:** The Paste Guard compares clipboard copies in memory only and never logs or uploads them.
- **Explicit rewrites only:** Text leaves your machine **only** when you explicitly click **De-slopify** (or press **`⌘⇧D`**), and goes directly to your own ChatGPT (OpenAI Responses API with `store: false`) or Claude account.
- **Password fields are always skipped.**

---

## Architecture

- `Sources/DeslopCore/Highlighter.swift` — Two-pass Slop Sans `calt` port (cue & contrast templates + prefix trie dictionary, 64-char HarfBuzz cap; verified `1192/1192` exact parity with `SlopSans.ttf`).
- `Sources/DeslopCore/PassageScore.swift` — Allocation-free packed `UInt64` implementation of the EcoGPT-distilled `ss03` character n-gram scorer (verified `40/40` exact parity with HarfBuzz shaping).
- `Sources/DeslopCore/OpenAIOAuth.swift` — Official OpenAI *Sign in with ChatGPT* dynamic-registration OAuth 2.0 + PKCE client with macOS Keychain storage and SSE streaming (`POST /v1/responses`, `store: false`).
- `Sources/DeslopCore/Humanizer.swift` — Applies the bundled `blader/humanizer` skill with an automatic cleanliness verification pass.
- `Sources/DeslopCore/PasteDiff.swift` & `Sources/Deslopify/PasteGuard.swift` — AI-source clipboard detector + word-LCS diff guard for messaging apps.
- `Sources/Deslopify/WindowScanner.swift` — Batched Mach IPC (`AXUIElementCopyMultipleAttributeValues`), cached `AXWebArea` + `AXUIElementsForSearchPredicate`, parallel block scoring, and instant motion-hide during scroll.
- `Sources/Deslopify/LocalBridge.swift` — Loopback-only (`127.0.0.1:47821`) bridge restricted to `chrome-extension://` origins for automatic Chrome ↔ Mac handoff, synced Ignore list, and Chrome rewrites.
- `chrome-extension/` — Manifest V3 extension using Chrome's native `CSS.highlights` API (`1192/1192` JS parity in ~7 ms).

---

## Credits & License

- Deslopify is licensed under the [MIT License](LICENSE).
- Privacy details: [PRIVACY.md](PRIVACY.md).
- Want to add a new AI cliché or contribute? See [CONTRIBUTING.md](CONTRIBUTING.md) or [suggest a phrase](../../issues/new?template=slop-phrase.yml).
- Phrase rules and passage scorer are adapted from [Slop Sans](https://github.com/context-dot-dev/slopsans) by Context.dev and distilled from [DualDet-v3-9B](https://huggingface.co/ecogpt/dualdet-v3-9b) by [EcoGPT](https://ecogpt.com) ([EcoGPT-LICENSE.txt](EcoGPT-LICENSE.txt)).
- Rewrite skill is from [blader/humanizer](https://github.com/blader/humanizer) by Siqi Chen ([MIT](Humanizer-LICENSE.txt)).
- See [NOTICE.md](NOTICE.md). A flag is a style cue, never proof of authorship.
