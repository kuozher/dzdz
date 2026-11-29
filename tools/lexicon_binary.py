#!/usr/bin/env python3
"""
SmoothInput 詞庫二進位編譯器（lexicon.tsv -> lexicon.bin）

將 `lexicon.tsv` 離線預先計算成 `LexiconStore` 所需的四組索引，輸出可直接以 `mmap`
零拷貝載入的二進位檔案。鍵盤擴充功能啟動時不再逐行解析 TSV、也不再建立 Swift 字典，
只在查詢時解碼實際觸及的資料列，記憶體占用以檔案映射的乾淨分頁為主。

索引語意與舊版 Swift `LexiconStore.init(entries:)` 完全一致：
  - exact     ：正規化讀音（移除一聲 `ˉ`）-> 詞條，依分數由高到低穩定排序。
  - toneless  ：去聲調讀音 -> 詞條，依分數由高到低穩定排序。
  - initials  ：各音節首字（聲母簡拼）以 `-` 串接 -> 詞條，穩定排序後僅保留前 48 筆。
  - associated：保留槽位，固定寫入空索引（BUILDER_VERSION 2 起）。原為詞面前綴聯想，
                2026-11 起送出後的聯想詞改由 `NextWordModel`（nextword.bin）提供。
  「穩定排序」對應 Swift 標準函式庫 `sort` 的穩定實作，分數相同時保留 TSV 原始順序。

二進位格式（版本 2，整數皆為小端序 UInt32，分數為小端序 Float64，各區段起點對齊 8 位元組）：

  偏移  欄位
  0     magic = b"SILX"
  4     version = 2（格式版本，對應 Swift `MappedLexicon.version`）
  8     fileLength            整個檔案的位元組長度（載入時用於驗證）
  12    stringPoolOffset      字串池起點
  16    stringPoolLength      字串池長度
  20    entryCount            詞條數 M
  24    entryTableOffset      詞條表，每筆 16 位元組：readingRef(UInt32)、surfaceRef(UInt32)、score(Float64)
  28    索引描述子 × 4（exact、toneless、initials、associated），每組 12 位元組：
          keyCount            K
          keyTableOffset      (K + 1) 筆 8 位元組紀錄：keyRef(UInt32)、postingStart(UInt32)；
                              最後一筆為哨兵（keyRef = 0xFFFFFFFF、postingStart = 清單總長）。
                              紀錄依鍵的位元組序排列，查詢時以二分搜尋（memcmp）比對。
          postingsOffset      UInt32 清單；第 k 個鍵對應 postings[start_k ..< start_{k+1}]。
                              前三組索引存放詞條編號；associated 為保留的空索引。
  76    builderVersion        編譯器版本（BUILDER_VERSION；索引語意改變時遞增）
  80    sourceSHA256          來源 lexicon.tsv 原始位元組的 SHA-256（32 位元組）
  112   保留至 128 位元組

  建置外掛會同時產生 `GeneratedLexiconBuildInfo.swift`（--swift-info），內含同一組 SHA-256 與
  builderVersion；Swift 載入時比對標頭，不一致即視為詞庫過期或毀損並明確報錯。

  字串池：每個字串為「1 位元組長度 + 內容」，以其在字串池中的位元組偏移（Ref）參照，
  全檔共用並去重。字串依用途分兩種編碼：
    - 讀音類（詞條讀音與 exact／toneless／initials 索引鍵）：緊湊注音編碼，每個音節 2 位元組
      （大端序 UInt16，code = 聲母 + 22 × (介音 + 4 × (韻母 + 14 × 聲調))，各索引見下方表格，
      0 代表空），省略 `-` 分隔。相較 UTF-8（每個注音符號 3 位元組）縮小約 70%。
      僅「聲母、介音、韻母、聲調依序各至多一個且非空」的音節可編碼；編譯時驗證可逆。
      查詢字串若無法編碼，必然不等於任何索引鍵，直接視為查無資料。
    - 詞面類（詞條詞面、associated 前綴與後綴）：UTF-8。
  分數保留 Float64，以確保查詢期加上懲罰值後的排序與舊版完全相同。
"""

