import Foundation

/// 按鍵層級解碼的誤差代價（對數機率懲罰，皆為負值）
public struct KeyEditCosts: Equatable, Sendable {
    /// 某鍵按成實體相鄰鍵（不分聲母／介音／韻母類別，例如 ㄨ 按成正上方的 ㄧ）
    public var substitution: Double
    /// 多按一鍵（刪除該鍵後才是合法音節）
    public var deletion: Double
    /// 漏按一鍵（補上一個注音符號後才是合法音節）
    public var insertion: Double
    /// 照打但不採貪婪切法（例如把 ㄉㄨㄛˇ 切成 ㄉ＋ㄨㄛˇ）；現行引擎只走貪婪切法，其他切法視同一個誤差
    public var resegment: Double
    /// 每個詞最多容許的誤差數
    public var maxEditsPerWord: Int
    /// 含誤差的整句須比照打（含近似音、聲調容錯）的整句高出此分數才採用，
    /// 避免把近似音就能解釋的輸入改掉（例如 ㄒㄧㄥˉㄑㄧㄣˊ 應為「心情」而非多按 ㄣ 的「星期」）
    public var correctionMargin: Double
    /// 照打優先下，未採用的修正讀音以選字引擎（含 bigram 的整句分數）重算；扣掉誤差代價後仍比照打高出此分數才改採修正讀音。
    /// nil 表示不做（只用按鍵解碼器的單詞分數判斷）。
    /// 2026-10 評測（Mac release）：3 → 真實句子誤改 2.5%、打錯類別約 75%；4 → 誤改約 1%、打錯類別約 68%；6 → 誤改 0.3%、約 56%。
    /// 使用者重視照打不被改，取 4；累積實機紀錄後可依實際打錯比例再調。
    /// 2026-11 換新酷音 bigram（PMI 加成）後分數尺度改變，重新評測：3 → real_dev 誤改 0.67%（比舊版 4 還低）、
    /// 漏打介音／鄰鍵／漏按約 74～76%；4 → 誤改 0.17%，但漏打介音退到 64%；取 3
    /// 2026-11-12 以實機紀錄重播（7,957 次組字，含學習與觸點）重選：3 → 71.53%；2.5 → 71.92%（救回 42、改壞 11）；
    /// 2 → 72.21%；1.5 → 72.57%。real_dev 誤改 3 → 0.83%、2.5 → 1.67%、2 → 2.67%、1.5 → 4.33%。維護者選 2.5
    public var contextMargin: Double?

    public init(
        substitution: Double = -1.85,
        deletion: Double = -2.2,
        insertion: Double = -2.4,
        resegment: Double = -2.0,
        maxEditsPerWord: Int = 2,
        correctionMargin: Double = 0.5,
        contextMargin: Double? = 2.5
    ) {
        self.substitution = substitution
        self.deletion = deletion
        self.insertion = insertion
        self.resegment = resegment
        self.maxEditsPerWord = maxEditsPerWord
        self.correctionMargin = correctionMargin
        self.contextMargin = contextMargin
    }

    public static let `default` = KeyEditCosts()
}

/// 按鍵層級音節圖解碼器（原型）。
///
/// 現行流程先把按鍵貪婪切成音節、再逐音節做模糊比對；一旦切錯（例如 ㄘㄧㄛ 被切成 ㄘ＋ㄧㄛ）就無法補救。
/// 本解碼器改以「按鍵位置」為節點：
/// 1. 對每段連續按鍵列出可能的音節假設：照打的合法音節（代價 0），以及換一個鄰鍵、刪一鍵、補一鍵後的合法音節（各有代價）。
/// 2. 以 Viterbi 在按鍵位置上搜尋整句最佳路徑，詞分數＝詞頻＋長詞獎勵＋誤差代價；
///    含誤差的詞以詞庫無調讀音前綴剪枝，避免組合爆炸。
/// 照打（零誤差）的詞沿用 `GramambularEngine` 的查詢與計分，因此完全照打時結果應與現行引擎一致。
public struct KeyLatticeDecoder: Sendable {
    public struct Segment: Equatable, Sendable {
        public let surface: String
        public let reading: String
        /// 涵蓋的按鍵範圍（不含結尾）
        public let keyRange: Range<Int>
        /// 修正後的音節（保留使用者輸入的聲調；照打者即貪婪切法的音節）
        public let syllables: [BopomofoSyllable]
        public let editCount: Int
        /// 誤差代價總和（負值；照打為 0）
        public var editCost: Double = 0
        /// 詞條分數（含聲調不符懲罰；查無詞條以原注音保底者為 nil）
        public var wordScore: Double? = nil
    }

