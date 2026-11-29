#!/usr/bin/env python3
"""由實機打字紀錄產生「帶前文」的個人評測集 `my_context`，評估選字參考前文（前一次送出的文字）的效果。

紀錄與產生的評測集都含個人打字內容，一律放在 repo 外（預設 ~/SmoothInputData/）。

用法：
    python3 -I tools/typing_log_to_context_eval.py [紀錄檔或目錄 ...] [-o 輸出 TSV]
    （未指定時讀 ~/SmoothInputData/log-*.jsonl，輸出 ~/SmoothInputData/my_context.tsv）
評測（第 6 欄 context 為前文；EVAL_NO_CONTEXT=1 時忽略前文，作為對照）：
    EVAL_EXTRA_FILE=~/SmoothInputData/my_context.tsv swift test -c release -Xswiftc -enable-testing \\
        --filter SmoothInputCoreTests.EvaluationTests

處理方式：組字方式同 `typing_log_to_eval.py`（按鍵取第一筆 raw、答案為各筆送出串接、捨棄放棄與 ⏎ 原樣）；
前文為上一次組字送出的文字（同一輸入欄位類別、間隔不超過 CONTEXT_GAP 秒，且結尾為漢字），取最後 8 個字。
沒有前文的組字不列入（有無前文結果相同）。相同（前文最後 4 字, 按鍵, 答案）只留一筆。
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from typing_log import DATA_DIR, HAN, final_text, group_compositions, is_scorable, load_records  # noqa: E402

CONTEXT_GAP = 60


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("logs", nargs="*", type=Path)
    parser.add_argument("-o", "--output", type=Path, default=DATA_DIR / "my_context.tsv")
    args = parser.parse_args()

    groups = group_compositions(load_records(args.logs or [DATA_DIR]))
    rows: list[tuple[str, str, str]] = []
    seen: set[tuple[str, str, str]] = set()
    previous: tuple[str, float, object] | None = None  # (送出文字, 結束時間, 欄位)
    for group in groups:
        start, end = group[0].get("ts") or 0, group[-1].get("ts") or 0
        field = group[0].get("field")
        text = final_text(group)
        if is_scorable(group) and previous is not None:
            context, previous_end, previous_field = previous
            if start - previous_end <= CONTEXT_GAP and field == previous_field and context and HAN.match(context[-1]):
                keys, expected = group[0].get("raw", ""), text
                key = (context[-4:], keys, expected)
                if key not in seen:
                    seen.add(key)
                    rows.append((keys, expected, context[-8:]))
        kinds = {r.get("kind") for r in group}
        previous = None if "abandon" in kinds else (text, end, field)

    with args.output.open("w", encoding="utf-8") as out:
        out.write("id\tcategory\tkeys\texpected\tnote\tcontext\n")
        for index, (keys, expected, context) in enumerate(rows, 1):
            out.write(f"my_context-{index:04d}\tmy_context\t{keys}\t{expected}\t\t{context}\n")
    print(f"組字 {len(groups)} 次 → 帶前文的評測 {len(rows)} 筆：{args.output}")


if __name__ == "__main__":
    main()