from __future__ import annotations

import hashlib
import re
import struct
import sys
from pathlib import Path

MAGIC = b"SILX"
VERSION = 2
# 索引建立邏輯（排序、上限、聯想詞規則等）有任何改變時遞增，Swift 端以產生的常數比對
BUILDER_VERSION = 2
HEADER_SIZE = 128
INITIALS_CAP = 48
SENTINEL_REF = 0xFFFFFFFF

TONES = {"ˉ", "ˊ", "ˇ", "ˋ", "˙"}

# 緊湊注音編碼表（須與 Swift `CompactReading` 完全一致）
CODE_CONSONANTS = ["", "ㄅ", "ㄆ", "ㄇ", "ㄈ", "ㄉ", "ㄊ", "ㄋ", "ㄌ", "ㄍ", "ㄎ", "ㄏ",
                   "ㄐ", "ㄑ", "ㄒ", "ㄓ", "ㄔ", "ㄕ", "ㄖ", "ㄗ", "ㄘ", "ㄙ"]
CODE_MEDIALS = ["", "ㄧ", "ㄨ", "ㄩ"]
CODE_VOWELS = ["", "ㄚ", "ㄛ", "ㄜ", "ㄝ", "ㄞ", "ㄟ", "ㄠ", "ㄡ", "ㄢ", "ㄣ", "ㄤ", "ㄥ", "ㄦ"]
CODE_TONES = ["", "ˊ", "ˇ", "ˋ", "˙", "ˉ"]

# 對應 Swift `Double(String)` 可接受的一般十進位格式（不含前後空白）
_SCORE_RE = re.compile(r"^[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?$")


def _check_surface(surface: str) -> None:
    """Python 以 Unicode 碼位處理字串，Swift 以字元（字素叢集）與正規等價比較處理。
    詞面僅含 CJK 統一表意文字時兩者完全一致，其餘一律中止編譯。"""
    for ch in surface:
        cp = ord(ch)
        if not (0x4E00 <= cp <= 0x9FFF or 0x3400 <= cp <= 0x4DBF):
            raise ValueError(f"詞面含非 CJK 統一表意文字：{surface!r}")


def encode_syllable(syl: str) -> int | None:
    parts = [CODE_CONSONANTS, CODE_MEDIALS, CODE_VOWELS, CODE_TONES]
    idx = [0, 0, 0, 0]
    slot = 0
    for ch in syl:
        while slot < 4 and ch not in parts[slot][1:]:
            slot += 1
        if slot >= 4:
            return None
        idx[slot] = parts[slot].index(ch)
        slot += 1
    code = idx[0] + 22 * (idx[1] + 4 * (idx[2] + 14 * idx[3]))
    return code if code != 0 else None


def decode_syllable(code: int) -> str:
    c = code % 22
    rest = code // 22
    m = rest % 4
    rest //= 4
    v = rest % 14
    t = rest // 14
    return CODE_CONSONANTS[c] + CODE_MEDIALS[m] + CODE_VOWELS[v] + CODE_TONES[t]


def encode_reading(reading: str) -> bytes:
    """讀音字串 -> 緊湊位元組；無法編碼或不可逆時中止編譯。"""
    out = bytearray()
    for syl in reading.split("-"):
        code = encode_syllable(syl)
        if code is None:
            raise ValueError(f"無法編碼的讀音：{reading!r}")
        out += struct.pack(">H", code)
    data = bytes(out)
    if decode_reading(data) != reading:
        raise ValueError(f"讀音編碼不可逆：{reading!r}")
    return data


def decode_reading(data: bytes) -> str:
    return "-".join(
        decode_syllable(struct.unpack_from(">H", data, i)[0]) for i in range(0, len(data), 2)
    )