    public struct Result: Equatable, Sendable {
        public let segments: [Segment]
        public let score: Double
        public var text: String { segments.map(\.surface).joined() }
        /// 整句的誤差代價總和（負值）
        public var editCost: Double { segments.reduce(0) { $0 + $1.editCost } }
    }

    /// 單段按鍵的音節假設。建立後不再改動；用 class 讓解碼迴圈複製時只需一次參照計數
    /// （struct 每複製一次要對音節的 4 個字串與編碼陣列各做一次，2026-12-09 Time Profiler 約佔 8%）
    final class SyllableHypothesis: Sendable {
        /// 涵蓋的按鍵數（相對位置，假設可跨起點沿用）
        let keyCount: Int
        let syllable: BopomofoSyllable
        let cost: Double
        /// 照打且為貪婪切法者為 false
        let isEdit: Bool
        /// 刪掉或替換的正是連按同一鍵中的一鍵（ㄧㄧˋ 刪一個 ㄧ、ㄕㄓㄓㄤˋ 的 ㄓ 換成 ˋ）；只有這種修正適用連按例外
        let editsRepeatedKey: Bool
        /// 無調讀音的緊湊編碼（2 位元組），供前綴剪枝直接比對位元組
        let tonelessCode: [UInt8]
        /// 聲調編碼（0 無、1 ˉ、2 ˊ、3 ˇ、4 ˋ、5 ˙），與 `tonelessCode` 合成詞條快取的鍵
        let toneCode: UInt8

        init(keyCount: Int, syllable: BopomofoSyllable, cost: Double, isEdit: Bool, editsRepeatedKey: Bool = false,
             tonelessCode: [UInt8], toneCode: UInt8 = 0) {
            self.keyCount = keyCount
            self.syllable = syllable
            self.cost = cost
            self.isEdit = isEdit
            self.editsRepeatedKey = editsRepeatedKey
            self.tonelessCode = tonelessCode
            self.toneCode = toneCode
        }

        static func toneCode(of tone: String?) -> UInt8 {
            switch tone {
            case nil: return 0
            case "ˉ": return 1
            case "ˊ": return 2
            case "ˇ": return 3
            case "ˋ": return 4
            case "˙": return 5
            default: return 6
            }
        }
    }

    public let lexicon: LexiconStore
    public let fuzzyConfig: FuzzyZhuyinConfig
    public let editCosts: KeyEditCosts
    public let maxSpanLength: Int

    /// 詞庫中實際存在的無調單音節（約 400 個，含 ㄓ、ㄙ 等只有聲母者），用來過濾誤差假設
    private let validToneless: Set<String>
    /// 跨按鍵沿用的查詢結果（逐鍵輸入時絕大多數查詢與上一鍵相同）
    let cache = KeyLatticeQueryCache()

    private let segmentTransitionPenalty = ScoringConstants.segmentTransitionPenalty
    private let lengthBonusPerSyllable = ScoringConstants.lengthBonusPerSyllable
    /// 一個音節最多幾個按鍵（聲母＋介音＋韻母＋聲調）
    private static let maxKeysPerSyllable = 4
    private static let phonemeSymbols: [String] =
        BopomofoSymbol.consonants.sorted() + BopomofoSymbol.medials.sorted() + BopomofoSymbol.vowels.sorted()
    private static let phonemeSymbolCategories: [BopomofoCategory] = phonemeSymbols.map { BopomofoSymbol.category(of: $0)! }

    public init(
        lexicon: LexiconStore,
        fuzzyConfig: FuzzyZhuyinConfig = .default,
        editCosts: KeyEditCosts = .default,
        maxSpanLength: Int = 6
    ) {
        self.lexicon = lexicon
        self.fuzzyConfig = fuzzyConfig
        self.editCosts = editCosts
        self.maxSpanLength = maxSpanLength

        var valid = Set<String>()
        let consonants: [String?] = [nil] + BopomofoSymbol.consonants.sorted()
        let medials: [String?] = [nil] + BopomofoSymbol.medials.sorted()
        let vowels: [String?] = [nil] + BopomofoSymbol.vowels.sorted()
        for c in consonants {
            for m in medials {
                // 含只有聲母的音節（ㄓ、ㄙ…，查詢時已排除沒有讀音的聲母）
                for v in vowels where c != nil || m != nil || v != nil {
                    let reading = (c ?? "") + (m ?? "") + (v ?? "")
                    if !lexicon.indexEntries(.toneless, key: reading, limit: 1).isEmpty {
                        valid.insert(reading)
                    }
                }
            }
        }
        self.validToneless = valid
    }

