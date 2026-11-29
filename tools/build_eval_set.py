#!/usr/bin/env python3
"""注音輸入法候選品質評測集產生器（確定性、固定種子）。

用法（於 repo 根目錄）：
    python3 -I tools/build_eval_set.py

輸出 eval/zhuyin_eval.tsv，欄位：id, category, keys, expected, note。

按鍵串（keys）編碼規則
----------------------
- 每個字元就是一次按鍵，順序即使用者實際按下的順序（聲母、介音、韻母、聲調）。
- 一聲（詞庫中無聲調符號）在實際輸入時是按「空白鍵」，此處以 `ˉ`（U+02C9）
  代表「空白鍵」；評測執行器會把 `ˉ` 轉成 `KeyAction.spaceOrFirstTone`，
  其餘符號轉成 `KeyAction.decode(符號)`。
- 二、三、四聲與輕聲則直接以 ˊ ˇ ˋ ˙ 表示（鍵盤第一排的聲調鍵）。

類別
----
exact / abbrev / tone_error / phonetic / missing_medial / spatial /
extra_key / missing_key / sentence / base_tone / mixed_latin

base_tone：含「一／不」的常用詞以本調輸入（不 = ㄅㄨˋ、一 = ㄧ 一聲），
對應 lexicon.tsv 第 4 欄「本調」變體（見 tools/lexicon_tone_sandhi.py）。

本調變體與其他類別的關係
------------------------
除 base_tone 外，各類別一律只從「原始詞條」（不含 `本調` 列）取樣與判斷碰撞，
讓補上本調變體後既有案例逐字不變，前後數字可直接比較。

歧義過濾（讓 expected 保持唯一合理答案）
----------------------------------------
- 所有詞語類別：原詞必須是其「完整正確讀音」下詞庫分數最高的條目，
  這樣乾淨輸入理應成功，量到的才是「容錯能力」。
- 錯誤輸入若恰好是另一個常用詞的完整讀音（分數 > COLLISION_SCORE，
  且字數與音節數相同），該案例被丟棄，因為那個詞也是合法答案。
- 簡拼：expected 在相同聲母序列、相同字數的詞條中，詞庫分數須排名前 3，
  排名記錄於 note（簡拼本質上有歧義，故不要求第 1）。
- 為了避開輕聲詞的歧義（我們 ㄇㄣˊ/ㄇㄣ˙），除 exact 與 sentence 外不使用含輕聲的詞。
- 句子：每個詞段的讀音必須能在詞庫中找到對應條目，否則產生器直接失敗。
"""
import os
import random
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LEXICON = os.path.join(
    ROOT, "Packages/SmoothInputCore/LexiconSource/lexicon.tsv"
)
LAYOUT = os.path.join(
    ROOT,
    "Packages/SmoothInputCore/Sources/SmoothInputCore/Layout/ZhuyinKeyboardLayout.swift",
)
OUT = os.path.join(ROOT, "eval/zhuyin_eval.tsv")

SEED = 20261028
COLLISION_SCORE = -7.0
COMMON_CHAR_SCORE = -6.0   # 單字分數高於此值才視為常用字
WORD_SCORE = -5.0          # 詞語分數門檻
TONE_MARKS = "ˊˇˋ˙"
FIRST_TONE = "ˉ"           # 空白鍵（一聲）
ALL_TONES = FIRST_TONE + TONE_MARKS

CONSONANTS = set("ㄅㄆㄇㄈㄉㄊㄋㄌㄍㄎㄏㄐㄑㄒㄓㄔㄕㄖㄗㄘㄙ")
MEDIALS = set("ㄧㄨㄩ")
VOWELS = set("ㄚㄛㄜㄝㄞㄟㄠㄡㄢㄣㄤㄥㄦ")


# ---------------------------------------------------------------- 詞庫
VARIANT_TAG = "本調"  # 與 tools/lexicon_tone_sandhi.py 一致


def load_lexicon():
    """回傳（原始詞條, 本調變體詞條）；兩者皆為 (讀音, 詞面, 分數)。"""
    entries = []
    variants = []
    with open(LEXICON, encoding="utf8") as f:
        for line in f:
            if line.startswith("#"):
                continue
            p = line.rstrip("\n").split("\t")
            if len(p) == 3:
                entries.append((p[0], p[1], float(p[2])))
            elif len(p) == 4 and p[3] == VARIANT_TAG:
                variants.append((p[0], p[1], float(p[2])))
            else:
                sys.exit("lexicon.tsv 格式不符：%r" % line)
    return entries, variants


