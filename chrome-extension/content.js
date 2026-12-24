(() => {
  if (window.__deslopifyLoaded) return;
  window.__deslopifyLoaded = true;

  const COLORS = {
    orange: { hex: "#f27405", hover: "#d86404", wash: "rgba(242, 116, 5, 0.16)" },
    red: { hex: "#f03842", hover: "#d42b35", wash: "rgba(240, 56, 66, 0.16)" },
    amber: { hex: "#e09e0a", hover: "#c48805", wash: "rgba(224, 158, 10, 0.16)" },
    purple: { hex: "#8f52eb", hover: "#7a3dd6", wash: "rgba(143, 82, 235, 0.16)" },
    blue: { hex: "#2980f5", hover: "#1c6cd8", wash: "rgba(41, 128, 245, 0.16)" },
  };

  const SKIP_TAGS = new Set([
    "SCRIPT", "STYLE", "NOSCRIPT", "SVG", "CODE", "PRE", "IFRAME",
    "CANVAS", "VIDEO", "AUDIO", "BUTTON", "SELECT", "OPTION", "HEAD", "TITLE",
  ]);
  const BLOCK_TAGS = new Set([
    "P", "LI", "BLOCKQUOTE", "ARTICLE", "SECTION", "DIV", "TD", "TH", "DD", "DT",
    "H1", "H2", "H3", "H4", "H5", "H6", "FIGCAPTION", "MAIN",
  ]);

  let detector = null;
  let enabled = true;
  let colorKey = "orange";
  let ignoredSet = new Set();

  function normPhrase(p) {
    return p.replaceAll("’", "'").trim().replace(/\s+/g, " ").toLowerCase();
  }

  async function addIgnoredPhrase(phrase) {
    const key = normPhrase(phrase);
    if (!key) return;
    ignoredSet.add(key);
    await chrome.storage.local.set({ ignoredPhrases: Array.from(ignoredSet) });
    chrome.runtime.sendMessage({ type: "ignorePhrase", phrase: key }).catch(() => {});
    hideCard();
    scanPage();
  }

  // Active highlights metadata for instant O(1)-ish hover lookup.
  let readOnlyEntries = [];   // { range, phrase, category, certainty }
  let editableEntries = [];   // { range, element, text, start, end, phrase, category }
  let passageEntries = [];    // { element, certainty, displayText, searchQuery }
  let textareaBadge = null;   // { el, count, strong }
  let activeTextarea = null;

  let scanTimer = null;
  let hideTimer = null;
  let cardState = null;       // null | { pinned, kind, anchorRect, ... }
  let overlayRoot = null;
  let orbLayer = null;
  let widgetEl = null;
  let cardEl = null;

  function applyColorTheme() {
    const c = COLORS[colorKey] || COLORS.orange;
    document.documentElement.style.setProperty("--deslop-accent", c.hex);
    document.documentElement.style.setProperty("--deslop-wash", c.wash);
    if (overlayRoot) {
      overlayRoot.host.style.setProperty("--accent", c.hex);
      overlayRoot.host.style.setProperty("--accent-hover", c.hover);
      overlayRoot.host.style.setProperty("--accent-wash", c.wash);
    }
  }

  function ensureShadowUI() {
    if (overlayRoot) return;
    const host = document.createElement("deslopify-root");
    host.style.cssText = "all: initial; position: fixed; inset: 0; pointer-events: none; z-index: 2147483647;";
    document.documentElement.appendChild(host);
    overlayRoot = host.attachShadow({ mode: "open" });

    const style = document.createElement("style");
    style.textContent = `
      :host {
        --accent: #f27405;
        --accent-hover: #d86404;
        --accent-wash: rgba(242, 116, 5, 0.14);
        --card-bg: rgba(255, 255, 255, 0.98);
        --card-border: rgba(0, 0, 0, 0.09);
        --surface-muted: #f5f6f8;
        --text: #1c1f24;
        --muted: #6b7280;
        --ghost-border: rgba(0, 0, 0, 0.14);
        --ghost-hover: rgba(0, 0, 0, 0.05);
        --clean: #14945c;
        font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif;
      }
      @media (prefers-color-scheme: dark) {
        :host {
          --card-bg: rgba(30, 32, 36, 0.98);
          --card-border: rgba(255, 255, 255, 0.12);
          --surface-muted: #292c33;
          --text: #f2f4f7;
          --muted: #9ca3af;
          --ghost-border: rgba(255, 255, 255, 0.16);
          --ghost-hover: rgba(255, 255, 255, 0.08);
          --clean: #3dcc85;
        }
      }
      .orbs { position: fixed; inset: 0; pointer-events: none; }
      .bar {
        position: fixed;
        width: 2px;
        border-radius: 1px;
        background: var(--accent);
        opacity: 0.55;
        pointer-events: none;
      }
      .orb {
        position: fixed;
        width: 18px;
        height: 18px;
        border-radius: 50%;
        background: var(--accent);
        color: #fff;
        font: 700 11px/18px -apple-system, BlinkMacSystemFont, "SF Pro Rounded", system-ui, sans-serif;
        text-align: center;
        box-shadow: 0 0 0 1.5px var(--card-bg), 0 1px 4px rgba(0, 0, 0, 0.16);
        pointer-events: auto;
        cursor: pointer;
        user-select: none;
        transition: transform 0.12s ease;
      }
      .orb:hover { transform: scale(1.1); }
      .widget {
        position: fixed;
        display: none;
        align-items: center;
        gap: 6px;
        height: 28px;
        padding: 0 9px 0 4px;
        border-radius: 999px;
        background: var(--card-bg);
        border: 1px solid var(--card-border);
        box-shadow: 0 2px 10px rgba(0, 0, 0, 0.12);
        pointer-events: auto;
        cursor: pointer;
        user-select: none;
        color: var(--text);
        font-size: 11.5px;
        font-weight: 600;
        font-variant-numeric: tabular-nums;
      }
      .widget:hover { border-color: var(--accent); }
      .mark {
        width: 20px;
        height: 20px;
        border-radius: 50%;
        background: var(--accent);
        color: #fff;
        font: 700 12px/20px -apple-system, BlinkMacSystemFont, "SF Pro Rounded", system-ui, sans-serif;
        text-align: center;
        flex-shrink: 0;
      }
      .card {
        position: fixed;
        display: none;
        width: 344px;
        padding: 14px 16px;
        border-radius: 12px;
        background: var(--card-bg);
        border: 1px solid var(--card-border);
        box-shadow: 0 10px 30px rgba(0, 0, 0, 0.18), 0 1px 3px rgba(0, 0, 0, 0.08);
        color: var(--text);
        pointer-events: auto;
        box-sizing: border-box;
      }
      .card.wide { width: 400px; }
      .hdr {
        display: flex;
        align-items: center;
        gap: 8px;
        margin-bottom: 11px;
      }
      .hdr-title { font-size: 12px; font-weight: 600; color: var(--muted); }
      .tag {
        font-size: 10.5px;
        font-weight: 600;
        padding: 2px 7px;
        border-radius: 5px;
        background: var(--accent-wash);
        color: var(--accent);
      }
      .tag.clean { background: rgba(20, 148, 92, 0.14); color: var(--clean); }
      .tag.muted { background: var(--surface-muted); color: var(--muted); }
      .close {
        margin-left: auto;
        width: 24px;
        height: 24px;
        border: 0;
        border-radius: 6px;
        background: transparent;
        color: var(--muted);
        font-size: 16px;
        line-height: 24px;
        cursor: pointer;
        padding: 0;
      }
      .close:hover { background: var(--ghost-hover); color: var(--text); }
      .chip {
        position: relative;
        padding: 8px 11px 8px 13px;
        border-radius: 7px;
        background: var(--accent-wash);
        font-size: 13.5px;
        font-weight: 500;
        line-height: 1.45;
        color: var(--text);
        margin-bottom: 12px;
        word-break: break-word;
      }
      .chip::before {
        content: "";
        position: absolute;
        left: 0; top: 0; bottom: 0;
        width: 3px;
        border-radius: 1.5px;
        background: var(--accent);
      }
      .reason {
        font-size: 12px;
        color: var(--muted);
        margin: -4px 0 9px;
      }
      .suggestion {
        position: relative;
        padding: 10px 12px 10px 14px;
        border-radius: 8px;
        background: var(--surface-muted);
        font-size: 13.5px;
        line-height: 1.5;
        color: var(--text);
        max-height: 185px;
        overflow-y: auto;
        margin-bottom: 12px;
        white-space: pre-wrap;
      }
      .suggestion::before {
        content: "";
        position: absolute;
        left: 0; top: 0; bottom: 0;
        width: 3px;
        border-radius: 1.5px;
        background: var(--clean);
      }
      .suggestion.warn::before { background: var(--accent); }
      .actions { display: flex; gap: 8px; align-items: center; flex-wrap: wrap; }
      .btn {
        height: 28px;
        padding: 0 12px;
        border-radius: 7px;
        font: 600 12px/28px -apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif;
        cursor: pointer;
        border: 1px solid transparent;
        user-select: none;
      }
      .btn.primary { background: var(--accent); color: #fff; }
      .btn.primary:hover { background: var(--accent-hover); }
      .btn.ghost {
        background: transparent;
        color: var(--text);
        border-color: var(--ghost-border);
        font-weight: 500;
      }
      .btn.ghost:hover { background: var(--ghost-hover); }
      .spinner-row {
        display: flex;
        align-items: center;
        gap: 10px;
        margin-bottom: 12px;
        color: var(--muted);
        font-size: 12.5px;
      }
      .spin {
        width: 14px; height: 14px;
        border: 2px solid var(--ghost-border);
        border-top-color: var(--accent);
        border-radius: 50%;
        animation: deslop-spin 0.7s linear infinite;
        flex-shrink: 0;
      }
      @keyframes deslop-spin { to { transform: rotate(360deg); } }
      .why-box {
        padding: 10px 12px;
        border-radius: 8px;
        background: var(--surface-muted);
        font-size: 12px;
        line-height: 1.5;
        color: var(--text);
        margin-bottom: 11px;
      }
      .why-box .why-pat { font-weight: 600; margin-bottom: 3px; }
      .why-box .why-desc { color: var(--muted); margin-bottom: 6px; }
      .why-box .why-meta { font-size: 11px; color: var(--muted); }
      .why-links { display: flex; gap: 10px; margin-top: 6px; font-size: 11px; }
      .why-links a { color: var(--accent); text-decoration: none; font-weight: 500; }
      .why-links a:hover { text-decoration: underline; }
      .status { margin-top: 8px; font-size: 11.5px; color: var(--muted); }
    `;
    overlayRoot.appendChild(style);

    orbLayer = document.createElement("div");
    orbLayer.className = "orbs";
    overlayRoot.appendChild(orbLayer);

    widgetEl = document.createElement("div");
    widgetEl.className = "widget";
    widgetEl.addEventListener("mousedown", (e) => {
      e.preventDefault();
      openEditableFromWidget();
    });
    overlayRoot.appendChild(widgetEl);

    cardEl = document.createElement("div");
    cardEl.className = "card";
    cardEl.addEventListener("mouseenter", () => cancelHide());
    cardEl.addEventListener("mouseleave", () => {
      if (cardState && !cardState.pinned) scheduleHide();
    });
    overlayRoot.appendChild(cardEl);

    applyColorTheme();
  }

  function isEditableEl(el) {
    if (!el || el.nodeType !== 1) return false;
    if (el.tagName === "TEXTAREA") return !el.readOnly && !el.disabled;
    if (el.isContentEditable) return true;
    return false;
  }

  function collectProseBlocks() {
    const blocks = [];
    const seen = new Set();

    const walker = document.createTreeWalker(document.body || document.documentElement, NodeFilter.SHOW_TEXT, {
      acceptNode(node) {
        if (!node.nodeValue || !node.nodeValue.trim()) return NodeFilter.FILTER_REJECT;
        let p = node.parentElement;
        while (p) {
          if (SKIP_TAGS.has(p.tagName) || p.tagName === "DESLOPIFY-ROOT") return NodeFilter.FILTER_REJECT;
          p = p.parentElement;
        }
        return NodeFilter.FILTER_ACCEPT;
      },
    });

    const byBlock = new Map();
    let textNode;
    while ((textNode = walker.nextNode())) {
      let block = textNode.parentElement;
      while (block && block !== document.body && !BLOCK_TAGS.has(block.tagName) && !block.isContentEditable) {
        block = block.parentElement;
      }
      if (!block) continue;
      if (block.isContentEditable) {
        let root = block;
        while (root.parentElement && root.parentElement.isContentEditable) root = root.parentElement;
        block = root;
      }
      if (!byBlock.has(block)) byBlock.set(block, []);
      byBlock.get(block).push(textNode);
    }

    for (const [el, nodes] of byBlock.entries()) {
      if (seen.has(el)) continue;
      seen.add(el);
      const editable = isEditableEl(el);
      let full = "";
      const segments = [];
      for (const n of nodes) {
        const val = n.nodeValue;
        const start = full.length;
        full += val;
        segments.push({ node: n, start, end: full.length });
      }
      if (full.trim().length < 4) continue;
      blocks.push({ el, editable, text: full, segments });
    }
    return blocks;
  }

  function buildRange(segments, start, end) {
    let startNode = null, startOff = 0, endNode = null, endOff = 0;
    for (let i = 0; i < segments.length; i++) {
      const s = segments[i];
      if (!startNode && start >= s.start && start < s.end) {
        startNode = s.node;
        startOff = start - s.start;
      }
      if (end > s.start && end <= s.end) {
        endNode = s.node;
        endOff = end - s.start;
        break;
      }
    }
    if (!startNode || !endNode) return null;
    try {
      const range = document.createRange();
      range.setStart(startNode, startOff);
      range.setEnd(endNode, endOff);
      return range;
    } catch {
      return null;
    }
  }

  function clearHighlights() {
    readOnlyEntries = [];
    editableEntries = [];
    passageEntries = [];
    if (typeof CSS !== "undefined" && CSS.highlights) {
      CSS.highlights.delete("deslop-phrase");
      CSS.highlights.delete("deslop-editable");
    }
    if (orbLayer) orbLayer.innerHTML = "";
    if (widgetEl) widgetEl.style.display = "none";
    hideCard();
  }

  function scanPage() {
    if (!detector || !enabled) {
      clearHighlights();
      return;
    }
    ensureShadowUI();

    const blocks = collectProseBlocks();
    const roRanges = [];
    const edRanges = [];
    const nextRO = [];
    const nextEd = [];
    const nextPassages = [];

    for (const block of blocks) {
      const ms = detector.matches(block.text).filter((m) => !ignoredSet.has(normPhrase(block.text.slice(m.start, m.end))));
      const pScore = detector.scorePassage(block.text);
      const passageStrong = pScore.kind === "scored" && pScore.strongSignal;
      let firstPhrase = null;

      for (const m of ms) {
        const range = buildRange(block.segments, m.start, m.end);
        if (!range) continue;
        const phrase = block.text.slice(m.start, m.end);
        if (!firstPhrase) firstPhrase = phrase;
        if (block.editable) {
          edRanges.push(range);
          nextEd.push({
            range,
            element: block.el,
            text: block.text,
            start: m.start,
            end: m.end,
            phrase,
            category: m.category,
          });
        } else {
          roRanges.push(range);
          nextRO.push({
            range,
            phrase,
            category: m.category,
            certainty: detector.phraseCertainty(m.category, ms.length, passageStrong),
            blockCount: ms.length,
            passageScore: passageStrong ? pScore.score : null,
          });
        }
      }

      if (!block.editable && passageStrong) {
        const words = block.text.trim().split(/\s+/).slice(0, 7).join(" ");
        nextPassages.push({
          element: block.el,
          certainty: detector.passageCertainty(pScore.score),
          displayText: firstPhrase || `${words}…`,
          searchQuery: firstPhrase || words,
          blockCount: ms.length,
          passageScore: pScore.score,
        });
      }
    }

    readOnlyEntries = nextRO;
    editableEntries = nextEd;
    passageEntries = nextPassages;

    if (typeof CSS !== "undefined" && CSS.highlights && typeof Highlight !== "undefined") {
      if (roRanges.length) CSS.highlights.set("deslop-phrase", new Highlight(...roRanges));
      else CSS.highlights.delete("deslop-phrase");
      if (edRanges.length) CSS.highlights.set("deslop-editable", new Highlight(...edRanges));
      else CSS.highlights.delete("deslop-editable");
    }

    renderPassageOrbs();
    updateEditableWidget();
  }

  function renderPassageOrbs() {
    if (!orbLayer) return;
    orbLayer.innerHTML = "";
    const vw = window.innerWidth;
    const vh = window.innerHeight;

    for (const p of passageEntries) {
      const rect = p.element.getBoundingClientRect();
      if (rect.width < 160 || rect.height < 32) continue;
      if (rect.bottom < 0 || rect.top > vh) continue;

      const bar = document.createElement("div");
      bar.className = "bar";
      bar.style.left = `${Math.max(4, rect.left - 10)}px`;
      bar.style.top = `${Math.max(4, rect.top)}px`;
      bar.style.height = `${Math.min(vh - Math.max(4, rect.top), rect.bottom - Math.max(4, rect.top))}px`;
      orbLayer.appendChild(bar);

      const orb = document.createElement("div");
      orb.className = "orb";
      orb.textContent = "D";
      const outsideX = rect.right + 12;
      const x = outsideX + 20 <= vw - 6 ? outsideX : Math.min(vw - 24, Math.max(6, rect.right - 20));
      const y = Math.min(vh - 24, Math.max(6, rect.bottom - 20));
      orb.style.left = `${x}px`;
      orb.style.top = `${y}px`;
      orb.addEventListener("mouseenter", () => {
        if (cardState?.pinned) return;
        cancelHide();
        showReadOnlyCard({
          category: "AI-style passage",
          certainty: p.certainty,
          phrase: p.displayText,
          searchQuery: p.searchQuery,
          blockCount: p.blockCount,
          passageScore: p.passageScore,
          expanded: false,
          anchorRect: orb.getBoundingClientRect(),
        });
      });
      orb.addEventListener("mouseleave", () => {
        if (cardState && !cardState.pinned) scheduleHide();
      });
      orbLayer.appendChild(orb);
    }
  }

  function updateEditableWidget() {
    if (!widgetEl || !detector || !enabled) return;
    const active = document.activeElement;
    if (!isEditableEl(active)) {
      widgetEl.style.display = "none";
      textareaBadge = null;
      return;
    }

    let text = "";
    let count = 0;
    let strong = false;
    if (active.tagName === "TEXTAREA") {
      activeTextarea = active;
      text = active.value || "";
      const ms = detector.matches(text);
      count = ms.length;
      const sc = detector.scorePassage(text);
      strong = sc.kind === "scored" && sc.strongSignal;
      textareaBadge = { el: active, text, matches: ms, strong };
    } else {
      activeTextarea = null;
      let root = active;
      while (root.parentElement && root.parentElement.isContentEditable) root = root.parentElement;
      text = root.innerText || "";
      const ms = detector.matches(text);
      count = ms.length;
      const sc = detector.scorePassage(text);
      strong = sc.kind === "scored" && sc.strongSignal;
      textareaBadge = { el: root, text, matches: ms, strong };
    }

    if (count === 0 && !strong) {
      widgetEl.style.display = "none";
      return;
    }

    const rect = active.getBoundingClientRect();
    if (rect.width < 40 || rect.height < 18 || rect.bottom < 0 || rect.top > window.innerHeight) {
      widgetEl.style.display = "none";
      return;
    }

    const label = count > 0 ? String(count) : "!";
    widgetEl.innerHTML = `<span class="mark">D</span><span>${label}</span>`;
    widgetEl.style.display = "flex";
    const wWidth = widgetEl.offsetWidth || 46;
    const x = rect.height < 48 && rect.right + 8 + wWidth <= window.innerWidth - 6
      ? rect.right + 8
      : rect.right - wWidth - 10;
    const y = rect.height < 48
      ? rect.top + (rect.height - 28) / 2
      : rect.bottom - 38;
    widgetEl.style.left = `${Math.max(6, x)}px`;
    widgetEl.style.top = `${Math.max(6, y)}px`;
  }

  function scheduleScan(delay = 140) {
    clearTimeout(scanTimer);
    scanTimer = setTimeout(() => {
      if (typeof requestIdleCallback === "function") {
        requestIdleCallback(() => scanPage(), { timeout: 250 });
      } else {
        scanPage();
      }
    }, delay);
  }

  function cancelHide() {
    clearTimeout(hideTimer);
    hideTimer = null;
  }

  function scheduleHide() {
    cancelHide();
    hideTimer = setTimeout(() => {
      if (cardState && !cardState.pinned) hideCard();
    }, 340);
  }

  function hideCard() {
    cancelHide();
    cardState = null;
    if (cardEl) cardEl.style.display = "none";
  }

  function positionCard(anchorRect, wide = false) {
    cardEl.classList.toggle("wide", wide);
    cardEl.style.display = "block";
    const cw = cardEl.offsetWidth || (wide ? 400 : 344);
    const ch = cardEl.offsetHeight || 140;
    let x = anchorRect.left;
    if (x + cw > window.innerWidth - 10) x = window.innerWidth - cw - 10;
    if (x < 10) x = 10;
    let y = anchorRect.bottom + 8;
    if (y + ch > window.innerHeight - 10) y = anchorRect.top - ch - 8;
    if (y < 10) y = 10;
    cardEl.style.left = `${x}px`;
    cardEl.style.top = `${y}px`;
  }

  function escapeHTML(str) {
    return str.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
  }

  function trimForXSearch(phrase, category) {
    const clean = phrase.replace(/^[\s"'“”‘’.,:;!?—-]+|[\s"'“”‘’.,:;!?—-]+$/g, "").trim();
    const lower = clean.toLowerCase();
    if (category === "Contrast cliché") {
      if (lower.includes("comes into play")) return "comes into play";
      if (lower.includes("not about")) return "it's not about";
      if (lower.includes("not just")) return "it's not just";
      if (lower.includes("you don't need more")) return "you don't need more";
    }
    const words = clean.split(/\s+/).filter(Boolean);
    if (words.length <= 4) return words.join(" ");
    const leadFiller = new Set(["in", "the", "a", "an", "of", "to", "for", "by", "with", "today's", "we'll", "this"]);
    let start = 0;
    while (start < words.length - 3 && leadFiller.has(words[start].toLowerCase())) start++;
    return words.slice(start, start + 4).join(" ");
  }

  function ruleExplanation(category, phrase, blockCount, passageScore) {
    const lower = phrase.toLowerCase();
    let pattern = "Stock AI phrasing";
    let desc = "Overrepresented phrase mined from paired human vs. AI writing corpora.";
    if (category === "Contrast cliché") {
      if (lower.includes("stop ") && lower.includes("start")) {
        pattern = 'Negative parallelism ("Stop X, start Y")';
      } else if (lower.includes("comes into play")) {
        pattern = 'Formulaic pivot ("where X comes into play")';
      } else {
        pattern = 'Negative parallelism ("Not just X, it\'s Y")';
      }
      desc = "LLMs lean heavily on punchy binary contrasts to sound authoritative.";
    } else if (category === "Signature cue") {
      pattern = "Staged hook / mic-drop closer";
      desc = "Dramatic opener or one-line closer heavily overrepresented in AI posts.";
    } else if (category === "AI word pair") {
      pattern = "High-odds AI word pair";
      desc = "Adverb–verb or adjective–noun pairing flagged by Slop Sans' Naive Bayes scorer.";
    } else if (category === "AI-style passage") {
      pattern = "Character n-gram passage signal";
      desc = "Overall phrasing rhythm tripped the EcoGPT DualDet-v3-9B distilled scorer.";
    }
    const metaParts = [];
    if (blockCount > 0) metaParts.push(`${blockCount} cliché${blockCount === 1 ? "" : "s"} in this post`);
    if (passageScore !== null && passageScore !== undefined) {
      metaParts.push(`score ${passageScore.toLocaleString()} (cutoff 1,292)`);
    }
    metaParts.push("Style cue, not proof of authorship");
    return { pattern, desc, meta: metaParts.join(" · ") };
  }

  function showReadOnlyCard({ category, certainty, phrase, searchQuery, blockCount = 0, passageScore = null, expanded = false, anchorRect }) {
    if (!expanded && cardState?.kind === "readonly" && cardState.phrase === phrase && cardState.category === category) {
      return;
    }
    cardState = { kind: "readonly", pinned: expanded, phrase, category, anchorRect };
    const tagClass = certainty === "Moderate" ? "tag muted" : "tag";
    const xQuery = trimForXSearch(searchQuery, category);
    let whyHTML = "";
    if (expanded) {
      const info = ruleExplanation(category, phrase, blockCount, passageScore);
      whyHTML = `
        <div class="why-box">
          <div class="why-pat">${escapeHTML(info.pattern)}</div>
          <div class="why-desc">${escapeHTML(info.desc)}</div>
          <div class="why-meta">${escapeHTML(info.meta)}</div>
          <div class="why-links">
            <a href="https://slopsans.vercel.app/benchmarks/" target="_blank" rel="noopener">Slop Sans rules ↗</a>
            <a href="https://github.com/blader/humanizer/blob/main/SKILL.md" target="_blank" rel="noopener">Humanizer guide ↗</a>
          </div>
        </div>
      `;
    }
    const ignoreBtnHTML = category !== "AI-style passage" ? `<button class="btn ghost" data-act="ignore">Ignore</button>` : "";
    const actionsHTML = expanded
      ? `<button class="btn primary" data-act="x">See similar X posts</button>${ignoreBtnHTML}`
      : `<button class="btn primary" data-act="why">Why is this slop?</button><button class="btn ghost" data-act="x">See similar X posts</button>${ignoreBtnHTML}`;

    cardEl.innerHTML = `
      <div class="hdr">
        <span class="mark">D</span>
        <span class="hdr-title">${escapeHTML(category)}</span>
        <span class="${tagClass}">${escapeHTML(certainty)}</span>
        <button class="close" data-act="close" aria-label="Close">×</button>
      </div>
      <div class="chip">${escapeHTML(phrase)}</div>
      ${whyHTML}
      <div class="actions">${actionsHTML}</div>
    `;
    cardEl.querySelector('[data-act="close"]').onclick = () => hideCard();
    const whyBtn = cardEl.querySelector('[data-act="why"]');
    if (whyBtn) {
      whyBtn.onclick = () => showReadOnlyCard({
        category, certainty, phrase, searchQuery, blockCount, passageScore, expanded: true, anchorRect,
      });
    }
    cardEl.querySelector('[data-act="x"]').onclick = () => {
      window.open(`https://x.com/search?q=${encodeURIComponent(`"${xQuery}"`)}&f=live`, "_blank", "noopener");
      hideCard();
    };
    const igBtn = cardEl.querySelector('[data-act="ignore"]');
    if (igBtn) igBtn.onclick = () => addIgnoredPhrase(phrase);
    positionCard(anchorRect, expanded);
  }

  function sentenceBounds(text, start, end) {
    const para = paragraphBounds(text, start, end);
    const slice = text.slice(para.start, para.end);
    const re = /[^.!?\n]+[.!?]*/g;
    let uStart = null, uEnd = null;
    let m;
    while ((m = re.exec(slice))) {
      const s = para.start + m.index;
      const e = s + m[0].length;
      if (e > start && s < end) {
        if (uStart === null) uStart = s;
        uEnd = e;
      }
    }
    if (uStart === null) return para;
    let s = uStart;
    while (s < uEnd && /\s/.test(text[s])) s++;
    let e = uEnd;
    while (e > s && /\s/.test(text[e - 1])) e--;
    return { start: s, end: e };
  }

  function paragraphBounds(text, start, end) {
    let s = text.lastIndexOf("\n", Math.max(0, start - 1));
    s = s === -1 ? 0 : s + 1;
    let e = text.indexOf("\n", end);
    e = e === -1 ? text.length : e;
    while (e > s && (text[e - 1] === "\r" || text[e - 1] === "\n")) e--;
    return { start: s, end: e };
  }

  function openEditableFromWidget() {
    if (!textareaBadge) return;
    const { el, text, matches } = textareaBadge;
    const first = matches[0];
    const start = first ? first.start : 0;
    const end = first ? first.end : text.length;
    const phrase = first ? text.slice(first.start, first.end) : null;
    showEditablePreview({
      el,
      text,
      start,
      end,
      phrase,
      anchorRect: widgetEl.getBoundingClientRect(),
    });
  }

  function showEditablePreview({ el, text, start, end, phrase, anchorRect }) {
    cardState = { kind: "editable", pinned: false, el, text, start, end, phrase, anchorRect };
    const sBounds = sentenceBounds(text, start, end);
    const pBounds = paragraphBounds(text, start, end);
    const sameScope = sBounds.start === pBounds.start && sBounds.end === pBounds.end;
    const title = phrase ? "Clarity · AI cliché" : "Tone · AI-style";
    const body = phrase
      ? `<div class="chip">${escapeHTML(phrase)}</div>`
      : `<div class="reason">AI-style passage detected in this field.</div>`;
    const ignoreEditHTML = phrase ? `<button class="btn ghost" data-act="ignore">Ignore</button>` : "";
    const buttons = phrase && !sameScope
      ? `<button class="btn primary" data-act="sentence">De-slopify sentence</button><button class="btn ghost" data-act="paragraph">Entire paragraph</button>${ignoreEditHTML}`
      : `<button class="btn primary" data-act="paragraph">${sameScope ? "De-slopify sentence" : "De-slopify paragraph"}</button>${ignoreEditHTML}`;

    cardEl.innerHTML = `
      <div class="hdr">
        <span class="mark">D</span>
        <span class="hdr-title">${title}</span>
        <button class="close" data-act="close" aria-label="Close">×</button>
      </div>
      ${body}
      <div class="actions">${buttons}</div>
    `;
    cardEl.querySelector('[data-act="close"]').onclick = () => hideCard();
    const sBtn = cardEl.querySelector('[data-act="sentence"]');
    if (sBtn) sBtn.onclick = () => runRewrite({ el, text, start, end, scope: "sentence", anchorRect });
    const pBtn = cardEl.querySelector('[data-act="paragraph"]');
    if (pBtn) pBtn.onclick = () => runRewrite({ el, text, start, end, scope: "paragraph", anchorRect });
    const igBtn = cardEl.querySelector('[data-act="ignore"]');
    if (igBtn && phrase) igBtn.onclick = () => addIgnoredPhrase(phrase);
    positionCard(anchorRect, false);
  }

  function runRewrite({ el, text, start, end, scope, anchorRect }) {
    const pBounds = paragraphBounds(text, start, end);
    const tBounds = scope === "sentence" ? sentenceBounds(text, start, end) : pBounds;
    const original = text.slice(tBounds.start, tBounds.end);
    const context = scope === "sentence" ? text.slice(pBounds.start, pBounds.end) : null;
    const flaggedPhrases = detector.matches(original).map((m) => original.slice(m.start, m.end));

    const requestId = Math.random().toString(36).slice(2);
    cardState = { kind: "loading", pinned: true, requestId, el, text, tBounds, original, scope, anchorRect };
    const snippet = original.length > 96 ? original.slice(0, 96) + "…" : original;

    cardEl.innerHTML = `
      <div class="hdr">
        <span class="mark">D</span>
        <span class="hdr-title">Rewriting ${scope}…</span>
        <span class="tag muted">Claude</span>
        <button class="close" data-act="close" aria-label="Close">×</button>
      </div>
      <div class="spinner-row"><span class="spin"></span><span>${escapeHTML(snippet)}</span></div>
      <div class="actions"><button class="btn ghost" data-act="close">Cancel</button></div>
    `;
    cardEl.querySelectorAll('[data-act="close"]').forEach((b) => (b.onclick = () => hideCard()));
    positionCard(anchorRect, false);

    chrome.runtime.sendMessage(
      { type: "rewrite", text: original, scope, flaggedPhrases, surroundingContext: context },
      (res) => {
        if (!cardState || cardState.requestId !== requestId) return;
        if (!res || !res.ok) {
          showRewriteError(res?.error || "Rewrite failed.", { el, text, start, end, scope, anchorRect });
          return;
        }
        showRewriteReady({
          el,
          tBounds,
          original,
          scope,
          suggestion: res.text,
          reason: res.reason,
          anchorRect,
          retryParams: { el, text, start, end, scope, anchorRect },
        });
      }
    );
  }

  function showRewriteReady({ el, tBounds, original, scope, suggestion, reason, anchorRect, retryParams }) {
    const remaining = detector.matches(suggestion).length;
    const badgeClass = remaining === 0 ? "tag clean" : "tag";
    const badgeText = remaining === 0 ? "Clean" : `${remaining} cue${remaining === 1 ? "" : "s"} left`;
    cardState = { kind: "ready", pinned: true, anchorRect };

    cardEl.innerHTML = `
      <div class="hdr">
        <span class="mark">D</span>
        <span class="hdr-title">Suggested ${scope}</span>
        <span class="${badgeClass}">${badgeText}</span>
        <button class="close" data-act="close" aria-label="Close">×</button>
      </div>
      ${reason ? `<div class="reason">${escapeHTML(reason)}</div>` : ""}
      <div class="suggestion ${remaining > 0 ? "warn" : ""}">${escapeHTML(suggestion)}</div>
      <div class="actions">
        <button class="btn primary" data-act="accept">Accept</button>
        <button class="btn ghost" data-act="copy">Copy</button>
        <button class="btn ghost" data-act="retry">Retry</button>
      </div>
      <div class="status" id="deslop-status"></div>
    `;
    cardEl.querySelector('[data-act="close"]').onclick = () => hideCard();
    cardEl.querySelector('[data-act="retry"]').onclick = () => runRewrite(retryParams);
    cardEl.querySelector('[data-act="copy"]').onclick = async () => {
      await navigator.clipboard.writeText(suggestion).catch(() => {});
      const st = cardEl.querySelector("#deslop-status");
      if (st) st.textContent = "Copied to clipboard.";
    };
    cardEl.querySelector('[data-act="accept"]').onclick = () => {
      const ok = replaceInDOM(el, tBounds, original, suggestion);
      if (ok) {
        hideCard();
        scheduleScan(40);
      } else {
        navigator.clipboard.writeText(suggestion).catch(() => {});
        const st = cardEl.querySelector("#deslop-status");
        if (st) st.textContent = "Original text changed — copied to clipboard.";
      }
    };
    positionCard(anchorRect, true);
  }

  function showRewriteError(message, retryParams) {
    cardState = { kind: "error", pinned: true, anchorRect: retryParams.anchorRect };
    cardEl.innerHTML = `
      <div class="hdr">
        <span class="mark">D</span>
        <span class="hdr-title">Could not rewrite</span>
        <button class="close" data-act="close" aria-label="Close">×</button>
      </div>
      <div class="reason">${escapeHTML(message)}</div>
      <div class="actions">
        <button class="btn primary" data-act="retry">Retry</button>
        <button class="btn ghost" data-act="close">Dismiss</button>
      </div>
    `;
    cardEl.querySelectorAll('[data-act="close"]').forEach((b) => (b.onclick = () => hideCard()));
    cardEl.querySelector('[data-act="retry"]').onclick = () => runRewrite(retryParams);
    positionCard(retryParams.anchorRect, false);
  }

  function replaceInDOM(el, tBounds, expectedOriginal, replacement) {
    if (el.tagName === "TEXTAREA") {
      const cur = el.value;
      let s = tBounds.start, e = tBounds.end;
      if (cur.slice(s, e) !== expectedOriginal) {
        const idx = cur.indexOf(expectedOriginal);
        if (idx === -1) return false;
        s = idx;
        e = idx + expectedOriginal.length;
      }
      el.focus();
      el.setRangeText(replacement, s, e, "end");
      el.dispatchEvent(new Event("input", { bubbles: true }));
      return true;
    }
    if (el.isContentEditable) {
      const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
      let full = "";
      const segs = [];
      let n;
      while ((n = walker.nextNode())) {
        const start = full.length;
        full += n.nodeValue;
        segs.push({ node: n, start, end: full.length });
      }
      const idx = full.indexOf(expectedOriginal);
      if (idx === -1) return false;
      const range = buildRange(segs, idx, idx + expectedOriginal.length);
      if (!range) return false;
      el.focus();
      const sel = window.getSelection();
      sel.removeAllRanges();
      sel.addRange(range);
      document.execCommand("insertText", false, replacement);
      return true;
    }
    return false;
  }

  function hitTestHover(clientX, clientY) {
    if (!enabled || cardState?.pinned) return;
    if (cardEl && cardEl.style.display === "block") {
      const cr = cardEl.getBoundingClientRect();
      if (clientX >= cr.left - 10 && clientX <= cr.right + 10 && clientY >= cr.top - 10 && clientY <= cr.bottom + 10) {
        cancelHide();
        return;
      }
    }

    for (const entry of editableEntries) {
      for (const r of entry.range.getClientRects()) {
        if (clientX >= r.left - 2 && clientX <= r.right + 2 && clientY >= r.top - 3 && clientY <= r.bottom + 4) {
          cancelHide();
          showEditablePreview({
            el: entry.element,
            text: entry.text,
            start: entry.start,
            end: entry.end,
            phrase: entry.phrase,
            anchorRect: r,
          });
          return;
        }
      }
    }

    for (const entry of readOnlyEntries) {
      for (const r of entry.range.getClientRects()) {
        if (clientX >= r.left - 2 && clientX <= r.right + 2 && clientY >= r.top - 3 && clientY <= r.bottom + 4) {
          cancelHide();
          showReadOnlyCard({
            category: entry.category,
            certainty: entry.certainty,
            phrase: entry.phrase,
            searchQuery: entry.phrase,
            blockCount: entry.blockCount,
            passageScore: entry.passageScore,
            expanded: false,
            anchorRect: r,
          });
          return;
        }
      }
    }

    if (cardState) scheduleHide();
  }

  let rafScroll = 0;
  function onScrollOrResize() {
    if (!enabled) return;
    if (cardState && !cardState.pinned) hideCard();
    if (!rafScroll) {
      rafScroll = requestAnimationFrame(() => {
        rafScroll = 0;
        renderPassageOrbs();
        updateEditableWidget();
      });
    }
  }

  async function boot() {
    const stored = await chrome.storage.local.get({ enabled: true, color: "orange", ignoredPhrases: [] });
    enabled = stored.enabled !== false;
    colorKey = stored.color || "orange";
    ignoredSet = new Set((stored.ignoredPhrases || []).map(normPhrase));
    applyColorTheme();

    const url = chrome.runtime.getURL("data/slop-data.json");
    const res = await fetch(url);
    const data = await res.json();
    detector = DeslopDetector.createDetector(data);

    chrome.runtime.sendMessage({ type: "heartbeat", active: enabled }).catch(() => {});
    chrome.runtime.sendMessage({ type: "getIgnored" }, (resp) => {
      if (resp?.ignored?.length) {
        for (const p of resp.ignored) ignoredSet.add(normPhrase(p));
        if (enabled) scanPage();
      }
    });

    if (enabled) scanPage();

    const observer = new MutationObserver((mutations) => {
      if (!enabled) return;
      for (const m of mutations) {
        if (m.target?.tagName === "DESLOPIFY-ROOT") continue;
        scheduleScan(160);
        return;
      }
    });
    observer.observe(document.documentElement, { childList: true, subtree: true, characterData: true });

    let moveRaf = 0;
    let lastX = 0, lastY = 0;
    document.addEventListener("mousemove", (e) => {
      lastX = e.clientX;
      lastY = e.clientY;
      if (!moveRaf) {
        moveRaf = requestAnimationFrame(() => {
          moveRaf = 0;
          hitTestHover(lastX, lastY);
        });
      }
    }, { passive: true });

    document.addEventListener("keydown", (e) => {
      if (e.key === "Escape" && cardState) hideCard();
    });
    document.addEventListener("focusin", () => updateEditableWidget(), true);
    document.addEventListener("focusout", () => setTimeout(updateEditableWidget, 50), true);
    document.addEventListener("input", (e) => {
      if (isEditableEl(e.target)) {
        updateEditableWidget();
        scheduleScan(150);
      }
    }, true);
    window.addEventListener("scroll", onScrollOrResize, { passive: true, capture: true });
    window.addEventListener("resize", onScrollOrResize, { passive: true });

    chrome.storage.onChanged.addListener((changes, area) => {
      if (area !== "local") return;
      if (changes.color) {
        colorKey = changes.color.newValue || "orange";
        applyColorTheme();
      }
      if (changes.enabled) {
        enabled = changes.enabled.newValue !== false;
        if (enabled) scanPage();
        else clearHighlights();
      }
      if (changes.ignoredPhrases) {
        ignoredSet = new Set((changes.ignoredPhrases.newValue || []).map(normPhrase));
        if (enabled) scanPage();
      }
    });

    chrome.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
      if (msg.type === "getStats") {
        const taCount = textareaBadge?.el?.tagName === "TEXTAREA" ? textareaBadge.matches.length : 0;
        sendResponse({
          phrases: readOnlyEntries.length + editableEntries.length + taCount,
          passages: passageEntries.length,
        });
      }
    });
  }

  boot().catch(() => {});
})();
