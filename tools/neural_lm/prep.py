"""C4 zh_TW → 字級語言模型訓練資料。

用法：python -I prep.py <c4 資料夾> <輸出資料夾> [--vocab 6000] [--clean] [--vocab-from <vocab.json>]
輸出：vocab.json（字表）、train.bin／valid.bin（uint16 token 序列，句子之間以 <s> 分隔）。

清理：依換行與句末標點切句；漢字比例 ≥ 0.8、至少 6 個漢字；英數字連續段 → <x>；
未收錄字 → <unk>；完全相同的句子只留一次；排除與評測答案（≥ 6 字）相同的句子，避免洩題。
--clean（2026-11-24 v3 實驗用；未上線）：整頁丟掉借貸 SEO 頁（每千漢字「貸」≥ 2 次或借貸標記詞 ≥ 4 次；
  未清洗時含「貸」句佔 12% token，抽樣 ≥ 95% 是 SEO），句首 12 字相同的句子最多留 3 句（模板頁近似去重）。
--vocab-from：沿用既有字表（新舊模型輸入輸出一致、可用同一份驗證集比較困惑度）。
"""
import argparse
import collections
import glob
import hashlib
import json
import os
import re
import sys

import numpy as np
import pyarrow.parquet as pq

PUNCT = "，。！？、；：「」『』（）…"
SPECIALS = ["<pad>", "<s>", "<unk>", "<x>"]
SPLIT = re.compile(r"[\n。！？!?]+")
LOAN_MARKS = re.compile("率利|小額|二胎|借錢|代辦|過件|試算|信貸|車貸|房貸|貸款|借款|快速撥款|免保人|當鋪|融資|利率")
TEMPLATE_PREFIX, TEMPLATE_CAP = 12, 3
ASCII_RUN = re.compile(r"[A-Za-z0-9０-９Ａ-Ｚａ-ｚ][A-Za-z0-9０-９Ａ-Ｚａ-ｚ.,%'\-_/]*")


def is_han(ch):
    o = ord(ch)
    return 0x3400 <= o <= 0x4DBF or 0x4E00 <= o <= 0x9FFF or 0xF900 <= o <= 0xFAFF or 0x20000 <= o <= 0x3134F


def sentences(text):
    for raw in SPLIT.split(text):
        s = ASCII_RUN.sub("\x01", raw.strip())
        s = re.sub(r"\s+", "", s)
        s = re.sub(r"\x01+", "\x01", s)
        han = sum(1 for c in s if is_han(c))
        if han < 6 or han / max(len(s), 1) < 0.8 or len(s) > 120:
            continue
        # 過濾同一字重複過多（垃圾頁）
        if collections.Counter(s).most_common(1)[0][1] > max(6, len(s) // 3):
            continue
        yield s


def is_loan_seo(text):
    """借貸 SEO 頁：每千漢字「貸」≥ 2 次，或借貸標記詞 ≥ 4 次"""
    han = sum(1 for c in text if is_han(c)) or 1
    return text.count("貸") * 1000 >= 2 * han or len(LOAN_MARKS.findall(text)) * 1000 >= 4 * han


def eval_answers():
    """評測答案（只排除 6 字以上，短詞本來就會在語料出現）"""
    out = set()
    root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "eval")
    personal = os.path.expanduser("~/SmoothInputData/my_context.tsv")   # 維護者的個人評測集（不在 repo，存在才排除）
    for path in glob.glob(f"{root}/*.tsv") + ([personal] if os.path.exists(personal) else []):
        with open(path, encoding="utf-8") as f:
            for line in f:
                cols = line.rstrip("\n").split("\t")
                if len(cols) >= 4 and len(cols[3]) >= 6:
                    out.add(cols[3])
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("src")
    ap.add_argument("dst")
    ap.add_argument("--vocab", type=int, default=6000)
    ap.add_argument("--clean", action="store_true")
    ap.add_argument("--vocab-from")
    a = ap.parse_args()
    os.makedirs(a.dst, exist_ok=True)
    banned = eval_answers()
    files = sorted(glob.glob(os.path.join(a.src, "train-*.parquet")))
    valid_file = glob.glob(os.path.join(a.src, "validation-*.parquet"))[0]

    seen = set()
    prefixes = collections.Counter()
    kept = {"train": [], "valid": []}
    dropped_eval = dropped_seo = dropped_template = 0
    for split, paths in (("valid", [valid_file]), ("train", files)):
        for p in paths:
            for text in pq.read_table(p, columns=["text"]).column("text").to_pylist():
                if a.clean and is_loan_seo(text):
                    dropped_seo += 1
                    continue
                for s in sentences(text):
                    h = hashlib.blake2b(s.encode(), digest_size=8).digest()
                    if h in seen:
                        continue
                    seen.add(h)
                    if a.clean and len(s) > TEMPLATE_PREFIX:
                        key = s[:TEMPLATE_PREFIX]
                        prefixes[key] += 1
                        if prefixes[key] > TEMPLATE_CAP:
                            dropped_template += 1
                            continue
                    if banned_hit(s, banned):
                        dropped_eval += 1
                        continue
                    kept[split].append(s)
            print(f"{os.path.basename(p)}：累計 train {len(kept['train']):,} 句、valid {len(kept['valid']):,} 句", file=sys.stderr)

    counts = collections.Counter()
    for s in kept["train"]:
        counts.update(c for c in s if c != "\x01")
    if a.vocab_from:
        with open(a.vocab_from, encoding="utf-8") as f:
            vocab = json.load(f)
        chars = vocab[len(SPECIALS):]
    else:
        chars = [c for c, _ in counts.most_common() if is_han(c) or c in PUNCT][: a.vocab]
        vocab = SPECIALS + chars
    index = {c: i for i, c in enumerate(vocab)}
    total = sum(counts[c] for c in counts if is_han(c))
    covered = sum(counts[c] for c in chars if is_han(c))
    print(f"字表 {len(vocab)}；漢字覆蓋率 {covered / total:.4%}；排除含評測答案 {dropped_eval} 句；"
          f"借貸 SEO 頁 {dropped_seo:,} 頁、模板句 {dropped_template:,} 句", file=sys.stderr)

    for split in ("train", "valid"):
        ids = []
        for s in kept[split]:
            ids.append(1)
            ids.extend(3 if c == "\x01" else index.get(c, 2) for c in s)
        arr = np.array(ids, dtype=np.uint16)
        arr.tofile(os.path.join(a.dst, f"{split}.bin"))
        print(f"{split}：{len(kept[split]):,} 句、{len(arr):,} tokens", file=sys.stderr)
    with open(os.path.join(a.dst, "vocab.json"), "w", encoding="utf-8") as f:
        json.dump(vocab, f, ensure_ascii=False)


_banned_by_len = None


def banned_hit(s, banned):
    """s 是否含任一評測答案（以子字串長度分組查詢）"""
    global _banned_by_len
    if _banned_by_len is None:
        _banned_by_len = collections.defaultdict(set)
        for b in banned:
            _banned_by_len[len(b)].add(b)
    for n, group in _banned_by_len.items():
        if n > len(s):
            continue
        for i in range(len(s) - n + 1):
            if s[i:i + n] in group:
                return True
    return False


if __name__ == "__main__":
    main()
