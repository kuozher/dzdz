#!/usr/bin/env python3
"""
SmoothInput MIT Traditional Chinese Zhuyin Lexicon Builder
Source: McBopomofo / McBopomofoWeb (MIT License, Copyright (c) The McBopomofo Authors)
Decodes McBopomofoWeb's WebData.ts absolute-order Bopomofo keys into a clean,
sorted TSV lexicon for SmoothInputCore.

輸出：
  - Packages/SmoothInputCore/LexiconSource/lexicon.tsv：唯一的詞庫來源（已提交，不打包）。
    寫出後會自動補上一／不本調讀音變體（第 4 欄標記「本調」，規則見 lexicon_tone_sandhi.py）。
  - lexicon.bin 不再提交：由 SwiftPM 建置外掛 `LexiconBinaryPlugin` 在每次建置時從 TSV 編譯並打包
    （`swift test` 與 Xcode 建置皆同），格式見 lexicon_binary.py。

用法：
  python3 -I tools/build_lexicon.py               重新下載並重建 TSV（含本調變體）
  python3 -I tools/build_lexicon.py --bake-sandhi 不下載，僅就地重新推導現有 TSV 的本調變體
  python3 -I tools/build_lexicon.py --bin-only    不下載，僅由現有 TSV 編譯 build/lexicon.bin
                                                  （供檢視或量測；App 與測試使用的是建置外掛的產物）
"""

from __future__ import annotations
import json
import os
import sys
import urllib.request
from pathlib import Path

# `python3 -I` 不會把腳本所在目錄加入 sys.path，故明確加入以載入同目錄模組
sys.path.insert(0, str(Path(__file__).resolve().parent))

from lexicon_binary import write_binary  # noqa: E402
from lexicon_tone_sandhi import HEADER_NOTE, VARIANT_TAG, apply_base_tone_variants, bake_tsv, format_row  # noqa: E402

CONSONANTS = [
    "", "ㄅ", "ㄆ", "ㄇ", "ㄈ",
    "ㄉ", "ㄊ", "ㄋ", "ㄌ",
    "ㄍ", "ㄎ", "ㄏ",
    "ㄐ", "ㄑ", "ㄒ",
    "ㄓ", "ㄔ", "ㄕ", "ㄖ",
    "ㄗ", "ㄘ", "ㄙ",
]
MEDIALS = ["", "ㄧ", "ㄨ", "ㄩ"]
VOWELS = [
    "", "ㄚ", "ㄛ", "ㄜ", "ㄝ",
    "ㄞ", "ㄟ", "ㄠ", "ㄡ",
    "ㄢ", "ㄣ", "ㄤ", "ㄥ",
    "ㄦ",
]
TONES = ["", "ˊ", "ˇ", "ˋ", "˙"]

WEBDATA_URL = "https://raw.githubusercontent.com/openvanilla/McBopomofoWeb/main/src/McBopomofo/WebData.ts"


def decode_syllable(two_chars: str) -> str | None:
    if len(two_chars) != 2:
        return None
    low = ord(two_chars[0]) - 48
    high = (ord(two_chars[1]) - 48) * 79
    order = low + high
    if order <= 0 or order >= 22 * 4 * 14 * 5:
        return None
    c_idx = order % 22
    order //= 22
    m_idx = order % 4
    order //= 4
    v_idx = order % 14
    order //= 14
    t_idx = order
    if t_idx >= len(TONES):
        return None
    s = CONSONANTS[c_idx] + MEDIALS[m_idx] + VOWELS[v_idx] + TONES[t_idx]
    return s if s else None


def decode_reading_key(key: str) -> str | None:
    if any(tag in key for tag in ("punctuation", "letter", "kana", "number", "ctrl")):
        return None
    if len(key) == 0 or len(key) % 2 != 0:
        return None
    syllables: list[str] = []
    for i in range(0, len(key), 2):
        syl = decode_syllable(key[i : i + 2])
        if not syl:
            return None
        syllables.append(syl)
    return "-".join(syllables)


def is_cjk_phrase(surface: str) -> bool:
    if not surface:
        return False
    for ch in surface:
        cp = ord(ch)
        if not (0x4E00 <= cp <= 0x9FFF or 0x3400 <= cp <= 0x4DBF):
            return False
    return True


