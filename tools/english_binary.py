#!/usr/bin/env python3
"""把英文詞表 `LexiconSource/english.tsv` 編成 mmap 用的 `english.bin`（建置外掛呼叫；只用標準函式庫）。

english.tsv：`詞<TAB>分數`，分數為 log10 相對詞頻；`#` 開頭為註解。
查詢鍵為小寫（撇號統一為 '），同鍵可有多個寫法（polish／Polish、us／US），各自一列。

english.bin（little-endian）：
    0  magic "SIEN"
    4  u32 版本（VERSION）
    8  u32 檔案總長
    12 u32 詞數 N
    16 u32 詞條表位移（每筆 ENTRY_STRIDE=12 bytes，依查詢鍵的位元組順序排序，同鍵依分數高到低）
    20 u32 字串池位移
    24 u32 字串池長度
    28 u32 保留
    詞條：u32 鍵位移、u32 寫法位移、u8 鍵長、u8 寫法長、i16 分數×100
          （寫法與鍵相同時，寫法位移＝鍵位移）
鍵只允許 a–z 與撇號；其他字元的詞略過。

用法：python3 -I tools/english_binary.py <english.tsv> <english.bin>
"""

from __future__ import annotations

import re
import struct
import sys
from pathlib import Path

MAGIC = b"SIEN"
VERSION = 1
HEADER = 32
ENTRY_STRIDE = 12
KEY_RE = re.compile(r"^[a-z']+$")


def normalize_key(word: str) -> str:
    return word.replace("’", "'").lower()


def main() -> None:
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    src, dst = Path(sys.argv[1]), Path(sys.argv[2])
    rows: dict[tuple[str, str], float] = {}
    for lineno, line in enumerate(src.read_text(encoding="utf-8").splitlines(), 1):
        if not line or line.startswith("#"):
            continue
        parts = line.split("\t")
        if len(parts) != 2:
            sys.exit(f"{src}:{lineno}: 欄位數應為 2")
        word, score = parts[0], float(parts[1])
        key = normalize_key(word)
        if not KEY_RE.match(key) or len(key) > 255 or len(word.encode()) > 255:
            continue
        surface = word.replace("’", "'")
        rows[(key, surface)] = max(score, rows.get((key, surface), -99.0))

    entries = sorted(rows.items(), key=lambda kv: (kv[0][0].encode(), -kv[1], kv[0][1]))
    pool = bytearray()
    offsets: dict[str, int] = {}

    def intern(s: str) -> int:
        if s not in offsets:
            offsets[s] = len(pool)
            pool.extend(s.encode())
        return offsets[s]

    table = bytearray()
    for (key, surface), score in entries:
        k_off = intern(key)
        s_off = k_off if surface == key else intern(surface)
        q = max(-32768, min(32767, round(score * 100)))
        table += struct.pack("<IIBBh", k_off, s_off, len(key.encode()), len(surface.encode()), q)

    entry_off = HEADER
    pool_off = entry_off + len(table)
    total = pool_off + len(pool)
    header = struct.pack("<4sIIIIIII", MAGIC, VERSION, total, len(entries), entry_off, pool_off, len(pool), 0)
    dst.parent.mkdir(parents=True, exist_ok=True)
    dst.write_bytes(header + table + pool)
    print(f"english.bin：{len(entries)} 詞，{total / 1_048_576:.2f} MB", file=sys.stderr)


if __name__ == "__main__":
    main()
