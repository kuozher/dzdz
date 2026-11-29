import Foundation

public enum InputEffect: Equatable, Sendable {
    case none
    case insertText(String)
    case deleteBackward
    /// 撤銷分段選字：游標前剛送出的這段文字要刪掉（組字區已還原成選字前的注音）
    case uncommit(String)
}

/// 組字長度上限設定：避免長句無限累積造成每鍵 Viterbi 計算成本上升
public struct CompositionLimits: Equatable, Sendable {
    /// 超過此音節數後，若最佳路徑首段穩定，即自動送出首段
    public var softSyllableLimit: Int
    /// 首段（詞彙＋跨度）需連續維持不變的組字按鍵次數
    public var stableKeyPressCount: Int
    /// 硬上限：達此音節數時，下一個新音節進來前先送出整句最佳組字
    public var hardSyllableLimit: Int

    public static let defaultSoftSyllableLimit = 12
    public static let defaultStableKeyPressCount = 3
    public static let defaultHardSyllableLimit = 24

    public static let `default` = CompositionLimits(
        softSyllableLimit: defaultSoftSyllableLimit,
        stableKeyPressCount: defaultStableKeyPressCount,
        hardSyllableLimit: defaultHardSyllableLimit
    )

    public init(softSyllableLimit: Int, stableKeyPressCount: Int, hardSyllableLimit: Int) {
        self.softSyllableLimit = softSyllableLimit
        self.stableKeyPressCount = stableKeyPressCount
        self.hardSyllableLimit = hardSyllableLimit
    }
}

public final class InputSessionController {
    public private(set) var engine: GramambularEngine
    public private(set) var currentPage: KeyboardPage = .zhuyin
    public private(set) var isShiftActive: Bool = false
    /// 大寫鎖定：連點兩下 Shift 進入，送字後不自動解除；再點一次 Shift 解除
    public private(set) var isCapsLockActive: Bool = false
    /// 兩次 Shift 點按間隔在此秒數內視為連點（比照 iOS 慣例）
    public static let shiftDoubleTapInterval: TimeInterval = 0.3
    private var lastShiftTapTime: Date?

    /// 英文句首自動大寫：開啟或解除單次 Shift（大寫鎖定中不動作）。
    /// 不記錄點按時間，所以自動開啟後使用者再點一下 Shift 是關閉，不會被當成連點進入大寫鎖定
    public func setAutomaticShift(_ active: Bool) {
        guard !isCapsLockActive, isShiftActive != active else { return }
        isShiftActive = active
        lastShiftTapTime = nil
    }
    /// 組字區原始按鍵串（注音符號與組字中滑出的英數字元依輸入順序串接），供 marked text 顯示與 ⏎ 原樣送出
    public var rawBopomofoStream: String {
        tokens.map(\.text).joined()
    }
    /// 組字區所有注音音節（不含英數段）
    public private(set) var syllables: [BopomofoSyllable] = []
    /// 組字區解碼單位（注音音節與英數段，英數段整段算 1 個單位），索引與候選詞 `startIndex`／`spanLength` 對齊
    public private(set) var compositionUnits: [CompositionUnit] = []
    public private(set) var committedHistory: String = "" {
        didSet { prefetchLanguageModelContext() }
    }
    /// 送出後的聯想詞（下一個詞預測，見 `NextWordModel`）
    public private(set) var associatedCandidates: [String] = []
    public let compositionLimits: CompositionLimits
    private let nextWord: NextWordModel

    public var fuzzyConfig: FuzzyZhuyinConfig {
        get { engine.fuzzyConfig }
        set {
            engine.fuzzyConfig = newValue
            keyDecoder = KeyLatticeDecoder(lexicon: engine.lexicon, fuzzyConfig: newValue, editCosts: keyDecoder.editCosts)
        }
    }

    /// 按鍵層級誤觸修正：以整句最佳路徑取代貪婪切音節（例如 ㄘㄧㄛ 修正為 ㄘㄨㄛ）
    /// 選字參考前文：以游標前已送出文字的最後一個詞當第一個詞的 bigram 前詞（見 `GramambularEngine.leadingContext`）
    public var isPrecedingContextEnabled = true {
        didSet { if isComposing { syncSyllablesToEngine(preservingAlternativesAnchor: true) } }
    }
    /// 前文最多看幾個字（取其中 bigram 有資料的最長結尾）
    static let maxPrecedingContextLength = 4
    /// 上次查詢的前文結尾與結果；前文不變時不重查（逐鍵只比對一個短字串）
    private var precedingContextLookup: (tail: String, word: String?)?

    public var isKeyLevelCorrectionEnabled = true {
        didSet { if isComposing { syncSyllablesToEngine(preservingAlternativesAnchor: true) } }
    }
    private var keyDecoder: KeyLatticeDecoder
    /// 按鍵層級修正的誤差代價與採用門檻
    public var keyEditCosts: KeyEditCosts {
        get { keyDecoder.editCosts }
        set {
            keyDecoder = KeyLatticeDecoder(lexicon: engine.lexicon, fuzzyConfig: engine.fuzzyConfig, editCosts: newValue)
            if isComposing { syncSyllablesToEngine(preservingAlternativesAnchor: true) }
        }
    }
    /// 使用者手動套用替代讀音後，本次組字不再自動修正，避免把使用者的選擇改回去
    private var keyCorrectionSuspended = false
    /// 整個組字區為單一段注音、且按鍵修正因未達門檻而未採用時的修正整句候選
    private var rejectedCorrectionCandidate: Candidate?
    /// 依實際按鍵貪婪切分的解碼單位（未經誤觸修正），供讀音列「打什麼顯示什麼」
    private var typedUnits: [CompositionUnit] = []
    /// 目前採用的讀音是否與實際按鍵不同（被自動修正；評測誤修正率用）
    var isReadingAutoCorrected: Bool { compositionUnits != typedUnits }

    /// 組字區按鍵記錄與觸點（見 `TypedKeys`）
    private var keys = TypedKeys()
    /// 組字區按鍵記錄（注音符號或英數字元）
    private var tokens: [CompositionToken] { keys.tokens }

    // MARK: 組字中移動游標

    /// 組字區游標位置（以按鍵為單位，0 為最前面）；nil 表示在最後面（一般打字狀態）
    private var editCursor: Int?

    /// 游標是否在組字區中間（不在最後面）
    public var isCompositionCursorInside: Bool { editCursor != nil }

    /// 游標後面還有幾個按鍵（輸入框中的注音即 `rawBopomofoStream`，每個按鍵一個字元）
    public var compositionCursorTail: Int { editCursor.map { tokens.count - $0 } ?? 0 }

    /// 在組字區內移動游標 `steps` 個按鍵，到頭尾就停住；沒有組字時回傳 false（由呼叫端移動輸入框游標）
    @discardableResult
    public func moveCompositionCursor(by steps: Int) -> Bool {
        guard isComposing else { return false }
        let target = min(max(0, (editCursor ?? tokens.count) + steps), tokens.count)
        editCursor = target == tokens.count ? nil : target
        // 移動游標也算「選字以外的操作」：之後的退格不再撤銷分段選字
        selectionUndoStack.removeAll()
        associatedCandidates.removeAll()
        return true
    }

    /// 讀音列（`composingReadingDisplay`）中游標的字元位置；游標在最後面時為 nil
    public var composingReadingCursorOffset: Int? {
        guard let cursor = editCursor else { return nil }
        var remaining = cursor
        var offset = 0
        for (index, unit) in typedUnits.enumerated() {
            let count = CompositionUnit.tokens(from: [unit]).count
            if remaining <= count {
                // 落在兩個音節之間時，游標放在空白前（緊接前一個音節）
                return offset + remaining
            }
            remaining -= count
            offset += unit.displayString.count + (index < typedUnits.count - 1 ? 1 : 0)
        }
        return nil
    }

