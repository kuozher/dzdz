#if canImport(UIKit)
import UIKit
import SmoothInputCore

/// 鍵盤對宿主文字的操作介面：系統鍵盤以 `textDocumentProxy` 實作，工作台以字串模擬
@MainActor
public protocol KeyboardTextHost: AnyObject {
    /// 包住鍵盤自己造成的文字變動（系統鍵盤用來略過自身引發的 textDidChange）
    func performOwnEdit(_ body: () -> Void)
    /// 游標前是否確實是鍵盤先前放入的這段文字；無法讀取前文或宿主尚未回報時視為是
    func textBeforeCursorEnds(with text: String) -> Bool
    /// 游標前的文字；宿主可能尚未回報剛送出的內容（Safari 等）或讀不到時回傳 nil
    func reliableTextBeforeCursor() -> String?
    func insertText(_ text: String)
    func deleteBackward()
    func adjustTextPosition(byCharacterOffset offset: Int)
    func dismissKeyboard()
    func playKeyHaptic()
}

/// 鍵盤互動流程：把畫面事件轉給 `InputSessionController`，再把結果同步回畫面與宿主文字
@MainActor
public final class KeyboardSessionDriver {
    public let controller: InputSessionController
    public let view: KeyboardContainerView
    public weak var host: KeyboardTextHost?
    /// 每次同步畫面前呼叫（系統鍵盤用來更新欄位預設頁與送出鍵）
    public var onWillSync: (() -> Void)?
    /// 鍵盤是否已「允許完整取用」（由 `KeyboardViewController.hasFullAccess` 提供；複製打字紀錄前檢查）
    public var hasFullAccess: () -> Bool = { true }

    /// 單次按鍵的耗時分段（秒），供打字紀錄與工作台量測找出卡頓來源
    public struct KeyTiming {
        public var decode: CFTimeInterval = 0
        /// 送字到宿主（含打字紀錄）
        public var apply: CFTimeInterval = 0
        /// 同步前的欄位檢查（onWillSync）
        public var field: CFTimeInterval = 0
        /// 取得候選與聯想詞
        public var candidates: CFTimeInterval = 0
        /// 候選列更新
        public var bar: CFTimeInterval = 0
        /// 其餘（鍵盤畫布屬性、展開面板、模式切換）
        public var other: CFTimeInterval = 0
        public var total: CFTimeInterval { decode + apply + field + candidates + bar + other }
        public var phases: [CFTimeInterval] { [apply, field, candidates, bar, other] }
    }
    public private(set) var lastKeyTiming = KeyTiming()
    private var syncTiming = KeyTiming()

    /// 符號面板「返回」要回到的頁面
    private var symbolReturnPage: KeyboardPage = .zhuyin
    /// 下次開啟符號面板時要顯示的分頁（nil 表示沿用上次）
    private var pendingSymbolTab: SymbolPanelView.Tab?
    /// 目前顯示在候選列的候選詞（點選時以索引對應）
    private var displayedCandidates: [Candidate] = []
    /// 長按選單目前針對的候選
    private var menuCandidate: Candidate?
    private var displayedAssociated: [String] = []
    private var isExpanded = false
    /// 剛回報、尚未送進引擎的注音鍵觸點
    private var pendingKeyTouch: TouchPoint?
    private var isSettingsOpen = false

    /// 組字是否顯示在宿主游標處（設定面板開關，預設開啟；關閉時改在候選列上方的讀音列顯示）。
    /// 比照 Gboard：未選字的注音直接以一般文字放進輸入框，選字時刪掉換成選定的字；
    /// 收起鍵盤、切換輸入法時注音已是正文，等於送出。不用 marked text：各 App 在鍵盤收起時會清掉標記文字
    public private(set) var isInlineCompositionEnabled: Bool
    /// 輸入框中鍵盤放進去、尚未選字的注音與游標位置（規則在 Core 的 `HostComposingState`）
    private var hostState = HostComposingState()
    /// 目前放在宿主游標前、尚未選字的注音；空字串表示輸入框中沒有組字內容
    public var hostComposingText: String { hostState.text }
    /// 宿主游標後面還有幾個 `hostComposingText` 的字元（組字中移動游標時 > 0）
    public var hostCaretTail: Int { hostState.caretTail }
    /// 本次組字曾把宿主游標移進注音中間；外部變動判斷時允許游標後文字跟著自身修改改變
    public var hostCaretMovedInsideComposition: Bool { hostState.caretMovedInsideComposition }

    // MARK: 英文拼字建議

