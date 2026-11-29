#!/usr/bin/env python3
"""實機打字紀錄歸因：第 1 候選成敗的原因分類（唯讀分析）。

用法：
    python3 -I tools/typing_log_attrib.py [紀錄檔或目錄 ...]
    （未指定時讀 ~/SmoothInputData/log-*.jsonl；多份重疊的紀錄會去重）
輸出：
- 組字結果矩陣：有無打錯 × 引擎是否修正讀音 × 第 1 候選成敗（照打對／未修正／第1錯 即「讀音對但選錯字」）
- 未抓到的打錯類型（鄰鍵替換、多按、漏按、聲調…）
- 退格自改的真實打錯組成、觸點／停頓判別力（AUC）、個人化觸控試算
- 各類範例寫到 ~/SmoothInputData/analysis/attrib_examples.json（含個人打字內容，不放進 repo）

「打錯」以詞庫讀音對齊實際按鍵判定：照打（含省略聲調、一聲 ˉ、只打聲母的簡拼）成本為 0。
"""
import json
import re
import sys
from collections import Counter, defaultdict
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from typing_log import (  # noqa: E402
    ANALYSIS_DIR, DATA_DIR, REPO, TONES, final_text, first_candidate_ok, group_compositions, is_scorable,
    load_records, touch_scale,
)

LOGS = [Path(p) for p in sys.argv[1:]] or [DATA_DIR]
INITIALS = set("ㄅㄆㄇㄈㄉㄊㄋㄌㄍㄎㄏㄐㄑㄒㄓㄔㄕㄖㄗㄘㄙ")

# ---- 詞庫：字 → 讀音集合（含詞中讀音） ----
char_readings = defaultdict(set)
for line in (REPO / "Packages/SmoothInputCore/LexiconSource/lexicon.tsv").open(encoding="utf-8"):
    if line.startswith("#"):
        continue
    parts = line.rstrip("\n").split("\t")
    if len(parts) < 2:
        continue
    syls = parts[0].split("-")
    word = parts[1]
    if len(syls) == len(word):
        for ch, s in zip(word, syls):
            char_readings[ch].add(s)


def forms(reading):
    """可接受的照打形式（cost 0）：完整、省略聲調、一聲加 ˉ、只打聲母（或首個符號）"""
    base = reading[:-1] if reading[-1] in TONES else reading
    out = {reading, base}
    if reading == base:
        out.add(base + "ˉ")
    out.add(base[0])
    return out


# ---- 鍵位：由鍵 ID 取列／欄 ----
pos = {}


def note_key(kid):
    m = re.match(r"r(\d+)_c(\d+)_(.+)", kid)
    if m:
        pos[m.group(3)] = (int(m.group(1)), int(m.group(2)))


def neighbors(a, b):
    if a not in pos or b not in pos:
        return False
    (r1, c1), (r2, c2) = pos[a], pos[b]
    return abs(r1 - r2) + abs(c1 - c2) == 1 or (abs(r1 - r2) == 1 and abs(c1 - c2) == 1)


def edit_ops(src, dst):
    """src（實打）→ dst（意圖）的最小編輯；鄰鍵替換成本 0.8"""
    n, m = len(src), len(dst)
    d = [[0.0] * (m + 1) for _ in range(n + 1)]
    for i in range(n + 1):
        d[i][0] = i
    for j in range(m + 1):
        d[0][j] = j
    for i in range(1, n + 1):
        for j in range(1, m + 1):
            a, b = src[i - 1], dst[j - 1]
            sub = 0 if a == b else (0.8 if neighbors(a, b) or (a in TONES and b in TONES) else 1)
            d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + sub)
    ops, i, j = [], n, m
    while i or j:
        if i and j:
            a, b = src[i - 1], dst[j - 1]
            sub = 0 if a == b else (0.8 if neighbors(a, b) or (a in TONES and b in TONES) else 1)
            if abs(d[i][j] - (d[i - 1][j - 1] + sub)) < 1e-9:
                if a != b:
                    if a in TONES or b in TONES:
                        ops.append(("tone", a, b))
                    else:
                        ops.append(("sub_nb" if neighbors(a, b) else "sub_far", a, b))
                i, j = i - 1, j - 1
                continue
        if i and abs(d[i][j] - (d[i - 1][j] + 1)) < 1e-9:
            ops.append(("extra", src[i - 1], ""))
            i -= 1
            continue
        ops.append(("missing", "", dst[j - 1]))
        j -= 1
    return d[n][m], ops


