import SwiftUI
import UIKit

/// App 主畫面：教使用者把「懂字打字」加入 iPhone 鍵盤，並說明權限與隱私
/// （開發用工作台改由 `-demo` 啟動參數進入，見 `SmoothInputApp`）
struct SetupGuideView: View {
    @State private var tryText = ""
    @FocusState private var isTryFieldFocused: Bool
    /// 截圖用：帶 `-guide licenses` 啟動時直接進「資料來源與授權」
    @State private var showsLicenses = ProcessInfo.processInfo.arguments.firstIndex(of: "-guide")
        .map { ProcessInfo.processInfo.arguments.dropFirst($0 + 1).first == "licenses" } ?? false
    /// 標題旁 App 圖示邊長：與大標題字等高，隨動態字級縮放
    @ScaledMetric(relativeTo: .largeTitle) private var titleIconSize: CGFloat = 34.0

    var body: some View {
        NavigationStack {
            List {
                Section {
                    GuideStepRow(
                        number: 1,
                        symbol: "gearshape.fill",
                        title: "打開設定",
                        detail: "點下方按鈕，會直接前往「設定 › 懂字打字」。"
                    )
                    GuideStepRow(
                        number: 2,
                        symbol: "keyboard.fill",
                        title: "開啟鍵盤",
                        detail: "點「鍵盤」，打開「懂字打字」。"
                    )
                    GuideStepRow(
                        number: 3,
                        symbol: "globe",
                        title: "切換輸入法",
                        detail: "在任何輸入框長按或點鍵盤上的地球鍵，選擇「懂字打字」。"
                    )
                } header: {
                    VStack(alignment: .leading, spacing: 20) {
                        titleHeader
                        Text("加入鍵盤")
                    }
                }

                Section {
                    Button {
                        openAppSettings()
                    } label: {
                        // 用 Text 並明確置中：List 內的 Label 在實機上會靠左
                        Text("打開設定")
                            .font(.body.weight(.semibold))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                .listSectionSpacing(12)

                Section {
                    InfoRow(symbol: "hand.tap.fill", text: "按鍵時有震動回饋。")
                    InfoRow(symbol: "doc.on.clipboard", text: "可以把打字紀錄複製出來，用於回報問題。")
                    InfoRow(symbol: "checkmark.circle", text: "不開也能正常打字、選字和學習。")
                } header: {
                    Text("選用：允許完整取用")
                } footer: {
                    Text("在「設定 › 懂字打字 › 鍵盤」打開「允許完整取用」。iOS 會顯示「可傳送你輸入的所有內容」的警語，這是系統對所有第三方鍵盤的固定說法；懂字打字不連網，不會傳送任何內容。")
                }

                Section {
                    InfoRow(symbol: "lock.iphone", text: "選字學習與按鍵習慣只存在這支手機的鍵盤裡，不上傳，也不與其他 App 共用。")
                    InfoRow(symbol: "list.bullet.rectangle", text: "打字紀錄預設關閉，只有在鍵盤的 ⚙︎ 手動開啟才會記錄；只存在手機上，按「複製紀錄」時才會拿出來。")
                    InfoRow(symbol: "trash", text: "隨時可以在鍵盤的 ⚙︎ 清除紀錄。")
                } header: {
                    Text("隱私")
                }

                Section {
                    TextField("在這裡試打看看", text: $tryText, axis: .vertical)
                        .lineLimit(1...4)
                        .focused($isTryFieldFocused)
                } header: {
                    Text("試打")
                }

                Section {
                    NavigationLink("資料來源與授權") { AboutLicensesView() }
                    LabeledContent("版本", value: Self.versionText)
                } header: {
                    Text("關於")
                }
            }
            .listStyle(.insetGrouped)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("懂字打字")
            // 系統大標題無法放圖示，改由清單開頭的自訂標題（圖示＋大標題字）呈現
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $showsLicenses) { AboutLicensesView() }
        }
    }

    /// App 圖示（iOS 圖示圓角比例約 22.37%）＋「懂字打字」大標題
    private var titleHeader: some View {
        HStack(spacing: 10) {
            Image("AppIconImage")
                .resizable()
                .frame(width: titleIconSize, height: titleIconSize)
                .clipShape(RoundedRectangle(cornerRadius: titleIconSize * 0.2237, style: .continuous))
                .overlay(
                    // 淺色圖示近白，加細框避免與背景融在一起
                    RoundedRectangle(cornerRadius: titleIconSize * 0.2237, style: .continuous)
                        .strokeBorder(Color(uiColor: .separator), lineWidth: 0.5)
                )
                .accessibilityHidden(true)
            Text("懂字打字")
                .font(.largeTitle.bold())
                .foregroundStyle(Color(uiColor: .label))
        }
        .textCase(nil)
        .padding(.top, 8)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    /// 例：0.1.0（1）· 7638f10（commit 由建置腳本 stamp_build_info.sh 寫入，沒有時省略）
    private static var versionText: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        var text = "\(version)（\(build)）"
        if let commit = info["SmoothBuildCommit"] as? String { text += " · \(commit)" }
        return text
    }

    private func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

private struct GuideStepRow: View {
    let number: Int
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(number). \(title)")
                    .font(.headline)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

private struct InfoRow: View {
    let symbol: String
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(Color.accentColor)
                .frame(width: 22)
                .accessibilityHidden(true)
            Text(text)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - 資料來源與授權

/// 「資料來源與授權」頁：內附資料的來源與授權（CC BY 要求標示來源）、MIT 授權全文、AI 參與揭露。
/// 內容與 repo 的 NOTICE.md、LICENSE、README.md 一致，修改時要一起改
private struct AboutLicensesView: View {
    private struct DataSource: Identifiable {
        let name: String
        let license: String
        let usage: String
        let url: URL
        var id: String { name }
    }

    private static let sources: [DataSource] = [
        DataSource(name: "小麥注音 McBopomofo", license: "MIT License",
                   usage: "主要詞庫：轉換格式、補上一／不本調讀音",
                   url: URL(string: "https://github.com/openvanilla/McBopomofo")!),
        DataSource(name: "國家教育研究院《通用詞頻表》", license: "CC BY 4.0",
                   usage: "決定詞庫中同分詞的先後順序，不改分數",
                   url: URL(string: "https://coct.naer.edu.tw/page.jsp?ID=41")!),
        DataSource(name: "新酷音 libchewing-data", license: "CC BY 4.0",
                   usage: "前後文選字（bigram）與送出後的下一個詞預測：由語言模型計算詞與詞的關聯",
                   url: URL(string: "https://codeberg.org/chewing/libchewing-data")!),
        DataSource(name: "zh_TW C4 臺灣正體中文網頁語料", license: "ODC-By 1.0",
                   usage: "語言模型選字：用來訓練字級神經語言模型（只隨附模型，不含語料）",
                   url: URL(string: "https://huggingface.co/datasets/botp/yentinglin-zh_TW_c4")!),
        DataSource(name: "twngrams 臺灣華語網路語料詞 n-gram", license: "CC0 1.0",
                   usage: "聲母組字的跨詞片語與分數",
                   url: URL(string: "https://huggingface.co/datasets/taiwan-corpora/twngrams")!),
        DataSource(name: "ESDB（English Speller Database，原 SCOWL）", license: "ESDB 授權（MIT 類寬鬆授權）",
                   usage: "英文拼字建議的詞表",
                   url: URL(string: "https://github.com/en-wl/wordlist")!),
        DataSource(name: "Google Books Ngram", license: "CC BY 3.0",
                   usage: "英文拼字建議的詞頻（2000–2019 年書籍）",
                   url: URL(string: "https://storage.googleapis.com/books/ngrams/books/datasetsv3.html")!),
        DataSource(name: "Leipzig Corpora Collection", license: "CC BY",
                   usage: "英文拼字建議的詞頻（新聞與網頁語料）",
                   url: URL(string: "https://wortschatz.uni-leipzig.de/en/download")!),
        DataSource(name: "Unicode Emoji 資料", license: "Unicode License v3",
                   usage: "Emoji 面板的表情清單",
                   url: URL(string: "https://unicode.org/Public/emoji/latest/emoji-test.txt")!),
    ]

    private static let licenseLinks: [(String, URL)] = [
        ("CC BY 4.0", URL(string: "https://creativecommons.org/licenses/by/4.0/")!),
        ("CC BY 3.0", URL(string: "https://creativecommons.org/licenses/by/3.0/")!),
        ("Leipzig Corpora Collection 使用條款", URL(string: "https://wortschatz.uni-leipzig.de/en/usage")!),
        ("CC0 1.0", URL(string: "https://creativecommons.org/publicdomain/zero/1.0/")!),
        ("ODC-By 1.0", URL(string: "https://opendatacommons.org/licenses/by/1-0/")!),
        ("Unicode License v3", URL(string: "https://www.unicode.org/license.txt")!),
    ]

    /// ESDB 授權要求在附帶文件中保留的聲明（Copyright 檔 `===` 之前的整段，逐字）
    private static let esdbText = """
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
        """

    private static func mitText(copyright: String) -> String {
        """
        \(copyright)

        Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

        The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

        THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
        """
    }

    var body: some View {
        List {
            Section {
                ForEach(Self.sources) { source in
                    // Link 會把 .primary／.secondary 也染成連結色，要用明確顏色；只有標題用連結色，表示可點
                    Link(destination: source.url) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(source.name)
                                .font(.headline)
                                .foregroundStyle(Color.accentColor)
                            Text(source.license)
                                .font(.subheadline)
                                .foregroundStyle(Color(uiColor: .label))
                            Text(source.usage)
                                .font(.subheadline)
                                .foregroundStyle(Color(uiColor: .secondaryLabel))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 2)
                    }
                }
            } header: {
                Text("資料來源")
            } footer: {
                Text("懂字打字內附的詞庫、語言模型與 Emoji 資料改作自以上來源，各自維持原授權。點選可開啟來源網頁。")
            }

            Section {
                DisclosureGroup("懂字打字（MIT License）") {
                    licenseText(Self.mitText(copyright: "Copyright (c) 2026 kuozher"))
                }
                DisclosureGroup("小麥注音 McBopomofo（MIT License）") {
                    licenseText(Self.mitText(copyright: "Copyright (c) The McBopomofo Authors"))
                }
                DisclosureGroup("ESDB／SCOWL") {
                    licenseText(Self.esdbText)
                }
                ForEach(Self.licenseLinks, id: \.0) { name, url in
                    Link(destination: url) {
                        Label(name, systemImage: "arrow.up.right.square")
                    }
                }
            } header: {
                Text("授權全文")
            }

            Section {
                Text("懂字打字的程式碼、測試、資料處理工具、評測集與文件，都由 Anthropic 的 Claude 模型撰寫。主要的設計與實作由 Claude Opus 5.5 負責，其餘工作依複雜程度，分派給不同等級的 Claude 模型以子代理（subagent）處理。")
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 6) {
                    Text("專案維護者（kuozher）負責：")
                    Text("・決定要做什麼、先後順序與取捨")
                    Text("・對介面與操作方式提出方向與判斷")
                    Text("・在實機上試用驗收，並提供自己的打字紀錄作為評測與改善依據")
                    Text("維護者沒有手動修改任何程式碼。")
                }
                .fixedSize(horizontal: false, vertical: true)
            } header: {
                Text("AI 參與揭露")
            }
            .font(.subheadline)
        }
        .listStyle(.insetGrouped)
        .navigationTitle("資料來源與授權")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func licenseText(_ text: String) -> some View {
        Text(text)
            .font(.footnote.monospaced())
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
            .padding(.vertical, 4)
    }
}
