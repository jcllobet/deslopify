#!/usr/bin/env python3
"""Compile DeslopCore phrase rules and EcoGPT-distilled rank.json into chrome-extension/data/slop-data.json."""

import json
import math
import re
from collections import Counter
from itertools import product
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
RESOURCES = ROOT / "Sources/DeslopCore/Resources"
OUT = ROOT / "chrome-extension/data/slop-data.json"

CUES = [
    "here's the thing",
    "the best part?",
    "the best part",
    "read that again",
    "buckle up",
    "let's dive in",
    "the good news",
    "the bad news",
    "let that sink in",
    "here's the catch",
    "the bottom line",
    "the key takeaway",
    "the takeaway",
    "think again",
    "picture this",
    "imagine this",
    "full stop",
]


def learned_pairs(training: str) -> set[str]:
    pairs: set[str] = set()
    for block in training.strip().split("\n\n"):
        rows = [line.split() for line in block.splitlines()]
        labels = [r[0] for r in rows]

        def weights(values):
            counts = Counter(zip(labels, values))
            size = len(set(values))
            pos_total = labels.count("+")
            neg_total = labels.count("-")
            out = {}
            for v in values:
                if v in out:
                    continue
                p_pos = (counts["+", v] + 1) / (pos_total + size)
                p_neg = (counts["-", v] + 1) / (neg_total + size)
                out[v] = math.log(p_pos / p_neg)
            return out

        left = weights([r[1] for r in rows])
        right = weights([r[2] for r in rows])
        for (a, x), (b, y) in product(left.items(), right.items()):
            if x + y >= 1.1:
                pairs.add(f"{a} {b}")
    return pairs


def expand(line: str):
    parts = re.split(r"[{}]", line)
    for combo in product(*(p.split("|") for p in parts)):
        yield "".join(combo)


def main():
    cues_set = set(CUES)
    learned = learned_pairs((RESOURCES / "training.txt").read_text()) - cues_set

    words: set[str] = set()
    for name in ("mined.txt", "cues.txt"):
        words.update(line for line in (RESOURCES / name).read_text().splitlines() if line)
    for line in (RESOURCES / "phrases.txt").read_text().splitlines():
        if line:
            words.update(expand(line))
    words -= cues_set
    words -= learned

    # Mirror HarfBuzz 64-glyph context cap so benchmarks stay exact.
    cliches = sorted(w for w in words if len(w) <= 64)
    learned_list = sorted(w for w in learned if len(w) <= 64)

    rank = json.loads((RESOURCES / "rank.json").read_text())
    payload = {
        "cues": CUES,
        "cliches": cliches,
        "learned": learned_list,
        "rank": rank,
    }
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(json.dumps(payload, separators=(",", ":"), ensure_ascii=False))
    print(f"Wrote {OUT} ({OUT.stat().st_size / 1024:.0f} KB): {len(cliches)} cliches, {len(learned_list)} learned, {len(rank['weights'])} rank weights")


if __name__ == "__main__":
    main()