    /// 英文詞表與建議引擎（第一次進英文頁才載入；mmap，不占常駐記憶體）
    private lazy var englishEngine: EnglishSuggestionEngine? = {
        guard let lexicon = EnglishLexicon.loadBundled() else { return nil }
        let engine = EnglishSuggestionEngine(lexicon: lexicon, learning: englishLearning)
        if let pending = pendingSystemLexicon {
            engine.setSystemLexicon(words: pending.words, shortcuts: pending.shortcuts)
            pendingSystemLexicon = nil
        }
        return engine
    }()
    private lazy var englishLearning = EnglishLearningStore(storageURL: EnglishLearningStore.defaultSandboxURL())
    private var englishTracker = EnglishInputTracker()
    private var pendingSystemLexicon: (words: [String], shortcuts: [(String, String)])?
    /// 目前顯示在候選列的英文建議
    private var displayedEnglish: [EnglishSuggestion] = []
    /// 上次查詢的字與結果（同一個字、學習沒變時沿用，sync 不重查）
    private var englishCache: (word: String, suggestions: [EnglishSuggestion])?
    /// 長按選單目前針對的英文建議
    private var menuEnglish: EnglishSuggestion?
    /// 目前欄位不給英文建議也不學習（網址、Email、帳號密碼、App 關閉自動修正的欄位），由系統鍵盤依欄位設定
    public var isEnglishSuggestionSuppressed = false
    /// 目前欄位允許句首自動大寫（欄位的 autocapitalizationType 不是 none），由系統鍵盤依欄位設定
    public var fieldAllowsAutoCapitalization = true
    /// 英文句首自動大寫（設定面板開關，預設關閉）
    private var isEnglishAutoCapitalizationEnabled = KeyboardSettings.isEnglishAutoCapitalizationEnabled
    /// 句首自動大寫的 Shift 狀態（使用者移到別處時要收回；規則在 Core 的 `AutomaticShift`）
    private var automaticShift = AutomaticShift()

    /// 實機打字紀錄（設定面板開關，預設關閉）
    public let typingLog: TypingLog
    /// 目前欄位不記錄（網址、Email、帳號密碼類欄位），由系統鍵盤依欄位類型設定
    public var isTypingLogSuppressed = false {
        didSet { if isTypingLogSuppressed != oldValue { updateTypingLogIndicators() } }
    }
    private var isTypingLogActive: Bool { typingLog.isEnabled && !isTypingLogSuppressed }

    public init(controller: InputSessionController, view: KeyboardContainerView, host: KeyboardTextHost?) {
        self.controller = controller
        self.view = view
        self.host = host
        self.isInlineCompositionEnabled = KeyboardSettings.isInlineCompositionEnabled
        self.typingLog = TypingLog(fileURL: KeyboardSettings.typingLogURL, isEnabled: KeyboardSettings.isTypingLogEnabled)
        #if DEBUG
        typingLog.buildTag = "debug"
        #else
        typingLog.buildTag = "release"
        #endif
        typingLog.isLanguageModelEnabled = controller.isNeuralRerankEnabled
        wireCallbacks()
        applyInlineCompositionSetting()
    }