    // MARK: - 解碼

    /// 每個按鍵位置起的音節假設
    private func lattice(keys: [String], substitutionCosts: SubstitutionCosts?) -> [[SyllableHypothesis]] {
        keys.indices.map { cachedHypotheses(keys: keys, start: $0, substitutionCosts: substitutionCosts) }
    }

    /// 每個按鍵換成各實體鄰鍵的代價（觸控各機適應，見 `TouchKeyModel`）；nil 或缺項沿用 `editCosts.substitution`
    public typealias SubstitutionCosts = [[String: Double]?]

    /// 整句最佳結果（照打優先）：照打已是合法讀音且查得到字的音節一律不修正，只修正照打不合法或查無字的部分，
    /// 且修正後的整句須比照打高出 `correctionMargin`。
    /// 例外：同一注音鍵連按兩次（例如 ㄧㄧˋ）幾乎必為誤觸，即使照打能成詞也可修正
    public func bestResult(keys: [String]) -> Result {
        resolve(keys: keys).best
    }

    /// 整句最佳結果，以及未採用的修正結果（不受照打優先限制的最佳修正，供候選列另外列出）
    public func resolve(keys: [String], substitutionCosts: SubstitutionCosts? = nil) -> (best: Result, rejectedCorrection: Result?) {
        let touch = substitutionCosts.map(Self.quantized)
        // 修正與限定範圍兩次解碼共用同一份音節假設
        let touchLattice = lattice(keys: keys, substitutionCosts: touch)
        let corrected = decode(keys: keys, maxEditsPerWord: editCosts.maxEditsPerWord, lattice: touchLattice)
        let editedRanges = corrected.segments.filter { $0.editCount > 0 }.map(\.keyRange)
        guard !editedRanges.isEmpty else { return (corrected, nil) }
        let typed = decode(keys: keys, maxEditsPerWord: 0, lattice: lattice(keys: keys, substitutionCosts: nil))
        let repeatedKeys = Set(keys.indices.dropFirst().filter {
            keys[$0] == keys[$0 - 1] && !BopomofoSymbol.tones.contains(keys[$0])
        }.flatMap { [$0 - 1, $0] })
        // 連按的按鍵不必解鎖：連按例外只放行刪掉重複鍵（見 `EditScope.allows`），不受鎖定限制
        let locked = typed.segments.filter { segment in
            segment.wordScore != nil
                && segment.syllables.allSatisfy { validToneless.contains($0.tonelessReading) }
        }.map(\.keyRange)
        // 只在照打不合法的音節內修正，且修正後仍是一個音節（ㄅㄧㄞˋ → ㄅㄧㄢˋ，不拆成 一百）；連按的按鍵不受此限
        let scope = EditScope(locked: locked, typedSyllables: Self.typedSyllableRanges(keys), repeatedKeys: repeatedKeys)
        let candidate = decode(keys: keys, maxEditsPerWord: editCosts.maxEditsPerWord, scope: scope, lattice: touchLattice)
        let hasEdits = candidate.segments.contains { $0.editCount > 0 }
        let best = hasEdits && candidate.score - typed.score >= editCosts.correctionMargin ? candidate : typed
        return (best, best == corrected ? nil : corrected)
    }

    /// 觸點代價量化為 0.25 一階，讓快取在觸點略有差異時仍可沿用
    static func quantized(_ costs: SubstitutionCosts) -> SubstitutionCosts {
        costs.map { $0?.mapValues { ($0 * 4).rounded() / 4 } }
    }

    /// 照打優先時允許修正的範圍
    struct EditScope {
        /// 照打合法且查得到字的按鍵，只照打
        let locked: [Range<Int>]
        /// 貪婪切法的各音節按鍵範圍；修正須恰好涵蓋其中一個音節
        let typedSyllables: Set<Range<Int>>
        /// 連按同一鍵的位置，修正不受上述限制
        let repeatedKeys: Set<Int>

