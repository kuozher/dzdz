#!/usr/bin/env python3
"""
SmoothInput bigram 二進位編譯器（bigram.tsv -> bigram.bin），供 `BigramModel` 以 `mmap` 載入。

輸入（`tools/build_bigram_pmi.py` 產生）：`previous<TAB>current<TAB>strength`，strength 為 PMI（log10，> 0）；`#` 開頭為註解。

二進位格式（版本 2，整數皆為小端序 UInt32，各區段起點對齊 8 位元組）：

  偏移  欄位
  0     magic = b"SIBG"
  4     version = 2（對應 Swift `BigramModel.version`）
  8     fileLength
  12    previousCount         前詞數 P
  16    previousTableOffset   (P + 1) 筆 12 位元組紀錄：previousRef(UInt32)、rowStart(UInt32)、maxStrength(UInt8)＋3 位元組補零；
                              依前詞 UTF-8 位元組序排列（查詢時二分搜尋）；最後一筆為哨兵（previousRef = 0xFFFFFFFF、rowStart = 總列數）
  20    rowCount              列數 R
  24    rowTableOffset        R 筆 5 位元組紀錄：surfaceRef(UInt32)、strength(UInt8)；
                              第 p 個前詞的後詞為 rows[rowStart_p ..< rowStart_{p+1}]，依後詞 UTF-8 位元組序排列（二分搜尋）
  28    stringPoolOffset
  32    stringPoolLength      字串池：每個字串為「1 位元組長度 + UTF-8 內容」，以位元組偏移參照並去重
  36    保留至 40 位元組

強度量化：round(PMI × 31)，上限 255（約 8.2）。

用法：bigram_binary.py <bigram.tsv> <bigram.bin>
"""

from __future__ import annotations

import struct
import sys
from pathlib import Path

MAGIC = b"SIBG"
VERSION = 2
HEADER_SIZE = 40
SENTINEL = 0xFFFFFFFF
STRENGTH_SCALE = 31


def parse(path: Path) -> list[tuple[str, str, float]]:
    rows: list[tuple[str, str, float]] = []
    for line in path.read_text(encoding="utf-8").splitlines():
        if not line or line.startswith("#"):
            continue
        cols = line.split("\t")
        if len(cols) != 3:
            raise ValueError(f"欄數錯誤：{line!r}")
        rows.append((cols[0], cols[1], float(cols[2])))
    return rows


def quantize(strength: float) -> int:
    return max(0, min(255, round(strength * STRENGTH_SCALE)))


def _align(buf: bytearray) -> None:
    while len(buf) % 8:
        buf.append(0)


def encode(rows: list[tuple[str, str, float]]) -> bytes:
    pool = bytearray()
    refs: dict[str, int] = {}

    def ref(s: str) -> int:
        if s not in refs:
            data = s.encode("utf-8")
            if len(data) > 255:
                raise ValueError(f"字串過長：{s!r}")
            refs[s] = len(pool)
            pool.append(len(data))
            pool.extend(data)
        return refs[s]

    grouped: dict[str, dict[str, int]] = {}
    for previous, surface, strength in rows:
        q = quantize(strength)
        if q == 0:
            continue
        successors = grouped.setdefault(previous, {})
        successors[surface] = max(successors.get(surface, 0), q)
    previous_keys = sorted(grouped, key=lambda s: s.encode("utf-8"))

    previous_table = bytearray()
    row_table = bytearray()
    row_count = 0
    for previous in previous_keys:
        successors = grouped[previous]
        previous_table += struct.pack("<IIB3x", ref(previous), row_count, max(successors.values()))
        for surface in sorted(successors, key=lambda s: s.encode("utf-8")):
            row_table += struct.pack("<IB", ref(surface), successors[surface])
            row_count += 1
    previous_table += struct.pack("<IIB3x", SENTINEL, row_count, 0)

    out = bytearray(HEADER_SIZE)
    previous_offset = len(out)
    out += previous_table
    _align(out)
    row_offset = len(out)
    out += row_table
    _align(out)
    pool_offset = len(out)
    out += pool
    _align(out)

    header = MAGIC + struct.pack(
        "<IIIIIIII", VERSION, len(out), len(previous_keys), previous_offset,
        row_count, row_offset, pool_offset, len(pool),
    )
    out[: len(header)] = header
    return bytes(out)


def main() -> None:
    args = sys.argv[1:]
    if len(args) != 2:
        print("用法：bigram_binary.py <bigram.tsv> <bigram.bin>", file=sys.stderr)
        sys.exit(2)
    data = encode(parse(Path(args[0])))
    out = Path(args[1])
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_bytes(data)


if __name__ == "__main__":
    main()
