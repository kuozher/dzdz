#!/usr/bin/env python3
"""英文拼字建議評測集產生器（固定種子，確定性），輸出 `eval/english_eval.tsv`。

取樣來源：Leipzig Corpora Collection eng_news_2023_30K 的句子（CC BY；與詞頻來源 eng_news_2024_1M 不同批，
但同屬新聞，數字會偏樂觀）。依句中出現次數取樣不重複的目標字（常用字較多），只取詞表內、只含字母的字。

類別（打法一律小寫，比對不分大小寫）：
- en_exact：照打完整的字，目標須排第 1（對照組：不能被更正蓋掉）
- en_typo：一個錯誤（鄰鍵替換 40%、少打 25%、多打鄰鍵或重複 20%、前後對調 15%），長度 ≥3
- en_typo2：兩個錯誤，長度 ≥7
- en_prefix：只打開頭 3–5 個字母（至少少打 2 個），目標須在前 3
錯字恰好是另一個常用字（詞表分數 > AMBIGUOUS_SCORE）時丟棄：沒有上下文無法判斷。
每類約 1/4 標為 test（保留測試，每階段只看一次），其餘為 dev。

用法：
    python3 -I tools/build_english_eval.py ~/SmoothInputData/corpora/english/leipzig/eng_news_2023_30K.tar.gz
"""

from __future__ import annotations

import random
import re
import sys
import tarfile
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LEXICON = ROOT / "Packages/SmoothInputCore/LexiconSource/english.tsv"
OUTPUT = ROOT / "eval/english_eval.tsv"
SEED = 20261109
PER_CATEGORY = 400
AMBIGUOUS_SCORE = -6.0
ROWS = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
OFFSETS = [0.0, 0.5, 1.5]
CENTER = {ch: (c + OFFSETS[r], r) for r, row in enumerate(ROWS) for c, ch in enumerate(row)}
NEIGHBORS = {
    a: [b for b in CENTER if b != a and ((CENTER[a][0] - CENTER[b][0]) ** 2 + (CENTER[a][1] - CENTER[b][1]) ** 2) ** 0.5 <= 1.25]
    for a in CENTER
}


def load_lexicon() -> dict[str, float]:
    best: dict[str, float] = {}
    for line in LEXICON.read_text(encoding="utf-8").splitlines():
        if line.startswith("#") or not line:
            continue
        w, s = line.split("\t")
        k = w.lower()
        best[k] = max(best.get(k, -99.0), float(s))
    return best


def typo(word: str, rng: random.Random) -> str:
    i = rng.randrange(len(word))
    r = rng.random()
    if r < 0.40:
        return word[:i] + rng.choice(NEIGHBORS[word[i]]) + word[i + 1 :]
    if r < 0.65:
        return word[:i] + word[i + 1 :]
    if r < 0.85:
        extra = word[i] if rng.random() < 0.4 else rng.choice(NEIGHBORS[word[i]])
        return word[: i + 1] + extra + word[i + 1 :]
    if i + 1 < len(word) and word[i] != word[i + 1]:
        return word[:i] + word[i + 1] + word[i] + word[i + 2 :]
    return word[:i] + rng.choice(NEIGHBORS[word[i]]) + word[i + 1 :]


def main() -> None:
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    lexicon = load_lexicon()
    counts: Counter[str] = Counter()
    with tarfile.open(sys.argv[1], "r:gz") as tar:
        member = next(m for m in tar if m.name.endswith("-sentences.txt"))
        f = tar.extractfile(member)
        assert f is not None
        for raw in f:
            sentence = raw.decode("utf-8", "replace").split("\t", 1)[-1]
            for token in re.findall(r"[A-Za-z]+", sentence):
                key = token.lower()
                if key in lexicon:
                    counts[key] += 1

    rng = random.Random(SEED)
    population = sorted(counts)
    weights = [counts[w] for w in population]

    def sample_targets(min_len: int, n: int) -> list[str]:
        chosen: list[str] = []
        seen: set[str] = set()
        while len(chosen) < n:
            w = rng.choices(population, weights)[0]
            if len(w) >= min_len and w not in seen:
                seen.add(w)
                chosen.append(w)
        return chosen

    rows: list[tuple[str, str, str]] = []
    for w in sample_targets(1, PER_CATEGORY):
        rows.append(("en_exact", w, w))
    for category, min_len, errors in [("en_typo", 3, 1), ("en_typo2", 7, 2)]:
        made = 0
        for w in sample_targets(min_len, PER_CATEGORY * 3):
            if made >= PER_CATEGORY:
                break
            t = w
            for _ in range(errors):
                t = typo(t, rng)
            if t == w or lexicon.get(t, -99.0) > AMBIGUOUS_SCORE:
                continue
            rows.append((category, t, w))
            made += 1
    for w in sample_targets(6, PER_CATEGORY):
        n = rng.randint(3, min(5, len(w) - 2))
        rows.append(("en_prefix", w[:n], w))

    OUTPUT.parent.mkdir(parents=True, exist_ok=True)
    with OUTPUT.open("w", encoding="utf-8") as out:
        out.write("# 由 tools/build_english_eval.py 產生（固定種子）；欄位：id、category、split、typed、expected\n")
        per_cat: Counter[str] = Counter()
        for category, typed, expected in rows:
            per_cat[category] += 1
            split = "test" if per_cat[category] % 4 == 0 else "dev"
            out.write(f"{category}-{per_cat[category]:03d}\t{category}\t{split}\t{typed}\t{expected}\n")
    print(f"{len(rows)} 筆 → {OUTPUT}：{dict(per_cat)}")


if __name__ == "__main__":
    main()