        /// 連按例外只放行「改動的正是連按鍵」：同段其他按鍵仍照原規則（ㄅㄧㄧ 不可把 ㄅ 換成 ㄉ 變「第一」）
        func allows(_ range: Range<Int>, editsRepeatedKey: Bool) -> Bool {
            if editsRepeatedKey && range.contains(where: { repeatedKeys.contains($0) }) { return true }
            return typedSyllables.contains(range) && !locked.contains { $0.overlaps(range) }
        }
    }

    /// 依貪婪切法（下一鍵能併入就併入）切出的各音節按鍵範圍
    static func typedSyllableRanges(_ keys: [String]) -> Set<Range<Int>> {
        var ranges = Set<Range<Int>>()
        var start = 0
        while start < keys.count {
            var end = start + 1
            while end < keys.count,
                  let syllable = sequentialSyllable(Array(keys[start..<end])),
                  syllable.canAcceptInSequentialStream(keys[end]) {
                end += 1
            }
            ranges.insert(start..<end)
            start = end
        }
        return ranges
    }

    /// `scope` 不為 nil 時，含誤差的音節假設只能落在它允許的範圍
    private func decode(
        keys: [String], maxEditsPerWord: Int, scope: EditScope? = nil, lattice: [[SyllableHypothesis]]
    ) -> Result {
        let n = keys.count
        guard n > 0 else { return Result(segments: [], score: 0) }

        var dpScore = Array(repeating: -Double.infinity, count: n + 1)
        var backpointer: [Segment?] = Array(repeating: nil, count: n + 1)
        dpScore[0] = 0

        for start in 0..<n where dpScore[start] > -Double.infinity {
            var path: [SyllableHypothesis] = []
            var prefixCode: [UInt8] = []
            var wordCode: [UInt8] = [0]
            extendWord(
                from: start, wordStart: start, path: &path, prefixCode: &prefixCode, wordCode: &wordCode,
                edits: 0, editCost: 0, maxEdits: maxEditsPerWord, scope: scope,
                lattice: lattice, dpScore: &dpScore, backpointer: &backpointer
            )
            // 照打無法成為任何音節時（例如孤立聲調），略過這個按鍵
            if dpScore[start + 1] == -Double.infinity {
                dpScore[start + 1] = dpScore[start] + ScoringConstants.rawSyllableFallbackScore
                backpointer[start + 1] = Segment(
                    surface: keys[start], reading: keys[start], keyRange: start..<(start + 1),
                    syllables: [], editCount: 0
                )
            }
        }

        var segments: [Segment] = []
        var cursor = n
        while cursor > 0, let segment = backpointer[cursor] {
            segments.append(segment)
            cursor = segment.keyRange.lowerBound
        }
        return Result(segments: segments.reversed(), score: dpScore[n])
    }

    /// 解碼結果的音節；完全照打時用貪婪切法，與現行行為一致
    func syllables(for result: Result, keys: [String]) -> [BopomofoSyllable] {
        guard result.segments.contains(where: { $0.editCount > 0 }) else {
            return BopomofoSyllableParser.parse(keys.joined())
        }
        return result.segments.flatMap(\.syllables)
    }

