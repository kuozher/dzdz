# 懂字打字（dzdz）

iPhone 上的注音輸入法鍵盤。程式碼內部沿用開發代號 SmoothInput（例如 `SmoothInput.xcodeproj`、`SmoothInputCore`）。

鍵位維持大千式排列，數字、英文字母與標點放在同一顆鍵上用滑的打，不必切換頁面就能中英數混打；選字只在手機上計算，不連網。整體操作方式參考舊版 Google 注音輸入法（Android），但本專案與 Google 無關，說明見〈[與 Google 注音的關係](#與-google-注音的關係)〉。本專案的程式碼全部由 AI 撰寫，分工見〈[AI 參與揭露](#ai-參與揭露)〉。

<p align="center">
  <img src="docs/screenshots/abbrev.png" width="360" alt="選過一次「懂字打字」之後，只打聲母 ㄉㄗㄉㄗ 也排在第一個">
  <img src="docs/screenshots/theme-dark.png" width="360" alt="深色模式">
</p>

## 開發者碎碎念

話說，我對 iOS 內建輸入法的ㄥㄥㄥ有點頭痛，Gboard 也長期成為替代品，但就是找不回上下滑動輸入英文和符號的方便感。所以既然 AI 這麼厲害，我這門外漢就只看產出結果，陸續生成了這個專案。

基於實驗、學習與自我增能的目的，我只在自己的手機上使用這個程式，個人沒有打算打包成完整安裝檔公開、上架或營利（這是我自己的打算，程式碼本身依 MIT 授權釋出，見〈[授權](#授權)〉）。很歡迎建設性、功能面的問題與交流，承蒙指導與互動，不勝感激。

## 特色

- **上下滑動按鍵來輸入數字、英文與符號**：每顆注音鍵上的小字就是滑動可以打出的字元，往下滑打數字、英文字母或符號，往上滑打大寫或其他符號，不用切到「123」。
- **整句選字**：依照詞庫詞頻與前後文組出整句內容，也可以分段選字。
- **語言模型選字**（可關閉）：用安裝在手機上的小型神經網路，參考游標前已經打好的文字，從引擎排出的前幾名候選中重新挑選，完全不需要網路連線。
- **聲母組字**：只輸入每個字的第一個注音（通常是聲母）也能出詞，例如 `ㄕㄖㄈ` → 輸入法；選過一次的詞（例如「懂字打字」）之後只打 `ㄉㄗㄉㄗ` 也會排在第一個。同一組按鍵如果剛好是完整讀音，完整讀音的詞會排在前面。聲母組字的準確度很吃選字學習，剛開始使用時靠的是內建的常用片語。
- **容錯輸入**：按到隔壁的鍵、漏按、多按、聲調打錯時，會試著還原成合理的詞，但照打的讀音通常優先。
- **選字學習**：選過的詞會排到前面，分段選出來的詞也會一起記住。長按候選字可以看讀音；如果是學過的詞，手指滑到「忘記學習」就能取消。
- **落點微調**（可關閉）：記住你按鍵時的手指落點習慣偏向哪一邊，一樣只存在手機上。
- **組字中移動游標**：在空白鍵上左右滑，就能在注音裡移動游標、插入或刪除，不必整段重打。
- **在游標處顯示組字**（預設開啟）：還沒選字的注音直接顯示在輸入框裡；遇到不相容的 App 時可以關閉，改在候選列上方另外顯示一行注音，候選字會往下移、讓出位置。
- **聯想詞**：選完字後列出通常會接在後面的詞彙。
- **英文鍵盤**：因為比較少用，姑且加入拼字建議與句首自動大寫（可關閉）。
- 符號與 Emoji 面板、平面與 iOS 兩種風格、深淺色、橫向鍵盤、按鍵震動。

| | |
|:---:|:---:|
| <img src="docs/screenshots/slide.png" width="360" alt="ㄕ 鍵往下滑直接打出 g"> | <img src="docs/screenshots/candidate-menu.png" width="360" alt="長按候選字顯示讀音"> |
| ㄕ 鍵往下滑直接打出 g | 長按候選字顯示讀音 |
| <img src="docs/screenshots/symbols.png" width="360" alt="符號面板"> | <img src="docs/screenshots/english.png" width="360" alt="英文鍵盤"> |
| 符號面板（另有最近使用與 Emoji 分頁） | 英文鍵盤，數字與符號同樣用滑的打 |
| <img src="docs/screenshots/theme-ios.png" width="360" alt="iOS 風格主題"> | <img src="docs/screenshots/settings.png" width="360" alt="鍵盤內的設定"> |
| iOS 風格主題 | 設定都在鍵盤裡，不用回到 App |

## 隱私

- 程式本身不需要網路，不會傳送任何輸入內容。
- 選字學習與按鍵習慣只存在手機裡，不會同步到其他裝置。
- 「允許完整取用」可以不開。開啟的目的除了按鍵震動，就是把打字紀錄複製出來回報問題；不開也能正常打字、選字和學習。
- 打字紀錄預設關閉，只有在鍵盤的 ⚙︎ 手動開啟才會記錄，隨時可以清除。App 標示為網址、Email、帳號密碼或付款資料的欄位不記錄。

## 安裝

目前沒有上架 App Store，需要用 Xcode 自行建置安裝到手機：

1. 下載本倉庫（`git clone https://github.com/kuozher/dzdz.git`），用 Xcode 打開 `SmoothInput.xcodeproj`。
2. 在 `SmoothInput` 與 `SmoothKeyboardExtension` 兩個 target 的 Signing 選擇自己的開發團隊（免費 Apple ID 也可以，但每 7 天要重新安裝一次）。
3. 把兩個 target 的 Bundle Identifier 改成自己的（鍵盤的要以 App 的開頭，例如 `com.yourname.dzdz` 與 `com.yourname.dzdz.Keyboard`）。
4. 選擇自己的 iPhone，執行 `SmoothInput` scheme。
5. 到手機的「設定 › 一般 › 鍵盤 › 鍵盤 › 新增鍵盤」加入「懂字打字」。

系統最低需求：iOS 17 以上的 iPhone。

## 現況與限制

- **這個輸入法只有我一個人實際使用過**。選字、容錯與學習的調整都依據我的打字紀錄，換成其他人的用詞與打字習慣，效果可能不同；不過選字學習會逐漸貼近你自己的用詞。
- 語言模型選字的整合權重來自我的個人打字紀錄，紀錄不公開，外部無法重現這一步；調整時以公開評測集不退步為條件。
- 只支援 iPhone。iPad 沒有專屬版面，也還沒支援 VoiceOver。
- 鍵盤上沒有地球小按鍵，要切換其他鍵盤請直接用系統顯示在鍵盤下方的地球鍵。

我的 iPhone 17 實機數據（Release 版，2026 年 11 月 24～29 日的打字紀錄，單一使用者）：

| 項目 | 數值 |
|---|---|
| 送出的字就是第 1 個候選的比例 | 85.0%（1,984 次組字） |
| 組字第 1 鍵的反應時間（中位數／95 百分位） | 9.3／17.1 毫秒 |
| 其他按鍵的反應時間（中位數／95 百分位） | 11.8／19.5 毫秒 |
| 安裝容量 | 約 56 MB |

## 與 Google 注音的關係

懂字打字的操作方式參考舊版 Google 注音輸入法（Android 2.4.5 版），包括 4×10 加第 5 排的鍵位比例、同一顆鍵上下滑打英數與標點、組字中空白鍵當一聲等。

開發初期（2026 年 10 月）分析過該 App 的實際操作、安裝檔中的版面設定與程式運作方式，整理成行為規格。鍵位對應與按鍵比例沿用其版面設定中的數值；其餘依規格重新撰寫，沒有複製或轉譯它的程式碼，也沒有使用它的圖片、圖示或詞庫；選字引擎與詞庫另外以開源資料建立（見〈[授權](#授權)〉）。本倉庫不包含該 App 的安裝檔，也不包含從安裝檔取出的任何檔案。

本專案與 Google 無關，也沒有獲得 Google 的認可或支援；Google 是 Google LLC 的商標。

## 開發

### 專案結構

| 路徑 | 內容 |
| --- | --- |
| `Packages/SmoothInputCore` | 輸入法核心（Swift Package）：注音拼音規則、詞庫、選字引擎、容錯、學習、語言模型、互動狀態 |
| `SmoothKeyboardExtension` | 鍵盤擴充功能（UIKit）：鍵盤畫面、候選列、手勢 |
| `SmoothInputApp` | 主 App：安裝說明與試打工作台 |
| `Packages/SmoothInputCore/LexiconSource` | 詞庫、聲母組字片語、bigram 的 TSV 原始檔與字級語言模型權重（建置時自動編譯成二進位檔） |
| `tools` | 詞庫建置、評測集產生、打字紀錄分析、行為不變驗證等 Python 與 Shell 工具 |
| `eval` | 候選品質評測集與基準線，說明見 [`eval/README.md`](eval/README.md) |

### 常用指令

```bash
# 核心單元測試
swift test --package-path Packages/SmoothInputCore

# 候選品質評測（與 eval/baseline.json 比對，退步超過門檻即失敗）
cd Packages/SmoothInputCore
swift test -c release -Xswiftc -enable-testing --filter SmoothInputCoreTests.EvaluationTests

# iOS 編譯
xcodebuild -project SmoothInput.xcodeproj -scheme SmoothInput -configuration Release \
  -destination 'generic/platform=iOS' -quiet build
```

詞庫二進位檔（`lexicon.bin` 等）不進 git，由 SwiftPM 建置外掛在每次建置時從 TSV 產生。修改詞庫請改 TSV 或用 `tools/` 裡的腳本重新產生，各腳本開頭有用法說明。

## AI 參與揭露

本專案的程式碼、測試、資料處理工具、評測集、語言模型的訓練與評估，以及文件（包含這份 README 與其中的截圖），都由 Anthropic 的 Claude 模型產生；README 的「開發者碎碎念」與部分文字由我自己改寫。主要的設計與實作由 Claude Opus 5.5 負責，其餘工作依複雜程度，分派給不同等級的 Claude 模型以子代理（subagent）處理。

我（kuozher）負責：

- 決定要做什麼、先後順序與取捨（例如照打的讀音優先、不上架、採用哪些資料來源與授權）；
- 對介面與操作方式提出方向與判斷；
- 在實機上試用驗收，並提供自己的打字紀錄作為評測與改善依據。

我沒有手動修改任何程式碼。

## 授權

程式碼以 [MIT License](LICENSE) 釋出。

內附的資料改作自以下來源，各自維持原授權，詳見 [NOTICE.md](NOTICE.md)：

- 詞庫：小麥注音 McBopomofo（MIT）；同分詞條的先後參考國家教育研究院《通用詞頻表》（CC BY 4.0）
- 聲母組字片語：twngrams（CC0 1.0）
- bigram 與聯想詞：新酷音 libchewing-data（CC BY 4.0）
- 字級語言模型：以 zh_TW C4 語料（ODC-By 1.0）訓練，只隨附模型權重、不含語料
- 英文詞表與詞頻：ESDB（原 SCOWL，MIT 類寬鬆授權）、Google Books Ngram（CC BY 3.0）、Leipzig Corpora Collection（CC BY）
- Emoji：Unicode emoji 資料（Unicode License v3）

整句組字引擎參考 Gramambular 2（MIT，Lukhnos Liu），見 NOTICE.md。
