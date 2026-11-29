#!/usr/bin/env python3
"""簡拼片語表：詞庫沒有、但兩個詞常連在一起出現的片語（在這個、過程中、要不要），供聲母簡拼找得到。

來源：twngrams（臺灣華語網路語料詞 1／2-gram，以不同網站數計次，CC0 1.0），
https://huggingface.co/datasets/taiwan-corpora/twngrams
- 片語 = 2-gram 兩詞相接，2～4 字、全為漢字、兩個詞都在本專案詞庫、整個片語不在詞庫；次數 ≥ MIN_COUNT。
- 「的」開頭（的方法）是斷在詞中間的片段，略過；含無詞頻字形（簡體、異體）的略過；網頁版型雜訊略過。
- 讀音：兩個詞各取詞庫中分數最高的讀音相接。
- 分數：以同時出現在 twngrams 1-gram 與詞庫的詞做線性迴歸，把網站數換算成詞庫分數（log10），再加 OFFSET。

用法：
    python3 -I tools/build_abbrev_phrases.py [--twngrams ~/SmoothInputData/corpora/twngrams] [-o <輸出.tsv>]
輸出 Packages/SmoothInputCore/LexiconSource/abbrev_phrases.tsv（欄位同 lexicon.tsv：reading<TAB>surface<TAB>score）。
建置外掛把它編成 abbrev_phrases.bin（與 lexicon.bin 同格式），執行期只在簡拼查詢使用（`LexiconStore` 的聲母索引），
不進完整讀音查詢：原型評測顯示片語直接併入詞庫會讓完整輸入各類別退步 1～2 個百分點。
"""

from __future__ import annotations

import argparse
import math
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LEXICON = ROOT / "Packages/SmoothInputCore/LexiconSource/lexicon.tsv"
DEFAULT_OUTPUT = ROOT / "Packages/SmoothInputCore/LexiconSource/abbrev_phrases.tsv"
DEFAULT_TWNGRAMS = Path.home() / "SmoothInputData/corpora/twngrams"
HAN = re.compile(r"^[一-鿿]+$")
MIN_COUNT = 300
OFFSET = -0.5  # 偏移 0／−0.5／−1.0／+0.3 比較：−0.5 時個人簡拼最高、舊 abbrev 類別不退步
RARE_CHAR_SCORE = -7.85
WEB_NOISE = {"留言列表", "個人部落", "人們盡情", "盡情分享", "開闊聯繫", "汽車借款", "機車借款", "年月"}


def load_lexicon():
    best: dict[str, tuple[float, str]] = {}
    char_best: dict[str, float] = {}
    for line in LEXICON.read_text(encoding="utf-8").splitlines():
        if not line or line.startswith("#"):
            continue
        cols = line.split("\t")
        if len(cols) < 3 or (len(cols) > 3 and cols[3] == "本調"):
            continue
        reading, surface, score = cols[0], cols[1], float(cols[2])
        if len(surface) == 1 and score > char_best.get(surface, -99.0):
            char_best[surface] = score
        if len(reading.split("-")) != len(surface):
            continue
        if surface not in best or score > best[surface][0]:
            best[surface] = (score, reading)
    rare = {c for c, s in char_best.items() if s <= RARE_CHAR_SCORE}
    return best, rare


def fit(twngrams: Path, best: dict[str, tuple[float, str]]) -> tuple[float, float]:
    xs, ys = [], []
    for line in (twngrams / "token_1gram.tsv").read_text(encoding="utf-8").splitlines():
        count, _, word = line.partition("\t")
        if len(word) >= 2 and word in best and int(count) >= 50:
            xs.append(math.log10(int(count)))
            ys.append(best[word][0])
    mx, my = sum(xs) / len(xs), sum(ys) / len(ys)
    slope = sum((x - mx) * (y - my) for x, y in zip(xs, ys)) / sum((x - mx) ** 2 for x in xs)
    return slope, my - slope * mx


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--twngrams", type=Path, default=DEFAULT_TWNGRAMS)
    parser.add_argument("--min-count", type=int, default=MIN_COUNT)
    parser.add_argument("--offset", type=float, default=OFFSET)
    parser.add_argument("-o", "--output", type=Path, default=DEFAULT_OUTPUT)
    args = parser.parse_args()

    twngrams = args.twngrams.expanduser()
    best, rare = load_lexicon()
    slope, intercept = fit(twngrams, best)
    phrases: dict[str, tuple[int, str]] = {}
    for line in (twngrams / "token_2gram.tsv").read_text(encoding="utf-8").splitlines():
        count_text, _, pair = line.partition("\t")
        a, _, b = pair.partition(" ")
        surface = a + b
        count = int(count_text)
        if (count < args.min_count or not 2 <= len(surface) <= 4 or not HAN.match(surface) or a == "的"
                or surface in best or a not in best or b not in best or surface in WEB_NOISE
                or any(c in rare for c in surface)):
            continue
        if surface not in phrases or count > phrases[surface][0]:
            phrases[surface] = (count, best[a][1] + "-" + best[b][1])

    rows = sorted(phrases.items(), key=lambda kv: (kv[1][1], kv[0]))
    with args.output.open("w", encoding="utf-8") as f:
        f.write("# SmoothInput 簡拼片語表，由 tools/build_abbrev_phrases.py 產生，請勿手動編輯\n")
        f.write("# 資料來源：twngrams（臺灣華語網路語料詞 n-gram），https://huggingface.co/datasets/taiwan-corpora/twngrams，CC0 1.0\n")
        f.write(f"# 分數 = {slope:.3f} × log10(網站數) + {intercept:.3f} + {args.offset}\n")
        for surface, (count, reading) in rows:
            score = slope * math.log10(count) + intercept + args.offset
            f.write(f"{reading}\t{surface}\t{score:.3f}\n")
    print(f"迴歸：分數 = {slope:.3f} × log10(網站數) + {intercept:.3f}；輸出 {len(rows)} 筆 -> {args.output}")


if __name__ == "__main__":
    main()