    /// 由 `wordStart` 起逐音節延伸同一個詞，每延伸一次即查詞並鬆弛 Viterbi 分數
    private func extendWord(
        from position: Int,
        wordStart: Int,
        path: inout [SyllableHypothesis],
        prefixCode: inout [UInt8],
        wordCode: inout [UInt8],
        edits: Int,
        editCost: Double,
        maxEdits: Int,
        scope: EditScope?,
        lattice: [[SyllableHypothesis]],
        dpScore: inout [Double],
        backpointer: inout [Segment?]
    ) {
        guard position < lattice.count, path.count < maxSpanLength else { return }

        for hyp in lattice[position] {
            let end = position + hyp.keyCount
            let newEdits = edits + (hyp.isEdit ? 1 : 0)
            guard newEdits <= maxEdits else { continue }
            // 照打優先：含誤差的音節須落在允許範圍；含誤差的詞仍可涵蓋照打的音節（ㄘㄨㄜ＋綜複雜 → 錯綜複雜）
            if hyp.isEdit, let scope, !scope.allows(position..<end, editsRepeatedKey: hyp.editsRepeatedKey) { continue }
            path.append(hyp)
            prefixCode.append(contentsOf: hyp.tonelessCode)
            wordCode.append(contentsOf: hyp.tonelessCode)
            wordCode.append(hyp.toneCode)
            defer {
                path.removeLast()
                prefixCode.removeLast(hyp.tonelessCode.count)
                wordCode.removeLast(hyp.tonelessCode.count + 1)
            }

            let newCost = editCost + hyp.cost
            if newEdits > 0 {
                // 含誤差的詞不與簡拼混用，並以無調讀音前綴剪枝；
                // 只有聲母但有聲調者是完整音節（ㄙˋ 思、ㄓˉ 之），不算簡拼
                guard path.allSatisfy({ $0.syllable.medial != nil || $0.syllable.vowel != nil || $0.syllable.hasExplicitTone }),
                      hasTonelessPrefix(prefixCode) else { continue }
            }
            // 詞條快取鍵：首位元組區分照打（0）與含誤差（1），其後每個音節為無調編碼＋聲調
            wordCode[0] = newEdits > 0 ? 1 : 0
            let best = newEdits > 0
                ? bestEditedEntry(for: path, tonelessKey: prefixCode, cacheKey: wordCode)
                : bestExactEntry(for: path, cacheKey: wordCode)

            if let best {
                let edge = best.score
                    + Double(path.count - 1) * lengthBonusPerSyllable
                    + segmentTransitionPenalty
                    + newCost
                let total = dpScore[wordStart] + edge
                if total > dpScore[end] {
                    dpScore[end] = total
                    backpointer[end] = Segment(
                        surface: best.surface, reading: best.reading,
                        keyRange: wordStart..<end, syllables: path.map(\.syllable), editCount: newEdits,
                        editCost: newCost, wordScore: best.score
                    )
                }
            } else if path.count == 1 && newEdits == 0 {
                // 與現行引擎相同：查無此音節時以原注音保底
                let total = dpScore[wordStart] + ScoringConstants.rawSyllableFallbackScore + segmentTransitionPenalty
                if total > dpScore[end] {
                    dpScore[end] = total
                    backpointer[end] = Segment(
                        surface: hyp.syllable.displayString, reading: hyp.syllable.displayString,
                        keyRange: wordStart..<end, syllables: [hyp.syllable], editCount: 0
                    )
                }
            }

            extendWord(
                from: end, wordStart: wordStart, path: &path, prefixCode: &prefixCode, wordCode: &wordCode,
                edits: newEdits, editCost: newCost, maxEdits: maxEdits, scope: scope,
                lattice: lattice, dpScore: &dpScore, backpointer: &backpointer
            )
        }
    }

    private func hasTonelessPrefix(_ prefixCode: [UInt8]) -> Bool {
        if let cached = cache.prefix(prefixCode) { return cached }
        let found = lexicon.hasTonelessKey(withEncodedPrefix: prefixCode)
        cache.storePrefix(found, for: prefixCode)
        return found
    }

    /// 照打的詞沿用現行引擎（先精確、再模糊）
    private func bestExactEntry(for path: [SyllableHypothesis], cacheKey: [UInt8]) -> LexiconEntry? {
        if let cached = cache.word(cacheKey) { return cached }
        let raw = path.map(\.syllable.displayString)
        var best = lexicon.entriesMatchingSyllables(raw, fuzzyConfig: .disabled).first
        if best == nil, fuzzyConfig.isAnyEnabled {
            best = lexicon.entriesMatchingSyllables(raw, fuzzyConfig: fuzzyConfig).first
        }
        cache.storeWord(best, for: cacheKey)
        return best
    }

