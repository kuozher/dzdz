# 注音候選品質評測集

量測鍵盤引擎在「不完美輸入」下還原使用者原意的能力，並在詞庫／語言模型變動時偵測退步（語料變多不一定變好）。目標是逼近 Gboard／Google 注音等級的容錯能力，目前數字是基準線。

## 檔案

| 檔案 | 說明 |
| :--- | :--- |
| `tools/build_eval_set.py` | 確定性（固定種子）評測集產生器，輸出 `eval/zhuyin_eval.tsv` |
| `eval/zhuyin_eval.tsv` | 評測集（已提交）：`id`、`category`、`keys`、`expected`、`note` |
| `tools/build_abbrev_eval.py`、`eval/abbrev_eval.tsv` | 簡拼片語評測集：答案取 twngrams（CC0）網路語料中該組按鍵最常見的片語（第 1 名次數 ≥ 第 2 名 2 倍）；類別 `abbrev_initial`（全聲母）、`abbrev_vowel`（含 ㄧㄨㄩ／無聲母）、`abbrev_mixed`（首音節完整）為 dev，`abbrev_test` 為保留測試（每階段只看一次）；不計入 ALL。簡拼片語表（`abbrev_phrases.tsv`）也取自 twngrams，這份會偏樂觀 |
| `eval/abbrev_naer_eval.tsv` | 簡拼獨立檢查集（`build_abbrev_eval.py --source naer`）：答案取國教院《通用詞頻表》書面語與口語每百萬詞頻平均，類別 `abbrev_naer`，不計入 ALL |
| `eval/context_dev_eval.tsv` | 有前文的單詞題（`tools/neural_lm/context_eval.py eval/real_sentences.tsv eval/context_dev_eval.tsv real_dev context_dev`）：real_dev 句依斷詞取 2～4 音節的詞當目標、前面的詞當前文（第 6 欄），類別 `context_dev`，2,559 題，不計入 ALL |
| `eval/baseline.json` | 基準線（已提交），測試以此比對：各類別 top1 與 top1Commit 退步不超過 1 個百分點；照打正確的類別（exact、base_tone、sentence、real_dev、context_dev）誤修正率增加不超過 0.5 個百分點。更新時加 `EVAL_INCLUDE_TEST=1`，保留測試集的數字才會一起寫入 |
| `eval/reports/latest.json` | 最近一次報告（不提交），含各類別數字與失敗案例清單 |
| `Packages/SmoothInputCore/Tests/SmoothInputCoreTests/EvaluationTests.swift` | 評測執行器（XCTest） |

## 指標說明

- `top1`：組字結果正確；組字結果不在候選清單時，清單第 1 個正確也算。保留供與歷史數字比較。
- `top1Commit`（報告表格的「送出%」）：只看按標點直接送出的文字。畫面第 1 個與送出不同時，只有這個量得出來；判斷改善以它為準（2026-11-24 起）。
- `real_test`、`abbrev_test` 已在 11/17～11/21 調參時反覆檢視，不再是乾淨的測試集：預設不跑，`EVAL_INCLUDE_TEST=1` 才跑。

## 按鍵串編碼

`keys` 欄的每個字元就是一次按鍵，順序與使用者實際按下的順序相同。

- 一聲在實際輸入時按的是「空白鍵」，評測集以 `ˉ`（U+02C9）表示空白鍵；執行器會將其轉為 `KeyAction.spaceOrFirstTone`，其餘符號轉為 `KeyAction.decode(符號)`。
- 二、三、四聲與輕聲直接以 `ˊ` `ˇ` `ˋ` `˙` 表示。
- 例：「電腦」→ `ㄉㄧㄢˋㄋㄠˇ`；「今天」→ `ㄐㄧㄣˉㄊㄧㄢˉ`。
- ASCII 英文字母與數字代表組字中以上下滑輸出的英數字元，執行器轉為 `KeyAction.commit(字元)`（大小寫照打）。例：「中午google」→ `ㄓㄨㄥˉㄨˇgoogle`。