def align(raw, text):
    """把實打注音切給每個字：回傳 (總成本, 編輯清單)。成本 0 表示照打正確（可含簡拼）"""
    INF = float("inf")
    n = len(raw)
    best = [[(INF, None, "")] * (n + 1) for _ in range(len(text) + 1)]
    best[0][0] = (0.0, [], "")
    for k, ch in enumerate(text):
        reads = sorted(char_readings.get(ch) or ())  # 固定順序，平手時結果穩定
        cands = set()
        for r in reads:
            cands |= forms(r)
        for i in range(n + 1):
            c0, ops0, _ = best[k][i]
            if c0 == INF:
                continue
            for j in range(i + 1, min(n, i + 6) + 1):
                chunk = raw[i:j]
                if chunk in cands:
                    c, ops, tgt = 0.0, [], chunk
                else:
                    tgts = [r[:-1] if r[-1] in TONES and r[-1] not in chunk and chunk[-1] not in TONES else r for r in reads]
                    scored = [(edit_ops(chunk, t), t) for t in tgts]
                    if scored:
                        (c, ops), tgt = min(scored, key=lambda x: x[0][0])
                    else:
                        c, ops, tgt = 3.0, [("unknown", ch, "")], chunk
                if c0 + c < best[k + 1][j][0]:
                    best[k + 1][j] = (c0 + c, ops0 + ops, best[k][i][2] + tgt)
    return best[len(text)][n]


# ---- 載入與分組 ----
records = load_records(LOGS)
for r in records:
    for t in r.get("taps", []):
        note_key(t[0])
pos["ㄦ"] = (5, 0)
groups = group_compositions(records)

matrix = Counter()
intents = []
typo_ops = Counter()
examples = defaultdict(list)
for g in groups:
    if not is_scorable(g):
        continue
    raw = g[0]["raw"]
    text = final_text(g)
    cost, ops, intended = align(raw, text)
    if ops is None:
        matrix[("無法對齊",)] += 1
        examples[("無法對齊",)].append((raw, g[0]["used"], g[0].get("top", ""), text, []))
        continue
    typo = cost > 0
    corrected = g[0]["used"].replace(" ", "") != raw
    ok = first_candidate_ok(g)
    key = ("打錯" if typo else "照打對", "有修正" if corrected else "未修正", "第1對" if ok else "第1錯")
    matrix[key] += 1
    if typo:
        for op in ops:
            typo_ops[(op[0], "成功" if ok else "失敗")] += 1
    if len(examples[key]) < 400:
        examples[key].append((raw, g[0]["used"], g[0].get("top", ""), text, ops))
    intents.append((g, raw, intended))

total = sum(matrix.values())
first_ok = sum(v for k, v in matrix.items() if k[-1] == "第1對")
typo_total = sum(v for k, v in matrix.items() if k[0] == "打錯")
typo_ok = sum(v for k, v in matrix.items() if k[0] == "打錯" and k[-1] == "第1對")
print(f"組字 {total} 次（排除放棄、⏎ 原樣、非漢字）；第 1 候選 {first_ok / max(total, 1):.1%}；"
      f"有打錯的組字第 1 候選 {typo_ok / max(typo_total, 1):.1%}")
for k in sorted(matrix):
    print(f"  {'／'.join(k)}: {matrix[k]}  ({matrix[k] / total:.1%})")
print("\n未自改的打錯（依編輯類型 × 第 1 候選成敗）：")
for k, v in sorted(typo_ops.items()):
    print(f"  {k[0]}／{k[1]}: {v}")

ANALYSIS_DIR.mkdir(parents=True, exist_ok=True)
out = ANALYSIS_DIR / "attrib_examples.json"
out.write_text(json.dumps({"／".join(k): v for k, v in examples.items()}, ensure_ascii=False, indent=1), encoding="utf-8")
print(f"\n範例存於 {out}")

