#!/usr/bin/env python3
"""簡拼評測集產生器：以獨立語料的「片語出現次數」決定每個簡拼最常見的意思。

舊的 abbrev 類別（build_eval_set.py）答案取自本專案詞庫的分數，等於拿詞庫考詞庫；
這裡改用 twngrams（臺灣華語網路語料詞 1／2-gram，以不同網站數計次，CC0 1.0）：
- 片語 = 單一詞（1-gram）或兩詞相連（2-gram，如「要 不要」→ 要不要），2～4 字、全為漢字、每個詞都在本專案詞庫。
- 讀音取本專案詞庫：整個片語是詞庫的詞就用它分數最高的讀音，否則各詞分別取分數最高的讀音相接。
- 同一組按鍵的片語中，第 1 名的次數須 ≥ 第 2 名的 DOMINANCE 倍，否則略過（答案不唯一）。
- 依第 1 名次數由高到低取樣（越常見越優先）。
- 按鍵本身能拼成較少音節者略過（ㄇㄧ 會先被當成「米」，不是單純的簡拼）。
- 按鍵本身就是詞庫某個詞的完整讀音者略過（ㄓㄨㄥㄨ＝中午、ㄓㄜㄧ＝這一）：照打優先，不期待被當成簡拼。

類型（按鍵都不含聲調；使用者打簡拼時不按聲調）：
- initial：每個音節只打第一個符號，且都是聲母（ㄐㄕㄈ 健身房、ㄍㄙ 公司）。
- vowel：每個音節只打第一個符號，至少一個是 ㄧㄨㄩ 或無聲母韻母（ㄧㄅㄧ 要不要、ㄒㄅㄒ 不屬此類）。
- mixed：第一個音節完整（不含聲調）、其餘只打第一個符號（ㄐㄧㄣㄊ 今天）；其餘音節本來就只有一個符號者
  （ㄧㄝㄕ 也是＝完整讀音）不算簡拼，略過。

依按鍵的 CRC32 分成 dev（約 2/3，調參用）與 test（約 1/3，每階段只看一次）：
abbrev_initial、abbrev_vowel、abbrev_mixed、abbrev_test。四類都不計入 ALL（與 real_* 相同）。
若之後的改善直接使用 twngrams（例如簡拼片語表），只能看 dev 調參，test 才能代表沒看過的片語。

另一份（--ambiguous）：收錄上面兩條規則略過的題目，看 top-5（不求第 1），輸出 eval/abbrev_ambiguous_eval.tsv：
- abbrev_fullread：按鍵本身是詞庫完整讀音（ㄓㄨㄥㄨ 中文；中午應維持第 1）。
- abbrev_merge：相鄰按鍵會合成音節（ㄇㄧ 沒有、ㄅㄧㄧ 不一樣），需拆開才是簡拼。
兩類都不分 dev／test、不計 ALL；另附 MANUAL 中使用者實際遇到的題目。

另一份獨立檢查集（--source naer）：答案改取國家教育研究院《通用詞頻表》（CC BY 4.0）書面語與口語每百萬詞頻的平均，
單一類別 abbrev_naer（不分 dev／test）。簡拼片語表用 twngrams 建，twngrams 評測集會偏樂觀，要以這份與 my_dev 交叉確認。

用法：
    python3 -I tools/build_abbrev_eval.py [--twngrams ~/SmoothInputData/corpora/twngrams]
    python3 -I tools/build_abbrev_eval.py --source naer [--naer ~/SmoothInputData/corpora/naer/frequency.tsv]
輸出 eval/abbrev_eval.tsv 或 eval/abbrev_naer_eval.tsv（欄位同 zhuyin_eval.tsv：id、category、keys、expected、note；
note 記片語次數與第 2 名）。
"""

from __future__ import annotations