    /// 在游標處插入按鍵（游標在中間時呼叫）；組字已達硬上限且會多出一個單位時不插入
    private func insertTokenAtCursor(_ token: CompositionToken, at cursor: Int, touch: TouchPoint?) -> InputEffect {
        var tentative = tokens
        tentative.insert(token, at: cursor)
        guard CompositionUnit.units(from: tentative).count <= compositionLimits.hardSyllableLimit else { return .none }
        keys.insert(token, touch: touch, at: cursor)
        editCursor = cursor + 1
        // 組字中間改過按鍵，記下的按鍵已對不上選字讀音，本次不學習
        touchLearningKeys = nil
        syncSyllablesToEngine()
        resetLeadingSegmentTracking()
        return .none
    }

    /// 游標前一個按鍵是否為尚未標調的注音（中間插入聲調或空白一聲的條件）
    private func cursorFollowsToneableSymbol(_ cursor: Int) -> Bool {
        guard cursor > 0, case .zhuyin(let previous) = tokens[cursor - 1] else { return false }
        return BopomofoSymbol.category(of: previous) != .tone
    }

    // MARK: 觸控各機適應

    /// 觸控各機適應模型；nil 表示關閉（評測與工作台預設關閉，系統鍵盤載入存檔後開啟）
    public var touchModel: TouchKeyModel?
    /// 觸控模型存檔位置；nil 表示不存檔
    public var touchModelStorageURL: URL?
    /// 本次組字第一次選字時的實際按鍵與觸點，整段選完時依選定讀音學習
    private var touchLearningKeys: (keys: [String], touches: [TouchPoint?])?
    /// 下一個按鍵的觸點（由 `handle(_:touch:)` 帶入，只供當次按鍵使用）
    private var pendingTouch: TouchPoint?
    private var touchLearnsSinceSave = 0
    private static let touchSaveInterval = 5
    private static let touchSaveQueue = DispatchQueue(label: "com.example.dzdz.TouchKeyModel.io", qos: .utility)

    /// 處理按鍵並帶入觸點（相對按鍵中心，鍵寬／鍵高為單位）；只有注音鍵的點按會用到觸點
    @discardableResult
    public func handle(_ action: KeyAction, touch: TouchPoint?) -> InputEffect {
        pendingTouch = touch
        defer { pendingTouch = nil }
        return handle(action)
    }