## 類別

| 類別 | 內容 |
| :--- | :--- |
| `exact` | 完全正確的輸入（對照組），原詞必為該讀音的最高分條目 |
| `abbrev` | 聲母簡拼（2–4 字詞），expected 在同聲母序列詞條中分數須排前 3 |
| `tone_error` | 一個音節聲調錯誤 |
| `phonetic` | 台灣常見混淆：ㄓ/ㄗ、ㄔ/ㄘ、ㄕ/ㄙ、ㄣ/ㄥ、ㄢ/ㄤ、ㄋ/ㄌ、ㄈ/ㄏ、ㄖ/ㄌ（雙向，每種約 8 筆） |
| `missing_medial` | 漏打介音 ㄧ/ㄨ/ㄩ（結果須仍為合法音節且含韻母） |
| `spatial` | 一個鍵被實體相鄰鍵取代（聲母、介音、韻母、聲調皆可）；相鄰關係由 `ZhuyinKeyboardLayout.swift` 的 4x10 鍵位以上下左右定義，產生器直接解析該檔，無需手動同步 |
| `extra_key` | 多按（重複）一個鍵 |
| `missing_key` | 漏按一個鍵 |
| `sentence` | 日常台灣口語句（6–12 音節），每句含一筆乾淨輸入與一筆恰有一個錯誤的輸入 |
| `base_tone` | 含「一／不」的常用詞（2–4 字，依詞庫分數由高到低取不 50 筆、一 30 筆）以本調輸入（不 = ㄅㄨˋ、一 = ㄧ 一聲）；note 註明該本調讀音來自 `lexicon.tsv` 的「本調」變體或原詞庫已有 |
| `mixed_latin` | 中英混輸：注音詞段之間夾英數段（app、LINE、email、ok、iPhone、Google、wifi、101 等，大小寫照打）。英數段為硬邊界，前後注音各自獨立解碼；英數段不在開頭（未組字時滑出的英數字元直接送出）。前 30 筆為手寫常用片語（詞段經詞庫驗證，與句子相同），後 30 筆為確定性產生的「詞＋英數＋詞」或「詞＋英數」組合（詞為其讀音下分數最高的條目） |

### 歧義過濾

- 若錯誤輸入恰好是另一個常用詞（分數 > -7.0）的完整讀音，該案例會被丟棄，避免 expected 不唯一。
- 簡拼本質上有歧義，僅要求 expected 在同組內排名前 3（排名寫在 `note`）。
- 除 `exact` 與 `sentence` 外，不使用含輕聲的詞（如「我們」有 ㄇㄣˊ／ㄇㄣ˙ 兩種讀音）。
- 句子每個詞段都必須能在 `lexicon.tsv` 找到對應讀音，否則產生器直接失敗；多音字以「表面=讀音」指定標準台灣讀音。
- `lexicon.tsv` 第 4 欄標記「本調」的資料列（一／不本調讀音變體，見 `tools/lexicon_tone_sandhi.py`）只供 `base_tone` 使用；其餘類別一律只從原始詞條取樣與判斷碰撞，因此補上變體後既有案例逐字不變。
- `base_tone`：同一詞面推導出多個同分的本調讀音（如 一模一樣 ㄇㄛˊ／ㄇㄨˊ）時略過；本調讀音下若有其他詞面分數更高（如 不適 vs 不是）亦略過。

## 指標

