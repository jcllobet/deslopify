(() => {
  const CONTRAST_NOT_JUST = [
    ["it's", "it's"], ["it is", "it is"], ["is", "it is"],
    ["it's", "it is"], ["it is", "it's"], ["is", "it's"],
  ];
  const CONTRAST_SEPS = [", ", ". ", " — "];
  const CONTRAST_TEMPLATES = [
    ["you don't need more ", ", you need"],
    ["that's where ", " comes into play"],
    ["this is where ", " comes into play"],
    ["where ", " comes into play"],
    ["stop ", ", start"],
    ["stop ", " and start"],
    ["it's not about ", ", it's about"],
    ["it's not about ", ". it's about"],
    ["this isn't ", ", it's"],
    ["it's not ", ", it's"],
    ["it's not ", ". it's"],
  ];

  const CATEGORY_PRIORITY = {
    "Contrast cliché": 4,
    "Signature cue": 3,
    "AI cliché": 2,
    "AI word pair": 1,
  };

  function canonical(code) {
    if (code >= 0x41 && code <= 0x5A) return code + 0x20;
    if ((code >= 0x61 && code <= 0x7A) || (code >= 0x30 && code <= 0x39)
      || code === 0x20 || code === 0x2C || code === 0x2E || code === 0x2D
      || code === 0x3F || code === 0x21 || code === 0x3A || code === 0x2014 || code === 0x27) {
      return code;
    }
    if (code === 0x2019) return 0x27;
    return -1;
  }

  function isLetter(code) {
    return (code >= 0x41 && code <= 0x5A) || (code >= 0x61 && code <= 0x7A);
  }

  function isGap(code) {
    return (code >= 0x61 && code <= 0x7A) || code === 0x20 || code === 0x2D || code === 0x27;
  }

  function toUnits(str) {
    const out = new Int32Array(str.length);
    for (let i = 0; i < str.length; i++) out[i] = canonical(str.charCodeAt(i));
    return out;
  }

  function createDetector(data) {
    const guards = new Map();
    const patterns = new Map();

    const addPattern = (p) => {
      const first = p.prefix[0];
      if (!patterns.has(first)) patterns.set(first, []);
      patterns.get(first).push(p);
    };

    for (const cue of data.cues) {
      const units = toUnits(cue);
      const lastCode = cue.charCodeAt(cue.length - 1);
      if (isLetter(lastCode)) {
        const first = units[0];
        if (!guards.has(first)) guards.set(first, []);
        guards.get(first).push(units);
      }
      addPattern({ prefix: units, minGap: 0, maxGap: 0, suffix: new Int32Array(0), category: "Signature cue" });
    }
    for (const [pre, suf] of CONTRAST_NOT_JUST) {
      for (const sep of CONTRAST_SEPS) {
        addPattern({
          prefix: toUnits(pre + " not just "),
          minGap: 1,
          maxGap: 32,
          suffix: toUnits(sep + suf),
          category: "Contrast cliché",
        });
      }
    }
    for (const [pre, suf] of CONTRAST_TEMPLATES) {
      addPattern({
        prefix: toUnits(pre),
        minGap: 2,
        maxGap: 28,
        suffix: toUnits(suf),
        category: "Contrast cliché",
      });
    }

    // Build flat prefix trie for O(match length) dictionary scanning.
    const trie = [{ children: new Map(), category: null }];
    const insertWord = (word, category) => {
      const units = toUnits(word);
      if (units.length > 64) return;
      let node = 0;
      for (let i = 0; i < units.length; i++) {
        const u = units[i];
        let next = trie[node].children.get(u);
        if (next === undefined) {
          next = trie.length;
          trie.push({ children: new Map(), category: null });
          trie[node].children.set(u, next);
        }
        node = next;
      }
      trie[node].category = category;
    };
    for (const w of data.cliches) insertWord(w, "AI cliché");
    for (const w of data.learned) insertWord(w, "AI word pair");

    // Passage scorer (EcoGPT-distilled ss03 linear model).
    const rankWeights = data.rank.weights;
    const rankThreshold = data.rank.threshold;
    let rankMaxLen = 0;
    for (const k in rankWeights) {
      if (k.length > rankMaxLen) rankMaxLen = k.length;
    }

    function matches(text) {
      const n = text.length;
      if (n === 0) return [];
      const keys = new Int32Array(n);
      const letter = new Uint8Array(n);
      for (let i = 0; i < n; i++) {
        const c = text.charCodeAt(i);
        keys[i] = canonical(c);
        letter[i] = isLetter(c) ? 1 : 0;
      }
      const marked = new Array(n).fill(null);

      const matchesSeq = (seq, start) => {
        if (start + seq.length > n) return false;
        for (let o = 0; o < seq.length; o++) {
          if (keys[start + o] !== seq[o] || marked[start + o] !== null) return false;
        }
        return true;
      };

      // Pass 1: cues & contrast templates
      for (let i = 0; i < n; ) {
        const first = keys[i];
        if (first < 0 || (i > 0 && letter[i - 1] && letter[i])) { i++; continue; }
        const gs = guards.get(first);
        let guarded = false;
        if (gs) {
          for (let g = 0; g < gs.length; g++) {
            const cue = gs[g];
            if (matchesSeq(cue, i)) {
              const after = i + cue.length;
              if (after + 1 < n && keys[after] === 0x20 && letter[after + 1]) {
                guarded = true;
                break;
              }
            }
          }
        }
        if (guarded) { i++; continue; }
        const pats = patterns.get(first);
        let step = 1;
        if (pats) {
          outer: for (let p = 0; p < pats.length; p++) {
            const pat = pats[p];
            if (!matchesSeq(pat.prefix, i)) continue;
            const gapStart = i + pat.prefix.length;
            for (let len = pat.minGap; len <= pat.maxGap; len++) {
              if (gapStart + len > n) break;
              if (len > 0 && !isGap(keys[gapStart + len - 1])) break;
              if (!matchesSeq(pat.suffix, gapStart + len)) continue;
              const end = gapStart + len + pat.suffix.length;
              if (end < n && letter[end]) {
                step = end - i;
                break outer;
              }
              for (let k = i; k < end; k++) marked[k] = pat.category;
              step = end - i;
              break outer;
            }
          }
        }
        i += step;
      }

      // Pass 2: trie dictionary scan
      for (let i = 0; i < n; ) {
        if (marked[i] !== null || (i > 0 && letter[i - 1])) { i++; continue; }
        const first = keys[i];
        let node = first >= 0 ? trie[0].children.get(first) : undefined;
        if (node === undefined) { i++; continue; }
        let longestLen = 0;
        let longestCat = null;
        if (trie[node].category) {
          longestLen = 1;
          longestCat = trie[node].category;
        }
        let pos = i + 1;
        while (pos < n && marked[pos] === null) {
          const u = keys[pos];
          const next = u >= 0 ? trie[node].children.get(u) : undefined;
          if (next === undefined) break;
          node = next;
          pos++;
          if (trie[node].category) {
            longestLen = pos - i;
            longestCat = trie[node].category;
          }
        }
        if (longestLen === 0) { i++; continue; }
        const end = i + longestLen;
        if (end < n && letter[end]) {
          i += longestLen;
          continue;
        }
        for (let k = i; k < end; k++) marked[k] = longestCat;
        i += longestLen;
      }

      const out = [];
      let start = -1;
      let dominant = "AI cliché";
      for (let i = 0; i <= n; i++) {
        const cat = i < n ? marked[i] : null;
        if (cat !== null) {
          if (start === -1) {
            start = i;
            dominant = cat;
          } else if (CATEGORY_PRIORITY[cat] > CATEGORY_PRIORITY[dominant]) {
            dominant = cat;
          }
        } else if (start !== -1) {
          out.push({ start, end: i, category: dominant });
          start = -1;
        }
      }
      return out;
    }

    function scorePassage(input) {
      const trimmed = input.trim();
      if (!trimmed) return { kind: "tooShort", words: 0 };
      const rawWords = trimmed.split(/\s+/);
      if (rawWords.length < 45) return { kind: "tooShort", words: rawWords.length };
      const cleaned = rawWords
        .slice(0, 160)
        .join(" ")
        .replaceAll("’", "'")
        .replace(/[0-9]+/g, "0")
        .replace(/[^a-zA-Z0 ,.'?!:;-]+/g, " ")
        .replace(/ +/g, " ")
        .trim();
      if (cleaned.length > 8000 || cleaned.split(" ").length < 40) {
        return { kind: "unavailable" };
      }
      const padded = " " + cleaned + " ";
      let total = 0;
      const len = padded.length;
      for (let s = 0; s < len; s++) {
        const limit = Math.min(s + rankMaxLen, len);
        for (let e = s + 1; e <= limit; e++) {
          const w = rankWeights[padded.slice(s, e)];
          if (w !== undefined) total += w;
        }
      }
      return { kind: "scored", score: total, strongSignal: total >= rankThreshold };
    }

    function phraseCertainty(category, blockCount, passageFlagged) {
      const boosted = passageFlagged || blockCount >= 3;
      if (category === "Contrast cliché" || category === "Signature cue") return "Very high";
      if (category === "AI cliché") return boosted ? "Very high" : "High";
      return boosted ? "High" : "Moderate";
    }

    function passageCertainty(score) {
      if (score >= 3000) return "Very high";
      if (score >= 2000) return "High";
      return "Moderate";
    }

    return { matches, scorePassage, phraseCertainty, passageCertainty };
  }

  if (typeof module !== "undefined" && module.exports) {
    module.exports = { createDetector };
  } else {
    globalThis.DeslopDetector = { createDetector };
  }
})();
