"""判別式整合層：每候選特徵 × 權重，同題候選間 softmax（列表式），權重從資料學。

用法：
  python -I discrim.py score <模型.pt> <vocab.json> <匯出.feat.jsonl>...   算 LM 分數存 <檔>.lm.json（只需一次）
  python -I discrim.py fit <replay.feat.jsonl> [--test]                   訓練 60%／調參 20%；--test 才報告最後 20%
  python -I discrim.py apply <replay.feat.jsonl> <其他.feat.jsonl>...      用 replay 全部前 80% 訓練的權重套到其他集（回歸檢查）
  python -I discrim.py weights <replay.feat.jsonl>                         上線權重：replay 全部、不含照打路徑、l2=0，印出 Swift 常數
  python -I discrim.py fixture <replay.feat.jsonl> <輸出.json> <公開評測.feat.jsonl>...
                                                                          Swift 一致性測試資料（只用公開評測集，不含個人資料；
                                                                          有前文的題用 context_eval.py 產生）
  python -I discrim.py check <replay.feat.jsonl> <其他.feat.jsonl>...      上線版（全部 replay 權重＋守門）套到其他集

字表外判斷讀 ~/SmoothInputData/neural/data/vocab.json（環境變數 LM_VOCAB 可改；只有用到 LM 特徵時才讀）。

變體：A＝引擎既有特徵；B＝A＋神經 LM；M＝B 的小型 MLP（只看線性離非線性多遠，不上線）。
"""
import json
import math
import os
import sys

import torch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

VARIANTS = str.maketrans({"臺": "台", "汙": "污", "裏": "裡", "着": "著", "綫": "線", "麪": "麵", "峯": "峰"})
TONES = set("ˉˊˇˋ˙")


def norm(s):
    return s.translate(VARIANTS).replace("充份", "充分")


def load(path):
    rows = [json.loads(l) for l in open(path, encoding="utf-8")]
    lm_path = path.replace(".jsonl", ".lm.json")
    if os.path.exists(lm_path):
        lm = json.load(open(lm_path, encoding="utf-8"))
        for r, s in zip(rows, lm):
            for c, v in zip(r["cands"], s):
                c["lm"] = v
    return rows


# ---------- LM 分數 ----------
def cmd_score(model_path, vocab_path, *paths):
    from rerank import score_rows  # noqa: E402
    from train import CharLM  # noqa: E402
    ck = torch.load(model_path, map_location="cpu")
    model = CharLM(**ck["cfg"])
    model.load_state_dict(ck["state"])
    model.eval()
    vocab = json.load(open(vocab_path, encoding="utf-8"))
    index = {c: i for i, c in enumerate(vocab)}
    for path in paths:
        rows = load(path)
        for r in rows:
            r["list"] = [c["s"] for c in r["cands"]]
        score_rows(model, index, rows, ck["cfg"]["ctx"])
        json.dump([r["lm"] for r in rows], open(path.replace(".jsonl", ".lm.json"), "w"))
        print(f"{path}：{len(rows)} 題已算 LM")


# ---------- 特徵 ----------
def syl_match(typed, reading):
    """回傳 (嚴格相容, 忽略聲調與 ㄜ/ㄝ 後相容, 簡拼音節數)。按鍵符號需依序出現在讀音中"""
    units = typed.split()
    parts = reading.split("-")
    if len(units) != len(parts) or not units:
        return False, False, 0
    strict, loose, abbrev = True, True, 0
    for u, p in zip(units, parts):
        ut = u[-1] if u[-1] in TONES else None
        pt = p[-1] if p[-1] in TONES else "ˉ"
        t = [c for c in u if c not in TONES]
        r = [c for c in p if c not in TONES]

        def sub(t, r):
            i = 0
            for ch in r:
                if i < len(t) and t[i] == ch:
                    i += 1
            return i == len(t) and len(t) > 0
        ok = sub(t, r)
        ok_loose = ok or sub(["ㄝ" if c == "ㄜ" else c for c in t], r)
        if not ok_loose:
            return False, False, 0
        if not ok or (ut and ut != pt):
            strict = False
        abbrev += len(t) < len(r)
    return strict, loose, abbrev


BASE_NAMES = ["rank0", "rank1", "rank2", "logrank", "nbest", "full", "composed", "learnedWhole",
              "chars", "dlen", "samelen", "t_strict", "t_loose", "c_loose", "abbrev", "dabbrev",
              "loglearn", "learnhit", "dloglearn", "bigram", "bigramhit", "corrected_row",
              "rank0_x_corrected", "rank0_x_t_strict"]