    /// 立即把觸控模型寫入存檔（鍵盤收起時呼叫）
    public func saveTouchModel() {
        guard let url = touchModelStorageURL, let data = touchModel?.encoded() else { return }
        touchLearnsSinceSave = 0
        Self.touchSaveQueue.async {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    /// 清除觸控模型的個人資料
    public func resetTouchModel() {
        touchModel?.reset()
        saveTouchModel()
    }

    // MARK: 撤銷分段選字

    /// 分段選字前的狀態：選字後緊接著按退格，就把剛選的詞還原成注音（比照原生注音與 Gboard）
    private struct SelectionUndo {
        let keys: TypedKeys
        let touchLearningKeys: (keys: [String], touches: [TouchPoint?])?
        let assembledReadings: [String]
        let assembledSurfaces: [String]
        let keyCorrectionSuspended: Bool
        /// 這次選字送出的文字（含緊接著一併送出的英數段）
        var insertedText = ""
        /// 這次選字寫入的學習記錄與寫入前的狀態
        var learned: (reading: String, surface: String, previous: LearnedEntry?)?
    }

    /// 連續分段選字的撤銷紀錄；選字以外的任何操作都會清空（只有「選字後緊接著退格」才撤銷）
    private var selectionUndoStack: [SelectionUndo] = []

    /// 目前是否可用退格撤銷剛才的分段選字
    public var canUndoSelection: Bool { isComposing && !selectionUndoStack.isEmpty }

    private func undoLastSelection() -> InputEffect {
        guard let undo = selectionUndoStack.popLast() else { return .none }
        if let learned = undo.learned {
            engine.learningStore.restoreEntry(reading: learned.reading, surface: learned.surface, to: learned.previous)
        }
        keys = undo.keys
        editCursor = nil
        touchLearningKeys = undo.touchLearningKeys
        sessionAssembledReadings = undo.assembledReadings
        sessionAssembledSurfaces = undo.assembledSurfaces
        keyCorrectionSuspended = undo.keyCorrectionSuspended
        if committedHistory.hasSuffix(undo.insertedText) {
            committedHistory.removeLast(undo.insertedText.count)
        }
        associatedCandidates.removeAll()
        syncSyllablesToEngine()
        resetLeadingSegmentTracking()
        return .uncommit(undo.insertedText)
    }

    private func learnTouches(intendedReading: String) {
        guard touchModel != nil, let learning = touchLearningKeys else { return }
        touchModel?.learn(keys: learning.keys, touches: learning.touches, intendedReading: intendedReading)
        touchLearnsSinceSave += 1
        if touchLearnsSinceSave >= Self.touchSaveInterval { saveTouchModel() }
    }

    /// 改寫按鍵記錄（非使用者逐鍵輸入）：觸點一律清空，本次組字不再學習
    private func replaceTokens(_ newTokens: [CompositionToken]) {
        keys.rewrite(newTokens)
        editCursor = nil
    }

    /// 音節替代讀音的基準：首次查詢替代讀音時記下的原輸入音節，套用替代讀音後仍以原輸入列出完整清單
    private var alternativesAnchor: (unitIndex: Int, original: BopomofoSyllable)?
    private var alternativesCache: [SyllableAlternative]?

    /// 追蹤單次組字過程中分段點選的讀音與詞彙（如先選「閉門」再選「思過」），完成整詞時自動組合記憶為「閉門思過」
    private var sessionAssembledReadings: [String] = []
    private var sessionAssembledSurfaces: [String] = []

    /// 追蹤最佳路徑首段（詞彙＋跨度）連續維持不變的組字按鍵次數，供長句自動送出判斷
    private var leadingSegmentSignature: LeadingSegmentSignature?
    private var leadingSegmentStableCount = 0

    private struct LeadingSegmentSignature: Equatable {
        let surface: String
        let spanLength: Int
    }

    private var openQuoteStates: [String: Bool] = [
        "「": false,
        "『": false,
        "“": false
    ]

    private static let quotePairs: [String: (open: String, close: String)] = [
        "「": ("「", "」"),
        "」": ("「", "」"),
        "『": ("『", "』"),
        "』": ("『", "』"),
        "“": ("“", "”"),
        "”": ("“", "”")
    ]

    public init(
        lexicon: LexiconStore,
        learningStore: UserLearningStore = UserLearningStore(),
        compositionLimits: CompositionLimits = .default,
        bigram: BigramModel? = BigramModel.sharedDefault(),
        nextWord: NextWordModel = .sharedDefault(),
        languageModel: CharLM? = CharLM.sharedDefault()
    ) {
        self.engine = GramambularEngine(lexicon: lexicon, learningStore: learningStore, bigram: bigram)
        self.nextWord = nextWord
        self.languageModel = languageModel
        self.keyDecoder = KeyLatticeDecoder(lexicon: lexicon)
        self.compositionLimits = compositionLimits
    }

    public var isComposing: Bool {
        !compositionUnits.isEmpty
    }

    /// 空白鍵當一聲：當組字中且最後一個音節尚未輸入顯式聲調時，空白鍵作為一聲 `ˉ`（組字區以英數段結尾時不適用）
    public var isFirstToneOnSpace: Bool {
        if let cursor = editCursor { return cursorFollowsToneableSymbol(cursor) }
        guard let last = compositionUnits.last?.syllable else { return false }
        return BopomofoSyllableParser.shouldSpaceActAsFirstTone(for: [last])
    }

    /// 空白鍵現階段單純作為「一聲 `ˉ`」或「空白」鍵，不作為候選詞送出鍵
    public var spaceKeyLabel: String {
        if currentPage != .zhuyin {
            return "space"
        }
        return isFirstToneOnSpace ? "ˉ" : "空白"
    }

    /// 引擎整句組字結果（游標處顯示的組字文字；評測 top-1 也用它）。
    /// 注意「第 1 候選」有三處：這裡不含拆音節簡拼升位；`candidates` 第 1 個與 `consumeComposing`（按標點等直接送出）
    /// 都含升位（`promotedResegmentedCandidate`）。改升位規則時三處要一起看。
    /// 語言模型選字換掉第 1 候選時，三處都改用換上的候選；只有一個單位時三處都用候選列第 1 個（見 `singleUnitTopCandidate`）
    public var composedPreviewText: String {
        if let top = singleUnitTopCandidate() { return top.surface }
        if let winner = neuralRerankWinner() { return winner.surface }
        engine.prepareComposedSegments()
        return engine.composedText
    }

    /// 候選列上方小字讀音列：注音音節（含聲調符號）與英數段原文，以空白分隔，例如 `ㄓㄨㄥ ㄨ google ㄕㄨ ㄖㄨ ㄈㄚ`。
    /// 一律顯示實際按鍵（不顯示誤觸修正後的讀音）
    public var composingReadingDisplay: String {
        typedUnits.map(\.displayString).joined(separator: " ")
    }

    public var candidates: [Candidate] {
        engine.prepareComposedSegments()
        var list = engine.candidatesAtCursor()
        // 未達門檻的修正整句排在第 2 位（例如照打成「跛腳還是要」時，仍可點選「畢竟還是要」）
        var fixedSurface: String?
        if let correction = rejectedCorrectionCandidate,
           !list.contains(where: { $0.surface == correction.surface }) {
            list.insert(correction, at: min(1, list.count))
            fixedSurface = correction.surface
        }
        insertResegmentedAbbreviations(into: &list, after: fixedSurface)
        return neuralRerank(list).list
    }

    // MARK: 語言模型選字（神經 LM 重排）

    /// 語言模型選字：以字級神經語言模型與引擎特徵重新決定整段候選的第 1 名（見 `NeuralReranker`）。
    /// 只換第 1 名，其餘順序不變；模型載不到時無作用
    public var isNeuralRerankEnabled = true {
        didSet {
            rerankCache = nil
            prefetchLanguageModelContext()
        }
    }
    private let languageModel: CharLM?
    /// 送字後在背景先算好語言模型前文（鍵盤開啟；評測與測試預設關閉）。結果與當場計算相同，只是不落在組字第 1 鍵上
    public var prefetchesLanguageModelContext = false {
        didSet {
            contextPrefetcher = prefetchesLanguageModelContext ? languageModel.map(LanguageModelContextPrefetcher.init) : nil
            prefetchLanguageModelContext()
        }
    }
    private(set) var contextPrefetcher: LanguageModelContextPrefetcher?
    private struct RerankKey: Equatable {
        let list: [Candidate]
        let typed: [CompositionUnit]
        let corrected: [CompositionUnit]
        let previousWord: String?
        let context: String
        let learningGeneration: UInt64
    }
    /// 同一組字狀態下 `candidates`、`composedPreviewText`、送出等多次存取只算一次
    private var rerankCache: (key: RerankKey, list: [Candidate], replacedTop: Candidate?)?
    /// 前文的語言模型快取（前文不變時每鍵只算候選）
    private var languageModelContext: (text: String, context: CharLM.Context)?

    /// 目前第 1 候選若是語言模型選字換上來的，回傳原本引擎的第 1 候選（打字紀錄用）
    public var neuralRerankReplacedTop: String? {
        guard isComposing else { return nil }
        _ = candidates
        return rerankCache?.replacedTop?.surface
    }

    /// 只有一個單位（單音節）時的候選列第 1 個：游標處顯示與按標點直接送出都用它，畫面第 1 個就是送出的字。
    /// 單音節的候選列先排學過的字（只看學習次數）、再依字頻，整句組字另外考慮前一個詞的 bigram，兩者常不同（號／好、三／傘）。
    /// 兩者不同時，實機紀錄使用者多選候選列第 1 個（2026-11-24 重播 49 比 22）；my_context 單音節 1,650 題（不含學習）
    /// 只看實際送出的字：候選列第 1 個對 1,152、組字結果對 1,120
    private func singleUnitTopCandidate() -> Candidate? {
        guard isComposing, compositionUnits.count == 1, let first = candidates.first,
              first.startIndex == 0, first.spanLength == 1 else { return nil }
        return first
    }

    /// 語言模型選字換上的第 1 候選（沒換時為 nil）；`composedPreviewText` 與按標點直接送出依此與候選列一致
    private func neuralRerankWinner() -> Candidate? {
        guard isComposing, isNeuralRerankEnabled, languageModel != nil else { return nil }
        let list = candidates
        return rerankCache?.replacedTop == nil ? nil : list.first
    }

    /// 語言模型選字的挑選池：候選列中的整段候選（起點 0、涵蓋全部單位，依字去重）前 10 個，
    /// 加上整句解碼其他路徑中不在其內的前 2 句（`NeuralReranker.alternativeLimit`；不含留有注音的句子；只有一個單位時沒有）。
    /// `main` 為前者個數。離線匯出特徵的工具也用這裡，與上線版挑選池一致
    public func neuralRerankPool(_ list: [Candidate]) -> (pool: [Candidate], main: Int) {
        let total = compositionUnits.count
        var seen = Set<String>()
        var pool: [Candidate] = []
        for candidate in list where candidate.startIndex == 0 && candidate.spanLength == total {
            guard pool.count < NeuralReranker.candidateLimit else { break }
            if seen.insert(candidate.surface).inserted { pool.append(candidate) }
        }
        let main = pool.count
        guard total > 1 else { return (pool, main) }
        engine.prepareComposedSegments()
        var extra = 0
        for sentence in engine.sentenceAlternatives where extra < NeuralReranker.alternativeLimit {
            guard !sentence.surface.contains(where: { BopomofoSymbol.isValid(String($0)) }),
                  seen.insert(sentence.surface).inserted else { continue }
            pool.append(sentence)
            extra += 1
        }
        return (pool, main)
    }

    /// 收到系統記憶體警告時呼叫：清掉詞庫查詢、按鍵解碼、整句解碼與語言模型前文的快取，以及語言模型閒置的暫存區。
    /// 都是可重算的快取，選字結果不變，只是接下來幾鍵要重新查詢。組字狀態、學習資料不動
    public func releaseCaches() {
        engine.releaseCaches()
        engine.lexicon.releaseCaches()
        keyDecoder.cache.removeAll()
        languageModelContext = nil
        contextPrefetcher?.discard()
        languageModel?.releaseWorkspaces()
    }

    /// 前文改變時請背景先算（前文為空不需要：無前文不重排）
    private func prefetchLanguageModelContext() {
        guard let prefetcher = contextPrefetcher, isNeuralRerankEnabled else { return }
        let contextText = String(committedHistory.suffix(NeuralReranker.contextLength))
        guard !contextText.isEmpty, languageModelContext?.text != contextText else { return }
        prefetcher.request(contextText)
    }

    /// 挑選池（見 `neuralRerankPool`）中選第 1；勝出者移到清單最前面（整句解碼路徑的句子則插入最前面）。
    /// 長句（超過軟上限、可能自動送出首段）與沒有前文時不重排
    private func neuralRerank(_ list: [Candidate]) -> (list: [Candidate], replacedTop: Candidate?) {
        // 守門不重排時清掉快取：`neuralRerankWinner` 與 `neuralRerankReplacedTop` 讀快取的 replacedTop，
        // 留著會沿用前一次組字換字的結果（預覽與按標點送出改用候選列第 1 個、打字紀錄 nn 記錯）
        guard isNeuralRerankEnabled, let lm = languageModel,
              !compositionUnits.isEmpty, compositionUnits.count <= compositionLimits.softSyllableLimit else {
            rerankCache = nil
            return (list, nil)
        }
        guard let first = list.first, first.startIndex == 0, first.spanLength == compositionUnits.count else {
            rerankCache = nil
            return (list, nil)
        }

        // 無前文不換（守門，見 NeuralReranker），也省掉 LM 計算
        let contextText = String(committedHistory.suffix(NeuralReranker.contextLength))
        guard !contextText.isEmpty else {
            rerankCache = nil
            return (list, nil)
        }
        let key = RerankKey(list: list, typed: typedUnits, corrected: compositionUnits,
                            previousWord: engine.leadingContext, context: contextText,
                            learningGeneration: engine.learningStore.generation)
        if let cache = rerankCache, cache.key == key { return (cache.list, cache.replacedTop) }

        let (full, main) = neuralRerankPool(list)
        guard full.count >= 2 else {
            rerankCache = (key, list, nil)
            return (list, nil)
        }
        let context: CharLM.Context
        if let cached = languageModelContext, cached.text == contextText {
            context = cached.context
        } else {
            context = contextPrefetcher?.take(contextText) ?? lm.prepare(contextText)
            languageModelContext = (contextText, context)
        }
        let input = NeuralReranker.Input(
            candidates: full, mainCount: main, lmScores: lm.score(context, full.map(\.surface)),
            typed: typedUnits.map(\.displayString), corrected: compositionUnits.map(\.displayString),
            previousWord: engine.leadingContext, contextIsEmpty: contextText.isEmpty)
        let winner = NeuralReranker.choose(input, learning: engine.learningStore, bigram: engine.bigram, lm: lm)
        var result = list
        var replaced: Candidate?
        if winner > 0 {
            replaced = list[0]
            if let index = list.firstIndex(of: full[winner]) {
                result.insert(result.remove(at: index), at: 0)
            } else {
                result.insert(full[winner], at: 0)
            }
        }
        rerankCache = (key, result, replaced)
        return (result, replaced)
    }

    /// 拆開合成音節後的簡拼詞，比照打的詞額外扣的分數（目標進前 5、不搶第 1）。
    /// 比較過 1.0／1.5／2.0／3.0（abbrev_merge top-5 81／79／64／47%）：1.0 時太多常用單字被擠到後面，取 1.5
    static let resegmentAbbreviationPenalty = 1.5
    /// 拆音節簡拼詞選過幾次（有效次數，隨時間衰減）後可排第 1；2026-11 維護者決定 2 次。
    /// 用 1.5 而非 2.0：選 2 次後約一週內衰減到 1.7，仍應維持第 1
    static let resegmentPromotionCount = 1.5
    /// 每次最多插入幾個拆音節簡拼詞
    private static let resegmentAbbreviationLimit = 3
    /// 可拆音節超過此數（拆法組合過多）時不考慮
    private static let resegmentMaxSplittable = 4
    /// 鍵：照打音節＋修正後的組字單位。結果依賴後者（spanLength、修正後是否與照打不同）：同一組按鍵在學習或設定改變後
    /// 重新同步時，修正判斷可能改變單位數，只用照打音節當鍵會拿到舊的 spanLength，點選後組字區殘留注音（表演藝術＋ㄕㄨ）
    private var resegmentCache: (keys: [String], units: [CompositionUnit], candidates: [Candidate])?

    /// 拆開合成音節的簡拼候選（ㄇㄧ → ㄇ＋ㄧ 沒有、ㄅㄧㄧ → ㄅ＋ㄧ＋ㄧ 不一樣、ㄉㄧㄘ → 第一次）：
    /// 貪婪切法把「聲母＋一個符號」併成一個音節，但使用者可能是每個字只打一個符號的簡拼。
    /// 只在整段都是注音且沒按聲調時考慮（有聲調表示逐字打完整讀音，例如 ㄑㄩˋ 區域），
    /// 以實際按鍵（未經誤觸修正）拆開查詞，扣分後依分數插入，但不排第 1（照打優先）
    private func resegmentedAbbreviationCandidates() -> [Candidate] {
        guard !tokens.isEmpty,
              !tokens.contains(where: { $0.isLiteral || BopomofoSymbol.tones.contains($0.text) }) else { return [] }
        let typed = typedUnits.compactMap(\.syllable)
        guard typed.count == typedUnits.count else { return [] }
        let key = typed.map(\.displayString)
        if let cache = resegmentCache, cache.keys == key, cache.units == compositionUnits { return cache.candidates }

        // 可拆的音節：沒有聲調、「聲母＋一個介音或韻母」（ㄅㄧ、ㄇㄧ、ㄈㄢ）
        let splittable: [Int] = typed.indices.filter { index in
            let syllable = typed[index]
            return syllable.consonant != nil && !syllable.hasExplicitTone
                && (syllable.medial == nil) != (syllable.vowel == nil)
        }
        guard !splittable.isEmpty, splittable.count <= Self.resegmentMaxSplittable else {
            resegmentCache = (key, compositionUnits, [])
            return []
        }
        // 逐一嘗試各種拆法（ㄗㄞㄊㄨ 只拆 ㄊㄨ），扣拆音節分
        var best: [String: LexiconEntry] = [:]
        for mask in 1..<(1 << splittable.count) {
            var query: [String] = []
            for (index, syllable) in typed.enumerated() {
                if let bit = splittable.firstIndex(of: index), mask & (1 << bit) != 0,
                   let consonant = syllable.consonant, let rest = syllable.medial ?? syllable.vowel {
                    query.append(consonant)
                    query.append(rest)
                } else {
                    query.append(syllable.displayString)
                }
            }
            // 讀音與這組按鍵完全相同的詞不是簡拼（一般候選已列出），略過，免得佔掉名額
            let queryToneless = query.joined()
            let abbreviated = engine.lexicon.entriesMatchingSyllables(query, fuzzyConfig: .disabled).lazy.filter {
                LexiconStore.stripTones(fromReadingKey: $0.reading).replacingOccurrences(of: "-", with: "") != queryToneless
            }
            for entry in abbreviated.prefix(Self.resegmentAbbreviationLimit)
            where (best[entry.surface]?.score ?? -.infinity) < entry.score {
                best[entry.surface] = entry
            }
        }
        let spanLength = compositionUnits.count
        var result = best.values.sorted { $0.score > $1.score }.prefix(Self.resegmentAbbreviationLimit).map {
            Candidate(surface: $0.surface, reading: $0.reading, startIndex: 0, spanLength: spanLength,
                      score: $0.score - Self.resegmentAbbreviationPenalty)
        }
        // 按鍵被誤觸修正改掉時（連按 ㄧㄧ 讓 ㄅㄧㄧ 變成 ㄉㄧㄧ 第一），實際按鍵不拆的讀音也列出（比一、必要、畢業），不扣拆音節分
        if compositionUnits != typedUnits {
            let unsplit = engine.lexicon.entriesMatchingSyllables(key, fuzzyConfig: .disabled)
                .filter { best[$0.surface] == nil }.prefix(Self.resegmentAbbreviationLimit)
            result += unsplit.map {
                Candidate(surface: $0.surface, reading: $0.reading, startIndex: 0, spanLength: spanLength, score: $0.score)
            }
        }
        resegmentCache = (key, compositionUnits, result)
        return result
    }

    /// 拆音節簡拼詞依分數插入候選清單（第 2 位之後；比不過任何候選時排在最後）。
    /// 比較時比照整句組字加上長詞獎勵（每多一個音節 +1.85），否則多字詞永遠比不過單字；
    /// 學習庫的讀音數與按鍵音節數不同時查不到（ㄇㄧ 對 沒有），這裡以選定的完整讀音另查學習加分，選過的排第 2；
    /// 選過夠多次者排第 1（見 `promotedResegmentedCandidate`）
    /// `fixed`（修正整句）視為分數 0：沒選過的拆音節詞（分數為負）排在它後面，選過的（學習加分）排在它前面
    private func insertResegmentedAbbreviations(into list: inout [Candidate], after fixed: String?) {
        let ranked = rankedResegmentedAbbreviations()
        // 已插入的拆音節候選以含學習加分的分數比較，否則後插入的會排到選過的詞前面
        var insertedScores: [String: Double] = [:]
        if let fixed { insertedScores[fixed] = 0 }
        if let promoted = promotedResegmentedCandidate(over: list.first, ranked: ranked.map(\.candidate)) {
            list.removeAll { $0.surface == promoted.surface }
            list.insert(promoted, at: 0)
        }
        for (candidate, score) in ranked where !list.contains(where: { $0.surface == candidate.surface }) {
            let index = list.indices.dropFirst().first {
                (insertedScores[list[$0].surface] ?? Self.effectiveScore(list[$0])) < score
            } ?? list.count
            list.insert(candidate, at: index)
            insertedScores[candidate.surface] = score
        }
    }

    /// 比照整句組字加上長詞獎勵（每多一個音節 +1.85）的分數，否則多字詞永遠比不過單字
    private static func effectiveScore(_ candidate: Candidate) -> Double {
        let syllableCount = candidate.reading.split(separator: "-").count
        return candidate.score + Double(max(0, syllableCount - 1)) * lengthBonusPerSyllable
    }

    /// 拆音節簡拼詞依含學習加分的分數由高到低
    private func rankedResegmentedAbbreviations() -> [(candidate: Candidate, score: Double)] {
        let learning = engine.learningStore
        return resegmentedAbbreviationCandidates()
            .map { ($0, Self.effectiveScore($0) + learning.scoreBoost(reading: $0.reading, surface: $0.surface)) }
            .sorted { $0.1 > $1.1 }
    }

    /// 選過夠多次的拆音節簡拼詞可排第 1（ㄅㄧㄧ 常打「不一樣」、ㄇㄧ 常打「沒有」）：
    /// 有效選字次數達門檻，且不少於目前第 1 候選的次數（常選照打的「密」時仍維持照打優先）。
    /// `ranked` 依分數由高到低，取第一個符合者
    private func promotedResegmentedCandidate(over first: Candidate?, ranked: [Candidate]) -> Candidate? {
        let learning = engine.learningStore
        let firstCount = first.map { learning.effectiveSelectionCount(reading: $0.reading, surface: $0.surface) } ?? 0
        return ranked.first { candidate in
            guard candidate.surface != first?.surface else { return false }
            let count = learning.effectiveSelectionCount(reading: candidate.reading, surface: candidate.surface)
            return count >= Self.resegmentPromotionCount && count >= firstCount
        }
    }

    private static let lengthBonusPerSyllable = ScoringConstants.lengthBonusPerSyllable

    @discardableResult
    public func handle(_ action: KeyAction) -> InputEffect {
        associatedCandidates.removeAll()
        if action != .backspace {
            selectionUndoStack.removeAll()
        }

        switch action {
        case .decode(let symbol):
            guard BopomofoSymbol.isValid(symbol) else {
                return handle(.commit(symbol))
            }
            if let cursor = editCursor {
                if BopomofoSymbol.category(of: symbol) == .tone && !cursorFollowsToneableSymbol(cursor) {
                    return .none
                }
                return insertTokenAtCursor(.zhuyin(symbol), at: cursor, touch: pendingTouch)
            }
            // 聲調鍵必須接在注音音節之後：組字區為空或以英數段結尾時忽略
            if BopomofoSymbol.category(of: symbol) == .tone && compositionUnits.last?.syllable == nil {
                return .none
            }
            if let hardCapEffect = commitWholeCompositionIfHardCapReached(appending: .zhuyin(symbol)) {
                return hardCapEffect
            }
            keys.append(.zhuyin(symbol), touch: pendingTouch)
            // 分段選字後又補打按鍵：記下的按鍵已對不上最後的讀音，本次不學習
            if !sessionAssembledReadings.isEmpty { touchLearningKeys = nil }
            syncSyllablesToEngine()
            return autoCommitStableLeadingSegmentIfNeeded()

        case .spaceOrFirstTone:
            guard isComposing else {
                return commitDirectText(" ")
            }
            if let cursor = editCursor {
                return cursorFollowsToneableSymbol(cursor)
                    ? insertTokenAtCursor(.zhuyin("ˉ"), at: cursor, touch: nil)
                    : .none
            }
            if isFirstToneOnSpace {
                keys.append(.zhuyin("ˉ"), touch: nil)
                syncSyllablesToEngine()
                return autoCommitStableLeadingSegmentIfNeeded()
            }
            // 組字區以英數段結尾時，空白併入該英數段並繼續組字（可打出 `google map`，也保留中英之間的空白）
            if tokens.last?.isLiteral == true {
                return appendLiteral(" ")
            }
            return .none

        case .commit(let text):
            var resolvedText = resolvePairedQuotationIfNeeded(text)
            if currentPage == .qwerty && isShiftActive {
                resolvedText = resolvedText.uppercased()
                if !isCapsLockActive {
                    isShiftActive = false
                }
            }
            // 組字中於注音鍵盤滑出的英數字元併入組字區（原樣保留），標點則維持先送出組字
            if isComposing && currentPage == .zhuyin,
               let literal = CompositionToken.literalCharacter(from: resolvedText) {
                return appendLiteral(literal)
            }
            if isComposing {
                let composed = consumeComposing()
                let combined = composed + resolvedText
                committedHistory.append(combined)
                return .insertText(combined)
            } else {
                return commitDirectText(resolvedText)
            }

        case .shift:
            let now = Date()
            if isCapsLockActive {
                isCapsLockActive = false
                isShiftActive = false
                lastShiftTapTime = nil
            } else if isShiftActive,
                      let last = lastShiftTapTime,
                      now.timeIntervalSince(last) <= Self.shiftDoubleTapInterval {
                isCapsLockActive = true
                lastShiftTapTime = nil
            } else {
                isShiftActive.toggle()
                lastShiftTapTime = isShiftActive ? now : nil
            }
            return .none

        case .backspace:
            if isComposing, let cursor = editCursor {
                // 游標在中間：刪游標前一個按鍵；在最前面時不動作
                guard cursor > 0 else { return .none }
                keys.remove(at: cursor - 1)
                editCursor = cursor - 1
                touchLearningKeys = nil
                syncSyllablesToEngine()
                resetLeadingSegmentTracking()
                return .none
            }
            if isComposing && !selectionUndoStack.isEmpty {
                return undoLastSelection()
            }
            if isComposing {
                if !tokens.isEmpty {
                    keys.removeLast()
                }
                syncSyllablesToEngine()
                observeLeadingSegment()
                return .none
            } else {
                if !committedHistory.isEmpty {
                    committedHistory.removeLast()
                }
                return .deleteBackward
            }

        case .enter:
            if isComposing {
                return flushRawBopomofo()
            } else {
                return commitDirectText("\n")
            }

        case .switchKeyboard(let page):
            let effect = isComposing ? flushRawBopomofo() : .none
            currentPage = page
            return effect
        }
    }

    /// 當使用者手動點選候選詞時：
    /// - 若點選全句候選詞（如「今天天氣晴」），整句立即送出並清空組字區。
    /// - 若點選前綴詞（如在「ㄐㄊㄊㄑㄑ」點選「今天」），立即將「今天」送出，並保留剩餘未選音節「ㄊㄑㄑ」於輸入框繼續組字（若此時按 ⏎ 則輸出「今天ㄊㄑㄑ」）。
    @discardableResult
    public func selectCandidate(_ candidate: Candidate) -> InputEffect {
        guard isComposing else { return .none }
        var undo = SelectionUndo(
            keys: keys,
            touchLearningKeys: touchLearningKeys, assembledReadings: sessionAssembledReadings,
            assembledSurfaces: sessionAssembledSurfaces, keyCorrectionSuspended: keyCorrectionSuspended
        )
        let span = max(1, min(candidate.spanLength, compositionUnits.count))
        let coversLiteral = compositionUnits.prefix(span).contains(where: \.isLiteral)

        // 本次組字第一次選字：記下實際按鍵與觸點，整段選完時依選定讀音學習觸點
        if sessionAssembledReadings.isEmpty {
            touchLearningKeys = nil
            if touchModel != nil, keys.isIntact, !tokens.contains(where: \.isLiteral) {
                touchLearningKeys = (tokens.map(\.text), keys.touches)
            }
        }
        if coversLiteral {
            // 英數段永不學習；跨越英數段的整句候選也不參與分段組合記憶
            sessionAssembledReadings.removeAll()
            sessionAssembledSurfaces.removeAll()
            touchLearningKeys = nil
        } else {
            undo.learned = (
                candidate.reading, candidate.surface,
                engine.learningStore.entry(reading: candidate.reading, surface: candidate.surface)
            )
            engine.learningStore.recordSelection(reading: candidate.reading, surface: candidate.surface)
            sessionAssembledReadings.append(candidate.reading)
            sessionAssembledSurfaces.append(candidate.surface)
        }

        // 選字流程略過英數段：選完英數段前的最後一段注音時，緊接的英數段一併送出
        var insertedText = candidate.surface
        var remainingUnits = Array(compositionUnits.dropFirst(span))
        var skippedLiteral = false
        while case .literal(let text)? = remainingUnits.first {
            insertedText += text
            remainingUnits.removeFirst()
            skippedLiteral = true
        }

        // 一段連續注音全部選完（遇到英數段或組字結束）時，分段點選的詞彙組合記憶為整詞
        var finalSurfaceForAssociation = candidate.surface
        if remainingUnits.isEmpty && !skippedLiteral && !sessionAssembledReadings.isEmpty {
            learnTouches(intendedReading: sessionAssembledReadings.joined(separator: "-"))
        }
        if remainingUnits.isEmpty || skippedLiteral {
            if sessionAssembledSurfaces.count >= 2 {
                let combinedReading = sessionAssembledReadings.joined(separator: "-")
                let combinedSurface = sessionAssembledSurfaces.joined()
                engine.learningStore.recordSelection(
                    reading: combinedReading,
                    surface: combinedSurface,
                    weight: 2
                )
                finalSurfaceForAssociation = combinedSurface
            }
            sessionAssembledReadings.removeAll()
            sessionAssembledSurfaces.removeAll()
        }

        if remainingUnits.isEmpty {
            resetComposing()
            associatedCandidates = nextWord.predictions(
                after: skippedLiteral ? insertedText : finalSurfaceForAssociation
            )
        } else {
            replaceTokens(CompositionUnit.tokens(from: remainingUnits))
            syncSyllablesToEngine()
            resetLeadingSegmentTracking()
            associatedCandidates.removeAll()
            undo.insertedText = insertedText
            selectionUndoStack.append(undo)
        }

        committedHistory.append(insertedText)
        return .insertText(insertedText)
    }

    // MARK: 長按候選選單

    /// 候選詞的讀音（音節以空白分隔，例如 `ㄒㄩˋ ㄧˋ`），長按選單顯示用
    public func readingDisplay(for candidate: Candidate) -> String {
        candidate.reading.split(separator: "-").joined(separator: " ")
    }

    /// 候選詞是否有學習記錄（長按選單是否顯示「忘記學習」）
    public func canForgetLearning(_ candidate: Candidate) -> Bool {
        engine.learningStore.hasLearnedEntry(reading: candidate.reading, surface: candidate.surface)
    }

    /// 忘記候選詞的學習記錄；組字內容不變、不送字，候選依新排序重算
    public func forgetLearning(_ candidate: Candidate) {
        guard engine.learningStore.forget(reading: candidate.reading, surface: candidate.surface) > 0 else { return }
        if isComposing { syncSyllablesToEngine(preservingAlternativesAnchor: true) }
    }

    @discardableResult
    public func selectCandidate(at index: Int) -> InputEffect {
        let list = candidates
        guard index >= 0 && index < list.count else { return .none }
        return selectCandidate(list[index])
    }

    /// 點選送出後的聯想詞（例如送出「今天」後點選「下午」），立即送出並以它預測下一個詞
    @discardableResult
    public func selectAssociatedCandidate(_ phrase: String) -> InputEffect {
        guard !phrase.isEmpty else { return .none }
        committedHistory.append(phrase)
        associatedCandidates = nextWord.predictions(after: phrase)
        return .insertText(phrase)
    }

    public func clearAssociatedCandidates() {
        associatedCandidates.removeAll()
    }

    @discardableResult
    public func flushComposing() -> InputEffect {
        guard isComposing else { return .none }
        let text = consumeComposing()
        guard !text.isEmpty else { return .none }
        committedHistory.append(text)
        return .insertText(text)
    }

    /// 組字中未手動選字而直接按下「⏎（送出鍵）」時，僅送出目前輸入框內的原始注音符號（例如「ㄐㄊㄊㄑㄑ」或「ㄅㄆㄇㄈ」）
    @discardableResult
    public func flushRawBopomofo() -> InputEffect {
        guard isComposing else { return .none }
        let rawText = rawBopomofoStream
        resetComposing()
        guard !rawText.isEmpty else { return .none }
        committedHistory.append(rawText)
        return .insertText(rawText)
    }

    public func resetComposing() {
        keys.removeAll()
        editCursor = nil
        selectionUndoStack.removeAll()
        touchLearningKeys = nil
        syllables = []
        compositionUnits = []
        alternativesAnchor = nil
        alternativesCache = nil
        keyCorrectionSuspended = false
        rejectedCorrectionCandidate = nil
        typedUnits = []
        sessionAssembledReadings.removeAll()
        sessionAssembledSurfaces.removeAll()
        resetLeadingSegmentTracking()
        engine.clear()
    }

    /// 依按鍵記錄重新切分解碼單位並同步至引擎；除套用替代讀音外，任何組字變動都會重設替代讀音基準
    private func syncSyllablesToEngine(preservingAlternativesAnchor: Bool = false) {
        engine.leadingContext = precedingContextWord()
        if let cursor = editCursor, cursor >= tokens.count { editCursor = nil }
        typedUnits = CompositionUnit.units(from: tokens)
        rejectedCorrectionCandidate = nil
        var precomputed: (units: [CompositionUnit], path: [Candidate], alternatives: [Candidate])?
        if isKeyLevelCorrectionEnabled && !keyCorrectionSuspended {
            let decoded = decodeWithKeyCorrection()
            compositionUnits = decoded.units
            if let rejected = decoded.rejected, !tokens.contains(where: \.isLiteral) {
                let decision = contextDecision(rejected: rejected, units: decoded.units)
                compositionUnits = decision.units
                rejectedCorrectionCandidate = decision.offered
                precomputed = decision.path
            }
        } else {
            compositionUnits = typedUnits
        }
        syllables = compositionUnits.compactMap(\.syllable)
        if compositionUnits.isEmpty {
            sessionAssembledReadings.removeAll()
            sessionAssembledSurfaces.removeAll()
        }
        if !preservingAlternativesAnchor {
            alternativesAnchor = nil
        }
        alternativesCache = nil
        if let precomputed, precomputed.units == compositionUnits {
            engine.setUnits(compositionUnits, precomputed: precomputed.path, alternatives: precomputed.alternatives)
        } else {
            engine.setUnits(compositionUnits)
        }
    }

    /// 依按鍵解碼（照打優先，含觸點代價）切出組字單位；`rejected` 為最後一段注音未採用的修正結果
    private func decodeWithKeyCorrection() -> (units: [CompositionUnit], rejected: KeyLatticeDecoder.Result?) {
        let decoder = keyDecoder
        var rejected: KeyLatticeDecoder.Result?
        // 各段連續注音依序對應 `tokens` 中的注音按鍵，按順序取出各段的觸點
        let zhuyinTouches = touchModel == nil ? [] : zip(tokens, keys.touches).filter { !$0.0.isLiteral }.map(\.1)
        var touchCursor = 0
        let model = touchModel
        let baseCost = decoder.editCosts.substitution
        let units = CompositionUnit.units(from: tokens) { keys in
            var substitutionCosts: KeyLatticeDecoder.SubstitutionCosts?
            if let model, touchCursor + keys.count <= zhuyinTouches.count {
                let touches = Array(zhuyinTouches[touchCursor..<(touchCursor + keys.count)])
                if touches.contains(where: { $0 != nil }) {
                    substitutionCosts = model.substitutionCosts(keys: keys, touches: touches, base: baseCost)
                }
            }
            touchCursor += keys.count
            let resolved = decoder.resolve(keys: keys, substitutionCosts: substitutionCosts)
            rejected = resolved.rejectedCorrection
            return decoder.syllables(for: resolved.best, keys: keys)
        }
        return (units, rejected)
    }

    /// 游標前已送出文字結尾、bigram 有資料的最長詞（只看結尾連續的漢字；結尾是標點、英數或沒有前文時為 nil）
    private func precedingContextWord() -> String? {
        guard isPrecedingContextEnabled, let bigram = engine.bigram else { return nil }
        let tail = String(committedHistory.suffix(Self.maxPrecedingContextLength))
        if let cached = precedingContextLookup, cached.tail == tail { return cached.word }
        let han = Array(tail.reversed().prefix { Self.isHan($0) }.reversed())
        var word: String?
        for length in stride(from: han.count, through: 1, by: -1) {
            let candidate = String(han.suffix(length))
            if bigram.successors(of: candidate) != nil {
                word = candidate
                break
            }
        }
        precedingContextLookup = (tail, word)
        return word
    }

    private static func isHan(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1 else { return false }
        switch scalar.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3134F: return true
        default: return false
        }
    }

    /// 外部變動（點選別處、換欄位）後以宿主回報的游標前文字取代送出紀錄，避免拿別處的文字當前文；
    /// `text` 為 nil 表示讀不到前文
    public func replaceCommittedHistory(with text: String?) {
        // 語言模型選字看最後 40 字（bigram 前文只看結尾 4 字，不受影響）
        let keep = max(Self.maxPrecedingContextLength * 4, NeuralReranker.contextLength)
        committedHistory = text.map { String($0.suffix(keep)) } ?? ""
    }

    /// 照打優先未採用的修正讀音，以選字引擎（含 bigram 的整句分數）重算；扣掉誤差代價後仍明顯勝過照打時改採修正讀音，
    /// 照打的整句改列第 2 候選（例如 ㄊㄠˉㄒㄩㄢˇ：照打「濤選」遠不如「挑選」常見）。
    /// 回傳採用的組字單位、另外列出的整句候選（未改採時為修正整句，改採時為照打整句），以及比較時已算好的整句結果
    private func contextDecision(
        rejected correction: KeyLatticeDecoder.Result, units: [CompositionUnit]
    ) -> (units: [CompositionUnit], offered: Candidate,
          path: (units: [CompositionUnit], path: [Candidate], alternatives: [Candidate])?) {
        let offered = Candidate(
            surface: correction.text,
            reading: correction.segments.map(\.reading).joined(separator: "-"),
            startIndex: 0,
            spanLength: units.count,
            score: correction.score,
            isFullSentencePrediction: true
        )
        guard let margin = keyDecoder.editCosts.contextMargin else { return (units, offered, nil) }
        let correctedUnits = correction.segments.flatMap(\.syllables).map(CompositionUnit.syllable)
        // 有按鍵無法成為音節（以原按鍵保底）時不比較
        guard correction.segments.allSatisfy({ !$0.syllables.isEmpty }),
              correctedUnits != units else { return (units, offered, nil) }
        // 只有一個未按聲調的音節時沒有上下文可佐證，不改（ㄉㄠ 不改成「的」）。
        // 2026-11-10 起結尾音節可改（ㄖㄢㄌㄡ→然後、ㄊㄧㄍㄨㄤ→提供）：實機重播第 1 候選 70.02%→71.05%，評測不變
        if units.count == 1, units[0].syllable?.hasExplicitTone == false {
            return (units, offered, nil)
        }
        let typed = engine.bestPath(for: units)
        let corrected = engine.bestPath(for: correctedUnits)
        guard corrected.score + correction.editCost - typed.score >= margin else {
            return (units, offered, (units, typed.segments, typed.alternatives))
        }
        let typedCandidate = Candidate(
            surface: typed.segments.map(\.surface).joined(),
            reading: typed.segments.map(\.reading).joined(separator: "-"),
            startIndex: 0,
            spanLength: units.count,
            score: typed.score,
            isFullSentencePrediction: true
        )
        return (correctedUnits, typedCandidate, (correctedUnits, corrected.segments, corrected.alternatives))
    }

    /// 組字中加入一個英數字元：接在既有英數段後即延長該段，否則開新英數段（新單位受硬上限約束）
    private func appendLiteral(_ literal: Character) -> InputEffect {
        if let cursor = editCursor {
            return insertTokenAtCursor(.literal(literal), at: cursor, touch: nil)
        }
        let opensNewUnit = tokens.last?.isLiteral != true
        if opensNewUnit && compositionUnits.count >= compositionLimits.hardSyllableLimit {
            // 已達硬上限：先送出整句最佳組字，未組字狀態下英數字元直接輸出
            let composed = consumeComposing()
            let combined = composed + String(literal)
            committedHistory.append(combined)
            return .insertText(combined)
        }
        keys.append(.literal(literal), touch: nil)
        syncSyllablesToEngine()
        return autoCommitStableLeadingSegmentIfNeeded()
    }

    /// 取出目前整句最佳組字並清空組字區。只學習使用者明確點選的候選詞，因此這裡不寫入學習庫。
    private func consumeComposing() -> String {
        engine.prepareComposedSegments()
        var composed = engine.composedText
        if let top = singleUnitTopCandidate() {
            composed = top.surface
        } else if let winner = neuralRerankWinner() {
            // 語言模型選字換上的第 1 候選：與候選列一致
            composed = winner.surface
        } else if let promoted = promotedResegmentedCandidate(over: engine.candidatesAtCursor().first,
                                                           ranked: rankedResegmentedAbbreviations().map(\.candidate)) {
            // 候選列第 1 個是升上來的拆音節簡拼詞時，直接送出（按標點等）也送它，與候選列一致。
            // 與 `candidates` 的差別：那裡以插入修正整句後的清單第 1 個比較（清單本來為空時會是修正整句），這裡以引擎第 1 候選比較
            composed = promoted.surface
        }
        resetComposing()
        return composed
    }

    // MARK: - 組字長度上限

    private func resetLeadingSegmentTracking() {
        leadingSegmentSignature = nil
        leadingSegmentStableCount = 0
    }

    /// 每次改變組字內容的按鍵後，記錄最佳路徑首段是否與上一次相同。
    /// 每次按鍵至多增加 1 個音節，因此只需在音節數接近軟上限時才追蹤，短句不必每鍵解碼。
    private func observeLeadingSegment() {
        let trackingFloor = compositionLimits.softSyllableLimit
            - min(compositionLimits.stableKeyPressCount, compositionLimits.softSyllableLimit)
        guard compositionUnits.count > trackingFloor else {
            resetLeadingSegmentTracking()
            return
        }
        engine.prepareComposedSegments()
        guard let first = engine.composedSegments.first else {
            resetLeadingSegmentTracking()
            return
        }
        let signature = LeadingSegmentSignature(surface: first.surface, spanLength: first.spanLength)
        if signature == leadingSegmentSignature {
            leadingSegmentStableCount += 1
        } else {
            leadingSegmentSignature = signature
            leadingSegmentStableCount = 1
        }
    }

    /// 音節數超過軟上限，且首段已連續 `stableKeyPressCount` 次按鍵維持不變時，自動送出首段（不寫入學習庫），其餘音節繼續組字
    private func autoCommitStableLeadingSegmentIfNeeded() -> InputEffect {
        observeLeadingSegment()
        guard compositionUnits.count > compositionLimits.softSyllableLimit,
              leadingSegmentStableCount >= compositionLimits.stableKeyPressCount,
              let first = engine.composedSegments.first,
              first.spanLength > 0,
              first.spanLength < compositionUnits.count,
              !first.surface.contains(where: { BopomofoSymbol.isValid(String($0)) }) else {
            return .none
        }

        // 自動送出的首段並非使用者點選，之後不得與先前點選的分段組合學習
        sessionAssembledReadings.removeAll()
        sessionAssembledSurfaces.removeAll()
        // 首段之後緊接的英數段一併送出，讓組字區不以英數段開頭
        var insertedText = first.surface
        var remainingUnits = Array(compositionUnits.dropFirst(first.spanLength))
        while case .literal(let text)? = remainingUnits.first {
            insertedText += text
            remainingUnits.removeFirst()
        }
        replaceTokens(CompositionUnit.tokens(from: remainingUnits))
        syncSyllablesToEngine()
        resetLeadingSegmentTracking()
        committedHistory.append(insertedText)
        return .insertText(insertedText)
    }

    /// 已達硬上限（英數段算 1 個單位）且下一個注音符號會形成新單位時，先送出整句最佳組字，再以該符號開始新的組字
    private func commitWholeCompositionIfHardCapReached(appending token: CompositionToken) -> InputEffect? {
        guard compositionUnits.count >= compositionLimits.hardSyllableLimit else { return nil }
        let tentative = CompositionUnit.units(from: tokens + [token])
        guard tentative.count > compositionLimits.hardSyllableLimit else { return nil }

        let composed = consumeComposing()
        keys.append(token, touch: pendingTouch)
        syncSyllablesToEngine()
        observeLeadingSegment()
        guard !composed.isEmpty else { return InputEffect.none }
        committedHistory.append(composed)
        return .insertText(composed)
    }

    private func commitDirectText(_ text: String) -> InputEffect {
        committedHistory.append(text)
        return .insertText(text)
    }

    private func resolvePairedQuotationIfNeeded(_ text: String) -> String {
        guard let pair = Self.quotePairs[text] else {
            return text
        }
        let isCurrentlyOpen = openQuoteStates[pair.open] ?? false
        openQuoteStates[pair.open] = !isCurrentlyOpen
        return isCurrentlyOpen ? pair.close : pair.open
    }
}

// MARK: - 目前音節替代讀音（展開候選面板左欄）

extension InputSessionController {
    /// 替代讀音清單上限（含原輸入）；面板一次顯示 5 格，其餘可捲動
    public static let maxSyllableAlternatives = 10