    private func wireCallbacks() {
        view.canvas.onHapticTap = { [weak self] in
            self?.host?.playKeyHaptic()
        }
        view.canvas.onCursorMove = { [weak self] offset in
            guard let self else { return }
            // 組字中：游標在注音裡以按鍵為單位移動（頭尾停住、不送字）；沒有組字時移動輸入框游標
            if self.controller.moveCompositionCursor(by: offset) {
                self.apply(.none)
                self.sync()
                return
            }
            self.host?.performOwnEdit {
                self.host?.adjustTextPosition(byCharacterOffset: offset)
            }
        }
        view.canvas.onKeyAction = { [weak self] action in
            self?.handleKeyAction(action)
        }
        view.canvas.onKeyTouch = { [weak self] keyID, direction, dx, dy in
            guard let self, self.controller.currentPage == .zhuyin else { return }
            // 觸控各機適應：注音鍵點按的觸點隨緊接的按鍵動作送進引擎（畫布先回報觸點、再送出動作）
            self.pendingKeyTouch = direction == "t" ? TouchPoint(dx: dx, dy: dy) : nil
            guard self.isTypingLogActive else { return }
            self.typingLog.recordTap(keyID: keyID, direction: direction, dx: dx, dy: dy, at: CACurrentMediaTime())
        }

        view.topBar.onSelectCandidateIndex = { [weak self] index in
            self?.selectDisplayedCandidate(at: index)
        }
        view.topBar.onLongPressCandidate = { [weak self] index, source, rect, gesture in
            guard let self else { return }
            self.handleCandidateLongPress(index: index, source: source, rect: rect,
                                          cornerRadius: self.view.topBar.candidateHighlightCornerRadius, gesture: gesture)
        }
        view.expandedPanel.onLongPressCandidate = { [weak self] index, source, rect, gesture in
            self?.handleCandidateLongPress(index: index, source: source, rect: rect, cornerRadius: nil, gesture: gesture)
        }
        view.topBar.onSelectAssociatedPhrase = { [weak self] phrase in
            self?.selectAssociated(phrase)
        }
        view.topBar.onToggleExpand = { [weak self] in
            guard let self else { return }
            self.setExpanded(!self.isExpanded)
        }
        view.topBar.onSwitchPage = { [weak self] page in
            guard let self else { return }
            if self.isSettingsOpen {
                self.isSettingsOpen = false
                self.updateMode()
            }
            guard self.controller.currentPage != page else { return }
            self.handleKeyAction(.switchKeyboard(page))
        }
        view.topBar.onToggleSettings = { [weak self] in
            guard let self else { return }
            self.isSettingsOpen.toggle()
            self.updateMode()
        }
        view.themeStyle = KeyboardSettings.themeStyle
        view.settingsPanel.themeStyle = view.themeStyle
        view.settingsPanel.onThemeStyleChanged = { [weak self] style in
            KeyboardSettings.themeStyle = style
            self?.view.themeStyle = style
        }
        view.settingsPanel.isKeyHapticOn = KeyboardSettings.isKeyHapticEnabled
        view.settingsPanel.onKeyHapticChanged = { enabled in
            KeyboardSettings.isKeyHapticEnabled = enabled
        }
        view.settingsPanel.isTouchAdaptationOn = KeyboardSettings.isTouchAdaptationEnabled
        view.settingsPanel.onTouchAdaptationChanged = { [weak self] enabled in
            KeyboardSettings.isTouchAdaptationEnabled = enabled
            self?.applyTouchAdaptationSetting()
        }
        view.settingsPanel.isNeuralRerankOn = KeyboardSettings.isNeuralRerankEnabled
        view.settingsPanel.onNeuralRerankChanged = { [weak self] enabled in
            KeyboardSettings.isNeuralRerankEnabled = enabled
            self?.controller.isNeuralRerankEnabled = enabled
            self?.typingLog.isLanguageModelEnabled = enabled
        }
        view.settingsPanel.onResetTouchAdaptation = { [weak self] in
            guard let self else { return }
            // 關閉時記憶體中沒有模型，直接寫入空模型覆蓋存檔
            if self.controller.touchModel == nil, let url = self.controller.touchModelStorageURL {
                try? TouchKeyModel().encoded()?.write(to: url, options: .atomic)
            } else {
                self.controller.resetTouchModel()
            }
        }
        view.settingsPanel.isTypingLogOn = typingLog.isEnabled
        view.settingsPanel.onTypingLogChanged = { [weak self] enabled in
            guard let self else { return }
            KeyboardSettings.isTypingLogEnabled = enabled
            self.typingLog.isEnabled = enabled
            self.updateTypingLogIndicators()
        }
        view.settingsPanel.onCopyTypingLog = { [weak self] in
            guard let self else { return }
            // 需「允許完整取用」才能寫入剪貼簿（沒開時系統不報錯、剪貼簿也沒內容）；可透過通用剪貼簿貼到 Mac
            guard self.hasFullAccess() else {
                self.view.settingsPanel.flashCopyNeedsFullAccess()
                return
            }
            let text = self.typingLog.exportText()
            UIPasteboard.general.string = text
            self.view.settingsPanel.flashCopyResult(text.isEmpty ? "沒有紀錄" : "已複製")
        }
        view.settingsPanel.onClearTypingLog = { [weak self] in
            self?.typingLog.clear()
            self?.updateTypingLogIndicators()
        }
        updateTypingLogIndicators()
        view.settingsPanel.isInlineCompositionOn = isInlineCompositionEnabled
        view.settingsPanel.onInlineCompositionChanged = { [weak self] enabled in
            guard let self else { return }
            KeyboardSettings.isInlineCompositionEnabled = enabled
            self.isInlineCompositionEnabled = enabled
            self.applyInlineCompositionSetting()
        }
        view.settingsPanel.isEnglishAutoCapitalizationOn = isEnglishAutoCapitalizationEnabled
        view.settingsPanel.onEnglishAutoCapitalizationChanged = { [weak self] enabled in
            guard let self else { return }
            KeyboardSettings.isEnglishAutoCapitalizationEnabled = enabled
            self.isEnglishAutoCapitalizationEnabled = enabled
            if !enabled, let value = self.automaticShift.update(allowed: false, isShiftActive: self.controller.isShiftActive,
                                                                 atSentenceStart: { false }) {
                self.controller.setAutomaticShift(value)
            }
        }
        view.topBar.onDismissKeyboard = { [weak self] in
            self?.host?.dismissKeyboard()
        }

        view.expandedPanel.onSelectAlternative = { [weak self] index in
            self?.applyAlternative(at: index)
        }
        view.expandedPanel.onSelectCandidateIndex = { [weak self] index in
            self?.selectDisplayedCandidate(at: index)
        }
        view.expandedPanel.onBackspace = { [weak self] in
            self?.handleKeyAction(.backspace)
        }
        view.expandedPanel.onDismissKeyboard = { [weak self] in
            self?.host?.dismissKeyboard()
        }

        view.onSymbolPanelCreated = { [weak self] panel in
            panel.onKeyHaptic = { self?.host?.playKeyHaptic() }
            panel.onInsert = { text in
                guard let self else { return }
                self.host?.performOwnEdit {
                    self.host?.insertText(text)
                }
                if self.isTypingLogActive { self.typingLog.noteDirectText(text) }
                self.sync()
            }
            panel.onBackspace = { self?.handleKeyAction(.backspace) }
            panel.onEnter = { self?.handleKeyAction(.enter) }
            panel.onReturn = {
                guard let self else { return }
                self.handleKeyAction(.switchKeyboard(self.symbolReturnPage))
            }
        }
    }