# ENTRIES：原始詞條（既有類別只用這份）；ALL_ENTRIES：含本調變體（base_tone 用）
ENTRIES, VARIANT_ENTRIES = load_lexicon()
ALL_ENTRIES = ENTRIES + VARIANT_ENTRIES
ALL_BY_READING = {}
for r, s, sc in ALL_ENTRIES:
    ALL_BY_READING.setdefault(r, []).append((s, sc))
BY_READING = {}
for r, s, sc in ENTRIES:
    BY_READING.setdefault(r, []).append((s, sc))
for r in BY_READING:
    BY_READING[r].sort(key=lambda x: (-x[1], x[0]))

COMMON_CHARS = {
    s for r, s, sc in ENTRIES if "-" not in r and sc > COMMON_CHAR_SCORE and len(s) == 1
}
# 詞庫中出現過的所有「無調」音節（用來判斷省略介音後是否仍是合法音節）
VALID_TONELESS = set()
for r, _, _ in ENTRIES:
    for syl in r.split("-"):
        VALID_TONELESS.add(syl.rstrip(TONE_MARKS))


def is_cjk(s):
    return all("一" <= c <= "鿿" for c in s)


def split_syl(syl):
    """回傳 (無調音節, 聲調符號)；一聲回傳 ˉ。"""
    if syl and syl[-1] in TONE_MARKS:
        return syl[:-1], syl[-1]
    return syl, FIRST_TONE


def syl_keys(syl):
    base, tone = split_syl(syl)
    return list(base) + [tone]


def reading_keys(syllables):
    out = []
    for s in syllables:
        out += syl_keys(s)
    return out


# ------------------------------------------------- 移植自 BopomofoSyllableParser
YI_OK = set("ㄅㄆㄇㄉㄊㄋㄌㄐㄑㄒ")
WU_OK = set("ㄅㄆㄇㄈㄉㄊㄋㄌㄍㄎㄏㄓㄔㄕㄖㄗㄘㄙ")
YU_OK = set("ㄋㄌㄐㄑㄒ")
LABIAL = set("ㄅㄆㄇㄈ")


def cat(sym):
    if sym in CONSONANTS:
        return 0
    if sym in MEDIALS:
        return 1
    if sym in VOWELS:
        return 2
    if sym in ALL_TONES:
        return 3
    return None


class Syl:
    __slots__ = ("c", "m", "v", "t")

    def __init__(self):
        self.c = self.m = self.v = self.t = None

    def empty(self):
        return self.c is None and self.m is None and self.v is None and self.t is None

    def has_phoneme(self):
        return self.c is not None or self.m is not None or self.v is not None

    def highest(self):
        if self.t:
            return 3
        if self.v:
            return 2
        if self.m:
            return 1
        if self.c:
            return 0
        return None

    def accepts_seq(self, sym):
        k = cat(sym)
        h = self.highest()
        if h is None:
            return k != 3
        if k <= h:
            return False
        if k == 1 and self.c:
            if sym == "ㄧ":
                return self.c in YI_OK
            if sym == "ㄨ":
                return self.c in WU_OK
            if sym == "ㄩ":
                return self.c in YU_OK
        if k == 2 and self.m == "ㄨ" and self.c in LABIAL:
            return False
        return True

    def append(self, sym):
        k = cat(sym)
        if k == 0:
            self.c = sym
        elif k == 1:
            self.m = sym
        elif k == 2:
            self.v = sym
        else:
            self.t = sym

    def lexicon_reading(self):
        base = (self.c or "") + (self.m or "") + (self.v or "")
        if self.t and self.t != FIRST_TONE:
            return base + self.t
        return base


def parse(raw):
    result = []
    cur = Syl()
    for ch in raw:
        k = cat(ch)
        if k is None:
            continue
        if cur.empty():
            if k == 3:
                if result:
                    result[-1].append(ch)
            else:
                cur.append(ch)
            continue
        if cur.accepts_seq(ch):
            cur.append(ch)
            if k == 3:
                result.append(cur)
                cur = Syl()
        else:
            result.append(cur)
            cur = Syl()
            if k != 3:
                cur.append(ch)
    if not cur.empty():
        result.append(cur)
    return result