# ---- 退格自改：真實打錯組成 ----
self_fix = Counter()
err_taps, ok_taps = [], []  # (偏移量往正確鍵方向, 前間隔, 後間隔)
for r in records:
    taps = r.get("taps", [])
    stack = []  # (索引)
    i = 0
    while i < len(taps):
        kid = taps[i][0]
        if kid == "r5_backspace":
            run = 0
            while i < len(taps) and taps[i][0] == "r5_backspace":
                run += 1
                i += 1
            if run == 1 and stack and i < len(taps) and taps[i][0] not in ("r5_backspace", "r5_space", "r5_enter", "r5_comma"):
                wrong = taps[stack[-1]]
                right = taps[i]
                ws, rs = wrong[0].split("_")[-1], right[0].split("_")[-1]
                if ws == rs:
                    self_fix["同鍵重打"] += 1
                elif neighbors(ws, rs):
                    self_fix["鄰鍵"] += 1
                    (r1, c1), (r2, c2) = pos[ws], pos[rs]
                    # 觸點往正確鍵方向的偏移（千分之一鍵寬，舊格式為小數）
                    dx, dy = wrong[2], wrong[3]
                    scale = touch_scale(dx)
                    proj = ((c2 - c1) * dx + (r2 - r1) * dy) / scale
                    nxt = taps[stack[-1] + 1][4] if stack[-1] + 1 < len(taps) else None
                    err_taps.append((proj, wrong[4], nxt, (c2 - c1, r2 - r1)))
                else:
                    self_fix["非鄰鍵"] += 1
                stack = stack[:-1]
            else:
                stack = stack[: max(0, len(stack) - run)]
                self_fix[f"連刪{min(run, 5)}{'+' if run >= 5 else ''}"] += 1
            continue
        if not kid.startswith("r5_"):
            stack.append(i)
        i += 1
print("\n退格自改（刪 1 鍵後重打）：", dict(self_fix))

# 一般按鍵（未被刪除）往四個鄰鍵方向的偏移，作為判別力比較基準
deleted = set()
for ri, r in enumerate(records):
    taps = r.get("taps", [])
    stack = []
    for i, t in enumerate(taps):
        if t[0] == "r5_backspace":
            if stack:
                deleted.add((ri, stack.pop()))
        elif not t[0].startswith("r5_"):
            stack.append(i)
normal = []
for ri, r in enumerate(records):
    taps = r.get("taps", [])
    for i, t in enumerate(taps):
        if t[0].startswith("r5_") or (ri, i) in deleted:
            continue
        scale = touch_scale(t[2])
        nxt = taps[i + 1][4] if i + 1 < len(taps) else None
        normal.append((t[2] / scale, t[3] / scale, t[4], nxt))


def auc(pos_scores, neg_scores):
    neg = sorted(neg_scores)
    import bisect
    s = 0.0
    for x in pos_scores:
        lo = bisect.bisect_left(neg, x)
        hi = bisect.bisect_right(neg, x)
        s += lo + 0.5 * (hi - lo)
    return s / (len(pos_scores) * len(neg)) if pos_scores and neg else float("nan")


