# 字級神經語言模型（語言模型選字）

鍵盤的「語言模型選字」：整段候選的引擎特徵＋字級神經語言模型分數，經線性整合層（30 個權重）決定第 1 候選。
推論在 `Packages/SmoothInputCore/Sources/SmoothInputCore/Engine/CharLM.swift`、`NeuralReranker.swift`，
模型權重 `Packages/SmoothInputCore/LexiconSource/lm_fp16.bin`（建置時由 `tools/lm_binary.py` 轉成 mmap 用的 fp32 `lm.bin`）。

這裡的腳本只用來重現模型與權重，需要 Python 3＋PyTorch、numpy、pyarrow（不隨 App 發佈）。
個人打字資料一律放 repo 外的 `~/SmoothInputData/`，不進 git。

| 步驟 | 指令 | 產出 |
|---|---|---|
| 1. 語料 | `python -I prep.py <zh_TW C4 parquet 資料夾> <輸出資料夾>` | `vocab.json`、`train.bin`／`valid.bin`（排除評測答案句） |
| 2. 訓練 | `python -I train.py <資料夾> <模型.pt> --steps 60000`（預設 4 層、寬 256、ctx 96；上線版 2026-11-21 起為 6 萬步，驗證集困惑度 31.0→29.1） | `.pt` |
| 3. 匯出 | `python -I export_fp16.py <模型.pt> <vocab.json> ../../Packages/SmoothInputCore/LexiconSource/lm_fp16.bin` | 提交用 fp16 權重 |
| 4. 特徵 | `DumpRerank/`（`swift build -c release`；依賴 SmoothInputCore，挑選池用 `InputSessionController.neuralRerankPool`）：`DumpRerank replay <touch_replay.tsv> <輸出>` 重播打字紀錄、`DumpRerank eval <評測.tsv> <輸出> [類別]` 跑評測集，輸出 `*.feat.jsonl` | 每題挑選池候選的引擎特徵（src main＝候選列整段候選、nbest＝整句解碼其他路徑） |
| 5. LM 分數 | `python -I discrim.py score <模型.pt> <vocab.json> <*.feat.jsonl>` | `*.feat.lm.json` |
| 6. 權重 | `python -I discrim.py weights <replay.feat.jsonl>` | 貼進 `NeuralReranker.weights` |
| 7. 一致性資料 | `python3 -I context_eval.py ../../eval/real_sentences.tsv <context_eval.tsv>` → `DumpRerank eval` → 步驟 5 → `python -I discrim.py fixture <replay.feat.jsonl> ../../eval/neural_rerank_fixture.json <context.feat.jsonl> <zhuyin_eval.feat.jsonl>` | `NeuralRerankerTests` 用（有前文題＋無前文題各 400） |

上線版另有守門（`discrim.py guarded`＝`NeuralReranker.choose`）：無前文不換；原第 1 學過 ≥1.5 次且勝出者從沒選過也不換。
`python -I discrim.py check <replay.feat.jsonl> <其他.feat.jsonl>...` 列出上線版守門前後的結果。

`discrim.py fit`／`apply` 是離線實驗用（時間切分 60／20／20、回歸檢查）。
特徵定義改動時，`discrim.py featurize` 與 `NeuralReranker.choose` 要一起改，並重產步驟 6、7。
