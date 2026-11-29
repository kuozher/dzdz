# 第三方資料來源與授權

SmoothInput 的程式碼以 MIT 授權釋出（見 [LICENSE](LICENSE)）。隨附的詞庫、語言模型與 Emoji 資料改作自以下來源，各自維持原授權：

| 檔案 | 來源 | 授權 | 改作內容 |
|---|---|---|---|
| `Packages/SmoothInputCore/LexiconSource/lexicon.tsv`（及編譯後的 `lexicon.bin`） | [小麥注音 McBopomofo](https://github.com/openvanilla/McBopomofo) 詞庫 | MIT License | 轉換格式、補一／不本調讀音變體 |
| 同上（同分詞條的排列順序） | 國家教育研究院[《通用詞頻表》](https://coct.naer.edu.tw/page.jsp?ID=41)定稿1141208 | CC BY 4.0（依[千秋輸入法專案](https://chiaki.ch/blog/writing-an-input-method-in-2026)取得之國教院公文說明） | 只用詞頻決定同分詞條的先後，不改分數（`tools/lexicon_naer_tiebreak.py`） |
| `Packages/SmoothInputCore/LexiconSource/abbrev_phrases.tsv`（及編譯後的 `abbrev_phrases.bin`） | [twngrams](https://huggingface.co/datasets/taiwan-corpora/twngrams) 臺灣華語網路語料詞 n-gram | CC0 1.0 | 由詞 2-gram 次數挑出跨詞片語、換算分數，讀音取本專案詞庫（`tools/build_abbrev_phrases.py`） |
| `Packages/SmoothInputCore/LexiconSource/bigram.tsv`（及編譯後的 `bigram.bin`） | [新酷音 libchewing-data](https://codeberg.org/chewing/libchewing-data) chewing_v4 `static_lm` | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) | 由 bigram／unigram 機率計算 PMI，並以本專案詞庫篩選（`tools/build_bigram_pmi.py`） |
| `Packages/SmoothInputCore/LexiconSource/nextword.tsv`（及編譯後的 `nextword.bin`） | [新酷音 libchewing-data](https://codeberg.org/chewing/libchewing-data) chewing_v4 `static_lm` | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) | 取 bigram 條件機率，每個前詞留前 8 個，作為送出後的下一個詞預測（`tools/build_nextword.py`） |
| `Packages/SmoothInputCore/LexiconSource/lm_fp16.bin`（及編譯後的 `lm.bin`） | [zh_TW C4](https://huggingface.co/datasets/botp/yentinglin-zh_TW_c4)（臺灣正體中文網頁語料，C4 子集，源自 Common Crawl） | [ODC-By 1.0](https://opendatacommons.org/licenses/by/1-0/)（亦受 Common Crawl 使用條款約束） | 取前 6 個分片，清理、去重並排除評測集答案句後，訓練 4 層 Transformer 字級語言模型（約 471 萬參數），只隨附模型權重、不含語料（`tools/neural_lm/`） |
| `Packages/SmoothInputCore/LexiconSource/english.tsv`（及編譯後的 `english.bin`）的詞 | [ESDB（English Speller Database，原 SCOWLv2）](https://github.com/en-wl/wordlist) en_US-large（size ≤70），rel-2026.02.25，Kevin Atkinson | ESDB 授權（MIT 類寬鬆授權，全文見下） | 去掉所有格 's 形式（常用縮約除外）、加上本專案自寫的補充字 `english_extra.txt`（`tools/build_english_lexicon.py`） |
| 同上（英文詞頻分數） | [Google Books Ngram](https://storage.googleapis.com/books/ngrams/books/datasetsv3.html) v3（20200217）英文 1-gram，2000–2019 年 | [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/) | 加總次數、換算 log10 相對頻率，與下列來源加權平均（`tools/english_gbooks_counts.py`、`tools/build_english_lexicon.py`） |
| 同上（英文詞頻分數） | [Leipzig Corpora Collection](https://wortschatz.uni-leipzig.de/en/download) 英文新聞 eng_news_2024_1M、網頁 eng-com_web-public_2018_1M 的詞表 | CC BY（依其[使用條款](https://wortschatz.uni-leipzig.de/en/usage)，下載語料以 CC BY 提供） | 同上 |

| `SmoothKeyboardExtension/Resources/emoji.json` | Unicode [emoji-test.txt](https://unicode.org/Public/emoji/latest/emoji-test.txt) | [Unicode License v3](https://www.unicode.org/license.txt) | 轉成 JSON 並依版本篩選（`tools/build_emoji_json.py`） |

評測集（不隨 App 發佈）：`eval/real_sentences.tsv` 的句子取自 [Mozilla Common Voice](https://github.com/common-voice/common-voice/tree/main/server/data/zh-TW) 台灣華語句子（CC0 1.0），`eval/context_dev_eval.tsv` 與 `eval/neural_rerank_fixture.json` 由此衍生；`eval/english_eval.tsv` 的字取樣自 Leipzig Corpora Collection eng_news_2023_30K（CC BY）；`eval/abbrev_eval.tsv` 答案取自 twngrams（CC0 1.0），`eval/abbrev_naer_eval.tsv` 答案取自國教院《通用詞頻表》（CC BY 4.0）。

各資料檔檔頭亦載有來源與授權。

## 程式參考

`Packages/SmoothInputCore/Sources/SmoothInputCore/Engine/GramambularEngine.swift` 的整句組字（讀音格與 DAG Viterbi 解碼）參考 [Gramambular 2](https://github.com/openvanilla/McBopomofo/tree/master/Source/Engine/gramambular2)（隨小麥注音發布），以 Swift 重新實作並擴充。依其授權附上以下聲明：

```
Copyright (c) 2022 and onwards Lukhnos Liu.

Permission is hereby granted, free of charge, to any person
obtaining a copy of this software and associated documentation
files (the "Software"), to deal in the Software without
restriction, including without limitation the rights to use,
copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the
Software is furnished to do so, subject to the following
conditions:

The above copyright notice and this permission notice shall be
included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES
OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT
HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY,
WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
OTHER DEALINGS IN THE SOFTWARE.
```

## McBopomofo（MIT License）

```
Copyright (c) The McBopomofo Authors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Unicode Data（Unicode License v3）

`emoji.json` 改作自 Unicode, Inc. 發布的 emoji 資料，依 Unicode License v3 使用。授權全文見 <https://www.unicode.org/license.txt>。

## ESDB／SCOWL（English Speller Database）

`english.tsv` 的詞取自 ESDB 產生的 en_US-large 詞表（rel-2026.02.25，<https://github.com/en-wl/wordlist>），依其授權附上以下聲明：

```
Copyright 2000-2026 by Kevin Atkinson

Permission to use, copy, modify, distribute, and sell any part of SCOWLv2, or
word lists created from it, is hereby granted without fee, provided that the
above copyright notice appears in all copies and that both the above
copyright notice and this notice appear in supporting documentation.  Kevin
Atkinson makes no representations about the suitability of this database for
any purpose.  It is provided "as is" without express or implied warranty.

SCOWL is derived from many sources, most of which are in the Public Domain.
Data from the Corpus of Contemporary American English (COCA) was also used.

All data from COCA comes from 3-gram data that is not freely available;
however, the usage is within the rights given by the NDA that was signed when
purchasing the data.  More information on COCA is available at
https://www.english-corpora.org/coca/.

The primary source of words for SCOWL comes from 12dicts and ENABLE2K.  Both
are in the Public Domain, but Alan Beale <biljir@pobox.com> deserves special
credit as he is the author of 12dicts and a major contributor to ENABLE2K.  In
addition, he gave me an incredible amount of feedback and created a number of
special lists in order to help improve the overall quality of SCOWL.
```

## Google Books Ngram（CC BY 3.0）

英文詞頻部分改作自 Google Books Ngram Viewer 資料（<https://books.google.com/ngrams>），依 Creative Commons Attribution 3.0 Unported License 使用：<https://creativecommons.org/licenses/by/3.0/>。

## Leipzig Corpora Collection（CC BY）

英文詞頻部分改作自 Leipzig Corpora Collection（Universität Leipzig），依其使用條款以 CC BY 使用：<https://wortschatz.uni-leipzig.de/en/usage>。
D. Goldhahn, T. Eckart & U. Quasthoff: Building Large Monolingual Dictionaries at the Leipzig Corpora Collection: From 100 to 200 Languages. In: Proceedings of the 8th International Language Resources and Evaluation (LREC'12), 2012.