LM_NAMES = ["lm", "dlm", "dlm_per_char", "dlm_x_samelen", "dlm_x_corrected", "dlm_x_noctx"]
_VOCAB = None


def vocab():
    """LM 字表，第一次用到才讀（import 本模組不需要檔案）；路徑可用環境變數 LM_VOCAB 指定"""
    global _VOCAB
    if _VOCAB is None:
        path = os.environ.get("LM_VOCAB", "~/SmoothInputData/neural/data/vocab.json")
        _VOCAB = set(json.load(open(os.path.expanduser(path), encoding="utf-8")))
    return _VOCAB


def oov(s):
    """字表外的漢字數（LM 只看到 UNK，分數沒有意義）"""
    v = vocab()
    return sum(1 for ch in s if not ch.isascii() and ch not in v)


def origin_flags(c):
    """候選來源（整句組字結果、學過的整段詞）。2026-11-24 起 DumpRerank 匯出 origin 欄；
    較舊的匯出沒有，以分數哨兵值（1000、+500）辨認（學過的長詞分數可能超過門檻而被誤判）"""
    if "origin" in c:
        return [float(c["origin"] == "sentence"), float(c["origin"] == "learned")]
    return [float(c["score"] >= 999), float(400 < c["score"] < 999)]


def featurize(r, use_lm):
    cands = r["cands"]
    if not cands:
        return []
    top = cands[0]
    corrected_row = float(r["typed"] != r["corrected"])
    top_m = syl_match(r["typed"], top["reading"])
    top_ll = math.log1p(top["learn"])
    out = []
    for c in cands:
        rank = c["rank"] + (10 if c["src"] == "raw" else 0)
        ts, tl, ab = syl_match(r["typed"], c["reading"])
        _, cl, _ = syl_match(r["corrected"], c["reading"])
        samelen = float(c["chars"] == top["chars"])
        is0 = float(rank == 0)
        f = [is0, float(rank == 1), float(rank == 2), math.log1p(rank), float(c["src"] in ("raw", "nbest")),
             float(c["full"]), *origin_flags(c),
             c["chars"] / 4, (c["chars"] - top["chars"]) / 4, samelen, float(ts), float(tl), float(cl),
             ab / 2, (ab - top_m[2]) / 2,
             math.log1p(c["learn"]), float(c["learn"] > 0), math.log1p(c["learn"]) - top_ll,
             c["bigram"] / 5, float(c["bigramHit"]), corrected_row,
             is0 * corrected_row, is0 * float(ts)]
        if use_lm:
            d = c["lm"] - top["lm"]
            noctx = float(not r["context"])
            f += [c["lm"] / 20, d / 10, d / max(c["chars"], 1) / 5, d / 10 * samelen, d / 10 * corrected_row,
                  d / 10 * noctx]
        out.append(f)
    return out


def tensorize(rows, use_lm, train=False):
    """回傳 [(X, 正解索引或 -1)]；訓練時略過答案不在清單的題"""
    data = []
    for r in rows:
        X = featurize(r, use_lm)
        exp = norm(r["expected"])
        y = next((i for i, c in enumerate(r["cands"]) if norm(c["s"]) == exp), -1)
        if train and (y < 0 or len(X) < 2):
            continue
        if not X:
            data.append((None, y))
            continue
        top_oov = oov(r["cands"][0]["s"]) if use_lm else 0
        mask = torch.tensor([use_lm and oov(c["s"]) > top_oov for c in r["cands"]])
        data.append((torch.tensor(X, dtype=torch.float32), y, mask))
    return data


# ---------- 模型 ----------
class Linear(torch.nn.Module):
    def __init__(self, d):
        super().__init__()
        self.w = torch.nn.Linear(d, 1, bias=False)

    def forward(self, x):
        return self.w(x).squeeze(-1)


class MLP(torch.nn.Module):
    def __init__(self, d):
        super().__init__()
        self.net = torch.nn.Sequential(torch.nn.Linear(d, 32), torch.nn.Tanh(), torch.nn.Linear(32, 1))

    def forward(self, x):
        return self.net(x).squeeze(-1)


def pack(data):
    """把各題候選併成一個批次：X[N, d]、group[N]、每題正解的全域索引"""
    xs, groups, targets = [], [], []
    off = 0
    for g, (X, y, _) in enumerate(data):
        xs.append(X)
        groups.append(torch.full((len(X),), g, dtype=torch.long))
        targets.append(off + y)
        off += len(X)
    return torch.cat(xs), torch.cat(groups), torch.tensor(targets), len(data)


