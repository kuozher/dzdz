#!/usr/bin/env python3
"""中文「下一個詞預測」離線評估：比較現有聯想詞與 bigram 預測。

用法：
    python3 -I tools/nextword_eval.py            # real_dev（Common Voice 句子）＋個人打字紀錄
    python3 -I tools/nextword_eval.py --no-logs  # 只跑 real_dev

情境：送出一段文字（context）後，候選列顯示預測；若某個預測 p 是「接下來要打的文字」的開頭，
使用者點它就能少打 p 這幾個字。
- real_dev：eval/real_sentences.tsv 的 dev 句，在每個詞界（note 欄的斷詞）評估一次；
  context 為句首到詞界的文字，目標為詞界之後剩下的文字。
- 個人紀錄：~/SmoothInputData/log-*.jsonl 依時間相鄰的兩次組字（間隔 ≤ GAP 秒），
  context 為前一次送出的文字，目標為下一次送出的文字。個人資料只作參考，報告寫在 repo 外。

指標（每個預測器）：
- 命中@k：前 k 個預測中至少一個是目標開頭（取命中中最長者）
- 完整詞命中@k：預測恰好等於下一個詞（real_dev 用斷詞；紀錄用下一次組字的第一段送出）
- 省字率@k：假設使用者總是點最長的命中預測，省下的字數 ÷ 全部要打的字數
- 有顯示比例：預測清單非空的比例（沒有預測就不佔候選列）

2026-11-10 改版前的舊聯想（詞庫前綴＋預設聯想）real_dev top-3 命中 1.6%、省字 0.4%，個人 1.5%、0.5%；已移除。

預測器：
- app：App 實際打包的 `LexiconSource/nextword.tsv`（`NextWordModel` 的規則：語氣詞標點優先，再取最長有資料的結尾）
- chewing：新酷音 static_lm.arpa 的 bigram 條件機率，前詞取 context 最長且在 LM 中有後接詞的結尾
- twngrams：twngrams token_2gram 次數（c(prev,w)/c(prev)），前詞取法同上
"""

from __future__ import annotations

import argparse
import collections
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from typing_log import DATA_DIR, HAN, final_text, group_compositions, is_scorable, load_records  # noqa: E402

REPO = Path(__file__).resolve().parent.parent
NEXTWORD = REPO / "Packages/SmoothInputCore/LexiconSource/nextword.tsv"
CHEWING_ARPA = DATA_DIR / "corpora/chewing/static_lm.arpa"
TWNGRAMS_2 = DATA_DIR / "corpora/twngrams/token_2gram.tsv"
TWNGRAMS_1 = DATA_DIR / "corpora/twngrams/token_1gram.tsv"
KS = (1, 3, 5, 12)
KEEP_PER_PREV = 16
MAX_PREV_LEN = 6
GAP = 60

SENTENCE_FINAL = {"嗎": ["？", "！"], "呢": ["？", "！"], "吧": ["！", "？"]}
for _ch in "啊呀啦喔哦耶嘛唷囉":
    SENTENCE_FINAL[_ch] = ["！", "？"]


# ---------- 預測器 ----------

class AppTable:
    """App 打包的 nextword.tsv，規則同 NextWordModel"""
    name = "app"

    def __init__(self) -> None:
        rows: dict[str, list[tuple[float, str]]] = collections.defaultdict(list)
        for line in NEXTWORD.read_text(encoding="utf-8").splitlines():
            if line.startswith("#"):
                continue
            prev, nxt, strength = line.split("\t")
            rows[prev].append((round(float(strength) * 31), nxt))
        # 與 NextWordModel 相同：強度（1 位元組量化後）由高到低，同強度依 UTF-8 位元組序
        self.table = {p: [w for _, w in sorted(v, key=lambda x: (-x[0], x[1].encode("utf-8")))] for p, v in rows.items()}

    def predict(self, context: str, limit: int = 12) -> list[str]:
        text = context.strip()
        if not text:
            return []
        out = list(SENTENCE_FINAL.get(text[-1], []))
        for n in range(min(MAX_PREV_LEN, len(text)), 0, -1):
            nexts = self.table.get(text[-n:])
            if nexts:
                out += [w for w in nexts if w not in out]
                break
        return out[:limit]


class Bigram:
    def __init__(self, name: str, table: dict[str, list[str]], merge: bool = False) -> None:
        self.name = name + ("·補" if merge else "")
        self.table = table
        self.merge = merge

    def predict(self, context: str, limit: int = 12) -> list[str]:
        """前詞由長到短：最長的有後接詞的結尾先排，不足 limit 時以較短的結尾補（merge=False 時只用最長）"""
        text = context.strip()
        out: list[str] = []
        for n in range(min(MAX_PREV_LEN, len(text)), 0, -1):
            for w in self.table.get(text[-n:], []):
                if w not in out:
                    out.append(w)
            if out and (not self.merge or len(out) >= limit):
                break
        return out[:limit]


class Combined:
    """bigram 優先，不足再以現有聯想補"""

    def __init__(self, first, second) -> None:
        self.name = f"{first.name}+current"
        self.first, self.second = first, second

    def predict(self, context: str, limit: int = 12) -> list[str]:
        out = list(self.first.predict(context, limit))
        for w in self.second.predict(context, limit):
            if len(out) >= limit:
                break
            if w not in out:
                out.append(w)
        return out


