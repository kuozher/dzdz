import Foundation

public struct Candidate: Equatable, Hashable, Sendable {
    /// 候選的來源（語言模型選字的整合層特徵用；以前以分數 1000／+500 的哨兵值辨認，學過的長詞分數可能超過門檻而被誤判）
    public enum Origin: UInt8, Sendable {
        case ordinary
        /// 整句組字結果（候選列第 1，分數固定 1000）
        case composedSentence
        /// 學過、讀音涵蓋整段組字的詞（學習分數 +500）
        case learnedWhole
    }

    public let surface: String
    public let reading: String
    public let startIndex: Int
    public let spanLength: Int
    public let score: Double
    public let isFullSentencePrediction: Bool
    public let origin: Origin

    public init(
        surface: String,
        reading: String,
        startIndex: Int,
        spanLength: Int,
        score: Double,
        isFullSentencePrediction: Bool = false,
        origin: Origin = .ordinary
    ) {
        self.surface = surface
        self.reading = reading
        self.startIndex = startIndex
        self.spanLength = spanLength
        self.score = score
        self.isFullSentencePrediction = isFullSentencePrediction
        self.origin = origin
    }
}

/// 純 Swift 實作之 Gramambular 2 風格整句組字引擎（ReadingGrid + DAG Viterbi 動態規劃解碼）
public struct GramambularEngine: Sendable {
    public let lexicon: LexiconStore
    public let learningStore: UserLearningStore
    /// 同音消歧 bigram；nil 時整句解碼只用單詞頻率
    public let bigram: BigramModel?
    public let maxSpanLength: Int
    public var fuzzyConfig: FuzzyZhuyinConfig {
        didSet { segmentCache = nil }
    }

    /// 各解碼單位的顯示字串：注音音節為輸入讀音，英數段為原文字
    public private(set) var syllables: [String] = []
    /// 各單位是否為英數段（硬邊界：任何詞彙都不得跨越，整段直接作為自身的唯一候選）
    private var literalFlags: [Bool] = []
    /// 各注音單位所在連續注音段的結束位置（不含）；英數段位置為自身 + 1
    private var runEnds: [Int] = []
    /// 組字前方已送出文字的最後一個詞（bigram 的前詞，例如送出「明天」後打 ㄗㄞ 偏向「再」）；nil 表示沒有前文。
    /// 只影響整句解碼的第一個詞，由 `InputSessionController` 在組字開始時設定
    public var leadingContext: String? {
        didSet { if leadingContext != oldValue { segmentCache = nil } }
    }

    /// Viterbi 分段結果快取：音節或模糊設定變動時失效，由 `prepareComposedSegments()` 延遲重算；
    /// 另記錄學習庫版本，學習內容在外部變動後自動改為即時重算，排序結果與未快取時完全一致。
    private var segmentCache: (learningGeneration: UInt64, segments: [Candidate], alternatives: [Candidate])?
    /// 跨按鍵沿用的詞段候選（逐鍵輸入時前面的詞段查詢幾乎全數重複）；複本（`bestPath(for:)`）共用同一份
    private let sliceCache = SliceCandidateCache()
    /// 最近幾次整句解碼的各位置路徑；新的解碼單位與其中一次前段相同時，只從變動處往後重算
    private let pathCache = PathStateCache()

    /// 每個位置保留的路徑數（bigram 需要知道前詞；不同前詞的路徑各自保留）
    private static let beamWidth = 16
    /// 同一個最後詞最多保留幾條路徑（前段不同），整句候選才有多樣性
    private static let pathsPerLastWord = 2
    /// 每段音節分數前幾名的詞都進詞圖（第 1 名以外不套 bigram 加成）。只放第 1 名時，該段第 1 名錯了，
    /// 含正確詞的整句就組不出來，語言模型選字也挑不到。
    /// 2026-11-21 以實機重播（11/18 前 9,143 次組字，後 40% 測試）比較 束寬 8／16／32 × 每最後詞 1／2／4 × 每段 1／2／3 詞：
    /// 引擎第 1 72.03→72.91%；加語言模型選字 76.00→77.72%（束寬 32、每最後詞 4 條 77.83%，但 Mac 每鍵 p95 多一倍）
    private static let wordsPerSlice = 3

