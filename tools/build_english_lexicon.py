#!/usr/bin/env python3
"""產生英文拼字建議詞表 `LexiconSource/english.tsv`（`詞<TAB>log10 相對詞頻`）。

來源（皆可與 MIT 相容，詳見 NOTICE.md）：
- 詞表：ESDB（原 SCOWLv2）en_US-large（size ≤70），rel-2026.02.25，Kevin Atkinson，MIT 類寬鬆授權
  https://github.com/en-wl/wordlist-diff/blob/rel-2026.02.25/en_US-large.txt
- 詞頻 1：Google Books Ngram v3（20200217）英文 1-gram，2000–2019 年，CC BY 3.0
  （先以 tools/english_gbooks_counts.py 串流統計）
- 詞頻 2：Leipzig Corpora Collection 英文新聞（eng_news_2024_1M）與網頁（eng-com_web-public_2018_1M）語料詞表，CC BY
  https://wortschatz.uni-leipzig.de/en/download
- 補充字：LexiconSource/english_extra.txt（本專案自寫，MIT）：詞表沒收的常用口語、網路與科技用字，只列字、不給分數，
  分數一樣由上面的語料算出。

分數：有出現的來源各取相對頻率（大小寫合併規則見下）的 log10，加權平均（books 0.4、news 0.3、web 0.3），
每缺一個來源再扣 MISSING_PENALTY（不用極小值平滑：Google Books 有 40 次門檻、斷詞也不同，缺席不代表罕用）。
含撇號的字不採計 Google Books（它把 don't 拆成 do＋n't，也不算缺席）。
三個來源都沒出現的字給「最低觀測分數 − FLOOR_MARGIN」，排在所有有詞頻的字之後。
大小寫：小寫的字合計小寫、首字大寫、全大寫三種寫法的次數（句首、標題）；有大寫的字（Google、iPhone）只算原寫法與全大寫；
詞表另有的寫法（i／I、polish／Polish、us／US）不合併。
所有格 's（dog's）不收：補完時會擠掉正常的字；常見的縮約（it's、that's、let's…）例外。

用法：
    python3 -I tools/build_english_lexicon.py \
        --wordlist ~/SmoothInputData/corpora/english/esdb/en_US-large.txt \
        --gbooks ~/SmoothInputData/corpora/english/gbooks_2000_2019.tsv \
        --leipzig ~/SmoothInputData/corpora/english/leipzig/eng_news_2024_1M.tar.gz \
        --leipzig ~/SmoothInputData/corpora/english/leipzig/eng-com_web-public_2018_1M.tar.gz \
        -o Packages/SmoothInputCore/LexiconSource/english.tsv
"""

from __future__ import annotations

import argparse
import math
import re
import tarfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
EXTRA = ROOT / "Packages/SmoothInputCore/LexiconSource/english_extra.txt"
FLOOR_MARGIN = 0.5
MISSING_PENALTY = 0.3
WEIGHTS = {"gbooks": 0.4, "news": 0.3, "web": 0.3}
KEY_RE = re.compile(r"^[a-z']+$")
POSSESSIVE_KEEP = {
    "it's", "he's", "she's", "that's", "what's", "there's", "here's", "who's", "where's",
    "let's", "how's", "when's", "why's", "one's", "everyone's", "someone's", "nobody's",
}

HEADER = """\
# 英文拼字建議詞表（由 tools/build_english_lexicon.py 產生，請勿手動修改）
# 詞：ESDB／SCOWL en_US-large rel-2026.02.25（Kevin Atkinson，MIT 類授權）＋ english_extra.txt（本專案）
# 分數：log10 相對詞頻，Google Books Ngram v3 2000–2019（CC BY 3.0）與 Leipzig Corpora Collection 英文新聞、網頁語料（CC BY）加權平均
"""


def read_counts_tsv(path: Path) -> tuple[dict[str, int], int]:
    counts: dict[str, int] = {}
    total = 0
    with path.open(encoding="utf-8") as f:
        for line in f:
            word, _, n = line.rstrip("\n").partition("\t")
            if word == "#total":
                total = int(n)
            elif n:
                counts[word] = counts.get(word, 0) + int(n)
    return counts, total


def read_leipzig(path: Path) -> tuple[dict[str, int], int]:
    """Leipzig 語料包中的 *-words.txt：`id<TAB>詞<TAB>次數`（含標點與數字；總詞數以全部列加總）"""
    counts: dict[str, int] = {}
    total = 0
    with tarfile.open(path, "r:gz") as tar:
        member = next(m for m in tar if m.name.endswith("-words.txt"))
        f = tar.extractfile(member)
        assert f is not None
        for raw in f:
            parts = raw.decode("utf-8", "replace").rstrip("\n").split("\t")
            if len(parts) < 3 or not parts[2].isdigit():
                continue
            n = int(parts[2])
            total += n
            word = parts[1].replace("’", "'")
            counts[word] = counts.get(word, 0) + n
    return counts, total


def surface_count(counts: dict[str, int], surface: str, listed: set[str]) -> int:
    """詞表另有該大小寫寫法時（I、Polish、US）不合併，那些次數歸給它自己"""
    n = counts.get(surface, 0)
    upper = surface.upper()
    if upper != surface and upper not in listed:
        n += counts.get(upper, 0)
    if surface == surface.lower():
        cap = surface[:1].upper() + surface[1:]
        if cap != surface and cap not in listed:
            n += counts.get(cap, 0)
    return n


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--wordlist", required=True, type=Path)
    ap.add_argument("--gbooks", required=True, type=Path)
    ap.add_argument("--leipzig", action="append", default=[], type=Path, help="依序為 news、web")
    ap.add_argument("-o", "--output", required=True, type=Path)
    args = ap.parse_args()

    words: list[str] = []
    for line in args.wordlist.read_text(encoding="utf-8").splitlines():
        w = line.strip().replace("’", "'")
        key = w.lower()
        if not w or not KEY_RE.match(key):
            continue
        if key.endswith("'s") and key not in POSSESSIVE_KEEP:
            continue
        words.append(w)
    extra = [l.strip() for l in EXTRA.read_text(encoding="utf-8").splitlines() if l.strip() and not l.startswith("#")]
    known = set(words)
    words += [w for w in extra if w not in known]

    sources: dict[str, tuple[dict[str, int], int]] = {"gbooks": read_counts_tsv(args.gbooks)}
    for name, path in zip(["news", "web"], args.leipzig):
        sources[name] = read_leipzig(path)
    listed = set(words)

    rows: list[tuple[str, float | None]] = []
    for w in words:
        acc = weight = 0.0
        missing = 0
        for name, (counts, total) in sources.items():
            if name == "gbooks" and "'" in w:
                continue
            n = surface_count(counts, w, listed)
            if n == 0:
                missing += 1
                continue
            acc += WEIGHTS[name] * math.log10(n / total)
            weight += WEIGHTS[name]
        rows.append((w, round(acc / weight - MISSING_PENALTY * missing, 2) if weight else None))

    floor = min(sc for _, sc in rows if sc is not None) - FLOOR_MARGIN
    rows = [(w, floor if sc is None else sc) for w, sc in rows]

    rows.sort(key=lambda r: (r[0].lower(), r[0]))
    with args.output.open("w", encoding="utf-8") as out:
        out.write(HEADER)
        for w, s in rows:
            out.write(f"{w}\t{s}\n")
    scored = sum(1 for _, s in rows if s > floor)
    print(f"{len(rows)} 詞（{scored} 有詞頻，無詞頻者 {floor:.2f}）→ {args.output}")


if __name__ == "__main__":
    main()
