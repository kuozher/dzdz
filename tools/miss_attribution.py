#!/usr/bin/env python3
"""選字歸因：把 `MissAttributionTests` 重播輸出的每一次「第 1 候選不是答案」分類（唯讀分析）。

用法：
    ATTRIB_REPLAY_FILE=~/SmoothInputData/touch_replay.tsv swift test -c release -Xswiftc -enable-testing \\
        --filter MissAttributionTests          # 在 Packages/SmoothInputCore 執行，約 6 分鐘
    python3 -I tools/miss_attribution.py [--dump 檔案] [--split 時間戳]
預設讀 ~/SmoothInputData/analysis/miss_dump.tsv；`--split` 之後（含）為測試集，之前為開發集，
預設為 log-20261202 的第一筆（1795938045）。範例寫到 ~/SmoothInputData/analysis/miss_examples.json
（含個人打字內容，不放進 repo）。

分類（依序取第一個符合的）：
  X 紀錄假象    ：按鍵根本對不上答案（字數多於按鍵、或編輯成本 ≥ 2.5，多為組字中途選字後接著打）
  U 組不出      ：逐段選也選不出答案；再分「照打仍組不出＝缺詞」（U1）與「打錯超出容錯」（U2）
  T 打錯        ：按鍵對不上答案的讀音（鄰鍵、多按、漏按、聲調）；再分「照打也是合法讀音」與其他
  L 語言模型改壞：關掉語言模型時第 1 候選就是答案
  M 學習改壞    ：不用學習時第 1 候選就是答案
  A 簡拼        ：有字只打聲母（本質歧義高）
  P 個人歧義    ：同一串按鍵，紀錄中送出過兩種以上的字
  S 整句不在候選：答案不在候選清單，但能逐段選出
  O 同音排序錯  ：答案在候選清單，只是不是第 1
"""
from __future__ import annotations

import argparse
import json
from collections import Counter, defaultdict
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
DATA = Path.home() / "SmoothInputData"
TONES = set("ˊˇˋ˙ˉ")
INITIALS = set("ㄅㄆㄇㄈㄉㄊㄋㄌㄍㄎㄏㄐㄑㄒㄓㄔㄕㄖㄗㄘㄙ")
NAMES = {"X": "紀錄假象", "U1": "缺詞（照打組不出）", "U2": "打錯超出容錯", "T1": "打錯（照打也合法）", "T2": "打錯（其他）", "L": "語言模型改壞", "M": "學習改壞",
         "A": "簡拼", "P": "個人歧義", "S": "整句不在候選", "O": "同音排序錯"}

char_readings: dict[str, set[str]] = defaultdict(set)
for line in (REPO / "Packages/SmoothInputCore/LexiconSource/lexicon.tsv").open(encoding="utf-8"):
    if line.startswith("#"):
        continue
    parts = line.rstrip("\n").split("\t")
    if len(parts) < 2:
        continue
    syls, word = parts[0].split("-"), parts[1]
    if len(syls) == len(word):
        for ch, s in zip(word, syls):
            char_readings[ch].add(s)


def forms(reading: str) -> set[str]:
    base = reading[:-1] if reading[-1] in TONES else reading
    out = {reading, base}
    if reading == base:
        out.add(base + "ˉ")
    return out


def edit(a: str, b: str) -> float:
    d = list(range(len(b) + 1))
    for i in range(1, len(a) + 1):
        prev, d[0] = d[0], i
        for j in range(1, len(b) + 1):
            cur = d[j]
            sub = 0 if a[i - 1] == b[j - 1] else (0.8 if a[i - 1] in TONES and b[j - 1] in TONES else 1)
            d[j] = min(d[j] + 1, d[j - 1] + 1, prev + sub)
            prev = cur
    return d[-1]