    public init(
        lexicon: LexiconStore,
        learningStore: UserLearningStore = UserLearningStore(),
        bigram: BigramModel? = nil,
        maxSpanLength: Int = 6,
        fuzzyConfig: FuzzyZhuyinConfig = .default
    ) {
        self.lexicon = lexicon
        self.learningStore = learningStore
        self.bigram = bigram
        self.maxSpanLength = maxSpanLength
        self.fuzzyConfig = fuzzyConfig
    }

    public mutating func setSyllables(_ newSyllables: [String]) {
        applyUnits(newSyllables, literalFlags: Array(repeating: false, count: newSyllables.count))
    }

    /// 設定混合注音與英數段的解碼單位；英數段為硬邊界，各段注音獨立解碼後串接
    public mutating func setUnits(_ units: [CompositionUnit]) {
        applyUnits(units.map(\.displayString), literalFlags: units.map(\.isLiteral))
    }

    /// 設定解碼單位並直接採用先前以 `bestPath(for:)` 算好的整句結果，省去重算
    public mutating func setUnits(_ units: [CompositionUnit], precomputed path: [Candidate], alternatives: [Candidate]) {
        setUnits(units)
        if !units.isEmpty {
            segmentCache = (learningStore.generation, path, alternatives)
        }
    }

    /// 該位置是否為英數段
    /// 是否含任何英數段
    public var containsLiteralUnits: Bool {
        literalFlags.contains(true)
    }

    /// 某跨度內是否含英數段
    public func spanContainsLiteral(startIndex: Int, spanLength: Int) -> Bool {
        let lower = max(0, startIndex)
        let upper = min(literalFlags.count, startIndex + spanLength)
        guard lower < upper else { return false }
        return literalFlags[lower..<upper].contains(true)
    }

    private mutating func applyUnits(_ newSyllables: [String], literalFlags newFlags: [Bool]) {
        self.syllables = newSyllables
        self.literalFlags = newFlags
        var ends = Array(repeating: 0, count: newSyllables.count)
        var index = newSyllables.count - 1
        while index >= 0 {
            if newFlags[index] || index + 1 >= newSyllables.count || newFlags[index + 1] {
                ends[index] = index + 1
            } else {
                ends[index] = ends[index + 1]
            }
            index -= 1
        }
        self.runEnds = ends
        segmentCache = nil
    }

    /// 清掉跨組字沿用的計算快取（記憶體警告用）；目前組字的結果保留，之後的查詢照常重算，結果不變
    func releaseCaches() {
        sliceCache.removeAll()
        pathCache.removeAll()
    }

    public mutating func clear() {
        syllables.removeAll()
        literalFlags.removeAll()
        runEnds.removeAll()
        segmentCache = nil
        sliceCache.removeAll()
        pathCache.removeAll()
    }

    /// 由 Viterbi 最佳路徑解出的分段結果（每次狀態變動只計算一次）
    public var composedSegments: [Candidate] {
        guard !syllables.isEmpty else { return [] }
        if let cache = segmentCache, cache.learningGeneration == learningStore.generation {
            return cache.segments
        }
        return decodeBestPath().segments
    }

    /// 若快取失效則重算一次 Viterbi 分段並存入快取；同一狀態下後續讀取 `composedSegments`、
    /// `composedText` 與 `candidatesAtCursor()` 皆直接沿用，不重複解碼。
    public mutating func prepareComposedSegments() {
        guard !syllables.isEmpty else {
            segmentCache = nil
            return
        }
        let generation = learningStore.generation
        if let cache = segmentCache, cache.learningGeneration == generation { return }
        let decoded = decodeBestPath()
        segmentCache = (generation, decoded.segments, decoded.alternatives)
    }

    /// 整句解碼最後保留的各條整句（分數高到低，含最佳路徑），供語言模型選字挑選；
    /// 須先 `prepareComposedSegments()`，快取失效時回傳空陣列
    public var sentenceAlternatives: [Candidate] {
        guard let cache = segmentCache, cache.learningGeneration == learningStore.generation else { return [] }
        return cache.alternatives
    }

    /// 以另一組解碼單位重算整句最佳路徑與分數，不改變引擎狀態；供比較照打與修正讀音
    public func bestPath(for units: [CompositionUnit]) -> (segments: [Candidate], score: Double, alternatives: [Candidate]) {
        var copy = self
        copy.setUnits(units)
        return units.isEmpty ? ([], 0, []) : copy.decodeBestPath()
    }