def parse_tsv(path: Path) -> list[tuple[str, str, float]]:
    """與 `LexiconStore(tsvFileURL:)` 相同的解析規則：略過空行與 `#` 開頭行，欄數 >= 3 且分數可解析。"""
    entries: list[tuple[str, str, float]] = []
    text = path.read_text(encoding="utf-8")
    for line in re.split(r"\r\n|[\n\r\x85  ]", text):
        if not line or line.startswith("#"):
            continue
        cols = line.split("\t")
        if len(cols) < 3 or not _SCORE_RE.match(cols[2]):
            continue
        reading, surface = cols[0], cols[1]
        _check_surface(surface)
        entries.append((reading, surface, float(cols[2])))
    return entries


def normalize_reading_key(reading: str) -> str:
    return reading.replace("ˉ", "")


def strip_tones(reading: str) -> str:
    return "".join(ch for ch in reading if ch not in TONES)


def build_indices(entries: list[tuple[str, str, float]]):
    exact: dict[str, list[int]] = {}
    toneless: dict[str, list[int]] = {}
    initials: dict[str, list[int]] = {}

    for idx, (reading, surface, score) in enumerate(entries):
        norm_key = normalize_reading_key(reading)
        exact.setdefault(norm_key, []).append(idx)

        toneless_key = strip_tones(norm_key)
        toneless.setdefault(toneless_key, []).append(idx)

        # Swift `split(separator:)` 預設略過空子序列
        parts = [p for p in toneless_key.split("-") if p]
        if parts:
            init_key = "-".join(p[0] for p in parts)
            if init_key:
                initials.setdefault(init_key, []).append(idx)


    def by_score(ids: list[int]) -> list[int]:
        return sorted(ids, key=lambda i: -entries[i][2])

    exact = {k: by_score(v) for k, v in exact.items()}
    toneless = {k: by_score(v) for k, v in toneless.items()}
    initials = {k: by_score(v)[:INITIALS_CAP] for k, v in initials.items()}

    assoc: dict[str, list[str]] = {}  # 保留槽位，寫入空索引
    return exact, toneless, initials, assoc


class _StringPool:
    """長度前綴字串池，以位元組內容去重，回傳位元組偏移作為參照。"""

    def __init__(self) -> None:
        self.refs: dict[bytes, int] = {}
        self.data = bytearray()

    def intern(self, raw: bytes) -> int:
        ref = self.refs.get(raw)
        if ref is None:
            if len(raw) > 255:
                raise ValueError(f"字串過長（{len(raw)} 位元組）")
            ref = len(self.data)
            self.refs[raw] = ref
            self.data.append(len(raw))
            self.data += raw
        return ref


def _align(buf: bytearray, alignment: int = 8) -> None:
    while len(buf) % alignment:
        buf.append(0)


def encode(entries: list[tuple[str, str, float]], source_sha256: bytes = bytes(32)) -> bytes:
    exact, toneless, initials, assoc = build_indices(entries)
    pool = _StringPool()

    def reading_ref(s: str) -> int:
        return pool.intern(encode_reading(s))

    def text_ref(s: str) -> int:
        return pool.intern(s.encode("utf-8"))

    entry_rows = bytearray()
    for reading, surface, score in entries:
        entry_rows += struct.pack("<IId", reading_ref(reading), text_ref(surface), score)

    def encode_index(index: dict[str, list], key_bytes, value_to_id) -> tuple[int, bytes, bytes]:
        encoded = sorted(((key_bytes(k), k) for k in index), key=lambda kv: kv[0])
        table = bytearray()
        postings = bytearray()
        count = 0
        for raw, key in encoded:
            table += struct.pack("<II", pool.intern(raw), count)
            for value in index[key]:
                postings += struct.pack("<I", value_to_id(value))
                count += 1
        table += struct.pack("<II", SENTINEL_REF, count)
        return len(encoded), bytes(table), bytes(postings)

    sections = [
        encode_index(exact, encode_reading, lambda i: i),
        encode_index(toneless, encode_reading, lambda i: i),
        encode_index(initials, encode_reading, lambda i: i),
        encode_index(assoc, lambda s: s.encode("utf-8"), text_ref),
    ]

    out = bytearray(HEADER_SIZE)
    _align(out)
    entry_table_offset = len(out)
    out += entry_rows
    descriptors: list[tuple[int, int, int]] = []
    for key_count, table, postings in sections:
        _align(out)
        table_offset = len(out)
        out += table
        _align(out)
        postings_offset = len(out)
        out += postings
        descriptors.append((key_count, table_offset, postings_offset))
    _align(out)
    pool_offset = len(out)
    out += pool.data
    _align(out)

    header = struct.pack(
        "<4sIIIIII",
        MAGIC,
        VERSION,
        len(out),
        pool_offset,
        len(pool.data),
        len(entries),
        entry_table_offset,
    )
    for d in descriptors:
        header += struct.pack("<III", *d)
    assert len(source_sha256) == 32
    header += struct.pack("<I", BUILDER_VERSION) + source_sha256
    assert len(header) <= HEADER_SIZE
    out[0 : len(header)] = header
    return bytes(out)