def top_by_prev(pairs, keep: int = KEEP_PER_PREV) -> dict[str, list[str]]:
    by_prev: dict[str, list[tuple[float, str]]] = collections.defaultdict(list)
    for prev, nxt, score in pairs:
        by_prev[prev].append((score, nxt))
    return {p: [w for _, w in sorted(v, key=lambda x: -x[0])[:keep]] for p, v in by_prev.items()}


def load_chewing() -> dict[str, list[str]]:
    def pairs():
        in_bigram = False
        with CHEWING_ARPA.open(encoding="utf-8") as f:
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
                    yield cols[1], cols[2], float(cols[0])
    return top_by_prev(pairs())


def load_twngrams() -> dict[str, list[str]]:
    unigram: dict[str, int] = {}
    with TWNGRAMS_1.open(encoding="utf-8") as f:
        for line in f:
            cols = line.rstrip("\n").split("\t")
            if len(cols) >= 2 and cols[0].isdigit():
                unigram[cols[1]] = int(cols[0])

    def pairs():
        with TWNGRAMS_2.open(encoding="utf-8") as f:
            for line in f:
                cols = line.rstrip("\n").split("\t")
                if len(cols) < 2 or not cols[0].isdigit():
                    continue
                words = cols[1].split(" ")
                if len(words) != 2 or not (HAN.match(words[0]) and HAN.match(words[1])):
                    continue
                yield words[0], words[1], int(cols[0]) / max(1, unigram.get(words[0], 1))
    return top_by_prev(pairs())


# ---------- 評測資料 ----------

def real_dev_cases() -> list[tuple[str, str, str]]:
    """(context, 剩下的文字, 下一個詞)"""
    cases = []
    for line in (REPO / "eval/real_sentences.tsv").read_text(encoding="utf-8").splitlines()[1:]:
        cols = line.split("\t")
        if len(cols) < 5 or cols[1] != "real_dev":
            continue
        words = [seg.split(":")[0] for seg in cols[4].split("|")]
        text = "".join(words)
        pos = 0
        for i, w in enumerate(words[:-1]):
            pos += len(w)
            cases.append((text[:pos], text[pos:], words[i + 1]))
    return cases


def log_cases() -> list[tuple[str, str, str]]:
    records = load_records([DATA_DIR])
    groups = [g for g in group_compositions(records) if is_scorable(g)]
    cases = []
    for prev, nxt in zip(groups, groups[1:]):
        gap = (nxt[0].get("ts") or 0) - (prev[-1].get("ts") or 0)
        if not (0 <= gap <= GAP):
            continue
        context, target = final_text(prev), final_text(nxt)
        first = next((r.get("out", "") for r in nxt if r.get("kind") != "undo"), target)
        if context and target and HAN.match(target):
            cases.append((context, target, first))
    return cases


# ---------- 評分 ----------

def evaluate(predictor, cases) -> dict:
    total_chars = sum(len(t) for _, t, _ in cases) or 1
    shown = 0
    hit = collections.Counter()
    exact = collections.Counter()
    saved = collections.Counter()
    for context, target, word in cases:
        preds = predictor.predict(context, max(KS))
        if preds:
            shown += 1
        for k in KS:
            top = preds[:k]
            best = max((len(p) for p in top if target.startswith(p)), default=0)
            if best:
                hit[k] += 1
                saved[k] += best
            if word in top:
                exact[k] += 1
    n = len(cases) or 1
    return {
        "shown": 100 * shown / n,
        "hit": {k: 100 * hit[k] / n for k in KS},
        "exact": {k: 100 * exact[k] / n for k in KS},
        "saved": {k: 100 * saved[k] / total_chars for k in KS},
    }


def report(title: str, cases, predictors) -> list[str]:
    lines = [f"\n## {title}（{len(cases)} 個詞界）",
             "預測器              顯示%   " + "  ".join(f"命中@{k:<2}" for k in KS)
             + "   " + "  ".join(f"完整@{k:<2}" for k in KS) + "   " + "  ".join(f"省字@{k:<2}" for k in KS)]
    for p in predictors:
        r = evaluate(p, cases)
        lines.append(f"{p.name:18} {r['shown']:6.1f}  "
                     + "  ".join(f"{r['hit'][k]:7.1f}" for k in KS) + "   "
                     + "  ".join(f"{r['exact'][k]:7.1f}" for k in KS) + "   "
                     + "  ".join(f"{r['saved'][k]:7.1f}" for k in KS))
    return lines


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--no-logs", action="store_true")
    parser.add_argument("--examples", type=int, default=0, help="印出前 N 個 real_dev 例子的預測")
    args = parser.parse_args()

    app = AppTable()
    chewing_table, twn_table = load_chewing(), load_twngrams()
    chewing = Bigram("chewing", chewing_table)
    twn = Bigram("twngrams", twn_table)
    predictors = [app, chewing, twn,
                  Bigram("chewing", chewing_table, merge=True), Bigram("twngrams", twn_table, merge=True)]

    dev = real_dev_cases()
    out = ["# 中文下一個詞預測離線評估（數字為 %）"]
    out += report("real_dev（Common Voice 句子 dev）", dev, predictors)
    if not args.no_logs:
        out += report("個人打字紀錄（相鄰組字，僅供參考）", log_cases(), predictors)
    print("\n".join(out))

    for context, target, word in dev[: args.examples]:
        print(f"\n{context}｜{target}（下一詞 {word}）")
        for p in predictors[:3]:
            print(f"  {p.name:9} {' '.join(p.predict(context, 5))}")


if __name__ == "__main__":
    main()