    // MARK: - 事件

    public func handleKeyAction(_ action: KeyAction) {
        if case .switchKeyboard(let page) = action, page == .symbols, controller.currentPage != .symbols {
            symbolReturnPage = controller.currentPage
        }
        let before = compositionSnapshot()
        let start = CACurrentMediaTime()
        let touch = pendingKeyTouch
        pendingKeyTouch = nil
        let pageBefore = controller.currentPage
        if action == .shift { automaticShift.forget() }
        let effect = controller.handle(action, touch: touch)
        let handled = CACurrentMediaTime()
        logComposition(from: before, effect: effect, kind: action == .enter ? .raw : .commit)
        apply(effect)
        updateEnglishTracking(after: action, effect: effect, pageBefore: pageBefore)
        let applied = CACurrentMediaTime()
        sync()
        var timing = syncTiming
        timing.decode = handled - start
        timing.apply = applied - handled
        lastKeyTiming = timing
        let total = CACurrentMediaTime() - start
        if isTypingLogActive { typingLog.noteKeyTiming(decode: handled - start, total: total, phases: timing.phases) }
        logKeyTiming(action, decode: handled - start, total: total)
        if case .switchKeyboard(let page) = action {
            logMemoryFootprint("切換到 \(page) 頁")
        }
    }

    /// 切到符號面板並指定分頁（數字欄位預設 123）
    public func openSymbolPanel(tab: SymbolPanelView.Tab?) {
        pendingSymbolTab = tab
        if controller.currentPage != .symbols {
            handleKeyAction(.switchKeyboard(.symbols))
        } else {
            sync()
        }
    }

    public func selectCandidate(_ candidate: Candidate) {
        setExpanded(false)
        let effect: InputEffect
        if controller.isComposing && candidate.spanLength > 0 {
            let before = compositionSnapshot()
            let top = displayedCandidates.first?.surface
            effect = controller.selectCandidate(candidate)
            logComposition(from: before, effect: effect, kind: .pick, rank: displayedCandidates.firstIndex(of: candidate), top: top)
        } else {
            effect = controller.selectAssociatedCandidate(candidate.surface)
        }
        apply(effect)
        sync()
    }

    /// 長按候選選單：開啟時顯示讀音（學過的詞多「忘記學習」），滑到選項放開執行，其他情況放開即關閉
    private func handleCandidateLongPress(index: Int, source: UIView, rect: CGRect, cornerRadius: CGFloat?,
                                          gesture: UILongPressGestureRecognizer) {
        let menu = view.candidateMenu
        switch gesture.state {
        case .began:
            if showsEnglishSuggestions {
                guard displayedEnglish.indices.contains(index) else { return }
                let suggestion = displayedEnglish[index]
                // 英文沒有讀音可顯示：只有學過的字才開選單（只放「忘記學習」）
                guard englishLearning.hasEntry(suggestion.text) else { return }
                menuEnglish = suggestion
                view.showCandidateMenu(from: source, sourceRect: rect, sourceCornerRadius: cornerRadius,
                                       reading: "", showsForget: true)
                return
            }
            guard controller.isComposing, displayedCandidates.indices.contains(index) else { return }
            let candidate = displayedCandidates[index]
            menuCandidate = candidate
            view.showCandidateMenu(
                from: source, sourceRect: rect, sourceCornerRadius: cornerRadius,
                reading: controller.readingDisplay(for: candidate),
                showsForget: controller.canForgetLearning(candidate)
            )
        case .changed:
            guard menuCandidate != nil || menuEnglish != nil else { return }
            menu.updateFocus(at: gesture.location(in: menu))
        case .ended:
            if let suggestion = menuEnglish {
                menu.updateFocus(at: gesture.location(in: menu))
                let forget = menu.content?.isForgetFocused == true
                menu.content = nil
                menuEnglish = nil
                if forget {
                    englishLearning.forget(suggestion.text)
                    englishCache = nil
                    sync()
                }
                return
            }
            guard let candidate = menuCandidate else { return }
            menu.updateFocus(at: gesture.location(in: menu))
            let forget = menu.content?.isForgetFocused == true
            menu.content = nil
            menuCandidate = nil
            if forget {
                controller.forgetLearning(candidate)
                sync()
            }
        default:
            menu.content = nil
            menuCandidate = nil
            menuEnglish = nil
        }
    }

