#!/usr/bin/env python3
"""由 Mozilla Common Voice 台灣華語句子（CC0）產生真實句子評測集 `eval/real_sentences.tsv`。

既有 `eval/zhuyin_eval.tsv` 的句子是手寫的 136 句，詞語類別又是以詞庫分數挑選
（原詞必為該讀音最高分），改動詞頻時會被結構性偏袒。本評測集用真人寫的日常句子，
只用來比較「整句首選是否正確」。

來源：https://github.com/common-voice/common-voice/tree/main/server/data/zh-TW （CC0 1.0）
用法：python3 -I tools/build_real_sentence_eval.py <zh-TW 句子檔目錄>

處理方式
--------
1. 以標點切成子句，只留 4–14 個漢字、全為漢字的子句，去重。
2. 以詞庫做最長詞優先的動態規劃斷詞（詞越長越好，同長度取分數高者），取得每段讀音；
   有任何字查不到讀音的子句捨棄。
3. 讀音歧義過濾：單字段若有兩個以上讀音且分數相差 < AMBIGUITY_GAP，視為無法確定讀音而捨棄；
   常見虛詞（了、的、得、著…）依 PARTICLE_READINGS 固定讀音。
4. 依子句文字的雜湊分成 dev（調參用）與 test（只在最後確認用），各取至多 MAX_PER_SPLIT 句。

讀音由我們的詞庫推得，仍可能有少數讀音錯誤；所有設定都用同一份按鍵比較，不影響前後比較的公平性。
"""

from __future__ import annotations

import hashlib
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LEXICON = ROOT / "Packages/SmoothInputCore/LexiconSource/lexicon.tsv"
OUTPUT = ROOT / "eval/real_sentences.tsv"
SOURCE_FILES = ["sentence-collector.txt", "setences.txt", "chatlogs.txt", "taipei_city_gov.txt", "lms.txt"]
MIN_CHARS, MAX_CHARS = 4, 14
MAX_WORD = 6
AMBIGUITY_GAP = 0.5
MAX_PER_SPLIT = 600
PARTICLE_READINGS = {
    "了": "ㄌㄜ˙", "的": "ㄉㄜ˙", "得": "ㄉㄜ˙", "著": "ㄓㄜ˙", "嗎": "ㄇㄚ˙",
    "呢": "ㄋㄜ˙", "吧": "ㄅㄚ˙", "啊": "ㄚ˙", "喔": "ㄛ", "哦": "ㄛˊ",
}
TONES = "ˊˇˋ˙"
HAN = re.compile(r"^[一-鿿]+$")


def load_lexicon() -> dict[str, list[tuple[str, float]]]:
    table: dict[str, list[tuple[str, float]]] = {}
    for line in LEXICON.read_text(encoding="utf-8").splitlines():
        if not line or line.startswith("#"):
            continue
        cols = line.split("\t")
        if len(cols) < 3 or (len(cols) > 3 and cols[3] == "本調"):
            continue
        reading, surface, score = cols[0], cols[1], float(cols[2])
        if len(reading.split("-")) != len(surface):
            continue
        table.setdefault(surface, []).append((reading, score))
    for readings in table.values():
        readings.sort(key=lambda r: -r[1])
    return table


def clauses(text: str) -> list[str]:
    out = []
    for part in re.split(r"[^一-鿿]+", text):
        if MIN_CHARS <= len(part) <= MAX_CHARS and HAN.match(part):
            out.append(part)
    return out


def segment(clause: str, table) -> list[str] | None:
    """最長詞優先：最小化段數，同段數時取分數總和較高者。"""
    n = len(clause)
    best: list[tuple[int, float, list[str]] | None] = [None] * (n + 1)
    best[0] = (0, 0.0, [])
    for i in range(n):
        if best[i] is None:
            continue
        count, score, segs = best[i]
        for j in range(i + 1, min(n, i + MAX_WORD) + 1):
            word = clause[i:j]
            if word not in table:
                continue
            cand = (count + 1, score + table[word][0][1], segs + [word])
            cur = best[j]
            if cur is None or (cand[0], -cand[1]) < (cur[0], -cur[1]):
                best[j] = cand
    return best[n][2] if best[n] else None


def reading_for(word: str, table) -> str | None:
    if word in PARTICLE_READINGS:
        return PARTICLE_READINGS[word]
    readings = table[word]
    if len(word) == 1 and len(readings) > 1 and readings[0][1] - readings[1][1] < AMBIGUITY_GAP:
        return None
    return readings[0][0]


def keys_for(reading: str) -> str:
    """詞庫讀音轉按鍵串：一聲（無聲調符號）補空白鍵 `ˉ`。"""
    return "".join(s if s[-1] in TONES else s + "ˉ" for s in reading.split("-"))


def main() -> None:
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    source_dir = Path(sys.argv[1])
    table = load_lexicon()
    seen: set[str] = set()
    rows = {"dev": [], "test": []}
    stats = {"子句": 0, "斷詞失敗": 0, "讀音歧義": 0}
    for name in SOURCE_FILES:
        path = source_dir / name
        if not path.exists():
            continue
        for line in path.read_text(encoding="utf-8").splitlines():
            for clause in clauses(line):
                if clause in seen:
                    continue
                seen.add(clause)
                stats["子句"] += 1
                segs = segment(clause, table)
                if not segs:
                    stats["斷詞失敗"] += 1
                    continue
                readings = [reading_for(w, table) for w in segs]
                if any(r is None for r in readings):
                    stats["讀音歧義"] += 1
                    continue
                digest = hashlib.sha256(clause.encode("utf-8")).hexdigest()
                split = "dev" if int(digest[:2], 16) % 2 == 0 else "test"
                keys = "".join(keys_for(r) for r in readings)
                note = "|".join(f"{w}:{r}" for w, r in zip(segs, readings))
                rows[split].append((digest, clause, keys, note))

    with OUTPUT.open("w", encoding="utf-8") as f:
        f.write("id\tcategory\tkeys\texpected\tnote\n")
        for split in ("dev", "test"):
            chosen = sorted(rows[split])[:MAX_PER_SPLIT]
            for index, (_, clause, keys, note) in enumerate(chosen, 1):
                f.write(f"real_{split}-{index:04d}\treal_{split}\t{keys}\t{clause}\t{note}\n")
    print(f"{stats}；可用 dev {len(rows['dev'])}、test {len(rows['test'])}，各取至多 {MAX_PER_SPLIT} 句 -> {OUTPUT}")


if __name__ == "__main__":
    main()
