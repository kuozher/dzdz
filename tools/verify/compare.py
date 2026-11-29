#!/usr/bin/env python3
"""行為不變驗證的比對（verify.sh、baseline.sh 呼叫）。

    python3 -I compare.py --base <基準目錄> <run 目錄>   # 與基準逐筆比對，印 PASS／FAIL
    python3 -I compare.py --baseline <基準目錄>          # 檢查基準兩次執行是否一致，並寫入延遲門檻 thresholds.json

比對項目：單元測試全過；選字／英文評測逐案相同（去掉時間欄位）；觸控重播逐筆輸出相同；
nextword（--no-logs）輸出相同；延遲 3 次中位數不超過門檻（基準 5 次的最大值 +5%）；iOS 編譯成功。
"""
from __future__ import annotations

import filecmp
import json
import re
import sys
from pathlib import Path

TIME_KEYS = ("ms", "latency", "time", "duration", "seconds")
LATENCY = re.compile(r"全部：按鍵處理 [\d.]+/([\d.]+)；候選計算 [\d.]+/([\d.]+)")


def strip(o):
    if isinstance(o, dict):
        return {k: strip(v) for k, v in o.items() if not any(s in k.lower() for s in TIME_KEYS)}
    if isinstance(o, list):
        return [strip(x) for x in o]
    return o


def latencies(paths: list[Path]) -> tuple[list[float], list[float]]:
    keys, cands = [], []
    for p in paths:
        m = LATENCY.search(p.read_text()) if p.exists() else None
        if m:
            keys.append(float(m.group(1)))
            cands.append(float(m.group(2)))
    return keys, cands


class Checker:
    def __init__(self):
        self.ok = True

    def __call__(self, name: str, cond: bool, detail: str = "") -> None:
        self.ok &= cond
        print(("PASS " if cond else "FAIL ") + name + (f"  {detail}" if detail else ""))


def compare(base: Path, out: Path) -> bool:
    check = Checker()
    unit = (out / "unit.log").read_text()
    m = re.findall(r"Executed (\d+) tests, with (\d+) tests? skipped and (\d+) failures", unit)
    check("unit tests", bool(m) and m[-1][2] == "0" and "exit 0" in unit, str(m[-1] if m else "no summary"))
    for name, cur, ref in [("eval", "eval_latest.json", "eval_latest_1.json"),
                           ("english", "english_latest.json", "english_latest_1.json")]:
        a = strip(json.loads((out / cur).read_text()))
        b = strip(json.loads((base / ref).read_text()))
        check(f"{name} per-case identical", a == b)
    if (base / "touch_dump_1.tsv").exists():
        check("touch replay identical", (out / "touch_dump.tsv").exists()
              and filecmp.cmp(out / "touch_dump.tsv", base / "touch_dump_1.tsv", shallow=False))
    check("nextword identical", (out / "nextword.log").read_text() == (base / "nextword.log").read_text())
    thresholds = base / "thresholds.json"
    if thresholds.exists():
        t = json.loads(thresholds.read_text())
        keys, cands = latencies([out / f"latency_{r}.log" for r in (1, 2, 3)])
        k = sorted(keys)[1] if len(keys) == 3 else 99
        c = sorted(cands)[1] if len(cands) == 3 else 99
        check(f"latency key p95 <= {t['key']}", k <= t["key"], f"median {k} runs {keys}")
        check(f"latency cand p95 <= {t['cand']}", c <= t["cand"], f"median {c} runs {cands}")
    for s in ("SmoothInput", "SmoothKeyboardExtension"):
        log = out / f"ios_{s}.log"
        check(f"iOS build {s}", log.exists() and "exit 0" in log.read_text())
    print("ALL PASS" if check.ok else "SOME FAILED")
    return check.ok


def baseline(base: Path) -> bool:
    check = Checker()
    unit = (base / "unit.log").read_text()
    m = re.findall(r"Executed (\d+) tests, with (\d+) tests? skipped and (\d+) failures", unit)
    check("unit tests", bool(m) and m[-1][2] == "0" and "exit 0" in unit, str(m[-1] if m else "no summary"))
    for name in ("eval", "english"):
        a = strip(json.loads((base / f"{name}_latest_1.json").read_text()))
        b = strip(json.loads((base / f"{name}_latest_2.json").read_text()))
        check(f"{name} stable (run 1 == run 2)", a == b)
    if (base / "touch_dump_1.tsv").exists():
        check("touch replay stable", filecmp.cmp(base / "touch_dump_1.tsv", base / "touch_dump_2.tsv", shallow=False))
    keys, cands = latencies([base / f"latency_{r}.log" for r in range(1, 6)])
    if keys:
        t = {"key": round(max(keys) * 1.05, 2), "cand": round(max(cands) * 1.05, 2), "runs_key": keys, "runs_cand": cands}
        (base / "thresholds.json").write_text(json.dumps(t, ensure_ascii=False, indent=1))
        print(f"延遲門檻（5 次最大值 +5%）：按鍵處理 p95 ≤ {t['key']}ms、候選計算 p95 ≤ {t['cand']}ms")
    print("BASELINE OK" if check.ok else "BASELINE UNSTABLE")
    return check.ok


if __name__ == "__main__":
    args = sys.argv[1:]
    if args[:1] == ["--baseline"]:
        sys.exit(0 if baseline(Path(args[1])) else 1)
    if args[:1] == ["--base"]:
        sys.exit(0 if compare(Path(args[1]), Path(args[2])) else 1)
    sys.exit(__doc__)