def simulate(keys):
    """模擬 InputSessionController 的按鍵處理，回傳最終音節陣列。
    - 組字區空時的聲調鍵會被忽略。
    - 一聲（ˉ，即空白鍵）只有在最後音節有音素且尚無顯式聲調時才生效。
    """
    raw = ""
    for k in keys:
        if k == FIRST_TONE:
            syls = parse(raw)
            if syls and syls[-1].has_phoneme() and syls[-1].t is None:
                raw += k
            continue
        if cat(k) == 3 and not raw:
            continue
        raw += k
    return parse(raw)


def sim_reading(keys):
    return "-".join(s.lexicon_reading() for s in simulate(keys))


def collides(keys, expected):
    """錯誤輸入是否恰為另一常用詞的完整讀音。"""
    rd = sim_reading(keys)
    for surf, sc in BY_READING.get(rd, []):
        if surf != expected and sc > COLLISION_SCORE:
            return True
    return False


# ------------------------------------------------------------ 鍵盤相鄰關係
def load_grid():
    text = open(LAYOUT, encoding="utf8").read()
    grid = []
    for n in (1, 2, 3, 4):
        m = re.search(r"let row%dSpecs[^=]*=\s*\[(.*?)\n\s*\]" % n, text, re.S)
        if not m:
            sys.exit("無法從 ZhuyinKeyboardLayout.swift 解析第 %d 排" % n)
        row = re.findall(r'\("([^"]+)",\s*"[^"]*",\s*"[^"]*"\)', m.group(1))
        if len(row) != 10:
            sys.exit("第 %d 排鍵數不是 10：%r" % (n, row))
        grid.append(row)
    return grid


GRID = load_grid()
POS = {k: (r, c) for r, row in enumerate(GRID) for c, k in enumerate(row)}


def neighbors(key):
    """上下左右相鄰的鍵（鍵寬相同、列對齊，故以曼哈頓距離 1 定義實體相鄰）。"""
    if key not in POS:
        return []
    r, c = POS[key]
    out = []
    for dr, dc in ((0, -1), (0, 1), (-1, 0), (1, 0)):
        rr, cc = r + dr, c + dc
        if 0 <= rr < len(GRID) and 0 <= cc < len(GRID[rr]):
            out.append(GRID[rr][cc])
    return out


# ------------------------------------------------------------------ 詞語池
def top_of_reading(reading, surface):
    lst = BY_READING.get(reading, [])
    return bool(lst) and lst[0][0] == surface


def build_word_pool(min_len, max_len, allow_neutral=False):
    pool = []
    seen = set()
    for r, s, sc in ENTRIES:
        n = r.count("-") + 1
        if not (min_len <= n <= max_len) or len(s) != n:
            continue
        if sc <= WORD_SCORE or not is_cjk(s):
            continue
        if not all(c in COMMON_CHARS for c in s):
            continue
        if "˙" in r and not allow_neutral:
            continue
        if not top_of_reading(r, s):
            continue
        if (r, s) in seen:
            continue
        seen.add((r, s))
        pool.append((r, s, sc))
    pool.sort(key=lambda x: (-x[2], x[0], x[1]))
    return pool


def rng_for(name):
    return random.Random("%d-%s" % (SEED, name))


def sample_pool(pool, rng):
    p = list(pool)
    rng.shuffle(p)
    return p


# ------------------------------------------------------------------ 錯誤產生器
def tone_error(syls, rng):
    i = rng.randrange(len(syls))
    base, tone = split_syl(syls[i])
    if "˙" == tone:
        return None
    new = rng.choice([t for t in "ˉˊˇˋ" if t != tone])
    keys = []
    for j, s in enumerate(syls):
        if j == i:
            keys += list(base) + [new]
        else:
            keys += syl_keys(s)
    return keys, "第%d音節 %s→%s" % (i + 1, tone, new)


PHONETIC_RULES = [
    # (名稱, 來源, 目標, 位置) 位置：c=聲母, v=韻母(最後一個韻母), m=整個韻母尾
    ("ㄓ→ㄗ", "ㄓ", "ㄗ", "c"), ("ㄗ→ㄓ", "ㄗ", "ㄓ", "c"),
    ("ㄔ→ㄘ", "ㄔ", "ㄘ", "c"), ("ㄘ→ㄔ", "ㄘ", "ㄔ", "c"),
    ("ㄕ→ㄙ", "ㄕ", "ㄙ", "c"), ("ㄙ→ㄕ", "ㄙ", "ㄕ", "c"),
    ("ㄣ→ㄥ", "ㄣ", "ㄥ", "e"), ("ㄥ→ㄣ", "ㄥ", "ㄣ", "e"),
    ("ㄢ→ㄤ", "ㄢ", "ㄤ", "e"), ("ㄤ→ㄢ", "ㄤ", "ㄢ", "e"),
    ("ㄋ→ㄌ", "ㄋ", "ㄌ", "c"), ("ㄌ→ㄋ", "ㄌ", "ㄋ", "c"),
    ("ㄈ→ㄏ", "ㄈ", "ㄏ", "c"), ("ㄏ→ㄈ", "ㄏ", "ㄈ", "c"),
    ("ㄖ→ㄌ", "ㄖ", "ㄌ", "c"), ("ㄌ→ㄖ", "ㄌ", "ㄖ", "c"),
]


