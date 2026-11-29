#!/usr/bin/env python3
"""一鍵處理新的實機打字紀錄：存檔、檢查格式、與上一份比較、重產個人評測集，選用時再跑 swift 評測。

用法：
    # 手機上「複製紀錄」、剪貼簿同步到 Mac 後（在 Claude Code 對話框內手打，前面加 ! 直接執行）：
    python3 -I tools/typing_log_report.py --paste seventh
    # 或處理已存好的紀錄：
    python3 -I tools/typing_log_report.py ~/SmoothInputData/log-20261108-sixth.jsonl [--prev 上一份.jsonl] [--swift]

步驟：
1. `--paste 名稱`：讀剪貼簿，確認每行都是 JSON 後存成 ~/SmoothInputData/log-YYYYMMDD-名稱.jsonl（不覆寫既有檔案）。
2. 檢查：筆數、時間範圍、build、各 kind 筆數、無法解析的行。
3. 本份與上一份（預設為結束時間早於本份開始的最近一份）比較：第 1 候選、有打錯時第 1 候選、讀音對但選錯字、
   逐鍵延遲（組字首鍵／其他鍵、依第幾鍵分組）、記憶體（依語言模型選字開關分組）、選第 13 名以後、選字撤銷。
4. 重產 ~/SmoothInputData/my_dev.tsv 與 touch_replay.tsv（全部紀錄去重）。
5. `--swift`：跑 EvaluationTests（含 my_dev，平行）與 LatencyProfileTests（Mac 逐鍵延遲）。
報告寫到 ~/SmoothInputData/analysis/report-<紀錄檔名>.txt。紀錄與報告含個人打字內容，不放進 repo。
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import subprocess
import sys
from collections import Counter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from typing_log import (  # noqa: E402
    ANALYSIS_DIR, DATA_DIR, LOG_GLOB, REPO, group_compositions, load_records, percentile,
)

TOOLS = Path(__file__).resolve().parent
PACKAGE = REPO / "Packages/SmoothInputCore"


def save_clipboard(name: str) -> Path:
    text = subprocess.run(["pbpaste"], capture_output=True, text=True, check=True).stdout
    lines = [line for line in text.splitlines() if line.strip()]
    if not lines:
        sys.exit("剪貼簿是空的：請先在手機 ⚙︎ 打字紀錄 → 複製紀錄，等剪貼簿同步到 Mac")
    bad = 0
    for line in lines:
        try:
            record = json.loads(line)
            if "kind" not in record or "cid" not in record:
                bad += 1
        except json.JSONDecodeError:
            bad += 1
    if bad:
        sys.exit(f"剪貼簿內容有 {bad}／{len(lines)} 行不是打字紀錄，未存檔")
    path = DATA_DIR / f"log-{dt.date.today():%Y%m%d}-{name}.jsonl"
    if path.exists():
        sys.exit(f"{path} 已存在，未覆寫；請換一個名稱")
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"已存檔：{path}（{len(lines)} 筆）")
    return path


def check(path: Path) -> list[str]:
    out = []
    lines = [line for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]
    records, bad = [], 0
    for line in lines:
        try:
            records.append(json.loads(line))
        except json.JSONDecodeError:
            bad += 1
    ts = [r["ts"] for r in records if r.get("ts")]
    span = (f"{dt.datetime.fromtimestamp(min(ts)):%m/%d %H:%M}～{dt.datetime.fromtimestamp(max(ts)):%m/%d %H:%M}"
            if ts else "—")
    out.append(f"檢查：{path.name} {len(records)} 筆（無法解析 {bad}）；{span}")
    out.append(f"  build：{dict(Counter(r.get('build', '未標記') for r in records))}")
    out.append(f"  kind：{dict(Counter(r.get('kind') for r in records))}")
    return out


def attrib_summary(path: Path) -> str:
    result = subprocess.run([sys.executable, "-I", str(TOOLS / "typing_log_attrib.py"), str(path)],
                            capture_output=True, text=True)
    lines = result.stdout.splitlines()
    head = lines[0] if lines else "（歸因失敗）"
    wrong_homophone = next((l.strip() for l in lines if l.strip().startswith("照打對／未修正／第1錯")), "")
    return f"{head}\n    {wrong_homophone}"


def latency(records: list[dict]) -> list[str]:
    """taps 第 7 欄為總耗時（0.1ms）；組字首鍵＝組字區從空變成 1 個按鍵的那一鍵"""
    first, other = [], []
    by_position: dict[int, list[float]] = {}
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
            if len(tap) < 7:
                continue
            total = tap[6] / 10
            (first if before == 0 and composing == 1 else other).append(total)
            by_position.setdefault(min((composing - 1) // 5 * 5, 20) if composing else 0, []).append(total)
    if not other:
        return ["  （沒有 release 版延遲資料）"]
    over = sum(1 for x in other if x > 16) / len(other)
    lines = [f"  組字首鍵 p50/p95 {percentile(first, .5):.1f}/{percentile(first, .95):.1f}ms（{len(first)} 鍵）；"
             f"其他鍵 p50/p95 {percentile(other, .5):.1f}/{percentile(other, .95):.1f}ms，超過 16ms {over:.0%}"]
    parts = [f"第{b + 1}鍵起 {percentile(v, .95):.0f}" for b, v in sorted(by_position.items())]
    lines.append("  依第幾鍵 p95(ms)：" + "、".join(parts))
    return lines


def usage(records: list[dict]) -> str:
    picks = [r for r in records if r.get("kind") == "pick"]
    deep = sum(1 for r in picks if (r.get("rank") or 0) >= 12)
    undo = sum(1 for r in records if r.get("kind") == "undo")
    groups = [g for g in group_compositions(records) if g[0].get("raw")]
    lengths = sorted(len(g[0]["raw"]) for g in groups)
    median = lengths[len(lengths) // 2] if lengths else 0
    line = f"  選字 {len(picks)} 次，選第 13 名以後 {deep}，選字撤銷 {undo}；組字按鍵數中位數 {median}"
    pre = [r["pre"] for r in records if r.get("pre")]   # 11/24 起：組字之間直接輸入的標點與換行
    if pre:
        ends = sum(1 for p in pre if any(c in "。！？!?\n" for c in p))
        line += f"；組字前有標點 {len(pre)} 筆（含句末或換行 {ends}）"
    return line


def memory(records: list[dict]) -> list[str]:
    """`mem` 欄：[footprint, 行程啟動以來最高 footprint, malloc 在用量（11/23 起）]（0.1 MiB）；依 `lm`（語言模型選字開關）分組"""
    groups: dict[str, list[list[int]]] = {}
    for record in records:
        if record.get("build") != "release" or not record.get("mem"):
            continue
        label = {True: "語言模型開", False: "語言模型關"}.get(record.get("lm"), "未標記")
        groups.setdefault(label, []).append(record["mem"])
    if not groups:
        return ["  （沒有記憶體資料）"]
    lines = []
    for label, values in sorted(groups.items()):
        current = [v[0] / 10 for v in values]
        peak = max(v[1] for v in values) / 10
        line = (f"  記憶體（{label}，{len(values)} 筆）：footprint p50/p95/最高 "
                f"{percentile(current, .5):.1f}/{percentile(current, .95):.1f}/{max(current):.1f} MiB；"
                f"行程最高 {peak:.1f} MiB")
        in_use = [v[2] / 10 for v in values if len(v) > 2]
        if in_use:
            line += f"；malloc 在用 p50/最高 {percentile(in_use, .5):.1f}/{max(in_use):.1f} MiB（{len(in_use)} 筆）"
        lines.append(line)
    return lines


def summarize(path: Path) -> list[str]:
    records = load_records([path], dedupe=False)
    return [f"■ {path.name}", "  " + attrib_summary(path), *latency(records), *memory(records), usage(records)]


def time_range(path: Path) -> tuple[int, int]:
    ts = []
    for line in path.read_text(encoding="utf-8").splitlines():
        try:
            ts.append(json.loads(line).get("ts") or 0)
        except json.JSONDecodeError:
            continue
    ts = [t for t in ts if t]
    return (min(ts), max(ts)) if ts else (0, 0)


def previous_log(path: Path) -> Path | None:
    """紀錄結束時間早於本份開始時間者中最晚的一份（檔名排序不可靠，例如 fifth 排在 fourth 前）"""
    start = time_range(path)[0]
    earlier = [(time_range(p)[1], p) for p in DATA_DIR.glob(LOG_GLOB) if p.resolve() != path]
    earlier = [(end, p) for end, p in earlier if 0 < end <= start]
    return max(earlier)[1] if earlier else None


def run(cmd: list[str], env: dict[str, str] | None = None, cwd: Path | None = None) -> str:
    result = subprocess.run(cmd, capture_output=True, text=True, env={**os.environ, **(env or {})}, cwd=cwd)
    return result.stdout + result.stderr


def swift_reports() -> list[str]:
    out = ["", "■ swift 評測（平行；延遲欄位不可比較）"]
    text = run(["swift", "test", "-c", "release", "-Xswiftc", "-enable-testing",
                "--filter", "SmoothInputCoreTests.EvaluationTests"],
               {"EVAL_EXTRA_FILE": str(DATA_DIR / "my_dev.tsv")}, PACKAGE)
    table = [l for l in text.splitlines() if l.startswith(("類別", "ALL", "real_dev", "my_dev", "sentence", "abbrev"))
             or "error" in l or "failed" in l]
    out += ["  " + l for l in table]
    out += ["", "■ Mac 逐鍵延遲（重播全部紀錄）"]
    text = run(["swift", "test", "-c", "release", "-Xswiftc", "-enable-testing", "--filter", "LatencyProfileTests"],
               {"LATENCY_REPLAY_FILE": str(DATA_DIR / "touch_replay.tsv")}, PACKAGE)
    out += ["  " + l.strip() for l in text.splitlines() if "全部" in l or "第 " in l and "鍵起" in l]
    return out


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("log", nargs="?", type=Path)
    parser.add_argument("--paste", metavar="名稱", help="從剪貼簿存成 log-今天日期-名稱.jsonl 再處理")
    parser.add_argument("--prev", type=Path, help="比較對象（預設為時間上緊接在前的一份紀錄）")
    parser.add_argument("--swift", action="store_true", help="另跑 swift 評測與 Mac 逐鍵延遲（約 5 分鐘）")
    args = parser.parse_args()

    path = save_clipboard(args.paste) if args.paste else args.log
    if path is None:
        parser.error("請指定紀錄檔，或用 --paste 名稱")
    path = path.expanduser().resolve()
    prev = args.prev or previous_log(path)

    report = check(path) + [""] + summarize(path)
    if prev:
        report += [""] + summarize(prev.expanduser().resolve())
    report += ["", "■ 重產個人評測集（全部紀錄去重）"]
    for tool in ("typing_log_to_eval.py", "typing_log_to_touch_replay.py"):
        first_lines = run([sys.executable, "-I", str(TOOLS / tool)]).splitlines()[:1]
        report += ["  " + l for l in first_lines]
    if args.swift:
        report += swift_reports()

    ANALYSIS_DIR.mkdir(parents=True, exist_ok=True)
    out = ANALYSIS_DIR / f"report-{path.stem}.txt"
    out.write_text("\n".join(report) + "\n", encoding="utf-8")
    print("\n".join(report))
    print(f"\n報告：{out}")
    print("逐筆「沒點第 1 候選」清單：python3 -I tools/typing_log_to_eval.py " + str(path) + " -o /dev/null")


if __name__ == "__main__":
    main()