def align(raw: str, text: str) -> tuple[float, bool]:
    """回傳 (成本, 是否含簡拼)：成本 0 表示照打（可含省略聲調、一聲 ˉ、只打聲母）"""
    inf = (float("inf"), False)
    best = [[inf] * (len(raw) + 1) for _ in range(len(text) + 1)]
    best[0][0] = (0.0, False)
    for k, ch in enumerate(text):
        reads = sorted(char_readings.get(ch) or ())
        exact = set().union(*(forms(r) for r in reads)) if reads else set()
        initials = {r[0] for r in reads}
        for i in range(len(raw) + 1):
            c0, ab0 = best[k][i]
            if c0 == float("inf"):
                continue
            for j in range(i + 1, min(len(raw), i + 6) + 1):
                chunk = raw[i:j]
                if chunk in exact:
                    c, ab = 0.0, False
                elif chunk in initials or (len(chunk) == 2 and chunk[0] in initials and chunk[1] in TONES):
                    c, ab = 0.0, True
                else:
                    c = min((edit(chunk, r) for r in reads), default=9.0)
                    ab = False
                cand = (c0 + c, ab0 or ab)
                if cand[0] < best[k + 1][j][0]:
                    best[k + 1][j] = cand
    return best[len(text)][len(raw)]


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--dump", type=Path, default=DATA / "analysis/miss_dump.tsv")
    ap.add_argument("--split", type=int, default=1795938045)
    args = ap.parse_args()

    rows = []
    with args.dump.open(encoding="utf-8") as f:
        header = f.readline().rstrip("\n").split("\t")
        for line in f:
            rows.append(dict(zip(header, line.rstrip("\n").split("\t"))))

    by_keys: dict[str, set[str]] = defaultdict(set)
    for r in rows:
        by_keys[r["keys"]].add(r["expected"])

    def classify(r: dict) -> str:
        raw = r["keys"].replace(" ", "")
        cost, abbrev = align(raw, r["expected"])
        if len(r["expected"]) > len(raw.replace("ˉ", "")) or cost >= 2.5:
            return "X"
        if r["reachable"] != "1":
            return "U1" if cost == 0 else "U2"
        if cost > 0:
            top_cost, _ = align(raw, r["top"]) if r["top"] else (9.0, False)
            return "T1" if top_cost == 0 else "T2"
        if r["top_nolm"] == r["expected"]:
            return "L"
        if r["top_nolearn"] == r["expected"]:
            return "M"
        if abbrev:
            return "A"
        if len(by_keys[r["keys"]]) > 1:
            return "P"
        if r["rank"] == "-1":
            return "S"
        return "O"

    examples: dict[str, dict[str, list]] = {"dev": defaultdict(list), "test": defaultdict(list)}
    for name, part in (("開發集（12/02 以前）", [r for r in rows if int(r["ts"]) < args.split]),
                       ("測試集（log-20261202）", [r for r in rows if int(r["ts"]) >= args.split])):
        n = len(part)
        misses = [r for r in part if r["top"] != r["expected"]]
        cats = Counter(classify(r) for r in misses)
        nolm = sum(r["top_nolm"] == r["expected"] for r in part)
        nolearn = sum(r["top_nolearn"] == r["expected"] for r in part)
        print(f"■ {name}：組字 {n}，第 1 候選錯 {len(misses)}（每 1,000 次 {len(misses) * 1000 / max(n, 1):.1f} 次）")
        fixable = sum(cats.get(k, 0) for k in ("U2", "T1", "T2", "L", "M", "S", "O"))
        print(f"   可能救回（U2 T1 T2 L M S O）{fixable}＝每 1,000 次 {fixable * 1000 / max(n, 1):.1f}；"
              f"現有資料下難救（X U1 A P）{len(misses) - fixable}＝每 1,000 次 {(len(misses) - fixable) * 1000 / max(n, 1):.1f}")
        print(f"   對照：關語言模型每 1,000 次錯 {(n - nolm) * 1000 / max(n, 1):.1f}；不用學習 {(n - nolearn) * 1000 / max(n, 1):.1f}")
        for key in NAMES:
            c = cats.get(key, 0)
            print(f"   {key:<2} {NAMES[key]:<12} {c:5d}  每 1,000 次 {c * 1000 / max(n, 1):5.1f}  占錯誤 {c * 100 / max(len(misses), 1):4.1f}%")
        bucket = "dev" if "開發" in name else "test"
        for r in misses:
            k = classify(r)
            if len(examples[bucket][k]) < 60:
                examples[bucket][k].append({x: r[x] for x in ("keys", "expected", "top", "rank", "top_nolm", "top_nolearn")})
    out = DATA / "analysis/miss_examples.json"
    out.write_text(json.dumps(examples, ensure_ascii=False, indent=1), encoding="utf-8")
    print(f"範例：{out}")


if __name__ == "__main__":
    main()