- top-1：模擬按下確認時的整串組字結果（`composedPreviewText`）等於 expected。
- top-3 / top-10：在游標 0 的候選清單前 3／前 10 名（含 top-1 命中）出現 expected。
- 延遲：每案從建立控制器、輸入所有按鍵到取得組字結果與候選清單的耗時（平均與 p95，單位毫秒）。每案使用全新的記憶體學習庫（`UserLearningStore()`），不受學習影響。延遲在 debug 建置下量測，僅供相對比較，不納入判定。
- 逐鍵延遲：每次 `handle` 的耗時 p95／p99。release 建置：`swift test -c release -Xswiftc -enable-testing --filter EvaluationTests`（Mac 上的數字，實機需另外量）。
- 自動修正%：結束時採用的讀音與實際按鍵不同的比例。exact、base_tone、real_* 的按鍵都是照打正確，此值即「改壞打對的讀音」的比例（誤修正率）。
- 失敗歸因：`改讀音`＝讀音被自動修正；`選錯字`＝讀音沒變、選錯同音詞。報告 `failures` 每筆有 `cause`（reading／homophone）。
- 異體字（臺／台、汙／污、裏／裡、着／著、綫／線、麪／麵、峯／峰、充份／充分）評分時視為相同。
- 個人評測集 `my_dev`：鍵盤 ⚙︎「打字紀錄」匯出後以 `tools/typing_log_to_eval.py` 產生（放在 repo 外的 `~/SmoothInputData/`），以 `EVAL_EXTRA_FILE` 指定；不計入 ALL、不比對基準線。

## 使用方式

```bash
# 重新產生評測集（確定性；詞庫或鍵位改變後才需要）
python3 -I tools/build_eval_set.py

# 執行評測並與基準線比對
swift test --package-path Packages/SmoothInputCore --filter EvaluationTests

# 刻意接受新數字，覆寫基準線（請在 PR 說明改善或退步原因）
EVAL_UPDATE_BASELINE=1 swift test --package-path Packages/SmoothInputCore --filter EvaluationTests
```

任一類別 top-1 比 `eval/baseline.json` 低超過 1 個百分點，測試即失敗。完整失敗案例請看 `eval/reports/latest.json` 的 `failures`。

注意：重新產生評測集後案例會改變，必須同時更新基準線。

## 英文拼字建議評測集

| 檔案 | 說明 |
| :--- | :--- |
| `tools/build_english_eval.py` | 產生器（固定種子）：從 Leipzig eng_news_2023_30K 句子依出現次數取樣不重複的詞表內英文字，輸出 `eval/english_eval.tsv` |
| `eval/english_eval.tsv` | `id`、`category`、`split`（dev／test）、`typed`（打的字，一律小寫）、`expected` |
| `eval/english_baseline.json` | dev 基準線；任一類別 top-1／top-3 掉超過 0.5 個百分點即失敗 |
| `EnglishEvaluationTests.swift` | 執行器；報告寫到 `eval/reports/english_latest.json`（含失敗清單） |

類別：`en_exact`（照打，目標須第 1）、`en_typo`（一個錯誤：鄰鍵 40%、少打 25%、多打 20%、對調 15%）、`en_typo2`（兩個錯誤，長度 ≥7）、`en_prefix`（只打開頭 3–5 個字母，看前 3）。錯字剛好是另一個常用字（分數 > -6）時丟棄（沒有上下文分不出來）。比對不分大小寫，原樣候選不算命中。

取樣來源與詞頻來源（eng_news_2024_1M）同屬新聞，數字會偏樂觀；實機打字紀錄累積後應另做真實集交叉檢查。test 每階段只看一次。

```bash
cd Packages/SmoothInputCore
swift test -c release -Xswiftc -enable-testing --filter EnglishEvaluationTests/testEnglishEvaluation
#   EVAL_SPLIT=test           保留測試
#   EVAL_UPDATE_BASELINE=1    覆寫基準線（確認數字後才用）
EN_GRID=1 swift test -c release -Xswiftc -enable-testing --filter EnglishEvaluationTests/testEnglishParameterGrid   # 調參網格（dev）
```

2026-11-09 dev 基準（release，Mac）：en_exact 97.67／98.67、en_typo 89.00／95.00、en_typo2 82.67／94.33、en_prefix top-1 29.33／top-3 59.67；每次查詢 p50 1.0ms、p95 1.7ms。