def phonetic_apply(syls, rule, rng):
    name, src, dst, where = rule
    cand = []
    for i, s in enumerate(syls):
        base, tone = split_syl(s)
        if where == "c":
            if base and base[0] == src:
                nb = dst + base[1:]
            else:
                continue
        else:
            if base and base[-1] == src:
                nb = base[:-1] + dst
            else:
                continue
        if nb not in VALID_TONELESS:
            continue
        cand.append((i, nb, tone))
    if not cand:
        return None
    i, nb, tone = rng.choice(cand)
    keys = []
    for j, s in enumerate(syls):
        keys += (list(nb) + [tone]) if j == i else syl_keys(s)
    return keys, name


def drop_medial(syls, rng):
    cand = []
    for i, s in enumerate(syls):
        base, tone = split_syl(s)
        for k, ch in enumerate(base):
            if ch in MEDIALS and len(base) > 1:
                nb = base[:k] + base[k + 1:]
                # 結果須為合法音節且至少含一個韻母（排除只剩聲母的情形）
                if nb in VALID_TONELESS and any(x in VOWELS for x in nb):
                    cand.append((i, nb, tone, ch))
    if not cand:
        return None
    i, nb, tone, ch = rng.choice(cand)
    keys = []
    for j, s in enumerate(syls):
        keys += (list(nb) + [tone]) if j == i else syl_keys(s)
    return keys, "第%d音節省略 %s" % (i + 1, ch)


def key_type(k):
    return ["consonant", "medial", "vowel", "tone"][cat(k)]


def spatial_error(keys, rng, want_type=None):
    idxs = [i for i, k in enumerate(keys) if k in POS and neighbors(k)]
    if want_type:
        idxs = [i for i in idxs if key_type(keys[i]) == want_type]
    if not idxs:
        return None
    i = rng.choice(idxs)
    nb = rng.choice(neighbors(keys[i]))
    new = keys[:i] + [nb] + keys[i + 1:]
    return new, "%s→%s(%s)" % (keys[i], nb, key_type(keys[i]))


def extra_key(keys, rng):
    idxs = [i for i, k in enumerate(keys) if k != FIRST_TONE]
    i = rng.choice(idxs)
    return keys[:i + 1] + [keys[i]] + keys[i + 1:], "重複第%d鍵 %s" % (i + 1, keys[i])


def missing_key(keys, rng):
    i = rng.randrange(len(keys))
    return keys[:i] + keys[i + 1:], "漏第%d鍵 %s" % (i + 1, keys[i])


def abbrev_keys(syls):
    out = []
    for s in syls:
        base, _ = split_syl(s)
        out.append(base[0])
    return out


# ------------------------------------------------------------------ 產生各類別
rows = []
seen_cases = set()


def add(cat_name, keys, expected, note):
    ks = "".join(keys)
    if (ks, expected) in seen_cases:
        return False
    seen_cases.add((ks, expected))
    rows.append([cat_name, ks, expected, note])
    return True


def count(cat_name):
    return sum(1 for r in rows if r[0] == cat_name)


def gen_exact():
    rng = rng_for("exact")
    quotas = {1: 12, 2: 45, 3: 35, 4: 38}
    for n, q in quotas.items():
        if n == 1:
            pool = []
            for r, s, sc in ENTRIES:
                if "-" in r or sc <= -4.5 or not is_cjk(s) or not top_of_reading(r, s):
                    continue
                pool.append((r, s, sc))
            pool.sort(key=lambda x: (-x[2], x[0], x[1]))
        else:
            pool = build_word_pool(n, n, allow_neutral=True)
        got = 0
        for r, s, sc in sample_pool(pool, rng):
            if got >= q:
                break
            if add("exact", reading_keys(r.split("-")), s, "len=%d score=%.2f" % (n, sc)):
                got += 1