    private func selectDisplayedCandidate(at index: Int) {
        if showsEnglishSuggestions {
            guard displayedEnglish.indices.contains(index) else { return }
            selectEnglish(displayedEnglish[index])
        } else if controller.isComposing {
            guard displayedCandidates.indices.contains(index) else { return }
            selectCandidate(displayedCandidates[index])
        } else {
            guard displayedAssociated.indices.contains(index) else { return }
            selectAssociated(displayedAssociated[index])
        }
    }

    public func selectAssociated(_ phrase: String) {
        setExpanded(false)
        apply(controller.selectAssociatedCandidate(phrase))
        sync()
    }

    private func applyAlternative(at index: Int) {
        let alternatives = controller.currentSyllableAlternatives
        guard alternatives.indices.contains(index) else { return }
        // 回傳 .none：之後依 rawBopomofoStream 更新輸入框中的注音並重新讀取候選詞
        if isTypingLogActive { typingLog.noteAlternativeApplied() }
        apply(controller.applySyllableAlternative(alternatives[index]))
        sync()
    }

    public func setExpanded(_ expanded: Bool) {
        // 英文建議只有固定幾格，不提供展開
        let canExpand = !showsEnglishSuggestions && (!displayedCandidates.isEmpty || !displayedAssociated.isEmpty)
        let target = expanded && canExpand && controller.currentPage != .symbols
        guard target != isExpanded else { return }
        isExpanded = target
        if target { refreshExpandedPanel() }
        updateMode()
    }

    /// 放棄目前組字狀態，只重設鍵盤內部，不對宿主送任何指令。
    /// 外部變動（點選別處、換欄位、收起鍵盤）時，輸入框中的注音原樣留下視為已送出；再刪除反而可能誤刪使用者的文字。
    public func resetComposition() {
        let before = compositionSnapshot()
        controller.resetComposing()
        logComposition(from: before, effect: .none, kind: .abandon)
        controller.clearAssociatedCandidates()
        hostState.reset()
    }

    // MARK: - 英文拼字建議

    /// 候選列正在顯示英文建議（英文頁、沒有組字、正在打一個字）
    private var showsEnglishSuggestions: Bool { !displayedEnglish.isEmpty }

    /// 原樣候選（詞表沒有的字）加上引號，與建議區分（同原生）
    private static func englishTitle(_ suggestion: EnglishSuggestion) -> String {
        suggestion.kind == .literal ? "\u{201C}\(suggestion.text)\u{201D}" : suggestion.text
    }

    private func englishSuggestionsForCurrentWord() -> [EnglishSuggestion] {
        guard controller.currentPage == .qwerty, !controller.isComposing, !isSettingsOpen,
              !isEnglishSuggestionSuppressed, !englishTracker.word.isEmpty,
              let engine = englishEngine else { return [] }
        let word = englishTracker.word
        if let cache = englishCache, cache.word == word { return cache.suggestions }
        // 英文只給前幾名（等寬幾格，同原生）；第 4 名以後增益小，瞄候選反而費時
        let suggestions = engine.suggestions(for: word, limit: CandidateBarView.englishSlotCount)
        englishCache = (word, suggestions)
        return suggestions
    }

    /// UILexicon 內容（系統鍵盤載入後設定）：聯絡人姓名等補充詞、使用者的文字替代
    public func setSystemLexicon(words: [String], shortcuts: [(String, String)]) {
        englishCache = nil
        if let engine = englishEngine {
            engine.setSystemLexicon(words: words, shortcuts: shortcuts)
        } else {
            pendingSystemLexicon = (words, shortcuts)
        }
    }

    /// 宿主前文有外部變動或可以重抓時呼叫（系統鍵盤的 textDidChange／selectionDidChange）。
    /// `isExternal` 為使用者點選別處、換欄位等；否則只在退格退到前一個字、等待重抓時才更新
    public func englishContextDidChange(isExternal: Bool) {
        guard controller.currentPage == .qwerty, !controller.isComposing else { return }
        guard isExternal || englishTracker.needsContextRefresh else { return }
        guard let before = host?.reliableTextBeforeCursor() else { return }
        englishTracker.reset(contextBefore: before)
        applyAutomaticCapitalization()
        sync()
    }

    private func updateEnglishTracking(after action: KeyAction, effect: InputEffect, pageBefore: KeyboardPage) {
        guard controller.currentPage == .qwerty, !controller.isComposing else { return }
        if pageBefore != .qwerty {
            // 剛切到英文頁：以宿主前文重抓（讀不到時視為從新的字開始）
            englishTracker.reset(contextBefore: host?.reliableTextBeforeCursor())
        } else {
            switch effect {
            case .insertText(let text):
                if let learned = englishTracker.didInsert(text) { learnEnglish(learned, chosen: false) }
            case .deleteBackward:
                englishTracker.didDeleteBackward()
            case .none, .uncommit:
                break
            }
        }
        // 使用者自己按 Shift（例如句首想打小寫）時不再自動開回去
        guard action != .shift else { return }
        applyAutomaticCapitalization()
    }

