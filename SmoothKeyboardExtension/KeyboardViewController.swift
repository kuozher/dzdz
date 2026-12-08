#if canImport(UIKit)
import UIKit
import SmoothInputCore

public final class KeyboardViewController: UIInputViewController {
    /// 鍵盤畫面與選字引擎延到第一次 viewWillAppear 才建立（見 `buildKeyboardIfNeeded`）
    private lazy var keyboardView = KeyboardContainerView()
    private var isKeyboardBuilt = false
    private var heightConstraint: NSLayoutConstraint?
    private var driver: KeyboardSessionDriver?
    private lazy var textHost = ProxyTextHost(controller: self)

    /// 單一觸覺回饋產生器，重複使用並預先 prepare
    private let hapticGenerator = UIImpactFeedbackGenerator(style: .light)

    /// 鍵盤自己呼叫 insertText / deleteBackward / adjustTextPosition 時 > 0，用來略過自身引發的 textDidChange
    fileprivate var ownEditDepth = 0
    /// 鍵盤最後一次自行修改後的游標前後文快照，用來辨識外部（點選別處、換欄位）造成的變動
    fileprivate var lastContextSnapshot: (before: String?, after: String?) = (nil, nil)
    /// 鍵盤最後一次自行修改的時間。Safari 等 WebKit 欄位會在修改後才非同步回報內容變動，
    /// 若當成外部變動會誤放棄組字（例如選「台北市」後，剩餘注音的預覽被當成一般文字送出）
    fileprivate var lastOwnEditTime: CFTimeInterval = 0
    /// 自行修改後多久內、且游標後方文字未變的變動，視為自身修改的延遲回報
    fileprivate static let ownEditEchoWindow: CFTimeInterval = 0.5
    /// 上一次套用預設頁面時的欄位特徵，避免覆蓋使用者手動切換的頁面
    private var lastFieldSignature: String?
    private var lastFieldInfoSignature: String?
    /// 欄位預設頁面套用中（避免在 sync 前置回呼裡遞迴切換頁面）
    private var isApplyingFieldDefaults = false

    private lazy var sessionController: InputSessionController = {
        let store = (try? LexiconStore.sharedDefault()) ?? LexiconStore(entries: [])
        UserLearningStore.removeLegacyFiles()
        let learningURL = UserLearningStore.defaultSandboxURL()
        let learning = UserLearningStore(storageURL: learningURL)
        let controller = InputSessionController(lexicon: store, learningStore: learning)
        controller.isNeuralRerankEnabled = KeyboardSettings.isNeuralRerankEnabled
        controller.prefetchesLanguageModelContext = true
        // 觸控各機適應：每支手機各自記住按鍵習慣，只存在鍵盤沙盒、不上傳
        let touchURL = TouchKeyModel.defaultSandboxURL()
        controller.touchModelStorageURL = touchURL
        if KeyboardSettings.isTouchAdaptationEnabled {
            controller.touchModel = TouchKeyModel.load(from: touchURL)
        }
        return controller
    }()

    public override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge {
        [.left, .right, .bottom]
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        // 總高度固定（頂部列 48pt 已含在內），切換頂部列狀態不會改變鍵盤高度
        let hConstraint = view.heightAnchor.constraint(equalToConstant: KeyboardMetrics.portraitTotalHeight)
        hConstraint.priority = UILayoutPriority(999)
        hConstraint.isActive = true
        heightConstraint = hConstraint
    }

    /// 系統有時建立了 VC、跑完 viewDidLoad，卻沒有顯示（連 viewWillAppear 都沒收到），之後也不釋放，
    /// 同一行程內一路累積（模擬器反覆叫出鍵盤約每 2 次留下 1 個）。這種 VC 若已建好鍵盤畫面與選字引擎，
    /// 每個都帶著整套畫面、引擎快取與英文詞表；所以延到真的要顯示時才建立，沒顯示的只剩空殼。
    /// 模擬器實測（每次叫出打 10 句、25 次）：malloc 在用量約 47→24 MiB；延後後這類 VC 多半也會被釋放（原因未查明）
    private func buildKeyboardIfNeeded() {
        guard !isKeyboardBuilt else { return }
        isKeyboardBuilt = true
        logMemoryFootprint("載入前")
        setupKeyboardHierarchy()
        driver?.sync()
        loadSystemLexicon()
        logMemoryFootprint("建立鍵盤畫面與詞庫後")
    }