def gen_abbrev():
    rng = rng_for("abbrev")
    # 預先建立「聲母序列+字數」→ 詞條排名
    groups = {}
    for r, s, sc in ENTRIES:
        syls = r.split("-")
        if len(s) != len(syls) or not is_cjk(s):
            continue
        key = "".join(abbrev_keys(syls))
        groups.setdefault(key, {})
        if s not in groups[key] or groups[key][s] < sc:
            groups[key][s] = sc
    quotas = {2: 45, 3: 45, 4: 40}
    for n, q in quotas.items():
        pool = build_word_pool(n, n)
        got = 0
        for r, s, sc in sample_pool(pool, rng):
            if got >= q:
                break
            syls = r.split("-")
            keys = abbrev_keys(syls)
            if len(simulate(keys)) != n:  # 簡拼被解析器合併成較少音節則略過
                continue
            g = groups["".join(keys)]
            ranked = sorted(g.items(), key=lambda x: (-x[1], x[0]))
            rank = [x[0] for x in ranked].index(s) + 1
            if rank > 3:
                continue
            if add("abbrev", keys, s, "rank=%d/%d" % (rank, len(ranked))):
                got += 1


def gen_simple(name, fn, quota, lens=(2, 4), weights=None):
    rng = rng_for(name)
    pool = build_word_pool(lens[0], lens[1])
    got = 0
    for r, s, sc in sample_pool(pool, rng):
        if got >= quota:
            break
        syls = r.split("-")
        res = fn(syls, rng)
        if not res:
            continue
        keys, note = res
        clean = reading_keys(syls)
        if keys == clean or collides(keys, s) or not keys:
            continue
        if add(name, keys, s, note):
            got += 1


def gen_phonetic():
    rng = rng_for("phonetic")
    pool = sample_pool(build_word_pool(2, 4), rng)
    per_rule = 8
    for rule in PHONETIC_RULES:
        got = 0
        for r, s, sc in pool:
            if got >= per_rule:
                break
            syls = r.split("-")
            res = phonetic_apply(syls, rule, rng)
            if not res:
                continue
            keys, note = res
            if collides(keys, s):
                continue
            if add("phonetic", keys, s, note):
                got += 1


def gen_spatial():
    rng = rng_for("spatial")
    pool = sample_pool(build_word_pool(2, 4), rng)
    quotas = {"consonant": 45, "medial": 25, "vowel": 35, "tone": 30}
    for t, q in quotas.items():
        got = 0
        for r, s, sc in pool:
            if got >= q:
                break
            syls = r.split("-")
            res = spatial_error(reading_keys(syls), rng, t)
            if not res:
                continue
            keys, note = res
            if collides(keys, s):
                continue
            if add("spatial", keys, s, note):
                got += 1


