import SwiftUI
import UIKit
import SmoothInputCore

/// 宿主 App 內嵌鍵盤工作台：與系統鍵盤共用 `KeyboardContainerView` 與 `KeyboardSessionDriver`，
/// 以字串模擬輸入框。
@MainActor
final class WorkbenchViewModel: ObservableObject, KeyboardTextHost {
    @Published var outputText: String = ""
    @Published var enablePhoneticFuzzy: Bool = true {
        didSet { updateFuzzyConfig() }
    }
    @Published var enableToneErrorTolerance: Bool = true {
        didSet { updateFuzzyConfig() }
    }
    @Published var cursorStatusHint: String = "空白鍵左右滑動可移動游標"
    @Published var systemKeyboardText: String = ""

    let learningStore: UserLearningStore
    let controller: InputSessionController
    private(set) var driver: KeyboardSessionDriver?

    init() {
        let store = (try? LexiconStore.sharedDefault()) ?? LexiconStore(entries: [])
        let url = UserLearningStore.defaultSandboxURL()
        let learning = UserLearningStore(storageURL: url)
        self.learningStore = learning
        self.controller = InputSessionController(lexicon: store, learningStore: learning)
    }

    /// 由內嵌鍵盤 View 建立後呼叫
    func attach(keyboardView: KeyboardContainerView) {
        let driver = KeyboardSessionDriver(controller: controller, view: keyboardView, host: self)
        self.driver = driver
        if !runLaunchDemoIfRequested() {
            // 預設展示打「ㄓㄕㄧㄌ」優先排出完整詞組「中山一路」
            runScenarioZhongshanRoad()
        }
    }

    private func updateFuzzyConfig() {
        controller.fuzzyConfig = FuzzyZhuyinConfig(
            enablePhoneticFuzzy: enablePhoneticFuzzy,
            enableToneErrorTolerance: enableToneErrorTolerance
        )
        driver?.sync()
    }

    // MARK: - KeyboardTextHost

    func performOwnEdit(_ body: () -> Void) {
        body()
    }

    func textBeforeCursorEnds(with text: String) -> Bool {
        outputText.hasSuffix(text)
    }

    func reliableTextBeforeCursor() -> String? {
        outputText
    }

    func insertText(_ text: String) {
        outputText.append(text)
    }

    func deleteBackward() {
        if !outputText.isEmpty {
            outputText.removeLast()
        }
    }

    func adjustTextPosition(byCharacterOffset offset: Int) {
        let dir = offset < 0 ? "◀ 左移 \(-offset) 字" : "右移 \(offset) 字 ▶"
        cursorStatusHint = "游標滑動：\(dir)"
    }

    func dismissKeyboard() {
        cursorStatusHint = "收起鍵盤（工作台中僅示意）"
    }

    func playKeyHaptic() {}

    // MARK: - 情境

    private func startScenario() {
        driver?.setExpanded(false)
        driver?.resetComposition()
        outputText = ""
        if controller.currentPage != .zhuyin {
            driver?.handleKeyAction(.switchKeyboard(.zhuyin))
        }
    }

    private func type(_ actions: [KeyAction]) {
        for action in actions {
            driver?.handleKeyAction(action)
        }
    }

    private func type(zhuyin symbols: [String]) {
        type(symbols.map { KeyAction.decode($0) })
    }

    func runScenarioZhongshanRoad() {
        startScenario()
        type(zhuyin: ["ㄓ", "ㄕ", "ㄧ", "ㄌ"])
    }

    func runScenarioTaipei() {
        startScenario()
        type(zhuyin: ["ㄊ", "ㄅ", "ㄕ"])
    }

    func runScenarioFuzzyPhonetic() {
        startScenario()
        // 示範將「支持 (ㄓˉㄔˊ)」誤打為平舌音「ㄗˉㄘˊ」，查詢期模糊展開仍自動救回「支持」排第 1
        type(zhuyin: ["ㄗ", "ˉ", "ㄘ", "ˊ"])
    }

    func runScenarioAssociatedPhrases() {
        startScenario()
        type(zhuyin: ["ㄐ", "ㄧ", "ㄣ", "ㄊ", "ㄧ", "ㄢ"])
        if let jintian = controller.candidates.first(where: { $0.surface == "今天" }) {
            driver?.selectCandidate(jintian)
        }
    }