    /// Viterbi 路徑上的一個狀態：到此位置為止的最佳分數、最後一個詞（bigram 的前詞）與回溯指標
    fileprivate struct PathState {
        let score: Double
        let candidate: Candidate?
        /// 前一個狀態在 `states[candidate.startIndex]` 中的位置
        let previousIndex: Int
    }

    /// 整句解碼：每個位置依「最後一個詞」保留至多 `beamWidth` 條路徑，讓 bigram 能依前詞改選同音詞。
    /// 節點分數：bigram 加成後的分數與原分數取較高者（見 `BigramModel.score`）。沒有 bigram 時等同只留最佳一條路徑。
    private func decodeBestPath() -> (segments: [Candidate], score: Double, alternatives: [Candidate]) {
        let n = syllables.count
        var states: [[PathState]] = Array(repeating: [], count: n + 1)
        // 起點帶前文的詞：第一個詞也依前詞套用 bigram（回溯在位置 0 停止，前文不會出現在結果中）
        let contextCandidate = leadingContext.map {
            Candidate(surface: $0, reading: "", startIndex: 0, spanLength: 0, score: 0)
        }
        states[0] = [PathState(score: 0.0, candidate: contextCandidate, previousIndex: -1)]
        var successorCache: [String: BigramModel.Successors?] = [:]
        let generation = learningStore.generation

        // 沿用前段：位置 0…reusedUpTo 的路徑與先前某次解碼完全相同（只取決於更前面的音節），
        // 只需重跑能延伸到 reusedUpTo 之後的起點；推入順序與完整重算相同，結果一致
        var reusedUpTo = -1
        if let reused = pathCache.longestReusablePrefix(
               syllables: syllables, literalFlags: literalFlags, generation: generation, fuzzy: fuzzyConfig,
               context: leadingContext
           ) {
            reusedUpTo = reused.upTo
            for position in 0...reused.upTo { states[position] = reused.states[position] }
        }
        let firstStart = reusedUpTo < 0 ? 0 : max(0, reusedUpTo - maxSpanLength + 1)

        func push(_ state: PathState, at position: Int) {
            if position <= reusedUpTo { return }
            let surface = state.candidate?.surface ?? ""
            // 同一個最後詞已有 pathsPerLastWord 條時，只取代其中最差的
            var sameCount = 0
            var sameWorst = -1
            for index in states[position].indices where (states[position][index].candidate?.surface ?? "") == surface {
                sameCount += 1
                if sameWorst < 0 || states[position][index].score < states[position][sameWorst].score { sameWorst = index }
            }
            if sameCount >= Self.pathsPerLastWord {
                if state.score > states[position][sameWorst].score { states[position][sameWorst] = state }
                return
            }
            if states[position].count < Self.beamWidth {
                states[position].append(state)
            } else if let worst = states[position].indices.min(by: { states[position][$0].score < states[position][$1].score }),
                      state.score > states[position][worst].score {
                states[position][worst] = state
            }
        }

        for start in firstStart..<n {
            let incoming = states[start]
            guard !incoming.isEmpty else { continue }
            // 沒有 bigram 時只需延伸最佳路徑（與舊版單一路徑 Viterbi 結果相同）
            let extendable: [Int] = bigram == nil
                ? [incoming.indices.max(by: { incoming[$0].score < incoming[$1].score })!]
                : Array(incoming.indices)

            // 英數段為硬邊界：所有路徑都必須以原文字通過，等同各段注音獨立解碼後串接
            if literalFlags[start] {
                let literal = literalCandidate(at: start)
                for i in extendable {
                    push(PathState(score: incoming[i].score, candidate: literal, previousIndex: i), at: start + 1)
                }
                continue
            }

            let maxLen = min(maxSpanLength, runEnds[start] - start)
            for span in 1...maxLen {
                let end = start + span
                let slice = Array(syllables[start..<end])
                let entry = rankedCandidatesForSlice(slice, startIndex: start, spanLength: span)
                guard let top = entry.first else {
                    if span == 1 {
                        let rawFallback = Candidate(
                            surface: slice[0],
                            reading: slice[0],
                            startIndex: start,
                            spanLength: 1,
                            score: ScoringConstants.rawSyllableFallbackScore
                        )
                        for i in extendable {
                            let total = incoming[i].score + rawFallback.score + ScoringConstants.segmentTransitionPenalty
                            push(PathState(score: total, candidate: rawFallback, previousIndex: i), at: end)
                        }
                    }
                    continue
                }
                let lengthBonus = Double(span - 1) * ScoringConstants.lengthBonusPerSyllable + ScoringConstants.segmentTransitionPenalty

                for i in extendable {
                    var best = top
                    var bestScore = top.score
                    if let bigram, let previous = incoming[i].candidate?.surface {
                        let successors: BigramModel.Successors?
                        if let cached = successorCache[previous] {
                            successors = cached
                        } else {
                            successors = bigram.successors(of: previous)
                            successorCache[previous] = successors
                        }
                        if let successors {
                            // 候選依分數由高到低：加上這個前詞的最大加成仍贏不了目前最佳者，之後的也不可能贏
                            let bound = bigram.boost * successors.maxStrength
                            for candidate in entry {
                                if candidate.score + bound <= bestScore { break }
                                guard let strength = successors.strength(of: candidate.surface) else { continue }
                                let score = bigram.score(unigramScore: candidate.score, strength: strength)
                                if score > bestScore {
                                    bestScore = score
                                    best = candidate
                                }
                            }
                        }
                    }
                    let total = incoming[i].score + bestScore + lengthBonus
                    push(PathState(score: total, candidate: best.placed(at: start), previousIndex: i), at: end)
                    for other in entry.prefix(Self.wordsPerSlice) where other.surface != best.surface {
                        push(PathState(score: incoming[i].score + other.score + lengthBonus,
                                       candidate: other.placed(at: start), previousIndex: i), at: end)
                    }
                }
            }
        }

        pathCache.store(states, syllables: syllables, literalFlags: literalFlags, generation: generation, fuzzy: fuzzyConfig,
                        context: leadingContext)
        // 分數高到低；同分依推入順序，結果固定
        let ordered = states[n].indices.sorted {
            states[n][$0].score != states[n][$1].score ? states[n][$0].score > states[n][$1].score : $0 < $1
        }
        guard let finalIndex = ordered.first else { return ([], -.infinity, []) }
        func backtrack(_ finalIndex: Int) -> [Candidate] {
            var segments: [Candidate] = []
            var position = n
            var index = finalIndex
            while position > 0, let candidate = states[position][index].candidate {
                segments.append(candidate)
                index = states[position][index].previousIndex
                position = candidate.startIndex
            }
            return segments.reversed()
        }
        let alternatives = ordered.map { index -> Candidate in
            let segments = backtrack(index)
            return Candidate(surface: segments.map(\.surface).joined(), reading: segments.map(\.reading).joined(separator: "-"),
                             startIndex: 0, spanLength: n, score: 0, isFullSentencePrediction: true)
        }
        return (backtrack(finalIndex), states[n][finalIndex].score, alternatives)
    }