    /// 系統每次叫出鍵盤都會建立新的 VC；舊 VC 釋放後，系統仍留著它的根畫面（UIInputView，已不在視窗裡），
    /// 掛在底下的整套鍵盤畫面會跟著留下（模擬器每次約 1.8 MiB、實機更多，同一行程內一路累積）。
    /// 釋放時先拆下鍵盤畫面，系統留著的只剩空的根畫面
    isolated deinit {
        if isKeyboardBuilt { keyboardView.removeFromSuperview() }
    }

    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        logMemoryFootprint("鍵盤顯示後")
    }

    public override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        logMemoryFootprint("收到系統記憶體警告")
        driver?.handleMemoryWarning()
        logMemoryFootprint("清除快取後")
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        buildKeyboardIfNeeded()
        updateKeyboardHeight()
        if KeyboardSettings.isKeyHapticEnabled {
            hapticGenerator.prepare()
        }
        driver?.resetComposition()
        driver?.closeSettings()
        lastFieldSignature = nil
        lastFieldInfoSignature = nil
        applyFieldDefaults()
        // 選字參考前文：以欄位中游標前的文字為準（鍵盤重新出現時可能已換欄位或游標）
        sessionController.replaceCommittedHistory(with: textDocumentProxy.documentContextBeforeInput)
        // 英文頁：以目前前文判斷正在打的字與句首大寫
        driver?.englishContextDidChange(isExternal: true)
        driver?.sync()
    }

    public override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        logMemoryFootprint("收起前")
        // 游標處組字時注音已是輸入框中的一般文字，收起時原樣留下即視為送出，這裡只重設鍵盤內部
        driver?.resetComposition()
        driver?.sync()
        // 鍵盤收起時將合併中的學習資料與最近使用符號寫入檔案，避免程序被系統結束而遺失
        driver?.flushPendingWrites()
    }

    public override func textWillChange(_ textInput: UITextInput?) {
        super.textWillChange(textInput)
    }

    public override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        handleExternalContextChange()
    }

    public override func selectionDidChange(_ textInput: UITextInput?) {
        super.selectionDidChange(textInput)
        handleExternalContextChange()
    }

    /// 鍵盤自行造成的變動不需重新解碼；只處理外部變動（點選別處、換欄位、系統清除文字）
    private func handleExternalContextChange() {
        guard ownEditDepth == 0, let driver else { return }
        var needsSync = false

        let current = (before: textDocumentProxy.documentContextBeforeInput,
                       after: textDocumentProxy.documentContextAfterInput)
        let change = HostTextSync.classifyContextChange(
            previousBefore: lastContextSnapshot.before, previousAfter: lastContextSnapshot.after,
            currentBefore: current.before, currentAfter: current.after,
            isWithinEchoWindow: CACurrentMediaTime() - lastOwnEditTime < Self.ownEditEchoWindow,
            hostComposingText: driver.hostComposingText,
            hostCaretTail: driver.hostCaretTail,
            caretMovedInsideComposition: driver.hostCaretMovedInsideComposition
        )
        if change != .unchanged {
            lastContextSnapshot = current
        }
        if change == .external,
           sessionController.isComposing || !sessionController.associatedCandidates.isEmpty {
            driver.resetComposition()
            needsSync = true
        }
        // 選字參考前文：外部變動（點選別處、換欄位）後改以宿主回報的游標前文字為準
        if change == .external {
            sessionController.replaceCommittedHistory(with: current.before)
        }
        // 英文頁：外部變動或退格退到前一個字時，以宿主回報的前文重抓正在打的字
        if change != .unchanged {
            driver.englishContextDidChange(isExternal: change == .external)
        }
        if applyFieldDefaults() { needsSync = true }
        if needsSync { driver.sync() }
    }

    /// 依 keyboardType 決定預設頁面，並更新送出鍵標籤；回傳畫面是否需要重繪
    @discardableResult
    private func applyFieldDefaults() -> Bool {
        guard !isApplyingFieldDefaults else { return false }
        isApplyingFieldDefaults = true
        defer { isApplyingFieldDefaults = false }

        let proxy = textDocumentProxy
        let keyboardType = proxy.keyboardType ?? .default
        let returnType = proxy.returnKeyType ?? .default
        let signature = "\(keyboardType.rawValue)-\(returnType.rawValue)"
        var changed = false

        if signature != lastFieldSignature {
            lastFieldSignature = signature
            switch keyboardType {
            // 網址列、搜尋欄、Twitter 類欄位常打中文關鍵字，維持目前頁面；只有電子郵件與 App 明確要求純英數時切英文
            case .emailAddress, .asciiCapable:
                if sessionController.currentPage != .qwerty {
                    driver?.handleKeyAction(.switchKeyboard(.qwerty))
                    changed = true
                }
            case .numberPad, .decimalPad, .phonePad, .numbersAndPunctuation, .asciiCapableNumberPad:
                // 數字欄位直接開啟符號面板的 123 分頁
                driver?.openSymbolPanel(tab: .numeric)
                changed = true
            default:
                break
            }
        }

        // 打字紀錄附上欄位設定類別（不含內容），只在設定改變時重建
        let autocorrection = proxy.autocorrectionType ?? .default
        let fieldInfoSignature = "\(signature)-\(autocorrection.rawValue)"
        if fieldInfoSignature != lastFieldInfoSignature {
            lastFieldInfoSignature = fieldInfoSignature
            driver?.typingLog.fieldInfo = [
                "kb": Self.logName(for: keyboardType),
                "ret": Self.logName(for: returnType),
                "ac": Self.logName(for: autocorrection)
            ]
        }

        // 打字紀錄不記錄網址、Email、帳號密碼與付款類欄位（密碼欄位 iOS 本來就改用系統鍵盤）
        driver?.isTypingLogSuppressed = keyboardType == .URL || keyboardType == .emailAddress
            || proxy.textContentType.map(Self.typingLogExcludedContentTypes.contains) == true

        // 英文建議與學習：網址、Email、帳號密碼類欄位，以及 App 關閉自動修正的欄位都不給（同原生）
        driver?.isEnglishSuggestionSuppressed = keyboardType == .URL || keyboardType == .emailAddress
            || autocorrection == .no
            || proxy.textContentType.map(Self.typingLogExcludedContentTypes.contains) == true
        driver?.fieldAllowsAutoCapitalization = (proxy.autocapitalizationType ?? .sentences) != UITextAutocapitalizationType.none

        // 送出鍵畫面上一律顯示換行圖示，欄位類型只用於無障礙名稱
        keyboardView.returnKeyAccessibilityLabel = Self.returnKeyLabel(for: returnType)
        // 前往、搜尋、傳送等明確動作的欄位：iOS 風格送出鍵改為藍底箭頭（同原生）
        keyboardView.isReturnKeyProminent = returnType != .default
        let hasText = !(proxy.documentContextBeforeInput ?? "").isEmpty
            || !(proxy.documentContextAfterInput ?? "").isEmpty
            || sessionController.isComposing
        let enabled = !(proxy.enablesReturnKeyAutomatically ?? false) || hasText
        if keyboardView.canvas.isReturnKeyEnabled != enabled {
            keyboardView.canvas.isReturnKeyEnabled = enabled
            changed = true
        }
        return changed
    }

    private static let typingLogExcludedContentTypes: Set<UITextContentType> = [
        .URL, .emailAddress, .username, .password, .newPassword, .oneTimeCode,
        .creditCardNumber, .creditCardSecurityCode
    ]

    /// 打字紀錄用的欄位類別名稱（英文代號，方便離線分析）
    private static func logName(for type: UIKeyboardType) -> String {
        switch type {
        case .default: return "default"
        case .asciiCapable: return "ascii"
        case .numbersAndPunctuation: return "numPunct"
        case .URL: return "url"
        case .numberPad: return "numberPad"
        case .phonePad: return "phonePad"
        case .namePhonePad: return "namePhone"
        case .emailAddress: return "email"
        case .decimalPad: return "decimal"
        case .twitter: return "twitter"
        case .webSearch: return "webSearch"
        case .asciiCapableNumberPad: return "asciiNumber"
        @unknown default: return "other\(type.rawValue)"
        }
    }

    private static func logName(for type: UIReturnKeyType) -> String {
        switch type {
        case .default: return "default"
        case .go: return "go"
        case .google: return "google"
        case .join: return "join"
        case .next: return "next"
        case .route: return "route"
        case .search: return "search"
        case .send: return "send"
        case .yahoo: return "yahoo"
        case .done: return "done"
        case .emergencyCall: return "emergency"
        case .continue: return "continue"
        @unknown default: return "other\(type.rawValue)"
        }
    }

    private static func logName(for type: UITextAutocorrectionType) -> String {
        switch type {
        case .default: return "default"
        case .no: return "no"
        case .yes: return "yes"
        @unknown default: return "other\(type.rawValue)"
        }
    }

    /// 送出鍵的無障礙名稱（VoiceOver 朗讀用）
    private static func returnKeyLabel(for type: UIReturnKeyType) -> String {
        switch type {
        case .go: return "前往"
        case .google, .search, .yahoo: return "搜尋"
        case .join: return "加入"
        case .next: return "下個"
        case .route: return "路線"
        case .send: return "傳送"
        case .done: return "完成"
        case .emergencyCall: return "撥打"
        case .continue: return "繼續"
        default: return "換行"
        }
    }

    private func setupKeyboardHierarchy() {
        keyboardView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(keyboardView)

        NSLayoutConstraint.activate([
            keyboardView.topAnchor.constraint(equalTo: view.topAnchor),
            keyboardView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            keyboardView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            keyboardView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        let driver = KeyboardSessionDriver(controller: sessionController, view: keyboardView, host: textHost)
        driver.onWillSync = { [weak self] in
            self?.applyFieldDefaults()
        }
        driver.hasFullAccess = { [weak self] in self?.hasFullAccess ?? false }
        self.driver = driver
    }

    /// 系統詞庫（UILexicon）：聯絡人姓名與使用者在「設定 > 鍵盤 > 文字替代」的縮寫，不需完整取用
    private func loadSystemLexicon() {
        // 系統在背景執行緒回呼（XPC 回覆）：閉包標成 @Sendable（不繼承主執行緒隔離），否則 Swift 6 的執行時隔離檢查
        // 會讓鍵盤一啟動就中止。`UILexicon` 標為主執行緒專用，交回主執行緒後才讀取
        requestSupplementaryLexicon { @Sendable [weak self] lexicon in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    var words: [String] = []
                    var shortcuts: [(String, String)] = []
                    for entry in lexicon.entries {
                        if entry.userInput == entry.documentText {
                            words.append(entry.documentText)
                        } else {
                            shortcuts.append((entry.userInput, entry.documentText))
                        }
                    }
                    self?.driver?.setSystemLexicon(words: words, shortcuts: shortcuts)
                }
            }
        }
    }

    private func updateKeyboardHeight() {
        let isLandscape = view.bounds.width > view.bounds.height && view.bounds.width > 500
        heightConstraint?.constant = isLandscape ? KeyboardMetrics.landscapeTotalHeight : KeyboardMetrics.portraitTotalHeight
    }

    fileprivate func playHaptic() {
        // 觸覺回饋需在 ⚙︎ 開啟「按鍵震動」且「允許完整取用」；否則略過
        guard KeyboardSettings.isKeyHapticEnabled, hasFullAccess else { return }
        hapticGenerator.impactOccurred()
        hapticGenerator.prepare()
    }
}