import argparse
import re
import zlib
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LEXICON = ROOT / "Packages/SmoothInputCore/LexiconSource/lexicon.tsv"
OUTPUT = ROOT / "eval/abbrev_eval.tsv"
AMBIGUOUS_OUTPUT = ROOT / "eval/abbrev_ambiguous_eval.tsv"
AMBIGUOUS_QUOTA = {2: 40, 3: 25, 4: 10}
# 使用者實際遇到、iOS 原生打得出來的題目（類別, 按鍵, 答案）
MANUAL = [
    ("abbrev_merge", "ㄧㄅㄧ", "要不要"),
    ("abbrev_merge", "ㄇㄧ", "沒有"),
    ("abbrev_merge", "ㄅㄧㄧ", "不一樣"),
    ("abbrev_merge", "ㄅㄧㄧ", "畢業"),
    ("abbrev_merge", "ㄅㄧㄧ", "必要"),
    ("abbrev_merge", "ㄉㄧㄘ", "第一次"),
    ("abbrev_fullread", "ㄓㄨㄥㄨ", "中文"),
]
NAER_OUTPUT = ROOT / "eval/abbrev_naer_eval.tsv"
DEFAULT_TWNGRAMS = Path.home() / "SmoothInputData/corpora/twngrams"
DEFAULT_NAER = Path.home() / "SmoothInputData/corpora/naer/frequency.tsv"
NAER_MIN_PER_MILLION = 1.0

INITIALS = set("ㄅㄆㄇㄈㄉㄊㄋㄌㄍㄎㄏㄐㄑㄒㄓㄔㄕㄖㄗㄘㄙ")
TONES = "ˊˇˋ˙ˉ"
HAN = re.compile(r"^[一-鿿]{1,4}$")
DOMINANCE = 2.0
# 網頁版型與廣告重複造成的高次數片語（逐站重複出現的部落格側欄、借款廣告、日期片段），不是日常打字內容
WEB_NOISE = {"留言列表", "個人部落", "人們盡情", "盡情分享", "開闊聯繫", "汽車借款", "機車借款", "年月"}
MIN_COUNT = 200
# 每類 dev 取樣數（依字數）；test 為同一排序中落在 test 雜湊的項目，數量約為 dev 的一半
QUOTA = {
    "initial": {2: 50, 3: 40, 4: 30},
    "vowel": {2: 30, 3: 20, 4: 10},
    "mixed": {2: 40, 3: 20, 4: 10},
}


def load_lexicon():
    """詞 -> 分數最高的讀音（音節串列，去聲調）；另回傳詞庫中所有無調音節"""
    best: dict[str, tuple[float, list[str]]] = {}
    syllable_set: set[str] = set()
    full_readings: set[str] = set()
    for line in LEXICON.read_text(encoding="utf-8").splitlines():
        if not line or line.startswith("#"):
            continue
        cols = line.split("\t")
        if len(cols) < 3 or (len(cols) > 3 and cols[3] == "本調"):
            continue
        reading, surface, score = cols[0], cols[1], float(cols[2])
        syllables = [s.strip(TONES) for s in reading.split("-")]
        syllable_set.update(syllables)
        full_readings.add("".join(syllables))
        if len(syllables) != len(surface):
            continue
        if surface not in best or score > best[surface][0]:
            best[surface] = (score, syllables)
    return {s: r for s, (_, r) in best.items()}, syllable_set, full_readings


def merges_into_fewer_syllables(key_syllables: list[str], syllable_set: set[str]) -> bool:
    """相鄰兩段按鍵能拼成一個合法音節（ㄇ+ㄧ＝ㄇㄧ 米、ㄅ+ㄧ＝ㄅㄧ 必）時，鍵盤會先當成一個字，
    這種按鍵本身就是另一種完整讀音，不是單純的簡拼，略過"""
    return any(a + b in syllable_set for a, b in zip(key_syllables, key_syllables[1:]) if len(a) == 1)