# ------------------------------------------------------------------ 句子
# 以「|」分詞；詞段須能在詞庫找到。多音字預設取詞庫分數最高的讀音，
# 若需指定標準讀音，寫成「表面=讀音」。
SENTENCES = """
今天|天氣|很|好
我|想|喝|一杯=ㄧ-ㄅㄟ|咖啡
明天|早上|要|開會
請問|捷運站|在|哪裡
這家|餐廳|的|牛肉麵|很|好吃=ㄏㄠˇ-ㄔ
我們=ㄨㄛˇ-ㄇㄣ˙|一起=ㄧ-ㄑㄧˇ|去|看|電影|吧=ㄅㄚ˙
謝謝|你|的|幫忙
週末|我|要|回|台中
老闆|說|下午|不用=ㄅㄨˋ-ㄩㄥˋ|上班
你|吃|過|晚餐|了=ㄌㄜ˙|嗎=ㄇㄚ˙
這個|問題|很|難|回答
我的|手機|沒|電|了=ㄌㄜ˙
我|喜歡|聽|音樂
他|每天|騎|腳踏車|上學
請|把|門|關|起來
明年|我們=ㄨㄛˇ-ㄇㄣ˙|打算|去|日本|旅行
外面|下=ㄒㄧㄚˋ|大雨|記得=ㄐㄧˋ-ㄉㄜ˙|帶|傘
媽媽=ㄇㄚ-ㄇㄚ˙|在|廚房|煮|飯
這本|書|非常|有趣
我|昨天|晚上|睡|得=ㄉㄜ˙|很|晚
公車|怎麼=ㄗㄣˇ-ㄇㄜ˙|還|沒|來
你|可以|幫|我|拍照|嗎=ㄇㄚ˙
我|要|去|銀行|領錢
今年|的|夏天|特別|熱
他|是|我|的|大學|同學
請|告訴|我|你|的|電話|號碼
這=ㄓㄜˋ|條|路|可以|通|到|高雄
老師|請|大家|安靜
我|想|買|一台=ㄧ-ㄊㄞˊ|新|電腦
明天|下午|三點|有|會議
超商|就|在|學校|旁邊
爸爸=ㄅㄚˋ-ㄅㄚ˙|開車|送|我|去|機場
這=ㄓㄜˋ|杯|紅茶|太|甜|了=ㄌㄜ˙
我們=ㄨㄛˇ-ㄇㄣ˙|晚上|吃|火鍋|好|不好
他|昨天|生病|沒|來|上班
請|問|廁所|在|哪裡
週日|我|想|在|家|休息
這=ㄓㄜˋ|間|房間|很|乾淨
你|知道|最近|的|郵局|嗎=ㄇㄚ˙
我|每天|早上|跑步
孩子|正在|寫|作業
冬天|的|時候|台北|常常|下雨
我|打算|明年|換|工作
這=ㄓㄜˋ|部|電影|很|感人
小心|不要|摔倒
他|的|中文|說|得=ㄉㄜ˙|很|流利
請|你|再|說|一次=ㄧ-ㄘˋ
晚上|的|夜市|人|很|多
我|已經|訂|好|機票|了=ㄌㄜ˙
咖啡|裡|不要|加|糖
這個|週末|我們=ㄨㄛˇ-ㄇㄣ˙|去|爬山
醫生|說|要|多|喝水
他|在|公司|負責|行銷
我|想|請|假=ㄐㄧㄚˋ|一天=ㄧ-ㄊㄧㄢ
火車|幾點|到|台北
老闆|請|大家|喝|飲料
這=ㄓㄜˋ|裡|的|風景|真|漂亮
我們=ㄨㄛˇ-ㄇㄣ˙|約|在|門口|見面
你|有|沒有|帶|錢包
地震|的|時候|要|躲|在|桌子|下=ㄒㄧㄚˋ
颱風|快|來|了=ㄌㄜ˙|請|注意|安全
我|最|喜歡|吃|臭豆腐
學生|們=ㄇㄣ˙|正在|準備|考試
今天|的|會議|改|到|明天
我|媽媽=ㄇㄚ-ㄇㄚ˙|煮|的|菜|最|好吃=ㄏㄠˇ-ㄔ
捷運|車廂|裡|很|擁擠
請|在|這裡|簽名
他|每個|月|都|會|存錢
""".strip().splitlines()


def lookup_segment(seg):
    if "=" in seg:
        surf, rd = seg.split("=", 1)
        ok = [e for e in BY_READING.get(rd, []) if e[0] == surf]
        if not ok:
            sys.exit("句子詞段無法驗證：%s 讀音 %s" % (surf, rd))
        return surf, rd
    best = None
    for r, s, sc in ENTRIES:
        if s == seg and (best is None or sc > best[2]):
            best = (r, s, sc)
    if best is None:
        sys.exit("句子詞段不在詞庫：%s" % seg)
    # 多個讀音同分時（如「吧」ㄅㄚ／ㄅㄚ˙）無法自動判定，須以「表面=讀音」明確指定台灣標準讀音
    ties = sorted({r for r, s, sc in ENTRIES if s == seg and sc == best[2]})
    if len(ties) > 1:
        sys.exit("句子詞段讀音同分，請指定：%s %s" % (seg, ties))
    return seg, best[0]


def gen_sentences():
    rng = rng_for("sentence")
    problems = []
    kinds = ["tone", "spatial", "phonetic", "medial", "extra", "missing"]
    for idx, line in enumerate(SENTENCES):
        try:
            segs = [lookup_segment(x) for x in line.split("|")]
        except SystemExit as e:
            problems.append(str(e.code))
            continue
        expected = "".join(s for s, _ in segs)
        syls = []
        for _, rd in segs:
            syls += rd.split("-")
        n = len(syls)
        if not (6 <= n <= 12):
            problems.append("句子音節數 %d 不在 6–12：%s" % (n, expected))
            continue
        clean = reading_keys(syls)
        seg_note = "|".join("%s:%s" % (s, r) for s, r in segs)
        add("sentence", clean, expected, "clean; " + seg_note)
        # 恰好一個錯誤；種類以輪替 + 隨機起點決定，確保分佈平均
        for attempt in range(12):
            kind = kinds[(idx + attempt) % len(kinds)]
            res = None
            if kind == "tone":
                res = tone_error(syls, rng)
            elif kind == "spatial":
                res = spatial_error(clean, rng)
            elif kind == "phonetic":
                rule = rng.choice(PHONETIC_RULES)
                res = phonetic_apply(syls, rule, rng)
            elif kind == "medial":
                res = drop_medial(syls, rng)
            elif kind == "extra":
                res = extra_key(clean, rng)
            else:
                res = missing_key(clean, rng)
            if not res or res[0] == clean:
                continue
            if add("sentence", res[0], expected, "err:%s %s; %s" % (kind, res[1], seg_note)):
                break
        else:
            problems.append("句子無法產生錯誤變體：" + expected)
    if problems:
        sys.exit("句子驗證失敗（共 %d 項）：\n" % len(problems) + "\n".join(problems))


