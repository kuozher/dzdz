#!/usr/bin/env python3
"""串流讀取 Google Books Ngram v3（20200217）英文 1-gram，統計近年詞次，供英文拼字建議的詞頻使用。

來源：Google Books Ngram Viewer，CC BY 3.0 Unported
  https://storage.googleapis.com/books/ngrams/books/datasetsv3.html
  檔案：http://storage.googleapis.com/books/ngrams/books/20200217/eng/1-000NN-of-00024.gz（24 片，壓縮後約 13.4GB）
格式：`詞<TAB>年,match_count,volume_count<TAB>年,…`；詞性分列帶 `_NOUN` 等後綴，另有不帶後綴的總計列。

處理：
- 只取不帶詞性後綴的列，加總 YEAR_FROM～YEAR_TO 的 match_count（偏向現代用法）。
- 只保留：小寫後在詞表（ESDB en_US-large）中的詞（保留原大小寫分列），縮約片段（n't、's、'm…），
  以及總次數 ≥ --keep-min 的純英文字母詞（給人工檢視詞表沒收的常用字）。
- 不落地原始檔：逐片下載、解壓、過濾，多片平行處理。

輸出 TSV：`詞<TAB>次數`，第一行為 `#total<TAB>同年段全語料總詞數`（取自 totalcounts-1）。

用法：
    python3 -I tools/english_gbooks_counts.py --wordlist ~/SmoothInputData/corpora/english/esdb/en_US-large.txt \
        -o ~/SmoothInputData/corpora/english/gbooks_2000_2019.tsv [--jobs 6] [--shards 0,1]
"""

from __future__ import annotations

import argparse
import re
import sys
import urllib.request
import zlib
from concurrent.futures import ProcessPoolExecutor, as_completed
from pathlib import Path

BASE = "http://storage.googleapis.com/books/ngrams/books/20200217/eng/"
SHARDS = 24
YEAR_FROM = 2000
YEAR_TO = 2019
FRAGMENTS = {"n't", "'s", "'m", "'re", "'ll", "'ve", "'d", "'S", "N'T"}
ALPHA = re.compile(r"^[A-Za-z]+$")

_wanted: set[str] = set()
_keep_min = 0


def _init(wanted: set[str], keep_min: int) -> None:
    global _wanted, _keep_min
    _wanted = wanted
    _keep_min = keep_min


def _sum_years(fields: list[str]) -> int:
    total = 0
    for f in fields:
        year_end = f.find(",")
        year = int(f[:year_end])
        if YEAR_FROM <= year <= YEAR_TO:
            total += int(f[year_end + 1 : f.find(",", year_end + 1)])
    return total


def process_shard(index: int) -> dict[str, int]:
    url = f"{BASE}1-{index:05d}-of-{SHARDS:05d}.gz"
    counts: dict[str, int] = {}
    decomp = zlib.decompressobj(16 + zlib.MAX_WBITS)
    tail = b""
    with urllib.request.urlopen(url, timeout=120) as resp:
        while True:
            chunk = resp.read(1 << 22)
            if not chunk:
                data = tail + decomp.flush()
                lines = data.split(b"\n")
                tail = b""
            else:
                data = tail + decomp.decompress(chunk)
                lines = data.split(b"\n")
                tail = lines.pop()
            for raw in lines:
                if not raw:
                    continue
                tab = raw.find(b"\t")
                word = raw[:tab].decode("utf-8", "replace")
                if "_" in word:
                    continue  # 詞性分列（word_NOUN）或標記（_START_ 等）
                lower = word.lower()
                in_list = lower in _wanted or word in FRAGMENTS
                if not in_list and not ALPHA.match(word):
                    continue
                n = _sum_years(raw[tab + 1 :].decode("ascii").split("\t"))
                if n == 0:
                    continue
                if in_list or n >= _keep_min:
                    counts[word] = counts.get(word, 0) + n
            if not chunk:
                break
    return counts


def total_tokens() -> int:
    with urllib.request.urlopen(BASE + "totalcounts-1", timeout=60) as resp:
        text = resp.read().decode("ascii")
    total = 0
    for f in text.split():
        parts = f.split(",")
        if len(parts) >= 2 and YEAR_FROM <= int(parts[0]) <= YEAR_TO:
            total += int(parts[1])
    return total


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--wordlist", required=True, type=Path)
    ap.add_argument("-o", "--output", required=True, type=Path)
    ap.add_argument("--jobs", type=int, default=6)
    ap.add_argument("--keep-min", type=int, default=200_000)
    ap.add_argument("--shards", default="", help="只跑指定片（逗號分隔，測試用）")
    args = ap.parse_args()

    wanted = set()
    for line in args.wordlist.read_text(encoding="utf-8").splitlines():
        w = line.strip()
        if w:
            wanted.add(w.lower())
    shards = [int(s) for s in args.shards.split(",")] if args.shards else list(range(SHARDS))

    merged: dict[str, int] = {}
    with ProcessPoolExecutor(max_workers=args.jobs, initializer=_init, initargs=(wanted, args.keep_min)) as pool:
        futures = {pool.submit(process_shard, i): i for i in shards}
        for done, fut in enumerate(as_completed(futures), 1):
            for w, n in fut.result().items():
                merged[w] = merged.get(w, 0) + n
            print(f"[{done}/{len(shards)}] shard {futures[fut]} 完成，累計 {len(merged)} 詞", file=sys.stderr, flush=True)

    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.open("w", encoding="utf-8") as out:
        out.write(f"#total\t{total_tokens()}\n")
        for w, n in sorted(merged.items(), key=lambda kv: -kv[1]):
            out.write(f"{w}\t{n}\n")
    print(f"寫出 {len(merged)} 詞 → {args.output}", file=sys.stderr)


if __name__ == "__main__":
    main()