    /// 點選英文建議：刪掉游標前正在打的字，換成建議並補一個空白
    public func selectEnglish(_ suggestion: EnglishSuggestion) {
        setExpanded(false)
        let word = englishTracker.word
        guard let host, !word.isEmpty else { return }
        // 游標前已不是這個字（宿主回報與自己的紀錄不符）時不刪，避免誤刪使用者的文字
        guard host.textBeforeCursorEnds(with: word) else {
            englishTracker.reset(contextBefore: host.reliableTextBeforeCursor())
            sync()
            return
        }
        let replacement = suggestion.text + " "
        host.performOwnEdit {
            for _ in 0..<word.count { host.deleteBackward() }
            host.insertText(replacement)
        }
        englishTracker.didReplaceWord(with: replacement)
        learnEnglish(suggestion.text, chosen: true, isLiteral: suggestion.kind == .literal)
        // 選字送出的字母不再保留單次 Shift（同打字送出）
        if controller.isShiftActive && !controller.isCapsLockActive { controller.setAutomaticShift(false) }
        automaticShift.forget()
        applyAutomaticCapitalization()
        sync()
    }

    /// 英文學習：打完的字（延後確認）與點選的建議。點選原樣候選等於確認這個新字，權重 2（直接學會）
    private func learnEnglish(_ word: String, chosen: Bool, isLiteral: Bool = false) {
        guard !isEnglishSuggestionSuppressed, let engine = englishEngine else { return }
        let inLexicon = !engine.lexicon.indices(ofKey: word.lowercased()).isEmpty
        englishLearning.record(word, isOutOfVocabulary: !inLexicon, weight: isLiteral ? EnglishLearningStore.activationCount : 1)
        englishCache = nil
    }

    /// 句首自動大寫（設定開啟、英文頁、欄位允許時）：句首開 Shift，離開句首收回自動開的 Shift
    private func applyAutomaticCapitalization() {
        let allowed = isEnglishAutoCapitalizationEnabled && fieldAllowsAutoCapitalization
            && controller.currentPage == .qwerty && !controller.isComposing && !controller.isCapsLockActive
        let change = automaticShift.update(allowed: allowed, isShiftActive: controller.isShiftActive) {
            englishTracker.word.isEmpty
                && englishTracker.isAtSentenceStart(contextBefore: englishTracker.recentTail.isEmpty ? host?.reliableTextBeforeCursor() : nil)
        }
        if let change { controller.setAutomaticShift(change) }
    }

    // MARK: - 打字紀錄

    private struct CompositionSnapshot {
        let raw: String
        let used: String
        /// 第 1 候選是語言模型選字換上的時候，原本引擎的第 1 候選
        let rerankReplacedTop: String?
    }

    /// 組字中的實際按鍵與系統採用的讀音（含自動修正）
    private func compositionSnapshot() -> CompositionSnapshot? {
        guard isTypingLogActive, controller.isComposing else { return nil }
        return CompositionSnapshot(
            raw: controller.rawBopomofoStream,
            used: controller.compositionUnits.map(\.displayString).joined(separator: " "),
            rerankReplacedTop: controller.neuralRerankReplacedTop
        )
    }

    /// 依組字前後狀態寫入一筆紀錄：有送出文字即記為 `kind`；組字被清空而沒有送出記為放棄；不在組字中的按鍵不記錄
    private func logComposition(from before: CompositionSnapshot?, effect: InputEffect, kind: TypingLog.Kind, rank: Int? = nil, top: String? = nil) {
        guard isTypingLogActive else { return }
        let ended = !controller.isComposing
        guard let before else {
            if case .insertText(let text) = effect { typingLog.noteDirectText(text) }
            if ended { typingLog.discardPendingTaps() }
            return
        }
        if case .insertText(let text) = effect {
            typingLog.recordCommit(kind: kind, raw: before.raw, used: before.used, output: text, rank: rank, top: top,
                                   rerankReplacedTop: before.rerankReplacedTop, compositionEnded: ended)
        } else if case .uncommit(let text) = effect {
            typingLog.recordCommit(kind: .undo, raw: before.raw, used: before.used, output: text, compositionEnded: false)
        } else if ended {
            typingLog.recordCommit(kind: .abandon, raw: before.raw, used: before.used, output: "", compositionEnded: true)
        } else {
            return
        }
        updateTypingLogIndicators()
    }