def load_phrases(twngrams: Path, lexicon: dict[str, list[str]]):
    """片語 -> (次數, 讀音)"""
    phrases: dict[str, tuple[int, list[str]]] = {}

    def add(surface: str, count: int, reading: list[str]):
        if surface in WEB_NOISE:
            return
        if surface not in phrases or count > phrases[surface][0]:
            phrases[surface] = (count, reading)

    for line in (twngrams / "token_1gram.tsv").read_text(encoding="utf-8").splitlines():
        count, _, word = line.partition("\t")
        if 2 <= len(word) <= 4 and HAN.match(word) and word in lexicon:
            add(word, int(count), lexicon[word])
    for line in (twngrams / "token_2gram.tsv").read_text(encoding="utf-8").splitlines():
        count, _, pair = line.partition("\t")
        a, _, b = pair.partition(" ")
        surface = a + b
        # 「的」開頭（的方法、的問題）是斷在詞中間的片段，不是使用者會單獨打的單位
        if not (2 <= len(surface) <= 4 and HAN.match(a) and HAN.match(b)) or a == "的":
            continue
        if surface in lexicon:
            reading = lexicon[surface]
        elif a in lexicon and b in lexicon:
            reading = lexicon[a] + lexicon[b]
        else:
            continue
        add(surface, int(count), reading)
    return phrases


def load_naer_phrases(path: Path, lexicon: dict[str, list[str]]):
    """詞 -> (書面語與口語每百萬詞頻平均, 讀音)；詞不在本專案詞庫時試著切成兩個詞庫詞"""
    phrases: dict[str, tuple[float, list[str]]] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        if line.startswith("#"):
            continue
        cols = line.split("\t")
        word = cols[0]
        if not (2 <= len(word) <= 4 and HAN.match(word)):
            continue
        reading = lexicon.get(word)
        if reading is None:
            reading = next((lexicon[word[:i]] + lexicon[word[i:]] for i in range(1, len(word))
                            if word[:i] in lexicon and word[i:] in lexicon), None)
        if reading is None:
            continue
        frequency = (float(cols[1]) + float(cols[2])) / 2
        if word not in phrases or frequency > phrases[word][0]:
            phrases[word] = (frequency, reading)
    return phrases


def keys_for(kind: str, reading: list[str]) -> str | None:
    firsts = [s[0] for s in reading]
    if kind == "initial":
        return "".join(firsts) if all(c in INITIALS for c in firsts) else None
    if kind == "vowel":
        return "".join(firsts) if any(c not in INITIALS for c in firsts) else None
    # mixed：第一個音節完整；第一個音節本身只有一個符號（ㄗ 自、ㄧ 一）與 initial／vowel 重複，略過
    if len(reading[0]) == 1 or all(len(s) == 1 for s in reading[1:]):
        return None
    return reading[0] + "".join(firsts[1:])


def key_syllables(kind: str, reading: list[str]) -> list[str]:
    firsts = [s[0] for s in reading]
    return [reading[0]] + firsts[1:] if kind == "mixed" else firsts


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--source", choices=["twngrams", "naer"], default="twngrams")
    parser.add_argument("--twngrams", type=Path, default=DEFAULT_TWNGRAMS)
    parser.add_argument("--naer", type=Path, default=DEFAULT_NAER)
    parser.add_argument("--ambiguous", action="store_true", help="輸出先前略過的題目（abbrev_fullread、abbrev_merge）")
    args = parser.parse_args()
    if args.ambiguous:
        build_ambiguous(args)
        return

    lexicon, syllable_set, full_readings = load_lexicon()
    naer = args.source == "naer"
    if naer:
        phrases = load_naer_phrases(args.naer.expanduser(), lexicon)
        min_count = NAER_MIN_PER_MILLION
    else:
        phrases = load_phrases(args.twngrams.expanduser(), lexicon)
        min_count = MIN_COUNT

    rows = []
    for kind, quota in QUOTA.items():
        groups: dict[str, list[tuple[int, str]]] = defaultdict(list)
        for surface, (count, reading) in phrases.items():
            key = keys_for(kind, reading)
            if (key and key not in full_readings
                    and not merges_into_fewer_syllables(key_syllables(kind, reading), syllable_set)):
                groups[key].append((count, surface))
        ranked = []
        for key, items in groups.items():
            items.sort(key=lambda x: (-x[0], x[1]))
            top_count, top = items[0]
            second_count, second = items[1] if len(items) > 1 else (0, "—")
            if top_count < min_count or top_count < DOMINANCE * second_count:
                continue
            ranked.append((top_count, key, top, second, second_count))
        ranked.sort(key=lambda x: (-x[0], x[1]))
        taken = {"dev": defaultdict(int), "test": defaultdict(int)}
        for top_count, key, top, second, second_count in ranked:
            if naer:
                if taken["dev"][len(top)] >= quota.get(len(top), 0) * 3 // 2:
                    continue
                taken["dev"][len(top)] += 1
                rows.append(("abbrev_naer", key, top, f"{kind} 每百萬={top_count:.1f} 次={second}:{second_count:.1f}"))
                continue
            split = "test" if zlib.crc32(key.encode("utf-8")) % 3 == 0 else "dev"
            limit = quota.get(len(top), 0) if split == "dev" else quota.get(len(top), 0) // 2
            if taken[split][len(top)] >= limit:
                continue
            taken[split][len(top)] += 1
            category = f"abbrev_{kind}" if split == "dev" else "abbrev_test"
            rows.append((category, key, top, f"{kind} n={top_count} 次={second}:{second_count}"))

    order = ["abbrev_initial", "abbrev_vowel", "abbrev_mixed", "abbrev_test", "abbrev_naer"]
    rows.sort(key=lambda r: order.index(r[0]))
    counters: dict[str, int] = defaultdict(int)
    output = NAER_OUTPUT if naer else OUTPUT
    with output.open("w", encoding="utf-8") as f:
        f.write("id\tcategory\tkeys\texpected\tnote\n")
        for category, key, expected, note in rows:
            counters[category] += 1
            f.write(f"{category}-{counters[category]:03d}\t{category}\t{key}\t{expected}\t{note}\n")
    print(f"片語 {len(phrases)} 個；輸出 {dict(counters)} -> {output}")


