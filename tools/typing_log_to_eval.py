#!/usr/bin/env python3
"""由鍵盤的實機打字紀錄（⚙︎ 打字紀錄 → 複製紀錄，貼到 Mac 存成 .jsonl）產生個人評測集 `my_dev`。

紀錄與產生的評測集都含個人打字內容，一律放在 repo 外（預設 ~/SmoothInputData/），不要放進 eval/ 或 git。

用法：
    python3 -I tools/typing_log_to_eval.py [紀錄檔或目錄 ...] [-o 輸出 TSV]
    （未指定時讀 ~/SmoothInputData/log-*.jsonl，輸出 ~/SmoothInputData/my_dev.tsv；多份重疊的紀錄會去重）
評測：
    EVAL_EXTRA_FILE=~/SmoothInputData/my_dev.tsv swift test --filter EvaluationTests
    （my_dev 不計入 ALL、不比對 baseline）

處理方式
--------
1. 同一次組字（cid 相同、時間相鄰）的多筆送出合併：按鍵取第一筆的 raw（整段實際按鍵），
   預期答案為各筆送出文字依序串接，視為使用者最後想打的內容。
   分段選字後按退格還原（kind=undo）會取消前一筆送出。
2. 捨棄放棄的組字（含 abandon）、⏎ 原樣送出注音（kind=raw）、以及送出文字含非漢字者。
3. 相同（按鍵, 預期）只留一筆。
4. 另輸出統計：自動修正後被改回（used 與 raw 讀音不同且使用者點了第 2 個以後的候選）的次數，供誤修正分析。
5. 實機逐鍵延遲：依建置設定（debug／release）分開統計解碼與總耗時的 p50／p95／p99（毫秒）；
   新版紀錄另含總耗時分段，分「組字首鍵」與「其他鍵」列出。
6. 依輸入欄位類別（field）分組列出第 1 候選比率，分辨錯誤率高是引擎還是欄位設定。
7. 列出沒點第 1 候選的紀錄（按鍵、當時的第 1 候選 top、實際選的字），供逐筆除錯；舊格式沒有 top 時顯示「?」。
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from typing_log import DATA_DIR, HAN, final_text, group_compositions, load_records, percentile  # noqa: E402


def print_latency(records: list[dict]) -> None:
    """taps 第 6、7 欄為解碼與總耗時（0.1 毫秒）"""
    by_build: dict[str, tuple[list[float], list[float]]] = {}
    for record in records:
        decode, total = by_build.setdefault(record.get("build", "未標記"), ([], []))
        for tap in record.get("taps", []):
            if len(tap) >= 7:
                decode.append(tap[5] / 10)
                total.append(tap[6] / 10)
    for build, (decode, total) in by_build.items():
        if not decode:
            continue
        stats = lambda xs: " / ".join(f"{percentile(xs, q):.1f}" for q in (0.5, 0.95, 0.99))
        print(f"實機逐鍵延遲（{build}，{len(decode)} 鍵）p50/p95/p99 ms：解碼 {stats(decode)}；總計 {stats(total)}；最大 {max(total):.1f}")
    print_phases(records)


PHASES = ("解碼", "送字", "欄位檢查", "候選計算", "候選列", "其他")


def print_phases(records: list[dict]) -> None:
    """taps 第 8 欄起為總耗時分段（送字、欄位檢查、候選計算、候選列、其他）；分「組字首鍵」與「其他鍵」列出 p50／p95"""
    groups: dict[str, list[list[float]]] = {"組字首鍵": [], "其他鍵": []}
    for record in records:
        if record.get("build") != "release":
            continue
        composing = 0
        for tap in record.get("taps", []):
            before = composing
            key = tap[0]
            if key == "r5_backspace":
                composing = max(0, composing - 1)
            elif not key.startswith("r5_") or key == "r5_er":
                composing += 1
            if len(tap) >= 12:
                label = "組字首鍵" if before == 0 and composing == 1 else "其他鍵"
                groups[label].append([tap[5] / 10] + [v / 10 for v in tap[7:12]])
    for label, rows in groups.items():
        if not rows:
            continue
        parts = "；".join(
            f"{name} {percentile([r[i] for r in rows], 0.5):.1f}/{percentile([r[i] for r in rows], 0.95):.1f}"
            for i, name in enumerate(PHASES)
        )
        print(f"  分段（release，{label} {len(rows)} 鍵）p50/p95 ms：{parts}")


def print_fields(records: list[dict]) -> None:
    """依輸入欄位類別（field：kb 鍵盤類型、ret 送出鍵、ac 自動修正）分組，列出選字次數、第 1 候選比率與放棄組字數；舊紀錄沒有 field 時歸「未記錄」"""
    stats: dict[str, list[int]] = {}
    for record in records:
        field = record.get("field")
        label = f"kb={field.get('kb')} ret={field.get('ret')} ac={field.get('ac')}" if field else "未記錄"
        stats.setdefault(label, [0, 0, 0])
        if record.get("kind") == "pick":
            stats[label][0] += 1
            stats[label][1] += (record.get("rank") or 0) == 0
        elif record.get("kind") == "abandon":
            stats[label][2] += 1
    print("依輸入欄位分組：")
    for label, (picks, firsts, abandons) in sorted(stats.items(), key=lambda item: -item[1][0]):
        rate = f"{firsts / picks:.1%}" if picks else "—"
        print(f"  {label}：選字 {picks} 次，第 1 候選 {rate}，放棄組字 {abandons}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("inputs", nargs="*", type=Path, default=[DATA_DIR])
    parser.add_argument("-o", "--output", type=Path, default=DATA_DIR / "my_dev.tsv")
    args = parser.parse_args()

    records = load_records(args.inputs)
    rows: list[tuple[str, str, str]] = []
    seen: set[tuple[str, str]] = set()
    picks_after_correction = 0
    missed: list[str] = []
    for group in group_compositions(records):
        kinds = {r.get("kind") for r in group}
        if "abandon" in kinds or "raw" in kinds:
            continue
        keys = group[0].get("raw", "")
        expected = final_text(group)
        if not keys or not HAN.match(expected):
            continue
        for r in group:
            if r.get("kind") == "pick" and (r.get("rank") or 0) >= 1:
                missed.append(f"  {r.get('raw', '')}\t第1候選 {r.get('top', '?')} → 選第{r['rank'] + 1}個 {r.get('out', '')}")
        if any(r.get("kind") == "pick" and (r.get("rank") or 0) >= 1 for r in group):
            first = group[0]
            if first.get("used", "").replace(" ", "") != first.get("raw", ""):
                picks_after_correction += 1
        if (keys, expected) in seen:
            continue
        seen.add((keys, expected))
        note = "alt" if any(r.get("alt") for r in group) else ""
        rows.append((keys, expected, note))

    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.open("w", encoding="utf-8") as out:
        out.write("id\tcategory\tkeys\texpected\tnote\n")
        for index, (keys, expected, note) in enumerate(rows, 1):
            out.write(f"my_dev-{index:04d}\tmy_dev\t{keys}\t{expected}\t{note}\n")
    print(f"紀錄 {len(records)} 筆 → 評測 {len(rows)} 句：{args.output}")
    print(f"自動修正後改點第 2 個以後候選：{picks_after_correction} 次")
    print_latency(records)
    print_fields(records)
    if missed:
        print(f"沒點第 1 候選：{len(missed)} 次")
        print("\n".join(missed))


if __name__ == "__main__":
    main()
