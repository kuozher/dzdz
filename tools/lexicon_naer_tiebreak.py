#!/usr/bin/env python3
"""同分詞條的先後改依國教院《通用詞頻表》排列（就地改寫 lexicon.tsv，不改任何分數）。

詞庫索引依分數排序、同分時維持 TSV 的列順序（tools/lexicon_binary.py 與 InMemoryLexiconIndex 皆為穩定排序），
所以同分候選誰排前面，原本取決於小麥詞庫資料列的位置，沒有依據（例：ㄔㄨˇ「楚」與「處」同分，楚在前）。
做法參考千秋輸入法：只把國教院詞頻當同分時的第二排序鍵，不混入分數
（tools/lexicon_naer_reweight.py 直接混入分數會因複合詞吸走單字詞頻而退步，見 doc/bigram_study.md；該腳本已於 2026-11-10 移除，可從 git 歷史找回）。

規則：依「無調讀音＋分數」分組（完整讀音的同分組必為其子集，因此兩種索引的同分順序都會跟著改），
組內各列留在原來的位置，只把內容依「書面語與口語每百萬詞頻平均」由高到低重新填回；國教院沒有的詞視為 0，
彼此維持原順序。重複執行結果不變。

詞頻來源：國家教育研究院《通用詞頻表》定稿1141208，CC BY 4.0（依千秋輸入法專案取得之國教院公文說明）。
https://coct.naer.edu.tw/page.jsp?ID=41 下載 xlsx 後轉成 TSV（詞<TAB>書面語每百萬<TAB>口語每百萬<TAB>新聞每百萬），
預設放在 ~/SmoothInputData/corpora/naer/frequency.tsv（repo 外）。

用法：python3 -I tools/lexicon_naer_tiebreak.py [--naer <frequency.tsv>] [--check]
--check：只回報會移動幾列，不寫檔。
"""

from __future__ import annotations

import argparse
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LEXICON = ROOT / "Packages/SmoothInputCore/LexiconSource/lexicon.tsv"
DEFAULT_NAER = Path.home() / "SmoothInputData/corpora/naer/frequency.tsv"
TONES = "ˊˇˋ˙ˉ"


def load_naer(path: Path) -> dict[str, float]:
    frequency: dict[str, float] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        if line.startswith("#"):
            continue
        cols = line.split("\t")
        frequency[cols[0]] = max(frequency.get(cols[0], 0.0), (float(cols[1]) + float(cols[2])) / 2)
    return frequency


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--naer", type=Path, default=DEFAULT_NAER)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()

    naer = load_naer(args.naer.expanduser())
    lines = LEXICON.read_text(encoding="utf-8").split("\n")
    groups: dict[tuple[str, str], list[int]] = defaultdict(list)
    for index, line in enumerate(lines):
        if not line or line.startswith("#"):
            continue
        cols = line.split("\t")
        if len(cols) < 3:
            continue
        toneless = "".join(ch for ch in cols[0] if ch not in TONES)
        groups[(toneless, cols[2])].append(index)

    moved = 0
    changed_groups = 0
    for positions in groups.values():
        if len(positions) < 2:
            continue
        rows = [lines[i] for i in positions]
        ordered = sorted(rows, key=lambda row: -naer.get(row.split("\t")[1], 0.0))  # 穩定排序：同頻率維持原順序
        if ordered != rows:
            changed_groups += 1
            moved += sum(1 for a, b in zip(rows, ordered) if a != b)
            for i, row in zip(positions, ordered):
                lines[i] = row

    print(f"同分組 {sum(1 for p in groups.values() if len(p) > 1)}；重新排列 {changed_groups} 組、{moved} 列")
    if not args.check:
        LEXICON.write_text("\n".join(lines), encoding="utf-8")
        print(f"已寫回 {LEXICON}")


if __name__ == "__main__":
    main()