def build_ambiguous(args) -> None:
    """twngrams 中被「完整讀音」或「合成音節」規則略過的簡拼題目（initial／vowel 型，每音節一個符號）"""
    lexicon, syllable_set, full_readings = load_lexicon()
    phrases = load_phrases(args.twngrams.expanduser(), lexicon)
    groups: dict[tuple[str, str], list[tuple[int, str]]] = defaultdict(list)
    for surface, (count, reading) in phrases.items():
        for kind in ("initial", "mixed"):
            if kind == "mixed" and (len(reading[0]) == 1 or all(len(s) == 1 for s in reading[1:])):
                continue
            key_syls = key_syllables(kind, reading)
            key = "".join(key_syls)
            # 先判斷合成音節（需拆開，第 2 項），其餘才是「整段是完整讀音」（介音簡拼扣分，第 1 項）
            if merges_into_fewer_syllables(key_syls, syllable_set):
                category = "abbrev_merge"
            elif key in full_readings:
                category = "abbrev_fullread"
            else:
                continue
            groups[(category, key)].append((count, surface))
    ranked = []
    for (category, key), items in groups.items():
        items.sort(key=lambda x: (-x[0], x[1]))
        top_count, top = items[0]
        second_count, second = items[1] if len(items) > 1 else (0, "—")
        if top_count < MIN_COUNT or top_count < DOMINANCE * second_count:
            continue
        ranked.append((top_count, category, key, top, second, second_count))
    ranked.sort(key=lambda x: (-x[0], x[2]))
    rows = [(c, k, e, "manual") for c, k, e in MANUAL]
    seen = {(k, e) for _, k, e in MANUAL}
    taken: dict[tuple[str, int], int] = defaultdict(int)
    for top_count, category, key, top, second, second_count in ranked:
        if (key, top) in seen or taken[(category, len(top))] >= AMBIGUOUS_QUOTA.get(len(top), 0):
            continue
        taken[(category, len(top))] += 1
        rows.append((category, key, top, f"n={top_count} 次={second}:{second_count}"))
    order = ["abbrev_fullread", "abbrev_merge"]
    rows.sort(key=lambda r: order.index(r[0]))
    counters: dict[str, int] = defaultdict(int)
    with AMBIGUOUS_OUTPUT.open("w", encoding="utf-8") as f:
        f.write("id\tcategory\tkeys\texpected\tnote\n")
        for category, key, expected, note in rows:
            counters[category] += 1
            f.write(f"{category}-{counters[category]:03d}\t{category}\t{key}\t{expected}\t{note}\n")
    print(f"輸出 {dict(counters)} -> {AMBIGUOUS_OUTPUT}")


if __name__ == "__main__":
    main()
