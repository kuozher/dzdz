#!/usr/bin/env python3
"""
「一／不」本調讀音變體（tone sandhi base-tone variants）

小麥注音詞庫的多字詞多半只收錄變調後的讀音，例如：
  - 不要  只有 ㄅㄨˊ-ㄧㄠˋ（「不」在四聲前變讀二聲）
  - 一定  只有 ㄧˊ-ㄉㄧㄥˋ、一起 只有 ㄧˋ-ㄑㄧˇ（「一」依後字變讀二聲或四聲）
但使用者常照字典本調輸入（不 = ㄅㄨˋ、一 = ㄧ 一聲），導致查不到詞或只能靠聲調容錯。

本模組在「詞庫建置期」一次補齊本調讀音，規則：
  1. 只處理字數 >= 2、且字數與音節數相同（逐字對齊）的詞條。
  2. 詞面中每個「不」若讀 ㄅㄨˊ 改為 ㄅㄨˋ；每個「一」若讀 ㄧˊ 或 ㄧˋ 改為 ㄧ（一聲，詞庫不標 ˉ）。
     同一詞條有多處變調時，一次全部改回本調（例：一模一樣 ㄧˋ-ㄇㄛˊ-ㄧˊ-ㄧㄤˋ → ㄧ-ㄇㄛˊ-ㄧ-ㄧㄤˋ）。
     輕聲（如 對不起 的 ㄅㄨ˙）不屬於一／不變調，不處理。
  3. 新讀音與原詞條同詞面、同分數（不另加懲罰）；若（讀音, 詞面）已存在則略過，不覆寫既有分數。
  4. 產生的資料列在 TSV 第 4 欄標記 `本調`，方便審閱與重新產生。

處理只發生在這一個地方，並直接寫回 `LexiconSource/lexicon.tsv`，因此 TSV 仍是唯一、可審閱的詞庫來源；
`lexicon.bin`（建置期由 SwiftPM 外掛編譯）與比對測試的參考實作都由同一份 TSV 產生。

步驟具確定性且可重複執行（idempotent）：先移除所有 `本調` 列，再由其餘詞條重新推導，
最後以與 `build_lexicon.py` 相同的鍵（讀音、分數由高到低、詞面）穩定排序寫回。

用法：`python3 -I tools/build_lexicon.py --bake-sandhi`（就地更新現有 TSV，不重新下載）
"""

from __future__ import annotations

from pathlib import Path

VARIANT_TAG = "本調"
HEADER_NOTE = (
    "# 第 4 欄標記「本調」者為一／不本調讀音變體，由 tools/lexicon_tone_sandhi.py 自動產生，"
    "請勿手動編輯（重新產生：python3 -I tools/build_lexicon.py --bake-sandhi）"
)

# 字 -> (變調讀音集合, 本調讀音)
SANDHI_RULES: dict[str, tuple[frozenset[str], str]] = {
    "不": (frozenset({"ㄅㄨˊ"}), "ㄅㄨˋ"),
    "一": (frozenset({"ㄧˊ", "ㄧˋ"}), "ㄧ"),
}

# TSV 資料列：(讀音, 詞面, 分數原始字串, 標記)；保留分數原字串以確保寫回時逐位元組不變
Row = tuple[str, str, str, str]


def base_tone_reading(reading: str, surface: str) -> str | None:
    """回傳把一／不變調改回本調後的讀音；不適用或無變調時回傳 None。"""
    syllables = reading.split("-")
    if len(surface) < 2 or len(syllables) != len(surface):
        return None
    changed = False
    out = list(syllables)
    for i, ch in enumerate(surface):
        rule = SANDHI_RULES.get(ch)
        if rule and syllables[i] in rule[0]:
            out[i] = rule[1]
            changed = True
    return "-".join(out) if changed else None


def sort_key(row: Row) -> tuple[str, float, str]:
    """與 build_lexicon.py 輸出順序相同：讀音遞增、分數遞減、詞面遞增。"""
    return (row[0], -float(row[2]), row[1])


def apply_base_tone_variants(rows: list[Row]) -> tuple[list[Row], list[Row]]:
    """移除舊的本調列、重新推導後合併排序。回傳（完整資料列, 新增的本調列）。"""
    base_rows = [r for r in rows if r[3] != VARIANT_TAG]
    existing = {(r[0], r[1]) for r in base_rows}
    added: list[Row] = []
    for reading, surface, score, _ in base_rows:
        variant = base_tone_reading(reading, surface)
        if variant is None or (variant, surface) in existing:
            continue
        existing.add((variant, surface))
        added.append((variant, surface, score, VARIANT_TAG))
    # Python 的 sorted 為穩定排序：既有列已依同一鍵排序，故相對順序完全不變
    merged = sorted(base_rows + added, key=sort_key)
    return merged, added


def read_tsv(path: Path) -> tuple[list[str], list[Row]]:
    comments: list[str] = []
    rows: list[Row] = []
    with path.open(encoding="utf-8", newline="") as f:
        for line in f:
            line = line.rstrip("\n")
            if not line:
                continue
            if line.startswith("#"):
                comments.append(line)
                continue
            cols = line.split("\t")
            if len(cols) < 3:
                raise ValueError(f"TSV 欄數不足：{line!r}")
            tag = cols[3] if len(cols) >= 4 else ""
            if tag not in ("", VARIANT_TAG):
                raise ValueError(f"未知的第 4 欄標記：{line!r}")
            rows.append((cols[0], cols[1], cols[2], tag))
    return comments, rows


def format_row(row: Row) -> str:
    reading, surface, score, tag = row
    return f"{reading}\t{surface}\t{score}\t{tag}\n" if tag else f"{reading}\t{surface}\t{score}\n"


def write_tsv(path: Path, comments: list[str], rows: list[Row]) -> None:
    if HEADER_NOTE not in comments:
        comments = comments + [HEADER_NOTE]
    with path.open("w", encoding="utf-8", newline="\n") as f:
        for c in comments:
            f.write(c + "\n")
        for row in rows:
            f.write(format_row(row))


def bake_tsv(path: Path) -> list[Row]:
    """就地更新 TSV 的本調變體，回傳新增的資料列。"""
    comments, rows = read_tsv(path)
    merged, added = apply_base_tone_variants(rows)
    write_tsv(path, comments, merged)
    return added


def missing_variant_count(path: Path) -> int:
    """TSV 與「重新推導本調變體」結果不一致的資料列數（0 代表已正確烘入）。"""
    _, rows = read_tsv(path)
    merged, _ = apply_base_tone_variants(rows)
    # 只比內容、不比順序：lexicon_naer_tiebreak.py 會跨聲調重排同分列（無調索引的同分順序），不能被當成未烘入
    return 0 if sorted(merged) == sorted(rows) else max(1, len(set(merged) ^ set(rows)))