    /// 含誤差的詞只容許聲調不符（計分同 `LexiconStore.entriesMatchingSyllables`），避免誤差層層疊加；
    /// 直接以編碼後的無調讀音查詢，只解碼分數最高的 `ScoringConstants.tonelessLookupLimit` 筆
    private func bestEditedEntry(for path: [SyllableHypothesis], tonelessKey: [UInt8], cacheKey: [UInt8]) -> LexiconEntry? {
        if let cached = cache.word(cacheKey) { return cached }
        let syllables = path.map(\.syllable)
        let exactKey = syllables.map(\.lexiconReading).joined(separator: "-")

        var best: LexiconEntry?
        for item in lexicon.tonelessEntries(encodedKey: tonelessKey, limit: ScoringConstants.tonelessLookupLimit) {
            var mismatches = 0
            for (part, syllable) in zip(item.reading.split(separator: "-"), syllables)
            where syllable.hasExplicitTone && part != syllable.lexiconReading {
                mismatches += 1
            }
            if mismatches > 0 && !fuzzyConfig.enableToneErrorTolerance { continue }
            let penalty = mismatches == 0
                ? (item.reading == exactKey ? 0 : ScoringConstants.inexactToneReadingPenalty)
                : Double(mismatches) * fuzzyConfig.toneMismatchPenalty
            if best.map({ item.score + penalty > $0.score }) ?? true {
                best = LexiconEntry(reading: item.reading, surface: item.surface, score: item.score + penalty)
            }
        }
        cache.storeWord(best, for: cacheKey)
        return best
    }

    // MARK: - 音節假設

    /// 依序組成音節（聲母→介音→韻母→聲調，須符合拼合規則）；不合法時回傳 nil
    static func sequentialSyllable(_ symbols: [String]) -> BopomofoSyllable? {
        var syllable = BopomofoSyllable()
        for symbol in symbols {
            guard syllable.canAcceptInSequentialStream(symbol) else { return nil }
            syllable.append(symbol)
        }
        return syllable.hasPhoneme ? syllable : nil
    }

    /// 輸入中有聲調鍵時（使用者按聲調結束音節），結尾未按聲調的音節視為仍在輸入中
    static func protectsTrailingSyllable(_ keys: [String]) -> Bool {
        keys.contains { BopomofoSymbol.tones.contains($0) }
    }

    /// 音節假設只取決於 `start` 起的幾個按鍵，以及其後是否已無按鍵（貪婪切法判斷、結尾音節保護），可跨按鍵沿用
    private func cachedHypotheses(keys: [String], start: Int, substitutionCosts: SubstitutionCosts? = nil) -> [SyllableHypothesis] {
        let window = keys[start..<min(keys.count, start + Self.maxKeysPerSyllable + 2)]
        let reachesEnd = start + window.count == keys.count
        // 前一鍵影響連按判斷（`editsRepeatedKey`），併入快取鍵
        let previous = start > 0 ? keys[start - 1] : "^"
        var key = previous + "|" + window.joined() + (reachesEnd ? (Self.protectsTrailingSyllable(keys) ? "$!" : "$") : "")
        if let substitutionCosts {
            // 觸點代價已量化（0.25 一階），併入快取鍵；沒有觸點的按鍵記為「-」
            for index in window.indices {
                key += "|"
                if index < substitutionCosts.count, let costs = substitutionCosts[index] {
                    key += costs.sorted { $0.key < $1.key }.map { "\($0.key)\($0.value)" }.joined()
                } else {
                    key += "-"
                }
            }
        }
        if let cached = cache.hypotheses(key) { return cached }
        let computed = hypotheses(keys: keys, start: start, substitutionCosts: substitutionCosts)
        cache.storeHypotheses(computed, for: key)
        return computed
    }