SEED_ENTRIES: list[tuple[str, str, float]] = [
    ("ㄅㄚ", "八", -4.10),
    ("ㄅㄚ", "吧", -4.25),
    ("ㄅㄚ", "巴", -4.50),
    ("ㄊㄞˊ-ㄅㄟˇ", "台北", -3.50),
    ("ㄊㄞˊ-ㄅㄟˇ", "臺北", -3.65),
    ("ㄊㄞˊ-ㄨㄢ", "台灣", -3.20),
    ("ㄊㄞˊ-ㄨㄢ", "臺灣", -3.30),
    ("ㄓㄨㄥ", "中", -3.10),
    ("ㄓㄨㄥ-ㄨㄣˊ", "中文", -3.60),
    ("ㄕㄨ-ㄖㄨˋ-ㄈㄚˇ", "輸入法", -3.80),
    ("ㄕㄨ-ㄖㄨˋ", "輸入", -3.90),
    ("ㄓㄨˋ-ㄧㄣ", "注音", -3.85),
    ("ㄐㄧㄣ-ㄊㄧㄢ", "今天", -3.19),
    ("ㄊㄧㄢ-ㄑㄧˋ", "天氣", -3.65),
    ("ㄊㄧㄢ-ㄑㄧˋ-ㄑㄧㄥˊ", "天氣晴", -3.45),
    ("ㄐㄧㄣ-ㄊㄧㄢ-ㄊㄧㄢ-ㄑㄧˋ", "今天天氣", -3.40),
    ("ㄐㄧㄣ-ㄊㄧㄢ-ㄊㄧㄢ-ㄑㄧˋ-ㄑㄧㄥˊ", "今天天氣晴", -3.10),
    ("ㄐㄧㄣ-ㄊㄧㄢ-ㄊㄧㄢ-ㄑㄧˋ-ㄏㄣˇ-ㄏㄠˇ", "今天天氣很好", -3.05),
    ("ㄊㄧㄢ-ㄑㄧˋ-ㄏㄣˇ-ㄏㄠˇ", "天氣很好", -3.40),
    ("ㄏㄣˇ-ㄏㄠˇ", "很好", -3.75),
    ("ㄏㄣˇ", "很", -3.30),
    ("ㄏㄠˇ", "好", -3.15),
    ("ㄨㄛˇ", "我", -2.50),
    ("ㄋㄧˇ", "你", -2.60),
    ("ㄊㄚ", "他", -2.70),
    ("ㄉㄜ˙", "的", -1.80),
    ("ㄕˋ", "是", -2.20),
    ("ㄅㄨˋ", "不", -2.40),
    ("ㄗㄞˋ", "在", -2.55),
    ("ㄧㄡˇ", "有", -2.50),
    ("ㄓㄜˋ", "這", -2.80),
    ("ㄍㄜ˙", "個", -2.65),
    ("ㄕㄣˊ-ㄇㄜ˙", "什麼", -3.35),
    ("ㄖㄨˊ-ㄍㄨㄛˇ", "如果", -3.60),
    ("ㄧㄣ-ㄨㄟˋ", "因為", -3.55),
    ("ㄙㄨㄛˇ-ㄧˇ", "所以", -3.58),
    ("ㄉㄢˋ-ㄕˋ", "但是", -3.52),
    ("ㄎㄜˇ-ㄧˇ", "可以", -3.25),
    ("ㄒㄧㄝˋ-ㄒㄧㄝ˙", "謝謝", -3.65),
    ("ㄗㄠˇ-ㄢ", "早安", -4.10),
    ("ㄨㄢˇ-ㄢ", "晚安", -4.15),
    ("ㄧ-ㄌㄨˋ", "一路", -3.85),
    ("ㄇㄧㄣˊ-ㄗㄨˊ-ㄧ-ㄌㄨˋ", "民族一路", -3.90),
    ("ㄇㄧㄣˊ-ㄗㄨˊ-ㄦˋ-ㄌㄨˋ", "民族二路", -4.20),
    ("ㄇㄧㄣˊ-ㄗㄨˊ-ㄙㄢ-ㄌㄨˋ", "民族三路", -4.30),
    ("ㄇㄧㄣˊ-ㄕㄥ-ㄧ-ㄌㄨˋ", "民生一路", -4.10),
    ("ㄇㄧㄣˊ-ㄑㄩㄢˊ-ㄧ-ㄌㄨˋ", "民權一路", -4.15),
    ("ㄓㄨㄥ-ㄏㄨㄚˊ-ㄧ-ㄌㄨˋ", "中華一路", -4.15),
    ("ㄓㄨㄥ-ㄕㄢ-ㄧ-ㄌㄨˋ", "中山一路", -4.10),
    ("ㄐㄧㄢˋ-ㄍㄨㄛˊ-ㄧ-ㄌㄨˋ", "建國一路", -4.20),
    ("ㄅㄛˊ-ㄞˋ-ㄧ-ㄌㄨˋ", "博愛一路", -4.20),
    ("ㄗˋ-ㄧㄡˊ-ㄧ-ㄌㄨˋ", "自由一路", -4.20),
]