    /// 目前音節在 `compositionUnits` 中的索引：第一個注音音節；無注音音節時為 nil
    public var currentSyllableUnitIndex: Int? {
        guard isComposing else { return nil }
        return compositionUnits.firstIndex { !$0.isLiteral }
    }

    /// 目前音節的替代讀音（至多 `maxSyllableAlternatives` 筆）：原輸入 ▸ 台灣常見近似音 ▸ 4x10 實體鄰鍵（含上下相鄰，
    /// 依該讀音最常用字的詞頻由高到低），已去重，並略過以該讀音單獨查詞庫沒有任何詞條的項目。
    /// 套用替代讀音後清單維持以原輸入為基準，`isCurrent` 標示目前採用者。
    public var currentSyllableAlternatives: [SyllableAlternative] {
        if let cached = alternativesCache { return cached }
        guard let index = currentSyllableUnitIndex,
              let current = compositionUnits[index].syllable else { return [] }

        let original: BopomofoSyllable
        if let anchor = alternativesAnchor, anchor.unitIndex == index {
            original = anchor.original
        } else {
            // 以實際按鍵的讀音為基準；自動修正後的讀音（若不同）列在清單中並標為目前採用
            let typed = typedUnits.count == compositionUnits.count ? typedUnits[index].syllable : nil
            original = typed ?? current
            alternativesAnchor = (index, original)
        }

        // 自動修正的讀音（可能來自漏按、多按而非鄰鍵）緊接在原輸入之後；使用者自選的替代讀音則留在原位置
        let autoCorrected = current != original && !keyCorrectionSuspended
        var seen: Set<String> = [original.displayString]
        if autoCorrected { seen.insert(current.displayString) }
        var phonetic: [SyllableAlternative] = []
        var spatial: [(alternative: SyllableAlternative, score: Double)] = []
        for (alternative, kind) in FuzzyZhuyinExpander.syllableAlternatives(for: original) {
            guard seen.insert(alternative.displayString).inserted,
                  unitsReplacingSyllable(at: index, with: alternative) != nil,
                  let best = engine.lexicon.entriesMatchingSyllables(
                      [alternative.displayString],
                      fuzzyConfig: .disabled
                  ).first else { continue }
            let item = SyllableAlternative(syllable: alternative, kind: kind, isCurrent: alternative == current)
            if kind == .phonetic {
                phonetic.append(item)
            } else {
                spatial.append((item, best.score))
            }
        }
        // 同分維持鄰鍵原順序（聲母、韻母、介音）
        let rankedSpatial = spatial.enumerated()
            .sorted { $0.element.score != $1.element.score ? $0.element.score > $1.element.score : $0.offset < $1.offset }
            .map(\.element.alternative)
        var head = [SyllableAlternative(syllable: original, kind: .original, isCurrent: original == current)]
        if autoCorrected {
            head.append(SyllableAlternative(syllable: current, kind: .spatial, isCurrent: true))
        }
        let list = head + (phonetic + rankedSpatial).prefix(Self.maxSyllableAlternatives - head.count)
        alternativesCache = list
        return list
    }

