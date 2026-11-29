#!/usr/bin/env python3
"""由實機打字紀錄匯出「依時間順序的選字」，供 `LearningReplayTests` 重播學習過程（重建學習資料、比對候選名次）。

紀錄與輸出都含個人打字內容，放在 repo 外（預設 ~/SmoothInputData/）。

用法：
    python3 -I tools/typing_log_to_pick_replay.py [紀錄檔或目錄 ...] [-o 輸出 TSV]
    （未指定時讀 ~/SmoothInputData/log-*.jsonl，輸出 ~/SmoothInputData/pick_replay.tsv）
重播：
    LEARNING_REPLAY_FILE=~/SmoothInputData/pick_replay.tsv LEARNING_REPLAY_WATCH=ㄅㄧㄧ \\
        swift test -c release -Xswiftc -enable-testing --filter LearningReplayTests

欄位：ts、raw（按鍵）、out（選的字）、rank（當時名次，0 起算）、top（當時第 1 候選）。只取 kind=pick。
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from typing_log import DATA_DIR, load_records  # noqa: E402


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("logs", nargs="*", type=Path)
    parser.add_argument("-o", "--output", type=Path, default=DATA_DIR / "pick_replay.tsv")
    args = parser.parse_args()
    rows = 0
    with args.output.open("w", encoding="utf-8") as out:
        for r in load_records(args.logs or [DATA_DIR]):
            if r.get("kind") != "pick" or not r.get("raw") or not r.get("out"):
                continue
            out.write(f"{r.get('ts')}\t{r['raw']}\t{r['out']}\t{r.get('rank')}\t{r.get('top') or ''}\n")
            rows += 1
    print(f"選字 {rows} 筆 → {args.output}")


if __name__ == "__main__":
    main()