if err_taps:
    # 正例：錯鍵往正確鍵方向的偏移；負例：一般按鍵往同一方向的偏移
    neg = [(dc * dx + dr * dy) for (_, _, _, (dc, dr)) in err_taps for (dx, dy, _, _) in normal[:: max(1, len(normal) // 3000)]]
    print(f"\n鄰鍵打錯 {len(err_taps)} 次；一般按鍵 {len(normal)} 次")
    print(f"觸點判別力 AUC（往正確鍵方向偏移）: {auc([e[0] for e in err_taps], neg):.3f}")
    pe = [e[1] for e in err_taps if e[1] and e[1] > 0]
    pn = [n[2] for n in normal if n[2] and n[2] > 0]
    print(f"前間隔判別力 AUC（打錯前較快？以負值計）: {auc([-x for x in pe], [-x for x in pn]):.3f}")
    ae = [e[2] for e in err_taps if e[2] and e[2] > 0]
    an = [n[3] for n in normal if n[3] and n[3] > 0]
    print(f"錯後減速判別力 AUC（下一鍵間隔較長）: {auc(ae, an):.3f}")
    import statistics
    print(f"中位數 ms：錯鍵前 {statistics.median(pe):.0f} vs 一般 {statistics.median(pn):.0f}；錯鍵後（多為退格）{statistics.median(ae):.0f} vs 一般 {statistics.median(an):.0f}")


# ---- 觸控模型試算：每鍵觸點中心（個人化偏移）重新判定按到哪個鍵 ----
def index_align(src, dst):
    """回傳 src 每個位置對應的意圖符號（替換／相同；多按的位置為 None）"""
    n, m = len(src), len(dst)
    d = [[0.0] * (m + 1) for _ in range(n + 1)]
    for i in range(n + 1):
        d[i][0] = i
    for j in range(m + 1):
        d[0][j] = j
    def sc(a, b):
        return 0 if a == b else (0.8 if neighbors(a, b) or (a in TONES and b in TONES) else 1)
    for i in range(1, n + 1):
        for j in range(1, m + 1):
            d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + sc(src[i - 1], dst[j - 1]))
    lab = [None] * n
    i, j = n, m
    while i and j:
        if abs(d[i][j] - (d[i - 1][j - 1] + sc(src[i - 1], dst[j - 1]))) < 1e-9:
            lab[i - 1] = dst[j - 1]
            i, j = i - 1, j - 1
        elif abs(d[i][j] - (d[i - 1][j] + 1)) < 1e-9:
            i -= 1
        else:
            j -= 1
    return lab


SYM = {"r5_space": "ˉ", "r5_er": "ㄦ"}
labeled = []  # (時間序, 按到的符號, 意圖符號, x, y)
order = 0
for g, raw, intended in intents:
    taps = g[0]["taps"]
    stack = []
    for t in taps:
        if t[0] == "r5_backspace":
            if stack:
                stack.pop()
        elif t[0] in SYM:
            stack.append((SYM[t[0]], None))
        elif not t[0].startswith("r5_"):
            stack.append((t[0].split("_")[-1], t))
    if "".join(s for s, _ in stack) != raw:
        continue
    lab = index_align(raw, intended)
    for (sym, t), want in zip(stack, lab):
        order += 1
        if t is None or want is None or want not in pos or sym not in pos:
            continue
        sc = touch_scale(t[2])
        r, c = pos[sym]
        labeled.append((order, sym, want, c + t[2] / sc, r + t[3] / sc))

n_err = sum(1 for x in labeled if x[1] != x[2])
print(f"\n觸控試算：可對齊按鍵 {len(labeled)}，其中按到鄰鍵（未自改）{n_err}（{n_err / len(labeled):.1%}）")
half = len(labeled) // 2
for name, train, test in (("前半訓練→後半測試", labeled[:half], labeled[half:]), ("後半訓練→前半測試", labeled[half:], labeled[:half])):
    cx = defaultdict(list)
    for _, _, want, x, y in train:
        cx[want].append((x, y))
    import statistics
    cent = {k: (statistics.fmean(a for a, _ in v), statistics.fmean(b for _, b in v)) for k, v in cx.items() if len(v) >= 20}
    sx = statistics.pstdev([x - cent[w][0] for _, _, w, x, _ in train if w in cent])
    sy = statistics.pstdev([y - cent[w][1] for _, _, w, _, y in train if w in cent])
    prior = {k: len(v) for k, v in cx.items()}
    import math
    fixed = broke = errs = goods = 0
    for _, hit, want, x, y in test:
        if hit not in cent:
            continue
        # 只在原鍵與其鄰鍵之間重新判定（貝氏：高斯似然 × 鍵頻）
        cands = [k for k in cent if k == hit or neighbors(k, hit)]
        best = max(cands, key=lambda k: -((x - cent[k][0]) / sx) ** 2 / 2 - ((y - cent[k][1]) / sy) ** 2 / 2 + math.log(prior[k]))
        if hit != want:
            errs += 1
            fixed += best == want
        else:
            goods += 1
            broke += best != want
    print(f"  {name}：打錯 {errs} 鍵修好 {fixed}（{fixed / max(errs, 1):.0%}）；正確 {goods} 鍵被改壞 {broke}（{broke / max(goods, 1):.2%}）")