/// 以 `textDocumentProxy` 實作的宿主文字操作；所有變動都標記為鍵盤自身造成
@MainActor
private final class ProxyTextHost: KeyboardTextHost {
    private unowned let controller: KeyboardViewController

    init(controller: KeyboardViewController) {
        self.controller = controller
    }

    private var proxy: UITextDocumentProxy { controller.textDocumentProxy }

    func performOwnEdit(_ body: () -> Void) {
        controller.ownEditDepth += 1
        body()
        controller.ownEditDepth -= 1
        controller.lastContextSnapshot = (proxy.documentContextBeforeInput, proxy.documentContextAfterInput)
        controller.lastOwnEditTime = CACurrentMediaTime()
    }

    func textBeforeCursorEnds(with text: String) -> Bool {
        // 剛修改完時宿主（Safari 等）可能尚未回報新內容，此時讀到的是舊前文，相信鍵盤自己的紀錄
        if CACurrentMediaTime() - controller.lastOwnEditTime < KeyboardViewController.ownEditEchoWindow { return true }
        guard let before = proxy.documentContextBeforeInput else { return true }
        return before.hasSuffix(text)
    }

    func reliableTextBeforeCursor() -> String? {
        // 剛修改完時宿主可能尚未回報新內容，讀到的是舊前文
        guard CACurrentMediaTime() - controller.lastOwnEditTime >= KeyboardViewController.ownEditEchoWindow else { return nil }
        // 空白欄位回報 nil，視為沒有前文（句首）
        return proxy.documentContextBeforeInput ?? ""
    }

    func insertText(_ text: String) {
        proxy.insertText(text)
    }

    func deleteBackward() {
        proxy.deleteBackward()
    }

    func adjustTextPosition(byCharacterOffset offset: Int) {
        proxy.adjustTextPosition(byCharacterOffset: offset)
    }

    func dismissKeyboard() {
        controller.dismissKeyboard()
    }

    func playKeyHaptic() {
        controller.playHaptic()
    }
}
#endif