def main() -> None:
    repo_root = Path(__file__).resolve().parent.parent
    package_root = repo_root / "Packages" / "SmoothInputCore"
    # TSV 為唯一詞庫來源（不打包進 App）；打包用的 lexicon.bin 由建置外掛產生
    out_path = package_root / "LexiconSource" / "lexicon.tsv"
    # 手動編譯的 bin 只放在 repo 的 build/（已忽略），不放進套件目錄，避免與外掛產物混淆
    bin_path = repo_root / "build" / "lexicon.bin"

    # `--bin-only`：不重新下載，僅由現有 TSV 編譯 build/lexicon.bin
    if "--bin-only" in sys.argv[1:]:
        write_binary(out_path, bin_path)
        return

    # `--bake-sandhi`：不重新下載，僅就地重新推導本調變體
    if "--bake-sandhi" in sys.argv[1:]:
        added = bake_tsv(out_path)
        print(f"已補上 {len(added)} 筆一／不本調讀音變體至 {out_path}")
        # 重排會打亂國教院同分排序，須接著重跑（重複執行結果不變）
        print("請接著執行 python3 -I tools/lexicon_naer_tiebreak.py 還原同分排序")
        return

    out_path.parent.mkdir(parents=True, exist_ok=True)

    entries_by_key: dict[tuple[str, str], float] = {}

    # Seed high-priority Taiwanese Mandarin entries
    for reading, surface, score in SEED_ENTRIES:
        if is_cjk_phrase(surface) and score > -50.0:
            entries_by_key[(reading, surface)] = score

    try:
        print(f"Downloading MIT McBopomofoWeb lexicon from {WEBDATA_URL} ...")
        raw_ts = urllib.request.urlopen(WEBDATA_URL, timeout=20).read().decode("utf-8")
        start_idx = raw_ts.find("`{")
        end_idx = raw_ts.rfind("}`")
        if start_idx != -1 and end_idx != -1:
            json_str = raw_ts[start_idx + 1 : end_idx + 1]
            json_str = json_str.replace("\\`", "`").replace("\\${", "${")
            raw_map: dict[str, str] = json.loads(json_str)
            print(f"Parsed {len(raw_map)} reading keys from McBopomofoWeb.")
            for enc_key, val_str in raw_map.items():
                clean_key = enc_key.replace("\\\\", "\\")
                reading = decode_reading_key(clean_key)
                if not reading:
                    continue
                parts = val_str.split(" ")
                for i in range(0, len(parts) - 1, 2):
                    surface = parts[i]
                    if not is_cjk_phrase(surface):
                        continue
                    try:
                        score = float(parts[i + 1])
                    except ValueError:
                        continue
                    # Import the full McBopomofo Traditional Chinese lexicon (~160,642 entries)
                    if len(surface) >= 1 and score >= -12.0:
                        prev = entries_by_key.get((reading, surface))
                        if prev is None or score > prev:
                            entries_by_key[(reading, surface)] = score
    except Exception as exc:
        print(f"Warning: online fetch failed ({exc}), using offline seed lexicon.", file=sys.stderr)

    # Sort by reading asc, then score desc
    sorted_items = sorted(
        entries_by_key.items(),
        key=lambda kv: (kv[0][0], -kv[1], kv[0][1]),
    )

    # 分數先格式化為 TSV 字串，再補上本調變體（與 `--bake-sandhi` 共用同一段邏輯）
    rows = [(reading, surface, f"{score:.4f}", "") for (reading, surface), score in sorted_items]
    rows, added = apply_base_tone_variants(rows)

    with out_path.open("w", encoding="utf-8", newline="\n") as f:
        f.write("# SmoothInput MIT Traditional Chinese Lexicon (derived from McBopomofo, MIT License)\n")
        f.write(HEADER_NOTE + "\n")
        for row in rows:
            f.write(format_row(row))

    print(
        f"Wrote {len(rows)} entries ({len(added)} {VARIANT_TAG} variants) to {out_path} "
        f"({out_path.stat().st_size / 1024:.1f} KB)"
    )


if __name__ == "__main__":
    main()
