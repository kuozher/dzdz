"""實機打字紀錄（JSON Lines）的共用解析：載入、去重、分組、最後送出文字、最後留下的按鍵。

紀錄格式定義在 `Packages/SmoothInputCore/Sources/SmoothInputCore/Controller/TypingLog.swift` 檔頭註解。
紀錄含個人打字內容，一律放在 repo 外（預設 ~/SmoothInputData/），本模組與使用它的工具都不寫進 repo。

給 `typing_log_to_eval.py`、`typing_log_to_touch_replay.py`、`typing_log_attrib.py`、`typing_log_report.py` 共用；
這些工具以 `python3 -I` 執行，`-I` 不會把腳本所在目錄加入匯入路徑，所以各工具自行加入 tools/。
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

DATA_DIR = Path.home() / "SmoothInputData"
ANALYSIS_DIR = DATA_DIR / "analysis"
REPO = Path(__file__).resolve().parent.parent
HAN = re.compile(r"^[㐀-鿿豈-﫿]+$")
TONES = set("ˊˇˋ˙ˉ")
# 不是注音鍵、但在組字中代表一個注音符號的按鍵
SPECIAL_KEYS = {"r5_space": "ˉ", "r5_er": "ㄦ"}
LOG_GLOB = "log-*.jsonl"


def log_files(paths: list[Path]) -> list[Path]:
    """目錄只取 `log-*.jsonl`（同目錄還有 FMProbe 等其他 .jsonl，不是打字紀錄）"""
    files: list[Path] = []
    for path in paths:
        files += sorted(path.glob(LOG_GLOB)) if path.is_dir() else [path]
    return files


def _identity(record: dict) -> tuple:
    return (record.get("ts"), record.get("cid"), record.get("kind"), record.get("raw"), record.get("out"))


def load_records(paths: list[Path], dedupe: bool = True) -> list[dict]:
    """載入紀錄。多份紀錄可能重疊（例如 third 含 second 全部），預設去掉「先前檔案已出現」的紀錄
    （同一筆保留按鍵較完整的版本；最早的紀錄沒有 taps），多檔時再依時間排序（同時間保持原順序）。
    同一檔內內容相同的兩筆照樣保留"""
    records: list[dict] = []
    seen: dict[tuple, int] = {}
    files = log_files(paths)
    for file in files:
        current: dict[tuple, int] = {}
        for number, line in enumerate(file.read_text(encoding="utf-8").splitlines(), 1):
            line = line.strip()
            if not line:
                continue
            try:
                record = json.loads(line)
            except json.JSONDecodeError:
                print(f"略過無法解析的一行：{file.name}:{number}", file=sys.stderr)
                continue
            if dedupe:
                key = _identity(record)
                if key in seen:
                    index = seen[key]
                    if len(record.get("taps", [])) > len(records[index].get("taps", [])):
                        records[index] = record
                    continue
                current.setdefault(key, len(records))
            records.append(record)
        seen.update(current)
    if dedupe and len(files) > 1:
        records.sort(key=lambda r: r.get("ts") or 0)
    return records


def group_compositions(records: list[dict]) -> list[list[dict]]:
    """cid 相同且相鄰的紀錄屬於同一次組字（cid 在鍵盤重新載入後會從 0 起算，故以相鄰判斷）；abandon 結束一次組字"""
    groups: list[list[dict]] = []
    for record in records:
        if groups and groups[-1][-1].get("cid") == record.get("cid") and groups[-1][-1].get("kind") != "abandon":
            groups[-1].append(record)
        else:
            groups.append([record])
    return groups


def final_text(group: list[dict]) -> str:
    """組字最後送出的文字：各筆送出依序串接，`undo`（選字後按退格還原）會取消前一筆送出"""
    outs: list[str] = []
    for record in group:
        if record.get("kind") == "undo":
            if outs:
                outs.pop()
        else:
            outs.append(record.get("out", ""))
    return "".join(outs)


def is_scorable(group: list[dict]) -> bool:
    """可用來評分的組字：沒有放棄、沒有 ⏎ 原樣送出注音、有按鍵，且最後送出全為漢字"""
    kinds = {r.get("kind") for r in group}
    if "abandon" in kinds or "raw" in kinds:
        return False
    return bool(group[0].get("raw")) and bool(HAN.match(final_text(group)))


def first_candidate_ok(group: list[dict]) -> bool:
    """整次組字一次就點第 1 候選（或直接送出）完成"""
    return len(group) == 1 and group[0].get("kind") in ("pick", "commit") and (group[0].get("rank") or 0) == 0


def touch_scale(value: float) -> int:
    """新格式座標為千分之一鍵寬整數，舊格式為小數"""
    return 1000 if isinstance(value, int) or abs(value) > 2 else 1


def final_keys(taps: list) -> list[tuple[str, tuple[float, float] | None]] | None:
    """依退格還原最後留下的按鍵（符號, 觸點）；空白記為一聲 ˉ（無觸點）。含滑動或其他功能鍵時回傳 None"""
    stack: list[tuple[str, tuple[float, float] | None]] = []
    for tap in taps:
        key = tap[0]
        if key == "r5_backspace":
            if stack:
                stack.pop()
            continue
        if key in SPECIAL_KEYS:
            stack.append((SPECIAL_KEYS[key], None))
            continue
        if key.startswith("r5_") or tap[1] != "t":
            return None
        scale = touch_scale(tap[2])
        stack.append((key.split("_")[-1], (tap[2] / scale, tap[3] / scale)))
    return stack


def percentile(values: list[float], q: float) -> float:
    ordered = sorted(values)
    return ordered[min(len(ordered) - 1, int(len(ordered) * q))] if ordered else 0.0