    /// 整句最佳預測文字
    public var composedText: String {
        composedSegments.map(\.surface).joined()
    }

    /// 取得目前游標處（與整句首選）的候選詞清單（絕不將單純注音符號列入候選字）
    public func candidatesAtCursor(at cursorOverride: Int? = nil) -> [Candidate] {
        guard !syllables.isEmpty else { return [] }
        let n = syllables.count
        let cursor = min(max(0, cursorOverride ?? 0), n - 1)

        // 游標位於英數段時，唯一候選就是原文字
        if literalFlags[cursor] {
            return [literalCandidate(at: cursor)]
        }
        let hasLiterals = containsLiteralUnits

        var list: [Candidate] = []
        var seenSurfaces = Set<String>()

        // 0. 若游標在 0，優先將符合完整音節長度的個人學習詞彙置於最前（如多次選擇的「台北市」、「閉門思過」）
        if cursor == 0 && !hasLiterals {
            let fullLearned = learningStore.learnedEntries(matchingSyllables: syllables)
            for item in fullLearned where seenSurfaces.insert(item.surface).inserted {
                list.append(
                    Candidate(
                        surface: item.surface,
                        reading: item.reading,
                        startIndex: 0,
                        spanLength: n,
                        score: item.score + 500.0,
                        isFullSentencePrediction: n > 1,
                        origin: .learnedWhole
                    )
                )
            }
        }

        // 1. 若目前為多音節且游標在 0，將整句 Viterbi 組字結果置於前段候選詞（排除含未匹配注音符號之組合）
        let segs = composedSegments
        let fullSentence = segs.map(\.surface).joined()
        let containsRawBopomofo = fullSentence.contains { BopomofoSymbol.isValid(String($0)) }
        if n > 1 && cursor == 0 && !fullSentence.isEmpty && !containsRawBopomofo {
            let fullReading = segs.map(\.reading).joined(separator: "-")
            let fullCandidate = Candidate(
                surface: fullSentence,
                reading: fullReading,
                startIndex: 0,
                spanLength: n,
                score: 1000.0,
                isFullSentencePrediction: true,
                origin: .composedSentence
            )
            // 整句組字結果排第 1（在學過的整段詞之前）：組字結果已含學習加分，與按標點直接送出的文字一致。
            // 否則讀音完全相容的學過詞（比一 ㄅㄧˇ-ㄧ）會壓過靠介音簡拼對上、選得更多的組字結果（ㄅㄧㄧ 必要）
            if seenSurfaces.insert(fullSentence).inserted {
                list.insert(fullCandidate, at: 0)
            } else if let index = list.firstIndex(where: { $0.surface == fullSentence }), index > 0 {
                list.insert(list.remove(at: index), at: 0)
            }
        }

        let maxLen = min(maxSpanLength, runEnds[cursor] - cursor)

        // 2. 優先排出標準詞組（由長到短 span >= 2，不套用模糊與鄰鍵容錯），確保完整詞組優先出現
        if maxLen >= 2 {
            for span in stride(from: maxLen, through: 2, by: -1) {
                let slice = Array(syllables[cursor..<(cursor + span)])
                let exactMatches = scoredCandidatesForSlice(
                    slice,
                    startIndex: cursor,
                    spanLength: span,
                    fuzzyOverride: .disabled
                )
                for cand in exactMatches where seenSurfaces.insert(cand.surface).inserted {
                    list.append(cand)
                }
            }
        }

        // 3. 次優先排出近似音與聲調容錯詞組（span >= 2；鄰鍵誤觸由按鍵層級解碼處理）
        if maxLen >= 2 && fuzzyConfig.isAnyEnabled {
            // 沿用預設懲罰值（與移除查詢期鄰鍵前的行為一致）
            let phoneticOnlyConfig = FuzzyZhuyinConfig(
                enablePhoneticFuzzy: fuzzyConfig.enablePhoneticFuzzy,
                enableToneErrorTolerance: fuzzyConfig.enableToneErrorTolerance
            )
            for span in stride(from: maxLen, through: 2, by: -1) {
                let slice = Array(syllables[cursor..<(cursor + span)])
                let phoneticMatches = scoredCandidatesForSlice(
                    slice,
                    startIndex: cursor,
                    spanLength: span,
                    fuzzyOverride: phoneticOnlyConfig
                )
                for cand in phoneticMatches where seenSurfaces.insert(cand.surface).inserted {
                    list.append(cand)
                }
            }
        }

        // 4. 最後排出單字候選（span == 1，同樣先標準讀音、再模糊容錯）
        let singleSlice = [syllables[cursor]]
        let exactSingle = scoredCandidatesForSlice(
            singleSlice,
            startIndex: cursor,
            spanLength: 1,
            fuzzyOverride: .disabled
        )
        for cand in exactSingle where seenSurfaces.insert(cand.surface).inserted {
            list.append(cand)
        }
        if fuzzyConfig.isAnyEnabled {
            let fuzzySingle = scoredCandidatesForSlice(
                singleSlice,
                startIndex: cursor,
                spanLength: 1,
                fuzzyOverride: fuzzyConfig
            )
            for cand in fuzzySingle where seenSurfaces.insert(cand.surface).inserted {
                list.append(cand)
            }
        }

        return list
    }