# ------------------------------------------------------------------ 一／不本調
# 變調讀音 -> 本調讀音（與 tools/lexicon_tone_sandhi.py 的 SANDHI_RULES 相同）
SANDHI_BASE = {"不": ({"ㄅㄨˊ"}, "ㄅㄨˋ"), "一": ({"ㄧˊ", "ㄧˋ"}, "ㄧ")}
BASE_TONE_QUOTAS = {"不": 50, "一": 30}


def base_tone_of(reading, surface):
    syls = reading.split("-")
    if len(syls) != len(surface):
        return None
    out = list(syls)
    for i, ch in enumerate(surface):
        rule = SANDHI_BASE.get(ch)
        if rule and syls[i] in rule[0]:
            out[i] = rule[1]
    return "-".join(out) if out != syls else None


def gen_base_tone():
    """常用的一／不詞（2–4 字，依原始詞庫分數由高到低）以本調輸入。

    - 每個詞面只取一案：原始詞庫中含變調讀音的詞條改回本調；若同一詞面推導出多個
      不同的本調讀音且分數同為最高（如 一模一樣 ㄇㄛˊ／ㄇㄨˊ），無法判定標準讀音，略過。
    - 本調讀音下若有其他詞面分數高於 expected（如 不適 vs 不是），expected 不唯一，略過。
    - 不、一 分別取前 50、30 筆（同時含兩字者歸入先出現的字）。
    """
    best = {}  # 詞面 -> [(分數, 本調讀音)]
    for r, s, sc in ENTRIES:
        if not (2 <= len(s) <= 4) or not is_cjk(s):
            continue
        base = base_tone_of(r, s)
        if base is None:
            continue
        best.setdefault(s, []).append((sc, base))
    pool = []
    for s, items in best.items():
        top = max(sc for sc, _ in items)
        readings = sorted({b for sc, b in items if sc == top})
        if len(readings) > 1:
            continue
        pool.append((top, readings[0], s))
    pool.sort(key=lambda x: (-x[0], x[1], x[2]))
    got = {k: 0 for k in BASE_TONE_QUOTAS}
    for sc, base, s in pool:
        key = next(ch for ch in s if ch in SANDHI_BASE)
        if got[key] >= BASE_TONE_QUOTAS[key]:
            continue
        if any(other != s and osc > sc for other, osc in ALL_BY_READING.get(base, [])):
            continue
        keys = reading_keys(base.split("-"))
        if sim_reading(keys) != base:
            continue
        origin = "本調變體" if (base, s) in BASE_TONE_VARIANT_SET else "原詞庫已有"
        if add("base_tone", keys, s, "%s score=%.2f %s" % (base, sc, origin)):
            got[key] += 1
    if sum(got.values()) < 60:
        sys.exit("base_tone 案例不足 60 筆：%r" % got)


BASE_TONE_VARIANT_SET = {(r, s) for r, s, _ in VARIANT_ENTRIES}


# ------------------------------------------------------------------ 中英混輸
# 組字中以上下滑輸入的英數字元原樣併入組字區，且為硬邊界（詞彙不得跨越），
# 前後注音各自獨立解碼。片語以「|」分段，`[文字]` 為英數段（大小寫照打），
# 其餘詞段與句子相同，須能在詞庫找到（必要時寫成「表面=讀音」）。
# 英數段不可在開頭：未組字時滑出的英數字元會直接送出，不進組字區。
MIXED_LATIN_PHRASES = """
下載|[app]
打開|[app]|設定
手機|[app]|更新=ㄍㄥ-ㄒㄧㄣ
加|[LINE]|好友
用|[LINE]|傳|訊息
寄|[email]|給|你
我的|[email]|帳號
沒問題|[ok]
明天|[ok]|嗎=ㄇㄚ˙
新的|[iPhone]
我的|[iPhone]|壞掉|了=ㄌㄜ˙
用|[Google]|搜尋
打開|[Google]|地圖
免費|[wifi]
這裡|的|[wifi]|密碼
台北|[101]
去|台北|[101]|看|煙火
看|[YouTube]|影片
上傳|到|[IG]
追蹤|[IG]
插入|[USB]
下載|[PDF]|檔案
轉成|[PDF]
買|[3C]|產品
用|[Excel]|做|報表
我的|[Gmail]|信箱
去|[ATM]|領錢
晚上|[7]|點
大約|[30]|分鐘
支援|[5G]|網路
""".strip().splitlines()