def train(data, kind, l2, epochs=300, seed=0):
    torch.manual_seed(seed)
    X, G, T, n = pack(data)
    model = (Linear if kind == "linear" else MLP)(X.shape[1])
    opt = torch.optim.LBFGS(model.parameters(), lr=1, max_iter=epochs, line_search_fn="strong_wolfe")

    def closure():
        opt.zero_grad()
        s = model(X)
        # 分組 log-softmax
        m = torch.full((n,), -1e9).scatter_reduce(0, G, s, reduce="amax", include_self=True)
        z = torch.zeros(n).index_add(0, G, torch.exp(s - m[G]))
        loss = -(s[T] - m[G[T]] - torch.log(z[G[T]])).mean()
        loss = loss + l2 * sum((p ** 2).sum() for p in model.parameters())
        loss.backward()
        return loss
    opt.step(closure)
    return model


@torch.no_grad()
def predict(model, X):
    return int(torch.argmax(model(X)))


LEARN_GUARD = 1.5


def guarded(r, j):
    """上線版守門（2026-11-17 維護者決定，NeuralReranker.choose 相同）：
    無前文不換（合成評測的下降都在無前文題；實機無前文題救回 2、改壞 2）；
    原第 1 學過 ≥1.5 次且新候選從沒選過也不換（保住「選過的詞優先」）"""
    if j == 0 or not r["context"]:
        return 0
    if r["cands"][0]["learn"] >= LEARN_GUARD and r["cands"][j]["learn"] == 0:
        return 0
    return j


def evaluate(model, rows, data, margin=0.0, guard=False):
    """第 1 候選正確率、救回、改壞；margin＞0 時新選擇需比原第 1 高出 margin 才換；guard＝上線版守門"""
    hit = fixed = broken = 0
    examples = []
    for r, item in zip(rows, data):
        X, y = item[0], item[1]
        base = y == 0
        pick = 0
        if X is not None and len(X) > 1:
            s = model(X).masked_fill(item[2], -1e9)
            j = int(torch.argmax(s))
            if j != 0 and s[j] - s[0] >= margin:
                pick = guarded(r, j) if guard else j
        new = y >= 0 and pick == y
        hit += new
        fixed += new and not base
        broken += base and not new
        if new != base:
            examples.append(("救回" if new else "改壞", r["keys"], r["context"][-8:], r["cands"][0]["s"],
                             r["cands"][pick]["s"], r["expected"]))
    return hit, fixed, broken, examples


def split(rows):
    n = len(rows)
    a, b = int(n * 0.6), int(n * 0.8)
    return rows[:a], rows[a:b], rows[b:]


L2_GRID = [0, 1e-4, 1e-3, 3e-3, 1e-2, 3e-2]


def fit_variant(train_rows, dev_rows, use_lm, kind):
    tr = tensorize(train_rows, use_lm, train=True)
    dv = tensorize(dev_rows, use_lm)
    best = None
    for l2 in L2_GRID:
        m = train(tr, kind, l2)
        h, f, b, _ = evaluate(m, dev_rows, dv)
        if best is None or h > best[0]:
            best = (h, l2, m)
    # 保守 margin：dev 上改壞 ≤ 救回 1/3 中救回最多者
    model = best[2]
    margins = [0, 0.25, 0.5, 1, 1.5, 2, 3]
    ok = [(mg, evaluate(model, dev_rows, dv, mg)) for mg in margins]
    safe = [(mg, e) for mg, e in ok if e[2] * 3 <= e[1]]
    margin = max(safe, key=lambda t: t[1][0])[0] if safe else 3
    return model, best[1], margin


def report(name, rows, data, model, margin, guard=False):
    base = sum(item[1] == 0 for item in data)
    h, f, b, ex = evaluate(model, rows, data, margin, guard)
    n = len(rows)
    print(f"  {name}：{base / n:.2%} → {h / n:.2%}（{(h - base) / n * 100:+.2f}pt），救回 {f}、改壞 {b}")
    return ex


def cmd_fit(path, *flags):
    rows = load(path)
    tr, dv, te = split(rows)
    has_lm = "lm" in rows[0]["cands"][0]
    ceiling = lambda rs: sum(any(norm(c["s"]) == norm(r["expected"]) for c in r["cands"]) for r in rs) / len(rs)
    print(f"切分 訓練 {len(tr)}／調參 {len(dv)}／測試 {len(te)}；調參段上限 {ceiling(dv):.2%}、測試段上限 {ceiling(te):.2%}")
    variants = [("A 引擎特徵", False, "linear")]
    if has_lm:
        variants += [("B ＋神經 LM", True, "linear"), ("M MLP(B)", True, "mlp")]
    for name, use_lm, kind in variants:
        model, l2, margin = fit_variant(tr, dv, use_lm, kind)
        print(f"■ {name}（l2={l2}，margin={margin}）")
        dvd = tensorize(dv, use_lm)
        report("調參段", dv, dvd, model, 0)
        report("調參段 保守", dv, dvd, model, margin)
        if "--test" in flags:
            ted = tensorize(te, use_lm)
            report("測試段", te, ted, model, 0)
            ex = report("測試段 保守", te, ted, model, margin)
            if "--examples" in flags:
                for e in ex[:40]:
                    print("    ", *e)
        if kind == "linear":
            names = BASE_NAMES + (LM_NAMES if use_lm else [])
            w = model.w.weight.detach().squeeze(0).tolist()
            print("   權重：" + "、".join(f"{n}={v:+.2f}" for n, v in sorted(zip(names, w), key=lambda t: -abs(t[1]))))