    private func literalCandidate(at index: Int) -> Candidate {
        Candidate(
            surface: syllables[index],
            reading: syllables[index],
            startIndex: index,
            spanLength: 1,
            score: 0.0
        )
    }

    /// 某跨度的候選（分數由高到低）：有標準讀音詞條時只用標準讀音，否則才用模糊與鄰鍵容錯
    /// 整句解碼用：回傳的候選 `startIndex` 一律為 0（快取共用），選中後再以 `placed(at:)` 設定位置
    private func rankedCandidatesForSlice(
        _ slice: [String],
        startIndex: Int,
        spanLength: Int
    ) -> SliceCandidateCache.Entry {
        let isWholeInput = startIndex == 0 && spanLength == syllables.count
        let exact = cachedSliceEntry(slice, isWholeInput: isWholeInput, fuzzy: .disabled)
        guard exact.isEmpty, fuzzyConfig.isAnyEnabled else { return exact }
        return cachedSliceEntry(slice, isWholeInput: isWholeInput, fuzzy: fuzzyConfig)
    }

    /// 詞庫沒有、只存在學習庫的詞（例如舊詞庫版本學到的詞）在組句時的底分（約為罕用詞）
    static let learnedOnlyBaseScore = -6.0

    private func scoredCandidatesForSlice(
        _ slice: [String],
        startIndex: Int,
        spanLength: Int,
        fuzzyOverride: FuzzyZhuyinConfig? = nil
    ) -> [Candidate] {
        let isWholeInput = startIndex == 0 && spanLength == syllables.count
        let list = cachedSliceCandidates(slice, isWholeInput: isWholeInput, fuzzy: fuzzyOverride ?? fuzzyConfig)
        return startIndex == 0 ? list : list.map { $0.placed(at: startIndex) }
    }

