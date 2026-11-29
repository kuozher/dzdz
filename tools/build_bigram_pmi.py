#!/usr/bin/env python3
"""由公開的詞層級 n-gram 資料產生 bigram（前後文加成），強度為 PMI。

來源（任選其一，皆為詞層級、不含讀音；讀音由本專案詞庫對應）：
- twngrams：臺灣華語網路語料詞 1／2-gram，以「不同網站數」計次，CC0 1.0
  https://huggingface.co/datasets/taiwan-corpora/twngrams（token_1gram.tsv、token_2gram.tsv：`次數<TAB>詞 詞`）
- chewing：新酷音 chewing_v4 static_lm.arpa（CC-100 訓練、KLD 剪枝的 unigram＋bigram，log10 機率），CC BY 4.0
  https://codeberg.org/chewing/libchewing-data/src/branch/main/dict/chewing_v4

強度 PMI = log10 P(後詞|前詞) − log10 P(後詞)：後詞接在前詞之後比平常更常見多少。
執行期分數 = min(後詞分數 + 加成 × PMI, −0.05)，與原分數取較高者（見 `BigramModel`）。
PMI 只依字面，不分讀音。只輸出可能改變結果者：
- PMI ≤ MIN_PMI 的略過（只加分、不扣分）。
- 前詞與後詞都須為本專案詞庫的詞。
- 前詞或後詞含「無詞頻字形」者略過：單字在詞庫的最高分只有底分（約 −7.9，小麥詞庫給無頻率字的分數）的字，
  多為簡體字、異體字（着、静、挙、裏、綫、臺），來源語料的簡轉繁殘留會讓它們被 PMI 抬成首選（駕着蓋過駕著）。
- 後詞在它的每個讀音下，即使用最大加成 MAX_BOOST 也贏不過該讀音首選分數者略過（減少體積）。
  後詞本身就是首選時保留：它影響整句斷詞（評測上這部分是主要效益）。

用法：
    python3 -I tools/build_bigram_pmi.py twngrams <token_1gram.tsv> <token_2gram.tsv> -o <bigram.tsv>
    python3 -I tools/build_bigram_pmi.py chewing <static_lm.arpa> -o <bigram.tsv>
資料檔與輸出預設放在 ~/SmoothInputData/corpora/（repo 外）；確定採用後再複製成 LexiconSource/bigram.tsv。
"""

from __future__ import annotations

import argparse
import math
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_LEXICON = ROOT / "Packages/SmoothInputCore/LexiconSource/lexicon.tsv"
MAX_BOOST = 2.5
MIN_PMI = 0.0
SCORE_CEILING = -0.05
RARE_CHAR_SCORE = -7.85

HEADERS = {
    "twngrams": """\
# SmoothInput bigram（同音消歧前後文加成），由 tools/build_bigram_pmi.py 產生，請勿手動編輯
# 資料來源：twngrams（臺灣華語網路語料詞 n-gram，taiwan-corpora），https://huggingface.co/datasets/taiwan-corpora/twngrams
# 授權：CC0 1.0（公眾領域貢獻）；本檔計算 PMI 並以本專案詞庫篩選
""",
    "chewing": """\
# SmoothInput bigram（同音消歧前後文加成），由 tools/build_bigram_pmi.py 產生，請勿手動編輯
# 資料來源：新酷音 chewing_v4 static_lm（libchewing-data），https://codeberg.org/chewing/libchewing-data
# 授權：CC BY 4.0（https://creativecommons.org/licenses/by/4.0/）；本檔為改作（計算 PMI 並以本專案詞庫篩選）
""",
}
COMMON_HEADER = """\
# 欄位：previous<TAB>current<TAB>strength（PMI，log10）
"""