def swift_build_info(source_sha256: bytes) -> str:
    """建置外掛一併產生的 Swift 常數，供載入時比對 lexicon.bin 標頭。"""
    return (
        "// 由 tools/lexicon_binary.py 於建置時自動產生，請勿手動編輯。\n"
        "enum GeneratedLexiconBuildInfo {\n"
        f"    static let formatVersion: UInt32 = {VERSION}\n"
        f"    static let builderVersion: UInt32 = {BUILDER_VERSION}\n"
        f"    static let sourceSHA256 = \"{source_sha256.hex()}\"\n"
        "}\n"
    )


def _write(path: Path, data: bytes) -> None:
    # 一律重寫（更新修改時間），讓建置系統的相依判斷保持單純
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)


def _warn_if_sandhi_not_baked(tsv_path: Path) -> None:
    # 本調變體須事先烘入 TSV（保持 TSV 為唯一可審閱來源）；此處只提醒、不修改
    try:
        sys.path.insert(0, str(Path(__file__).resolve().parent))
        from lexicon_tone_sandhi import missing_variant_count
    except ImportError:
        return
    if missing_variant_count(tsv_path):
        print(
            f"warning: {tsv_path} 的一／不本調變體與規則不一致，"
            "請執行 python3 -I tools/build_lexicon.py --bake-sandhi 後提交",
            file=sys.stderr,
        )


def write_binary(tsv_path: Path, bin_path: Path, swift_info_path: Path | None = None, sandhi_check: bool = True) -> None:
    raw = tsv_path.read_bytes()
    digest = hashlib.sha256(raw).digest()
    entries = parse_tsv(tsv_path)
    if not entries:
        raise ValueError(f"{tsv_path} 沒有任何詞條")
    data = encode(entries, digest)
    _write(bin_path, data)
    if swift_info_path is not None:
        _write(swift_info_path, swift_build_info(digest).encode("utf-8"))
    if sandhi_check:
        _warn_if_sandhi_not_baked(tsv_path)
    print(f"已輸出 {len(entries)} 筆詞條至 {bin_path}（{len(data) / 1024:.1f} KB，來源 SHA-256 {digest.hex()[:12]}…）")


if __name__ == "__main__":
    args = sys.argv[1:]
    swift_info: Path | None = None
    # --no-sandhi-check：簡拼片語表（abbrev_phrases.tsv）只用聲母索引，不需要一／不本調變體
    sandhi_check = "--no-sandhi-check" not in args
    args = [a for a in args if a != "--no-sandhi-check"]
    if "--swift-info" in args:
        i = args.index("--swift-info")
        if i + 1 >= len(args):
            print("--swift-info 需要輸出路徑", file=sys.stderr)
            sys.exit(2)
        swift_info = Path(args[i + 1])
        del args[i : i + 2]
    if len(args) != 2:
        print("用法：lexicon_binary.py <lexicon.tsv> <lexicon.bin> [--swift-info <GeneratedLexiconBuildInfo.swift>] [--no-sandhi-check]", file=sys.stderr)
        sys.exit(2)
    try:
        write_binary(Path(args[0]), Path(args[1]), swift_info, sandhi_check)
    except Exception as exc:  # 讓建置外掛／Xcode 顯示明確錯誤並中止建置
        print(f"error: 詞庫編譯失敗：{exc}", file=sys.stderr)
        sys.exit(1)