    /// 詞段候選（`startIndex` 為 0）。結果只取決於讀音、是否涵蓋整段輸入、模糊設定與學習庫內容，
    /// 因此以這些為鍵快取；學習庫版本變動時整批失效
    private func cachedSliceCandidates(_ slice: [String], isWholeInput: Bool, fuzzy: FuzzyZhuyinConfig) -> [Candidate] {
        cachedSliceEntry(slice, isWholeInput: isWholeInput, fuzzy: fuzzy)
    }

    private func cachedSliceEntry(_ slice: [String], isWholeInput: Bool, fuzzy: FuzzyZhuyinConfig) -> SliceCandidateCache.Entry {
        let key = SliceCandidateCache.Key(slice: slice, isWholeInput: isWholeInput, fuzzy: fuzzy)
        let generation = learningStore.generation
        if let cached = sliceCache.value(for: key, generation: generation) { return cached }
        let computed = computeSliceCandidates(slice, isWholeInput: isWholeInput, activeFuzzy: fuzzy)
        sliceCache.store(computed, for: key, generation: generation)
        return computed
    }

    private func computeSliceCandidates(_ slice: [String], isWholeInput: Bool, activeFuzzy: FuzzyZhuyinConfig) -> [Candidate] {
        let startIndex = 0
        let spanLength = slice.count
        let learned = learningStore.learnedEntries(matchingSyllables: slice)
        let lexiconEntries = lexicon.entriesMatchingSyllables(slice, fuzzyConfig: activeFuzzy)
        guard !learned.isEmpty || !lexiconEntries.isEmpty else { return [] }

        let queryKey = slice
            .map { BopomofoSyllableParser.parse($0).first?.lexiconReading ?? $0 }
            .joined(separator: "-")

        var seenSurfaces = Set<String>()
        var scored: [Candidate] = []

        // 學過的詞涵蓋整段輸入時保留大加分（同樣的輸入得到同樣的結果，點 1 次即排第 1）；
        // 只是句中一段時小幅加分（見 UserLearningStore.segmentBonus），避免學過的單字拆散多字詞
        func boost(_ reading: String, _ surface: String) -> Double {
            isWholeInput
                ? learningStore.scoreBoost(reading: reading, surface: surface)
                : learningStore.segmentBonus(reading: reading, surface: surface)
        }
        let lexiconSurfaces = Set(lexiconEntries.map(\.surface))
        for entry in learned where !lexiconSurfaces.contains(entry.surface) && seenSurfaces.insert(entry.surface).inserted {
            scored.append(
                Candidate(
                    surface: entry.surface,
                    reading: entry.reading,
                    startIndex: startIndex,
                    spanLength: spanLength,
                    score: isWholeInput ? entry.score : Self.learnedOnlyBaseScore + boost(entry.reading, entry.surface)
                )
            )
        }

        for entry in lexiconEntries where seenSurfaces.insert(entry.surface).inserted {
            let boost = max(boost(entry.reading, entry.surface), boost(queryKey, entry.surface))
            scored.append(
                Candidate(
                    surface: entry.surface,
                    reading: entry.reading,
                    startIndex: startIndex,
                    spanLength: spanLength,
                    score: entry.score + boost
                )
            )
        }

        scored.sort { $0.score > $1.score }
        return scored
    }
}

