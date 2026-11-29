"""以字級語言模型重排引擎整段候選，統計救回／改壞。

用法：python -I rerank.py <模型.pt> <vocab.json> <匯出.jsonl> [...]
  每個匯出檔各自依順序對半切：前半（dev）搜尋參數，後半（test）只報告一次。
  決策：c* = argmax(LM(c|前文) − β·名次)；c* ≠ 原第 1 且 LM 差 ≥ τ 才換。
"""
import json
import os
import sys
import time

import torch
import torch.nn.functional as F

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from train import CharLM  # noqa: E402

VARIANTS = str.maketrans({"臺": "台", "汙": "污", "裏": "裡", "着": "著", "綫": "線", "麪": "麵", "峯": "峰"})


def norm(s):
    return s.translate(VARIANTS).replace("充份", "充分")


def encode(text, index):
    out = []
    in_ascii = False
    for c in text:
        if c.isascii() and c.isalnum():
            if not in_ascii:
                out.append(3)
            in_ascii = True
            continue
        in_ascii = False
        if c.isspace():
            continue
        out.append(index.get(c, 2))
    return out


@torch.no_grad()
def score_rows(model, index, rows, ctx_len):
    """每列每個候選的 LM 對數機率（只計候選本身的字）"""
    seqs, owners = [], []
    for ri, r in enumerate(rows):
        ctx = [1] + encode(r["context"], index)
        for c in r["list"]:
            cand = encode(c, index)
            full = (ctx + cand)[-ctx_len:]
            seqs.append((full, len(cand)))
            owners.append(ri)
    scores = []
    B = 256
    for i in range(0, len(seqs), B):
        chunk = seqs[i:i + B]
        T = max(len(s) for s, _ in chunk)
        x = torch.zeros(len(chunk), T, dtype=torch.long)
        for j, (s, _) in enumerate(chunk):
            x[j, :len(s)] = torch.tensor(s)
        logp = F.log_softmax(model(x).float(), -1)
        for j, (s, n) in enumerate(chunk):
            L = len(s)
            tgt = torch.tensor(s[L - n:L])
            pos = torch.arange(L - n - 1, L - 1)
            scores.append(logp[j, pos, tgt].sum().item())
    k = 0
    for r in rows:
        r["lm"] = scores[k:k + len(r["list"])]
        k += len(r["list"])


def decide(r, beta, tau):
    if len(r["list"]) < 2:
        return r["list"][0] if r["list"] else ""
    best = max(range(len(r["list"])), key=lambda i: r["lm"][i] - beta * i)
    if best != 0 and r["lm"][best] - r["lm"][0] >= tau:
        return r["list"][best]
    return r["list"][0]


def evaluate(rows, beta, tau):
    hit = fixed = broken = 0
    for r in rows:
        exp = norm(r["expected"])
        base = norm(r["list"][0]) == exp if r["list"] else False
        new = norm(decide(r, beta, tau)) == exp
        hit += new
        fixed += new and not base
        broken += base and not new
    return hit, fixed, broken


def main():
    model_path, vocab_path, *dumps = sys.argv[1:]
    ck = torch.load(model_path, map_location="cpu")
    model = CharLM(**ck["cfg"])
    model.load_state_dict(ck["state"])
    model.eval()
    vocab = json.load(open(vocab_path, encoding="utf-8"))
    index = {c: i for i, c in enumerate(vocab)}
    grid_beta = [0, 0.5, 1, 1.5, 2, 3, 4, 6]
    grid_tau = [0, 1, 2, 3, 4, 5, 6, 8, 10, 12]
    for path in dumps:
        rows = [json.loads(l) for l in open(path, encoding="utf-8")]
        for r in rows:
            lst = [r["top"]] + [c["s"] for c in r["cands"]]
            r["list"] = list(dict.fromkeys(s for s in lst if s))
        t0 = time.time()
        score_rows(model, index, rows, ck["cfg"]["ctx"])
        ms = (time.time() - t0) * 1000 / max(len(rows), 1)
        half = len(rows) // 2
        dev, test = rows[:half], rows[half:]
        base_dev = sum(norm(r["list"][0]) == norm(r["expected"]) for r in dev if r["list"])
        best = max(((b, t) for b in grid_beta for t in grid_tau), key=lambda bt: evaluate(dev, *bt)[0])
        h, f, br = evaluate(dev, *best)
        print(f"■ {path.split('/')[-1]}：{len(rows)} 題（Mac CPU 每題約 {ms:.1f}ms，含全部候選）")
        print(f"  dev 前半 {len(dev)}：原本 {base_dev}（{base_dev / len(dev):.2%}）→ {h}（{h / len(dev):.2%}），"
              f"救回 {f}、改壞 {br}；最佳 β={best[0]} τ={best[1]}")
        base_t = sum(norm(r["list"][0]) == norm(r["expected"]) for r in test if r["list"])
        h, f, br = evaluate(test, *best)
        print(f"  test 後半 {len(test)}：原本 {base_t}（{base_t / len(test):.2%}）→ {h}（{h / len(test):.2%}），"
              f"救回 {f}、改壞 {br}")
        # 保守設定：改壞 ≤ 救回的 1/4 中救回最多者（dev）
        safe = [(b, t) for b in grid_beta for t in grid_tau if (lambda e: e[2] * 4 <= e[1])(evaluate(dev, b, t))]
        if safe:
            sb = max(safe, key=lambda bt: evaluate(dev, *bt)[1])
            h, f, br = evaluate(test, *sb)
            print(f"  保守 β={sb[0]} τ={sb[1]}（dev 改壞 ≤ 救回 1/4）test：{h / len(test):.2%}，救回 {f}、改壞 {br}")
        with open(path.replace(".jsonl", ".scored.jsonl"), "w", encoding="utf-8") as f_out:
            for r in rows:
                f_out.write(json.dumps({k: r[k] for k in ("id", "context", "expected", "list", "lm")},
                                       ensure_ascii=False) + "\n")


if __name__ == "__main__":
    main()
