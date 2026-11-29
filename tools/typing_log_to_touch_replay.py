#!/usr/bin/env python3
"""由實機打字紀錄產生「觸控重播」評測檔，供 `TouchReplayTests` 依時間順序重打、比較觸控各機適應開關。

紀錄含個人打字內容，輸出一律放在 repo 外（預設 ~/SmoothInputData/touch_replay.tsv）。

用法：
    python3 -I tools/typing_log_to_touch_replay.py [紀錄檔或目錄 ...] [-o 輸出 TSV]
評測（約數分鐘）：
    TOUCH_REPLAY_FILE=~/SmoothInputData/touch_replay.tsv swift test -c release -Xswiftc -enable-testing \\
        --filter TouchReplayTests

處理方式
--------
1. 同一次組字（cid 相同、時間相鄰）合併；只取全部以點選候選送出（kind=pick）的組字，送出文字須全為漢字；
   分段選字後按退格還原（kind=undo）會取消前一筆送出。
2. 按鍵依退格還原成最後留下的按鍵；空白鍵記為一聲 ˉ（無觸點）。含滑動（上滑／下滑）或其他功能鍵者略過。
3. 多份紀錄重疊（例如 third 含 second 全部）時依（時間、cid、按鍵）去重，再依時間排序。
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from typing_log import DATA_DIR, HAN, final_keys, final_text, group_compositions, load_records  # noqa: E402


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("inputs", nargs="*", type=Path, default=[DATA_DIR])
    parser.add_argument("-o", "--output", type=Path, default=DATA_DIR / "touch_replay.tsv")
    args = parser.parse_args()

    rows: dict[tuple, tuple] = {}
    for group in group_compositions(load_records(args.inputs)):
        if any(r.get("kind") not in ("pick", "undo") for r in group):
            continue
        expected = final_text(group)
        if not HAN.match(expected):
            continue
        keys = final_keys(group[0].get("taps", []))
        if not keys or "".join(k for k, _ in keys) != group[0].get("raw", ""):
            continue
        touches = " ".join(f"{t[0]:.3f},{t[1]:.3f}" if t else "-" for _, t in keys)
        identity = (group[0]["ts"], group[0].get("cid"), group[0].get("raw"))
        rows[identity] = (group[0]["ts"], " ".join(k for k, _ in keys), touches, expected)

    ordered = sorted(rows.values(), key=lambda row: row[0])
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.open("w", encoding="utf-8") as out:
        out.write("ts\tkeys\ttouches\texpected\n")
        for row in ordered:
            out.write("\t".join(str(v) for v in row) + "\n")
    print(f"組字 {len(ordered)} 筆 → {args.output}")


if __name__ == "__main__":
    main()