    /// 注音混入英文字母：ㄓㄨㄥㄨ 後以下滑輸入 google
    func runScenarioMixedLatin() {
        startScenario()
        type(zhuyin: ["ㄓ", "ㄨ", "ㄥ", "ㄨ"])
        type("google".map { KeyAction.commit(String($0)) })
    }

    func clearWorkbenchText() {
        startScenario()
    }

    #if DEBUG
    // MARK: - 首鍵延遲量測（`-demo bench`）

    private func runKeyTimingBench() {
        guard let driver else { return }
        let words = ["ㄓㄜˋ", "ㄍㄜ˙", "ㄨㄛˇ", "ㄐㄧㄣㄊㄧㄢ", "ㄕㄡㄉㄠˋ", "ㄒㄧㄢˋㄗㄞˋ", "ㄧˊㄒㄧㄚˋ", "ㄍㄨㄥㄗㄨㄛˋ",
                     "ㄎㄜˇㄧˇ", "ㄇㄟˊㄧㄡˇ", "ㄊㄚ", "ㄏㄠˇ", "ㄉㄜ˙", "ㄕˋ", "ㄗㄞˋ", "ㄧ", "ㄅㄨˋ", "ㄖㄣˊ",
                     "ㄊㄅㄕ", "ㄐㄑ", "ㄓㄉ", "ㄨㄛˇㄇㄣ˙", "ㄕㄥㄏㄨㄛˊ", "ㄉㄧㄢˋㄋㄠˇ"]
        // 按鍵為 nil 代表「選第一個候選」：同實機打完一個詞就選字，候選列切到聯想詞（或空白），下一鍵才是真正的組字首鍵
        var actions: [(KeyAction?, Bool)] = []  // (按鍵, 是否為組字首鍵)
        for _ in 0..<5 {
            for word in words {
                for (i, ch) in word.enumerated() { actions.append((.decode(String(ch)), i == 0)) }
                actions.append((nil, false))
            }
        }
        var first: [KeyboardSessionDriver.KeyTiming] = []
        var rest: [KeyboardSessionDriver.KeyTiming] = []
        func step(_ index: Int) {
            guard index < actions.count else {
                Self.printBench("首鍵", first)
                Self.printBench("其他鍵", rest)
                return
            }
            let (action, isFirst) = actions[index]
            guard let action else {
                if let top = controller.candidates.first { driver.selectCandidate(top) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { step(index + 1) }
                return
            }
            driver.handleKeyAction(action)
            if case .decode = action {
                if isFirst { first.append(driver.lastKeyTiming) } else { rest.append(driver.lastKeyTiming) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { step(index + 1) }
        }
        step(0)
    }

    private static func printBench(_ label: String, _ items: [KeyboardSessionDriver.KeyTiming]) {
        func stat(_ values: [CFTimeInterval]) -> String {
            let sorted = values.sorted()
            guard !sorted.isEmpty else { return "-" }
            let p = { (q: Double) in sorted[min(sorted.count - 1, Int(q * Double(sorted.count)))] * 1000 }
            return String(format: "%.2f/%.2f", p(0.5), p(0.95))
        }
        print("[BENCH] \(label) n=\(items.count) p50/p95 ms：總 \(stat(items.map(\.total)))｜解碼 \(stat(items.map(\.decode)))｜送字 \(stat(items.map(\.apply)))｜欄位 \(stat(items.map(\.field)))｜候選 \(stat(items.map(\.candidates)))｜候選列 \(stat(items.map(\.bar)))｜其他 \(stat(items.map(\.other)))")
    }
    #endif

    // MARK: - 實機逐鍵延遲重打（`-demo replaybench`，release 也可用）

    /// 讀取 Documents/touch_replay.tsv（`tools/typing_log_to_touch_replay.py` 的輸出），以全新的控制器（不學習）逐鍵重打，
    /// 依第幾鍵分組印出「按鍵處理」與「候選計算」p50/p95，與 Mac 的 `LatencyProfileTests` 及鍵盤擴充的打字紀錄比較。
    /// `-benchLimit N`：最多重打幾次組字（預設 2000）
    /// 不碰介面，在背景執行緒執行（`nonisolated`，避免 Swift 6 主執行緒隔離檢查）
    nonisolated static func runReplayBench() {
        let arguments = ProcessInfo.processInfo.arguments
        let limit = arguments.firstIndex(of: "-benchLimit").flatMap { arguments.indices.contains($0 + 1) ? Int(arguments[$0 + 1]) : nil } ?? 2000
        // -benchGap：每鍵之間停幾毫秒，模擬真人打字節奏（CPU 閒置降頻）
        let gap = arguments.firstIndex(of: "-benchGap").flatMap { arguments.indices.contains($0 + 1) ? Double(arguments[$0 + 1]) : nil } ?? 0
        // -benchSpin：間隔改用空轉等待（CPU 不閒置），對照是否為降頻造成
        let spin = arguments.contains("-benchSpin")
        // -benchContext：每次組字前以先前送出文字（最後 40 字）當前文，語言模型選字才會運作（同 Mac 的 LATENCY_CONTEXT）
        let useContext = arguments.contains("-benchContext")
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
              let text = try? String(contentsOf: docs.appendingPathComponent("touch_replay.tsv"), encoding: .utf8),
              let lexicon = try? LexiconStore.sharedDefault() else {
            print("[REPLAY] 找不到 Documents/touch_replay.tsv 或詞庫")
            return
        }
        let cases: [(keys: [(String, TouchPoint?)], expected: String)] = text.split(separator: "\n").dropFirst().compactMap { line in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 4 else { return nil }
            let keys = fields[1].split(separator: " ").map(String.init)
            let touches: [TouchPoint?] = fields[2].split(separator: " ").map { item in
                let parts = item.split(separator: ",").compactMap { Double($0) }
                return parts.count == 2 ? TouchPoint(dx: parts[0], dy: parts[1]) : nil
            }
            return (keys.enumerated().map { ($1, $0 < touches.count ? touches[$0] : nil) }, String(fields[3]))
        }.prefix(limit).map { $0 }
        let controller = InputSessionController(lexicon: lexicon, learningStore: UserLearningStore())
        let clock = ContinuousClock()
        func ms(_ d: Duration) -> Double { Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15 }
        var handle: [Int: [Double]] = [:], cands: [Int: [Double]] = [:]
        let started = clock.now
        var history = ""
        for (keys, expected) in cases {
            controller.resetComposing()
            controller.clearAssociatedCandidates()
            if useContext { controller.replaceCommittedHistory(with: history) }
            for (index, item) in keys.enumerated() {
                if gap > 0 {
                    if spin {
                        let until = clock.now + .milliseconds(Int(gap))
                        while clock.now < until {}
                    } else {
                        Thread.sleep(forTimeInterval: gap / 1000)
                    }
                }
                let t0 = clock.now
                if item.0 == "ˉ" { controller.handle(.spaceOrFirstTone) } else { controller.handle(.decode(item.0), touch: item.1) }
                let t1 = clock.now
                _ = controller.candidates
                let t2 = clock.now
                let bucket = min(index / 5 * 5, 30)
                handle[bucket, default: []].append(ms(t1 - t0))
                cands[bucket, default: []].append(ms(t2 - t1))
            }
            history = String((history + expected).suffix(40))
        }
        func p(_ xs: [Double], _ q: Double) -> Double {
            let s = xs.sorted()
            return s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count) * q))]
        }
        let all = handle.values.flatMap { $0 }, allC = cands.values.flatMap { $0 }
        print(String(format: "[REPLAY] 間隔 %.0fms%@%@；%d 次組字、%d 鍵、耗時 %.1f 秒；熱狀態 %d；按鍵處理 %.2f/%.2f；候選計算 %.2f/%.2f",
                     gap, spin ? "（空轉）" : "", useContext ? "、有前文" : "", cases.count, all.count, ms(clock.now - started) / 1000, ProcessInfo.processInfo.thermalState.rawValue,
                     p(all, 0.5), p(all, 0.95), p(allC, 0.5), p(allC, 0.95)))
        for bucket in handle.keys.sorted() {
            let h = handle[bucket]!, c = cands[bucket]!
            print(String(format: "[REPLAY] 第 %2d 鍵起：按鍵處理 %.2f/%.2f；候選計算 %.2f/%.2f（%d 鍵）",
                         bucket + 1, p(h, 0.5), p(h, 0.95), p(c, 0.5), p(c, 0.95), h.count))
        }
    }

    // MARK: - 截圖用啟動參數（`-demo <狀態>`）

    /// 依啟動參數直接進入指定畫面狀態，方便以 `xcrun simctl` 截圖驗收
    private func runLaunchDemoIfRequested() -> Bool {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "-demo"), arguments.indices.contains(flag + 1) else { return false }
        let demo = arguments[flag + 1]
        guard let driver else { return false }
        switch demo {
        case "idle":
            startScenario()
        case "english":
            startScenario()
            driver.handleKeyAction(.switchKeyboard(.qwerty))
        case "composing":
            runScenarioMixedLatin()
        case "expanded":
            runScenarioMixedLatin()
            driver.setExpanded(true)
        case "expanded-alternatives":
            startScenario()
            type(zhuyin: ["ㄓ", "ㄨ", "ㄥ"])
            driver.setExpanded(true)
        case "associated":
            runScenarioAssociatedPhrases()
        case "symbols":
            startScenario()
            driver.openSymbolPanel(tab: .symbols)
        case "numeric":
            startScenario()
            driver.openSymbolPanel(tab: .numeric)
        case "history":
            startScenario()
            driver.openSymbolPanel(tab: .symbols)
            for symbol in ["「", "」", "★", "→", "😀", "👍", "壹", "℃", "🫩"] {
                driver.view.symbolHistory.record(symbol)
            }
            driver.openSymbolPanel(tab: .history)
        case "emoji":
            startScenario()
            driver.openSymbolPanel(tab: .emoji)
        case "replaybench":
            // 逐鍵延遲：重打 App 文件夾的 touch_replay.tsv（以 devicectl 複製進去，不打包），與 Mac 的 LatencyProfileTests 同口徑
            // 在 userInteractive 執行緒跑，避免長時間佔住主執行緒被看門狗結束
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                let thread = Thread { Self.runReplayBench() }
                thread.qualityOfService = .userInteractive
                thread.start()
            }
        #if DEBUG
        case "emoji-variant":
            startScenario()
            driver.openSymbolPanel(tab: .emoji)
            driver.view.symbolPanelIfLoaded?.debugSelectCategory(1)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                driver.view.symbolPanelIfLoaded?.debugPresentFirstVariantPopup()
            }
        case "longpress":
            startScenario()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                driver.view.canvas.debugPresentPress(keyID: "r5_comma", direction: .longPressMenu(row: 0, column: 0))
            }
        case "press":
            startScenario()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                driver.view.canvas.debugPresentPress(keyID: "r3_c5_ㄕ", direction: .slideDown)
            }
        case "settings":
            startScenario()
            driver.view.topBar.onToggleSettings?()
        case "settings-bottom":
            startScenario()
            driver.view.topBar.onToggleSettings?()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                driver.view.settingsPanel.debugScrollToBottom()
            }
        case "candidate-menu":
            // 長按候選選單：打「ㄓㄨㄥ」後長按第 2 個候選
            startScenario()
            type(zhuyin: ["ㄓ", "ㄨ", "ㄥ"])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                driver.debugPresentCandidateMenu(index: 1)
            }
        case "partial":
            // 部分確定：打「ㄊㄅㄕㄕㄓ」後只選前段「台北市」，剩餘注音留在組字中
            startScenario()
            type(zhuyin: ["ㄊ", "ㄅ", "ㄕ", "ㄕ", "ㄓ"])
            if let city = controller.candidates.first(where: { $0.surface == "台北市" }) {
                driver.selectCandidate(city)
            }
        case "bench":
            // 首鍵延遲量測：依序打一批詞（每鍵間隔 80ms 讓畫面重繪），印出首鍵與其他鍵的分段耗時
            startScenario()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.runKeyTimingBench() }
        case "readme":
            // README 截圖：先記住一次「懂字打字」（模擬分段選過），再只打聲母 ㄉㄗㄉㄗ，示範學過的詞只打聲母也排第一
            startScenario()
            controller.engine.learningStore.recordSelection(reading: "ㄉㄨㄥˇ-ㄗˋ-ㄉㄚˇ-ㄗˋ", surface: "懂字打字", weight: 2)
            type(zhuyin: ["ㄉ", "ㄗ", "ㄉ", "ㄗ"])
        case "press-top":
            startScenario()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                driver.view.canvas.debugPresentPress(keyID: "r1_c5_ㄓ", direction: .tap)
            }
        #endif
        default:
            return false
        }
        return true
    }
}