    /// 以替代讀音改寫目前音節的按鍵（如同使用者重新輸入該音節），重算候選詞；
    /// 回傳 `.none`，呼叫端應依 `rawBopomofoStream` 更新 marked text 並重新讀取候選詞。
    /// 傳入的項目必須來自目前的 `currentSyllableAlternatives`，否則不動作。
    @discardableResult
    public func applySyllableAlternative(_ alternative: SyllableAlternative) -> InputEffect {
        selectionUndoStack.removeAll()
        let available = currentSyllableAlternatives
        guard let index = currentSyllableUnitIndex,
              available.contains(where: { $0.syllable == alternative.syllable }),
              let newUnits = unitsReplacingSyllable(at: index, with: alternative.syllable) else {
            return .none
        }
        associatedCandidates.removeAll()
        guard newUnits != compositionUnits else { return .none }
        replaceTokens(CompositionUnit.tokens(from: newUnits))
        keyCorrectionSuspended = true
        syncSyllablesToEngine(preservingAlternativesAnchor: true)
        resetLeadingSegmentTracking()
        return .none
    }

    /// 將指定音節換成替代讀音後的解碼單位；若改寫後重新切分會與相鄰音節合併或拆開（例如 ㄗ ㄧ → ㄗㄨ 被併入）則回傳 nil
    private func unitsReplacingSyllable(at index: Int, with syllable: BopomofoSyllable) -> [CompositionUnit]? {
        var units = compositionUnits
        units[index] = .syllable(syllable)
        let reparsed = CompositionUnit.units(from: CompositionUnit.tokens(from: units))
        return reparsed == units ? units : nil
    }
}