    /// 候選列右上角的已用百分比（記錄中才顯示）與設定面板的容量
    private func updateTypingLogIndicators() {
        let megabytes = Double(typingLog.byteCount) / 1_048_576
        let capacity = Double(typingLog.capacity) / 1_048_576
        view.settingsPanel.typingLogUsageText = String(format: "%.1f MB / %.0f MB", megabytes, capacity)
        view.topBar.typingLogUsageText = isTypingLogActive ? "\(Int((typingLog.usage * 100).rounded()))%" : nil
    }

    /// 鍵盤重新顯示時回到按鍵畫面
    public func closeSettings() {
        guard isSettingsOpen else { return }
        isSettingsOpen = false
        updateMode()
    }

    private func applyInlineCompositionSetting() {
        view.topBar.showsReadingLine = !isInlineCompositionEnabled
        guard let host else { return }
        host.performOwnEdit {
            // 在副本上改完再寫回：宿主操作期間若同步回呼讀取 hostComposingText，不會與這裡的修改同時存取
            var state = hostState
            state.relayout(target: inlineComposingTarget, tail: inlineCaretTail,
                           hostEndsWith: { host.textBeforeCursorEnds(with: $0) }, perform: { perform($0, on: host) })
            hostState = state
        }
    }

    /// 鍵盤收起時寫入學習資料與最近使用符號，並釋放 Emoji 資料
    /// 依設定開關落點微調：關閉時先存檔再卸下模型（資料保留），開啟時從存檔載入
    public func applyTouchAdaptationSetting() {
        guard let url = controller.touchModelStorageURL else { return }
        if KeyboardSettings.isTouchAdaptationEnabled {
            if controller.touchModel == nil { controller.touchModel = TouchKeyModel.load(from: url) }
        } else if controller.touchModel != nil {
            controller.saveTouchModel()
            controller.touchModel = nil
        }
    }

    public func flushPendingWrites() {
        writePendingData()
        view.symbolPanelIfLoaded?.releaseHeavyData()
    }

    /// 收到系統記憶體警告：清掉可重算的查詢快取（選字結果不變），待存資料先寫入檔案以防接著被系統結束；
    /// 表情符號資料只在符號面板沒顯示時釋放，避免正在看的表情清單變空白
    public func handleMemoryWarning() {
        controller.releaseCaches()
        englishCache = nil
        writePendingData()
        if let panel = view.symbolPanelIfLoaded, panel.isHidden || panel.window == nil {
            panel.releaseHeavyData()
        }
    }

    private func writePendingData() {
        controller.engine.learningStore.flushPendingWrites()
        englishLearning.flushPendingWrites()
        controller.saveTouchModel()
        view.symbolHistory.flush()
    }

    // MARK: - 套用結果

    /// 套用控制器結果到宿主。開啟游標處組字時，輸入框中的注音與「確定文字＋剩餘注音」比對，只刪補差異：
    /// 打注音只補一個字、組字中退格只刪一個字、選前段只換掉前段注音；按 ⏎ 時注音已在輸入框中，不再重送。
    public func apply(_ effect: InputEffect) {
        guard let host else { return }
        host.performOwnEdit {
            // 在副本上改完再寫回：宿主操作期間若同步回呼讀取 hostComposingText，不會與這裡的修改同時存取
            var state = hostState
            state.apply(effect, target: inlineComposingTarget, tail: inlineCaretTail,
                        hostEndsWith: { host.textBeforeCursorEnds(with: $0) }, perform: { perform($0, on: host) })
            hostState = state
        }
    }

    /// 執行 `HostComposingState` 要求的輸入框操作
    private func perform(_ operation: HostComposingState.Operation, on host: KeyboardTextHost) {
        switch operation {
        case .insert(let text): host.insertText(text)
        case .deleteBackward: host.deleteBackward()
        case .moveCaret(let offset): host.adjustTextPosition(byCharacterOffset: offset)
        }
    }

    /// 輸入框中應呈現的未選字注音
    private var inlineComposingTarget: String {
        isInlineCompositionEnabled && controller.isComposing ? controller.rawBopomofoStream : ""
    }

    /// 讀音列文字；游標在組字中間時插入游標符號（由候選列以強調色畫出）
    private var readingWithCaret: String {
        let reading = controller.composingReadingDisplay
        guard let offset = controller.composingReadingCursorOffset, offset <= reading.count else { return reading }
        var text = reading
        text.insert(CandidateBarView.readingCaret, at: text.index(text.startIndex, offsetBy: offset))
        return text
    }

    /// 輸入框中游標應在注音尾端往前幾個字元
    private var inlineCaretTail: Int {
        inlineComposingTarget.isEmpty ? 0 : controller.compositionCursorTail
    }

