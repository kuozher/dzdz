#!/usr/bin/env python3
"""由新酷音 static_lm（libchewing-data，CC BY 4.0）產生「下一個詞預測」表 `LexiconSource/nextword.tsv`。

用法：
    python3 -I tools/build_nextword.py ~/SmoothInputData/corpora/chewing/static_lm.arpa \
        -o Packages/SmoothInputCore/LexiconSource/nextword.tsv

做法：取 ARPA 檔的 bigram（log10 P(後詞|前詞)），前後詞都必須全為漢字；每個前詞依條件機率由高到低
只留前 KEEP 個。輸出欄位 `previous<TAB>next<TAB>strength`，strength = log10 機率 + OFFSET（正值，
供 `tools/bigram_binary.py` 以 1 位元組量化，解析度約 0.03）。建置外掛把它編成 `nextword.bin`，
由 `NextWordModel` 以 mmap 載入，送出文字後依強度由高到低顯示。

評估見 `tools/nextword_eval.py`（2026-11-10：real_dev top-3 命中 13.6%，舊聯想 1.6%）。
"""

from __future__ import annotations

import argparse
import re
from collections import defaultdict
from pathlib import Path

HAN = re.compile(r"^[㐀-鿿豈-﫿]+$")
KEEP = 8
OFFSET = 8.0
MIN_STRENGTH = 0.05


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("arpa", type=Path)
    parser.add_argument("-o", "--output", type=Path, required=True)
    parser.add_argument("--keep", type=int, default=KEEP)
    args = parser.parse_args()

    by_prev: dict[str, list[tuple[float, str]]] = defaultdict(list)
    in_bigram = False
    with args.arpa.open(encoding="utf-8") as f:
        for line in f:
            if line.startswith("\\2-grams"):
                in_bigram = True
                continue
            if not in_bigram:
                continue
            if line.startswith("\\"):
                break
            cols = line.split()
            if len(cols) >= 3 and HAN.match(cols[1]) and HAN.match(cols[2]):
                by_prev[cols[1]].append((float(cols[0]), cols[2]))

    rows = 0
    with args.output.open("w", encoding="utf-8") as out:
        out.write("# SmoothInput 下一個詞預測（送出文字後的聯想詞），由 tools/build_nextword.py 產生，請勿手動編輯\n")
        out.write("# 資料來源：新酷音 chewing_v4 static_lm（libchewing-data），https://codeberg.org/chewing/libchewing-data\n")
        out.write("# 授權：CC BY 4.0（https://creativecommons.org/licenses/by/4.0/）；本檔為改作（取 bigram 條件機率，每個前詞留前 "
                  f"{args.keep} 個）\n")
        out.write(f"# 欄位：previous<TAB>next<TAB>strength（log10 P(next|previous) + {OFFSET:g}）\n")
        for prev in sorted(by_prev):
            ranked = sorted(by_prev[prev], key=lambda x: (-x[0], x[1]))[: args.keep]
            for logp, nxt in ranked:
                out.write(f"{prev}\t{nxt}\t{max(MIN_STRENGTH, logp + OFFSET):.3f}\n")
                rows += 1
    print(f"前詞 {len(by_prev)} 個、{rows} 列 → {args.output}")


if __name__ == "__main__":
    main()