MIXED_LATIN_TOKENS = [
    "app", "line", "LINE", "email", "ok", "OK", "iPhone", "iphone", "google",
    "Google", "wifi", "101", "USB", "PDF", "IG", "3C", "5G", "ATM", "YouTube", "AI",
]
MIXED_LATIN_GENERATED = 30


def literal_ok(text):
    return bool(text) and all(c.isascii() and c.isalnum() for c in text)


def gen_mixed_latin():
    """中英混輸：手寫常用片語 + 確定性產生的「詞＋英數＋詞」組合。

    注音詞段皆經詞庫驗證；產生的組合中每個詞都是其讀音下分數最高的條目，
    因此各段獨立解碼時 expected 為唯一合理答案。
    """
    problems = []
    for line in MIXED_LATIN_PHRASES:
        keys, expected, notes = [], "", []
        parts = line.split("|")
        if parts[0].startswith("["):
            problems.append("英數段不可在開頭：" + line)
            continue
        try:
            for seg in parts:
                if seg.startswith("[") and seg.endswith("]"):
                    lit = seg[1:-1]
                    if not literal_ok(lit):
                        problems.append("英數段只能含 ASCII 英數字：" + line)
                        raise ValueError
                    keys += list(lit)
                    expected += lit
                    notes.append("[%s]" % lit)
                else:
                    surf, rd = lookup_segment(seg)
                    keys += reading_keys(rd.split("-"))
                    expected += surf
                    notes.append("%s:%s" % (surf, rd))
        except SystemExit as e:
            problems.append(str(e.code))
            continue
        except ValueError:
            continue
        add("mixed_latin", keys, expected, "phrase; " + "|".join(notes))

    rng = rng_for("mixed_latin")
    pool = sample_pool(build_word_pool(2, 4), rng)
    got = 0
    i = 0
    while got < MIXED_LATIN_GENERATED and i + 1 < len(pool):
        r1, s1, _ = pool[i]
        r2, s2, _ = pool[i + 1]
        i += 2
        tok = rng.choice(MIXED_LATIN_TOKENS)
        if got % 2 == 0:
            keys = reading_keys(r1.split("-")) + list(tok) + reading_keys(r2.split("-"))
            expected = s1 + tok + s2
            note = "gen; %s:%s|[%s]|%s:%s" % (s1, r1, tok, s2, r2)
        else:
            keys = reading_keys(r1.split("-")) + list(tok)
            expected = s1 + tok
            note = "gen; %s:%s|[%s]" % (s1, r1, tok)
        if add("mixed_latin", keys, expected, note):
            got += 1
    if problems:
        sys.exit("中英混輸驗證失敗（共 %d 項）：\n" % len(problems) + "\n".join(problems))


def main():
    gen_exact()
    gen_abbrev()
    gen_simple("tone_error", tone_error, 130)
    gen_phonetic()
    gen_simple("missing_medial", drop_medial, 125)
    gen_spatial()
    gen_simple("extra_key", lambda syls, rng: extra_key(reading_keys(syls), rng), 130)
    gen_simple("missing_key", lambda syls, rng: missing_key(reading_keys(syls), rng), 130)
    gen_sentences()
    gen_base_tone()
    gen_mixed_latin()

    counters = {}
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "w", encoding="utf8") as f:
        f.write("id\tcategory\tkeys\texpected\tnote\n")
        for c, keys, exp, note in rows:
            counters[c] = counters.get(c, 0) + 1
            f.write("%s-%03d\t%s\t%s\t%s\t%s\n" % (c, counters[c], c, keys, exp, note))
    for c, n in counters.items():
        print("%-16s %d" % (c, n))
    print("總計 %d 筆 -> %s" % (len(rows), OUT))


if __name__ == "__main__":
    main()