    /// 列出從 `start` 開始的所有音節假設（同一結尾與讀音只保留代價最小者）
    func hypotheses(keys: [String], start: Int, substitutionCosts: SubstitutionCosts? = nil) -> [SyllableHypothesis] {
        var best: [String: SyllableHypothesis] = [:]

        // 改動連按鍵的假設另外保留（即使同讀音有代價更小的其他修正），照打優先時只有它適用連按例外
        func offer(_ syllable: BopomofoSyllable, end: Int, cost: Double, isEdit: Bool = true, editsRepeatedKey: Bool = false) {
            let key = "\(end)|\(syllable.displayString)" + (editsRepeatedKey ? "|r" : "")
            if let existing = best[key], existing.cost >= cost { return }
            best[key] = SyllableHypothesis(
                keyCount: end - start, syllable: syllable, cost: cost, isEdit: isEdit, editsRepeatedKey: editsRepeatedKey,
                tonelessCode: CompactReading.encode(syllable.tonelessReading) ?? [],
                toneCode: SyllableHypothesis.toneCode(of: syllable.tone)
            )
        }

        func isPlausible(_ syllable: BopomofoSyllable) -> Bool {
            validToneless.contains(syllable.tonelessReading)
        }

        /// 該按鍵與前後鍵相同（連按同一注音鍵；前一鍵已併入快取鍵）
        func isRepeatedKey(_ keyIndex: Int) -> Bool {
            guard !BopomofoSymbol.tones.contains(keys[keyIndex]) else { return false }
            return (keyIndex > 0 && keys[keyIndex - 1] == keys[keyIndex])
                || (keyIndex + 1 < keys.count && keys[keyIndex + 1] == keys[keyIndex])
        }

        // 聲調只能出現在音節結尾：遇到聲調鍵後最多再多看一鍵（只供「多按一鍵」刪除，例如重複按 ˋˋ）
        var maxEnd = start
        var toneEnd: Int?
        while maxEnd < keys.count && maxEnd - start < Self.maxKeysPerSyllable + 1 {
            maxEnd += 1
            if toneEnd != nil { break }
            if BopomofoSymbol.tones.contains(keys[maxEnd - 1]) { toneEnd = maxEnd }
        }

        for end in (start + 1)...maxEnd {
            let span = Array(keys[start..<end])
            // 有按聲調的輸入中，結尾還沒按聲調的音節可能仍在輸入中，只照打不修正（例如 ㄕㄨㄟˋㄧㄛ 不改成 睡衣）
            // 例外：貪婪切法的結尾音節照打不合法（ㄑㄧˊㄐㄛ 的 ㄐㄛ）時照常修正，否則只能以原注音送出；
            // 只限該音節本身，不讓修正吃掉前一個音節（ㄗㄨㄛㄊ 的 ㄊ、ㄙㄨㄢㄢ 的 ㄢ 仍照打）
            if end == keys.count, toneEnd == nil, Self.protectsTrailingSyllable(keys) {
                let exact = span.count <= Self.maxKeysPerSyllable ? Self.sequentialSyllable(span) : nil
                let invalidTrailing = exact.map {
                    ($0.medial != nil || $0.vowel != nil) && !isPlausible($0)
                        && Self.typedSyllableRanges(keys).contains(start..<end)
                } ?? false
                if !invalidTrailing {
                    if let exact { offer(exact, end: end, cost: 0, isEdit: false) }
                    continue
                }
            }
            // 只有聲調鍵的片段不做替換或補鍵，避免多按的聲調被補成另一個字（例如 ㄐㄧㄥˋˋ → 靜二）
            let hasPhonemeKey = span.contains { !BopomofoSymbol.tones.contains($0) }
            let pastTone = toneEnd.map { end > $0 } ?? false

            // 照打：貪婪切法（下一鍵無法再併入本音節）的合法音節或聲母簡拼，代價 0；
            // 其他切法視同誤差，且不得為簡拼（避免 ㄑㄩˋ 被切成 ㄑ＋ㄩˋ 而成「區域」）
            if !pastTone, span.count <= Self.maxKeysPerSyllable, let exact = Self.sequentialSyllable(span) {
                let isGreedy = end == keys.count || !exact.canAcceptInSequentialStream(keys[end])
                if isGreedy {
                    offer(exact, end: end, cost: 0, isEdit: false)
                } else if isPlausible(exact) {
                    offer(exact, end: end, cost: editCosts.resegment)
                }
            }

            // 換成實體鄰鍵（不分類別）
            if !pastTone, hasPhonemeKey, span.count <= Self.maxKeysPerSyllable {
                for index in span.indices {
                    let keyIndex = start + index
                    let touchCosts = substitutionCosts.flatMap { keyIndex < $0.count ? $0[keyIndex] : nil }
                    for neighbor in ZhuyinKeyAdjacency.neighbors[span[index]] ?? [] {
                        var edited = span
                        edited[index] = neighbor
                        if let syl = Self.sequentialSyllable(edited), isPlausible(syl) {
                            let cost = touchCosts?[neighbor] ?? editCosts.substitution
                            offer(syl, end: end, cost: cost)
                            if isRepeatedKey(keyIndex) {
                                offer(syl, end: end, cost: cost, editsRepeatedKey: true)
                            }
                        }
                    }
                }
            }

            // 多按一鍵：刪除其中一鍵；聲調之後多出的一鍵只能是聲調（重複按），
            // 否則會把下一個音節整個吃掉（例如 好晃喔 ㄏㄨㄤˋㄛˉ 的 ㄛ 被當成多按）
            if span.count >= 2, !pastTone || BopomofoSymbol.tones.contains(span[span.count - 1]) {
                for index in span.indices {
                    var edited = span
                    edited.remove(at: index)
                    if let syl = Self.sequentialSyllable(edited), isPlausible(syl) {
                        offer(syl, end: end, cost: editCosts.deletion)
                        if isRepeatedKey(start + index) {
                            offer(syl, end: end, cost: editCosts.deletion, editsRepeatedKey: true)
                        }
                    }
                }
            }

            // 漏按一鍵：補上一個注音符號；單鍵片段不補，避免把一個音節拆成兩個（例如 ㄋㄧˊ → 哪一）。
            // 依序組音節須類別嚴格遞增（聲母→介音→韻母→聲調），所以原片段須已遞增、補上的符號類別須介於前後兩鍵之間；
            // 先以類別篩掉必定組不成的（輸出不變，只省下約九成的 sequentialSyllable 呼叫）
            let spanCategories = span.map(BopomofoSymbol.category(of:))
            let spanIncreasing = zip(spanCategories, spanCategories.dropFirst()).allSatisfy { a, b in
                guard let a, let b else { return false }
                return a < b
            } && spanCategories.allSatisfy { $0 != nil }
            if spanIncreasing, !pastTone, hasPhonemeKey, span.count >= 2, span.count < Self.maxKeysPerSyllable {
                for index in 0...span.count {
                    let lower = index > 0 ? spanCategories[index - 1] : nil
                    let upper = index < span.count ? spanCategories[index] : nil
                    for (symbol, category) in zip(Self.phonemeSymbols, Self.phonemeSymbolCategories) {
                        if let lower, category <= lower { continue }
                        if let upper, category >= upper { continue }
                        var edited = span
                        edited.insert(symbol, at: index)
                        if let syl = Self.sequentialSyllable(edited), isPlausible(syl) {
                            offer(syl, end: end, cost: editCosts.insertion)
                        }
                    }
                }
            }
        }

        // 照打的假設優先，其次依代價排序（結果穩定，便於除錯）
        return best.values.sorted {
            if $0.cost != $1.cost { return $0.cost > $1.cost }
            if $0.keyCount != $1.keyCount { return $0.keyCount < $1.keyCount }
            return $0.syllable.displayString < $1.syllable.displayString
        }
    }
}