    /// 依控制器狀態更新整個鍵盤畫面
    public func sync() {
        let t0 = CACurrentMediaTime()
        onWillSync?()
        let t1 = CACurrentMediaTime()
        let canvas = view.canvas
        canvas.currentPage = controller.currentPage == .symbols ? canvas.currentPage : controller.currentPage
        canvas.spaceKeyLabel = controller.spaceKeyLabel
        canvas.isFirstToneOnSpace = controller.isFirstToneOnSpace
        canvas.isShiftActive = controller.isShiftActive
        canvas.isCapsLockActive = controller.isCapsLockActive

        let composing = controller.isComposing
        let t2 = CACurrentMediaTime()
        displayedCandidates = composing ? controller.candidates : []
        displayedAssociated = composing ? [] : controller.associatedCandidates
        displayedEnglish = englishSuggestionsForCurrentWord()
        let t3 = CACurrentMediaTime()

        if showsEnglishSuggestions {
            view.topBar.update(content: .english(suggestions: displayedEnglish.map(Self.englishTitle)))
        } else if composing {
            view.topBar.update(content: .composing(
                reading: readingWithCaret,
                candidates: displayedCandidates.map(\.surface)
            ))
        } else if !displayedAssociated.isEmpty {
            view.topBar.update(content: .associated(phrases: displayedAssociated))
        } else {
            view.topBar.update(content: .idle(page: controller.currentPage))
        }
        let t4 = CACurrentMediaTime()

        if isExpanded && ((displayedCandidates.isEmpty && displayedAssociated.isEmpty) || showsEnglishSuggestions || controller.currentPage == .symbols) {
            isExpanded = false
        }
        if isExpanded {
            refreshExpandedPanel()
        }
        updateMode()
        let t5 = CACurrentMediaTime()
        syncTiming.field = t1 - t0
        syncTiming.candidates = t3 - t2
        syncTiming.bar = t4 - t3
        syncTiming.other = (t2 - t1) + (t5 - t4)
    }

    /// 只在面板顯示時更新展開面板內容
    private func refreshExpandedPanel() {
        let alternatives = controller.isComposing
            ? controller.currentSyllableAlternatives.map {
                ExpandedCandidatePanelView.AlternativeItem(title: $0.displayString, isCurrent: $0.isCurrent)
            }
            : []
        let surfaces = showsEnglishSuggestions ? displayedEnglish.map(Self.englishTitle)
            : controller.isComposing ? displayedCandidates.map(\.surface) : displayedAssociated
        view.expandedPanel.update(alternatives: alternatives, candidates: surfaces)
    }

    private func updateMode() {
        let newMode: KeyboardContainerView.Mode
        if controller.currentPage == .symbols {
            newMode = .symbols
        } else if isSettingsOpen {
            newMode = .settings
        } else if isExpanded {
            newMode = .expanded
        } else {
            newMode = .keys
        }
        let enteringSymbols = newMode == .symbols && view.mode != .symbols
        if newMode != .symbols && view.mode == .symbols {
            // 離開符號面板時釋放 Emoji 資料（記憶體），最近使用清單留待收起鍵盤時寫入
            view.symbolPanelIfLoaded?.releaseHeavyData()
        }
        view.mode = newMode
        if newMode == .symbols, let panel = view.symbolPanelIfLoaded {
            if let tab = pendingSymbolTab {
                panel.open(tab: tab)
                pendingSymbolTab = nil
            } else if enteringSymbols && panel.activeTab == .emoji {
                // Emoji 資料在面板關閉時已釋放，重新開啟時重新載入
                panel.open(tab: .emoji)
            }
        }
    }
}

// MARK: - 除錯

/// 除錯用：在 Xcode 主控台印出目前記憶體占用（phys_footprint，與 Xcode 記憶體面板相同口徑）；release 建置不執行
func logMemoryFootprint(_ stage: String) {
    #if DEBUG
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    guard result == KERN_SUCCESS else { return }
    print(String(format: "[記憶體] %@：%.1f MB", stage, Double(info.phys_footprint) / 1_048_576))
    #endif
}

/// debug 建置印出單次按鍵耗時（解碼／含送字與重繪），用於找出實機輸入卡頓來源
func logKeyTiming(_ action: KeyAction, decode: CFTimeInterval, total: CFTimeInterval) {
    #if DEBUG
    print(String(format: "[耗時] %@：解碼 %.1f ms，總計 %.1f ms", String(describing: action), decode * 1000, total * 1000))
    #endif
}
#endif

#if DEBUG
extension KeyboardSessionDriver {
    /// 截圖用：開啟第 index 個候選的長按選單（同長按候選時的內容）
    func debugPresentCandidateMenu(index: Int) {
        guard controller.isComposing, displayedCandidates.indices.contains(index),
              let column = view.topBar.debugCandidateColumn(at: index) else { return }
        let candidate = displayedCandidates[index]
        view.showCandidateMenu(from: column.host, sourceRect: column.rect,
                               sourceCornerRadius: view.topBar.candidateHighlightCornerRadius,
                               reading: controller.readingDisplay(for: candidate),
                               showsForget: controller.canForgetLearning(candidate))
    }
}
#endif