extension Candidate {
    /// 同一候選放到另一個起點
    func placed(at startIndex: Int) -> Candidate {
        startIndex == self.startIndex ? self : Candidate(
            surface: surface, reading: reading, startIndex: startIndex, spanLength: spanLength,
            score: score, isFullSentencePrediction: isFullSentencePrediction, origin: origin
        )
    }
}

/// 詞段候選的跨按鍵快取（見 `GramambularEngine.cachedSliceCandidates`）。超過上限時整批清空。
final class SliceCandidateCache: @unchecked Sendable {
    // `@unchecked Sendable`：所有可變狀態皆由 `lock` 保護。

    struct Key: Hashable {
        let slice: [String]
        let isWholeInput: Bool
        let fuzzyFlags: UInt8
        let penalties: [Double]

        init(slice: [String], isWholeInput: Bool, fuzzy: FuzzyZhuyinConfig) {
            self.slice = slice
            self.isWholeInput = isWholeInput
            self.fuzzyFlags = (fuzzy.enablePhoneticFuzzy ? 1 : 0) | (fuzzy.enableToneErrorTolerance ? 2 : 0)
            self.penalties = [fuzzy.phoneticPenalty, fuzzy.toneMismatchPenalty]
        }
    }

    static let entryBudget = 1_500

    private let lock = FastLock()
    private var generation: UInt64 = 0
    /// 一個詞段的候選（依分數由高到低）
    typealias Entry = [Candidate]

    private var entries: [Key: Entry] = [:]

    func value(for key: Key, generation: UInt64) -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        return generation == self.generation ? entries[key] : nil
    }

    func store(_ value: Entry, for key: Key, generation: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        if generation != self.generation || entries.count >= Self.entryBudget {
            entries.removeAll(keepingCapacity: true)
            self.generation = generation
        }
        entries[key] = value
    }

    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll(keepingCapacity: true)
    }

    /// 測試用：目前快取筆數
    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }
}

/// 整句解碼路徑的快取（見 `GramambularEngine.decodeBestPath`）。保留最近幾次（照打、修正讀音、目前組字）各一份。
fileprivate final class PathStateCache: @unchecked Sendable {
    // `@unchecked Sendable`：所有可變狀態皆由 `lock` 保護。

    private struct Run {
        let syllables: [String]
        let literalFlags: [Bool]
        let generation: UInt64
        let fuzzy: FuzzyZhuyinConfig
        let context: String?
        let states: [[GramambularEngine.PathState]]
    }

    static let capacity = 4

    private let lock = FastLock()
    private var runs: [Run] = []

    /// 可沿用到哪個位置（含）及該次解碼的路徑。位置 p 的路徑只取決於 p 之前的音節；
    /// 但「涵蓋整段輸入」的詞段計分不同，所以新舊組字的結尾位置不沿用
    func longestReusablePrefix(
        syllables: [String], literalFlags: [Bool], generation: UInt64, fuzzy: FuzzyZhuyinConfig, context: String?
    ) -> (upTo: Int, states: [[GramambularEngine.PathState]])? {
        lock.lock()
        defer { lock.unlock() }
        var best: (upTo: Int, states: [[GramambularEngine.PathState]])?
        for run in runs where run.generation == generation && run.fuzzy == fuzzy && run.context == context {
            var common = 0
            let limit = min(run.syllables.count, syllables.count)
            while common < limit, run.syllables[common] == syllables[common],
                  run.literalFlags[common] == literalFlags[common] {
                common += 1
            }
            var upTo = common
            if upTo == run.syllables.count && upTo == syllables.count {
                // 完全相同
            } else if upTo == run.syllables.count || upTo == syllables.count {
                upTo -= 1
            }
            if upTo >= 1, upTo > (best?.upTo ?? 0) { best = (upTo, run.states) }
        }
        return best
    }

    func store(
        _ states: [[GramambularEngine.PathState]], syllables: [String], literalFlags: [Bool],
        generation: UInt64, fuzzy: FuzzyZhuyinConfig, context: String?
    ) {
        lock.lock()
        defer { lock.unlock() }
        runs.removeAll { $0.syllables == syllables && $0.literalFlags == literalFlags && $0.context == context }
        runs.append(Run(syllables: syllables, literalFlags: literalFlags, generation: generation, fuzzy: fuzzy,
                        context: context, states: states))
        if runs.count > Self.capacity { runs.removeFirst(runs.count - Self.capacity) }
    }

    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        runs.removeAll()
    }
}