def load_lexicon(path: Path):
    """回傳 詞 -> [(讀音, 分數)]、讀音 -> 首選分數、無詞頻字形集合"""
    readings: dict[str, dict[str, float]] = {}
    top: dict[str, float] = {}
    char_best: dict[str, float] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        if not line or line.startswith("#"):
            continue
        cols = line.split("\t")
        if len(cols) < 3:
            continue
        reading, surface, score = cols[0].replace("ˉ", ""), cols[1], float(cols[2])
        by_reading = readings.setdefault(surface, {})
        if reading not in by_reading or score > by_reading[reading]:
            by_reading[reading] = score
        if reading not in top or score > top[reading]:
            top[reading] = score
        if len(surface) == 1 and score > char_best.get(surface, -99.0):
            char_best[surface] = score
    rare = {c for c, s in char_best.items() if s <= RARE_CHAR_SCORE}
    return {s: list(r.items()) for s, r in readings.items()}, top, rare


def twngrams_pmi(unigram_path: Path, bigram_path: Path):
    """以網站數近似機率：P(w) = c(w)/N，P(b|a) = c(a b)/c(a)"""
    unigram: dict[str, int] = {}
    for line in unigram_path.read_text(encoding="utf-8").splitlines():
        count, _, word = line.partition("\t")
        if word:
            unigram[word] = int(count)
    total = sum(unigram.values())
    for line in bigram_path.read_text(encoding="utf-8").splitlines():
        count, _, pair = line.partition("\t")
        a, _, b = pair.partition(" ")
        if not b or a not in unigram or b not in unigram:
            continue
        yield a, b, math.log10(int(count) / unigram[a]) - math.log10(unigram[b] / total)


def chewing_pmi(arpa_path: Path):
    unigram: dict[str, float] = {}
    section = None
    with arpa_path.open(encoding="utf-8") as f:
        for line in f:
            line = line.rstrip("\n")
            if line.startswith("\\"):
                section = line
                continue
            if not line or section not in ("\\1-grams:", "\\2-grams:"):
                continue
            cols = line.split()
            if section == "\\1-grams:" and len(cols) >= 2:
                unigram[cols[1]] = float(cols[0])
            elif section == "\\2-grams:" and len(cols) >= 3:
                a, b = cols[1], cols[2]
                if b in unigram:
                    yield a, b, float(cols[0]) - unigram[b]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("source", choices=["twngrams", "chewing"])
    parser.add_argument("inputs", nargs="+", type=Path)
    parser.add_argument("-o", "--output", type=Path, required=True)
    parser.add_argument("--lexicon", type=Path, default=DEFAULT_LEXICON)
    args = parser.parse_args()

    readings, top, rare_chars = load_lexicon(args.lexicon)
    pairs = twngrams_pmi(*args.inputs) if args.source == "twngrams" else chewing_pmi(args.inputs[0])

    best: dict[tuple[str, str], float] = {}
    stats = {"來源詞對": 0, "PMI≤0": 0, "前詞不在詞庫": 0, "後詞不在詞庫": 0, "含無詞頻字形": 0, "永不生效": 0}
    for previous, current, pmi in pairs:
        stats["來源詞對"] += 1
        if pmi <= MIN_PMI:
            stats["PMI≤0"] += 1
            continue
        if previous not in readings:
            stats["前詞不在詞庫"] += 1
            continue
        if current not in readings:
            stats["後詞不在詞庫"] += 1
            continue
        if any(c in rare_chars for c in previous + current):
            stats["含無詞頻字形"] += 1
            continue
        if not any(min(score + MAX_BOOST * pmi, SCORE_CEILING) > top[reading] for reading, score in readings[current]):
            stats["永不生效"] += 1
            continue
        key = (previous, current)
        best[key] = max(best.get(key, 0.0), pmi)

    rows = sorted(best.items(), key=lambda kv: tuple(x.encode("utf-8") for x in kv[0]))
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.open("w", encoding="utf-8") as f:
        f.write(HEADERS[args.source] + COMMON_HEADER)
        for (previous, current), pmi in rows:
            f.write(f"{previous}\t{current}\t{pmi:.2f}\n")
    print(f"{stats}；輸出 {len(rows)} 筆 -> {args.output}")


if __name__ == "__main__":
    main()