def cmd_apply(path, *others):
    rows = load(path)
    tr, dv, _ = split(rows)
    has_lm = all("lm" in load(p)[0]["cands"][0] for p in others if load(p) and load(p)[0]["cands"]) and "lm" in rows[0]["cands"][0]
    for name, use_lm in [("A", False)] + ([("B", True)] if has_lm else []):
        model, l2, margin = fit_variant(tr, dv, use_lm, "linear")
        print(f"■ {name}（訓練段權重，l2={l2}，margin={margin}）")
        for p in others:
            rs = [r for r in load(p) if r["cands"]]
            d = tensorize(rs, use_lm)
            report(os.path.basename(p), rs, d, model, margin)


ALT_LIMIT = 2  # 同 NeuralReranker.alternativeLimit


def drop_raw(rows):
    """上線版挑選池：不跑照打路徑（2026-11-17 離線比較：有無照打路徑結果相同）；
    整句解碼其他路徑的句子（src nbest，2026-11-21 起）只留前 ALT_LIMIT 句"""
    out = []
    for r in rows:
        cands, alts = [], 0
        for c in r["cands"]:
            if c["src"] == "raw":
                continue
            if c["src"] == "nbest":
                alts += 1
                if alts > ALT_LIMIT:
                    continue
            cands.append(c)
        out.append({**r, "cands": cands})
    return out


def production_model(path):
    rows = drop_raw(load(path))
    return train(tensorize(rows, True, train=True), "linear", 0)


def cmd_weights(path):
    model = production_model(path)
    w = model.w.weight.detach().squeeze(0).tolist()
    names = BASE_NAMES + LM_NAMES
    print("    static let weights: [Double] = [")
    for n, v in zip(names, w):
        print(f"        {v!r},  // {n}")
    print("    ]")


def cmd_check(path, *others):
    model = production_model(path)
    for p in others:
        rs = [r for r in drop_raw(load(p)) if r["cands"]]
        d = tensorize(rs, True)
        report(os.path.basename(p) + " 不守門", rs, d, model, 0)
        report(os.path.basename(p) + " 守門", rs, d, model, 0, guard=True)


def cmd_fixture(path, out_path, *eval_paths, per_file=400):
    """公開評測集上 Python 的上線版決策（含守門）。每個評測檔取：
    「模型想換第 1」的題（換成或被守門擋下）最多一半，其餘依序補未換的題"""
    model = production_model(path)
    out = []
    for eval_path in eval_paths:
        rows = [r for r in drop_raw(load(eval_path)) if len(r["cands"]) >= 2]
        data = tensorize(rows, True)
        wanted, kept = [], []
        for r, item in zip(rows, data):
            s = model(item[0]).masked_fill(item[2], -1e9)
            j = int(torch.argmax(s))
            pick = guarded(r, j)
            rec = {"id": r["id"], "keys": r["keys"], "context": r["context"], "top": r["cands"][0]["s"],
                   "pick": r["cands"][pick]["s"],
                   "margin": float(s[j] - torch.sort(s, descending=True).values[1])}
            (wanted if j else kept).append(rec)
        take = wanted[: per_file // 2]
        take += kept[: per_file - len(take)]
        out += take
        changed = sum(x["top"] != x["pick"] for x in take)
        print(f"{os.path.basename(eval_path)}：{len(take)} 題（模型想換 {len(wanted)}，取 {min(len(wanted), per_file // 2)}；"
              f"守門後實際換 {changed}）")
    json.dump(out, open(out_path, "w", encoding="utf-8"), ensure_ascii=False, indent=0)
    print(f"{out_path}：共 {len(out)} 題")


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    cmd, *rest = sys.argv[1:]
    {"score": cmd_score, "fit": cmd_fit, "apply": cmd_apply, "weights": cmd_weights, "fixture": cmd_fixture, "check": cmd_check}[cmd](*rest)