struct EmbeddedKeyboardRepresentable: UIViewRepresentable {
    let viewModel: WorkbenchViewModel

    func makeUIView(context: Context) -> KeyboardContainerView {
        let keyboardView = KeyboardContainerView()
        viewModel.attach(keyboardView: keyboardView)
        return keyboardView
    }

    func updateUIView(_ uiView: KeyboardContainerView, context: Context) {}
}

struct ContentView: View {
    @StateObject private var viewModel = WorkbenchViewModel()
    /// 截圖用：帶 `-focusSystemKeyboard` 啟動時聚焦系統鍵盤測試欄，叫出目前的系統鍵盤（量原生鍵盤尺寸用）
    @FocusState private var systemFieldFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        // 1. 狀態儀表板與組字輸入框
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Label("注音 4x10 實機互動工作台", systemImage: "keyboard.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.blue)
                                Spacer()
                                Text(viewModel.cursorStatusHint)
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.blue.opacity(0.14))
                                    .foregroundStyle(.blue)
                                    .clipShape(Capsule())
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("輸入框（閒置時頂部顯示 中／En 與收起鍵盤；選字後顯示聯想詞）：")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                HStack {
                                    if viewModel.outputText.isEmpty {
                                        Text("（閒置狀態）")
                                            .font(.system(size: 16))
                                            .foregroundStyle(.secondary)
                                    } else {
                                        Text(viewModel.outputText)
                                            .font(.system(size: 19, weight: .semibold))
                                            .foregroundColor(.primary)
                                    }
                                    Spacer()
                                    Button("清空") {
                                        viewModel.clearWorkbenchText()
                                    }
                                    .font(.caption)
                                    .buttonStyle(.bordered)
                                }
                            }
                            .padding(10)
                            .background(Color(uiColor: .tertiarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .padding(12)
                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 14))

                        // 2. 模糊拼字（Query-Time Fuzz）三層即時開關
                        HStack(spacing: 8) {
                            Text("模糊拼字：")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Toggle("近似音 (ㄓ⇄ㄗ/ㄣ⇄ㄥ)", isOn: $viewModel.enablePhoneticFuzzy)
                                .toggleStyle(.button)
                                .font(.caption2)
                            Toggle("聲調容錯", isOn: $viewModel.enableToneErrorTolerance)
                                .toggleStyle(.button)
                                .font(.caption2)
                        }

                        // 3. 快速驗證情境按鈕
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                Button("情境 1：打「ㄓㄕㄧㄌ」優先排「中山一路」") {
                                    viewModel.runScenarioZhongshanRoad()
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.blue)
                                .font(.caption)

                                Button("情境 2：打「ㄊㄅㄕ」排第1「台北市」") {
                                    viewModel.runScenarioTaipei()
                                }
                                .buttonStyle(.bordered)
                                .font(.caption)

                                Button("情境 3：選「今天」無縫顯示聯想詞") {
                                    viewModel.runScenarioAssociatedPhrases()
                                }
                                .buttonStyle(.bordered)
                                .font(.caption)

                                Button("情境 4：模糊拼字（打「ㄗˉㄘˊ」救回「支持」）") {
                                    viewModel.runScenarioFuzzyPhonetic()
                                }
                                .buttonStyle(.bordered)
                                .font(.caption)

                                Button("情境 5：注音混入英文（ㄓㄨㄥㄨ + google）") {
                                    viewModel.runScenarioMixedLatin()
                                }
                                .buttonStyle(.bordered)
                                .font(.caption)
                            }
                        }

                        // 4. 系統鍵盤輸入沙盒
                        HStack(spacing: 10) {
                            TextField("點此喚出系統鍵盤測試...", text: $viewModel.systemKeyboardText)
                                .textFieldStyle(.roundedBorder)
                                .font(.subheadline)
                                .focused($systemFieldFocused)
                                .onAppear {
                                    if ProcessInfo.processInfo.arguments.contains("-focusSystemKeyboard") {
                                        systemFieldFocused = true
                                    }
                                }

                            Text("學習資料只存在鍵盤本身，不與此 App 共用。")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }
                .background(Color(uiColor: .systemGroupedBackground))

                Divider()

                // 底部直接嵌入 1:1 比例之鍵盤（與系統鍵盤同高）
                EmbeddedKeyboardRepresentable(viewModel: viewModel)
                    .frame(height: KeyboardMetrics.portraitTotalHeight)
            }
            .navigationTitle("懂字打字")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
