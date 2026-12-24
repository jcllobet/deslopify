# Chrome Web Store Submission Kit

Upload package: `dist/deslopify-chrome-extension-v0.2.0.zip`

## Store listing fields

- **Name:** `Deslopify — AI Slop Detector`
- **Summary (≤ 132 chars):**
  `Grammarly for AI slop. Highlights AI clichés and AI-style posts at 120fps locally on X, LinkedIn, Gmail, and the web.`
- **Category:** `Productivity`
- **Language:** `English`
- **Homepage URL:** `https://github.com/jcllobet/deslopify`
- **Privacy Policy URL:** `https://github.com/jcllobet/deslopify/blob/master/PRIVACY.md`

### Detailed description

```text
Deslopify spots AI clichés and AI-style passages right where you read and write — at native 120fps scroll speed, 100% locally in your browser.

WHAT IT DOES
• Soft orange wash + wavy underline on AI clichés ("delve into the intricacies", "in today's fast-paced world", "it's not just X, it's Y", "let that sink in", and 8,900+ curated patterns).
• Quiet orange "D" side orb on longer passages (45+ words) that trip the local EcoGPT-distilled passage scorer — even when they avoid obvious buzzwords.
• Hover any highlight for an instant "Why is this slop?" rule explanation, "See similar X posts", or one-click "Ignore".
• Zero DOM mutation — uses Chrome's native CSS Custom Highlight API so X/Twitter, LinkedIn, Gmail, Substack, and Slack never lag or break.
• Pairs automatically with Deslopify for macOS (optional): pauses the Mac Accessibility overlay inside Chrome and enables one-click Humanizer rewrites using your own ChatGPT or Claude plan.

PRIVACY
All detection runs locally inside your browser. No tracking, no analytics, no remote servers, and no account required.

OPEN SOURCE
MIT licensed: https://github.com/jcllobet/deslopify
Phrase rules adapted from Slop Sans; passage scorer distilled from DualDet-v3-9B by EcoGPT; rewrite skill from blader/humanizer (MIT). A flag is a style cue, never proof of authorship.
```

## Single Purpose & Permission Justifications (Privacy Practices tab)

- **Single purpose:**
  `Detect and highlight AI writing clichés and AI-style passages on web pages, and optionally trigger local Humanizer rewrites through the companion Deslopify macOS app.`
- **`storage` permission:**
  `Stores the user's local preferences: on/off toggle, highlight color, and personal list of ignored phrases.`
- **`alarms` permission:**
  `Sends a lightweight local heartbeat to 127.0.0.1:47821 so the optional Deslopify macOS app knows the Chrome extension is active and avoids double-highlighting inside Chrome.`
- **Host permission (`http://127.0.0.1:47821/*`):**
  `Communicates strictly with the user's own local Deslopify macOS desktop app on loopback to coordinate automatic handoff, sync ignored phrases, and run user-initiated rewrites.`
- **Content script `<all_urls>`:**
  `Scans visible prose and editable text fields on whichever websites the user visits (such as X, LinkedIn, Gmail, Substack, and Slack) to highlight AI clichés locally using CSS.highlights.`
- **Remote code:** `No, I am not using remote code.` (All detection data and scripts are bundled inside the extension package.)
- **Data usage disclosures:** Check **No data collected** (all detection is local; no user data is collected by the developer).

## Store graphic assets (included in `docs/assets/`)

- **Screenshot (1280×800):** `docs/assets/cws-screenshot.png`
- **Small promo tile (440×280):** `docs/assets/cws-promo-small.png`
- **Store icon (128×128):** `chrome-extension/icons/icon-128.png`