/// 按鍵層級解碼的跨按鍵查詢快取。逐鍵輸入時前面的按鍵不變，音節假設、前綴剪枝與詞條查詢幾乎全數重複；
/// 總筆數超過上限時整批清空（重建成本約等於一次完整解碼）。
final class KeyLatticeQueryCache: @unchecked Sendable {
    // `@unchecked Sendable`：所有可變狀態皆由 `lock` 保護。

    static let entryBudget = 20_000

    private let lock = FastLock()
    private var prefixes: [[UInt8]: Bool] = [:]
    private var words: [[UInt8]: LexiconEntry?] = [:]
    private var hypothesisLists: [String: [KeyLatticeDecoder.SyllableHypothesis]] = [:]

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func trimIfNeeded() {
        if prefixes.count + words.count + hypothesisLists.count > Self.entryBudget {
            prefixes.removeAll(keepingCapacity: true)
            words.removeAll(keepingCapacity: true)
            hypothesisLists.removeAll(keepingCapacity: true)
        }
    }


    func prefix(_ key: [UInt8]) -> Bool? { withLock { prefixes[key] } }

    func storePrefix(_ value: Bool, for key: [UInt8]) {
        withLock { trimIfNeeded(); prefixes[key] = value }
    }

    /// 外層 nil 表示未快取；內層 nil 表示查無詞條
    func word(_ key: [UInt8]) -> LexiconEntry?? { withLock { words[key] } }

    func storeWord(_ value: LexiconEntry?, for key: [UInt8]) {
        withLock { trimIfNeeded(); words[key] = .some(value) }
    }

    func hypotheses(_ key: String) -> [KeyLatticeDecoder.SyllableHypothesis]? { withLock { hypothesisLists[key] } }

    func storeHypotheses(_ value: [KeyLatticeDecoder.SyllableHypothesis], for key: String) {
        withLock { trimIfNeeded(); hypothesisLists[key] = value }
    }

    /// 收到記憶體警告時清空並釋放容量
    func removeAll() {
        withLock {
            prefixes = [:]
            words = [:]
            hypothesisLists = [:]
        }
    }
}
