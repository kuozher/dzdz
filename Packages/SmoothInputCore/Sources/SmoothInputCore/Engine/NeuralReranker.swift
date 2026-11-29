import Foundation

/// 判別式整合層：整段候選的引擎特徵＋字級語言模型分數 × 權重，選出第 1 候選（只決定誰排第 1，其餘順序不變）。
///
/// - 特徵與權重來自 `tools/neural_lm/discrim.py`（變體 B，線性 30 權重）。權重以維護者實機打字重播
///   （2026-11-20 前全部 10,228 次組字，挑選池同上線版、不含照打路徑）列表式 softmax 訓練，l2=0；
///   `python -I tools/neural_lm/discrim.py weights <replay.feat.jsonl>` 重產。
/// - 守門（11/17 維護者決定，同 discrim.py `guarded`）：無前文不換；原第 1 學過 ≥1.5 次且勝出者從沒選過也不換。
/// - 2026-11-21 起挑選池加入整句解碼其他路徑的句子（最多 2 句）、語言模型換成 6 萬步的 v2。
///   以 11/18 前紀錄訓練、11/18 後 1,085 次組字測試（守門）：引擎第 1 73.27→76.41%，救回 54、改壞 20；
///   同一批的舊版（只看候選列、v1）為 71.98→74.56%。
/// - 特徵定義改動時 Python 與 Swift 要一起改，並重跑 `NeuralRerankerTests` 的一致性測試。
enum NeuralReranker {
    /// 順序同 discrim.py 的 BASE_NAMES＋LM_NAMES
    static let weights: [Double] = [
        -1.9049028158187866,    // rank0
        -0.4308936595916748,    // rank1
        -0.11329430341720581,   // rank2
        -2.171444892883301,     // logrank
        -1.0769482851028442,    // nbest（整句解碼其他路徑的句子）
        0.3999954164028168,     // full
        -0.3056308329105377,    // composed（整句組字結果）
        -0.07174570858478546,   // learnedWhole（學過的整段詞）
        1.712394118309021,      // chars
        1.7769098281860352,     // dlen
        0.2423122078180313,     // samelen
        2.7801671028137207,     // t_strict
        -1.4293042421340942,    // t_loose
        1.2971863746643066,     // c_loose
        -0.9100437164306641,    // abbrev
        -0.8280181288719177,    // dabbrev
        0.46367117762565613,    // loglearn
        -0.09931118041276932,   // learnhit
        0.26772022247314453,    // dloglearn
        1.6774698495864868,     // bigram
        0.20774932205677032,    // bigramhit
        0.1516067236661911,     // corrected_row
        0.6015355587005615,     // rank0_x_corrected
        0.4413359463214874,     // rank0_x_t_strict
        1.662455677986145,      // lm
        3.403085231781006,      // dlm
        -0.8273773789405823,    // dlm_per_char
        0.8797243237495422,     // dlm_x_samelen
        -0.5663154721260071,    // dlm_x_corrected
        -1.0207854509353638,    // dlm_x_noctx
    ]

    /// 原第 1 學過這麼多次（有效選字次數）時，從沒選過的候選不可取代它
    static let learnedGuard = 1.5

    /// 最多看幾個候選列中的整段候選（同離線實驗）
    static let candidateLimit = 10
    /// 另外最多看幾句整句解碼其他路徑的句子。2026-11-21 比較 0／1／2／3 句（11/18 前紀錄後 40% 測試）：
    /// 76.76／77.61／77.80／77.72%（11/18 後新紀錄 75.67／76.04／76.41／76.31%）；每多一句 LM 多算一個整句，
    /// iPhone 6 鍵以上的組字候選計算 p95 約多 1ms，取 2
    static let alternativeLimit = 2
    /// 語言模型看的前文字數
    static let contextLength = 40

    struct Input {
        /// 挑選池：候選列中的整段候選（引擎順序，已去重），其後接整句解碼其他路徑的句子
        let candidates: [Candidate]
        /// 前幾個是候選列中的整段候選
        let mainCount: Int
        /// 各候選的 LM 對數機率
        let lmScores: [Float]
        /// 實際按鍵音節、修正後音節（`composingReadingDisplay` 與 `compositionUnits` 的顯示字串）
        let typed: [String]
        let corrected: [String]
        /// bigram 前詞（`engine.leadingContext`）
        let previousWord: String?
        let contextIsEmpty: Bool
    }

    /// 回傳勝出候選的索引（0 表示維持原第 1）
    static func choose(_ input: Input, learning: UserLearningStore, bigram: BigramModel?, lm: CharLM) -> Int {
        let candidates = input.candidates
        guard !input.contextIsEmpty, candidates.count >= 2, input.lmScores.count == candidates.count,
              let top = candidates.first else { return 0 }
        let correctedRow: Double = input.typed != input.corrected ? 1 : 0
        let topMatch = syllableMatch(input.typed, top.reading)
        let topCount = learning.effectiveSelectionCount(reading: top.reading, surface: top.surface)
        let topLearn = log1p(topCount)
        let topChars = Double(top.surface.count)
        let topLM = Double(input.lmScores[0])
        let topUnknown = lm.unknownCount(top.surface)
        let successors = input.previousWord.flatMap { bigram?.successors(of: $0) }
        let noContext: Double = input.contextIsEmpty ? 1 : 0

        var best = 0
        var bestScore = -Double.infinity
        var bestNeverLearned = false
        for (rank, candidate) in candidates.enumerated() {
            // 字表外字比原第 1 多的候選，LM 只看到 <unk>，不可取代第 1（11/17 修掉 大→䲦、別→蹩）
            if rank > 0, lm.unknownCount(candidate.surface) > topUnknown { continue }
            let typedMatch = syllableMatch(input.typed, candidate.reading)
            let correctedMatch = syllableMatch(input.corrected, candidate.reading)
            let chars = Double(candidate.surface.count)
            let sameLength: Double = chars == topChars ? 1 : 0
            let isTop: Double = rank == 0 ? 1 : 0
            let count = learning.effectiveSelectionCount(reading: candidate.reading, surface: candidate.surface)
            let learn = log1p(count)
            var bigramStrength = 0.0, bigramHit = 0.0
            if let successors {
                let surface = Array(candidate.surface)
                for length in stride(from: min(surface.count, 6), through: 1, by: -1) {
                    if let value = successors.strength(of: String(surface[0..<length])) {
                        bigramStrength = value
                        bigramHit = 1
                        break
                    }
                }
            }
            let lmScore = Double(input.lmScores[rank])
            let delta = lmScore - topLM
            let features: [Double] = [
                isTop, rank == 1 ? 1 : 0, rank == 2 ? 1 : 0, log1p(Double(rank)), rank >= input.mainCount ? 1 : 0,
                candidate.isFullSentencePrediction ? 1 : 0, candidate.origin == .composedSentence ? 1 : 0,
                candidate.origin == .learnedWhole ? 1 : 0,
                chars / 4, (chars - topChars) / 4, sameLength,
                typedMatch.strict ? 1 : 0, typedMatch.loose ? 1 : 0, correctedMatch.loose ? 1 : 0,
                Double(typedMatch.abbreviated) / 2, Double(typedMatch.abbreviated - topMatch.abbreviated) / 2,
                learn, learn > 0 ? 1 : 0, learn - topLearn,
                bigramStrength / 5, bigramHit, correctedRow,
                isTop * correctedRow, isTop * (typedMatch.strict ? 1 : 0),
                lmScore / 20, delta / 10, delta / max(chars, 1) / 5, delta / 10 * sameLength,
                delta / 10 * correctedRow, delta / 10 * noContext,
            ]
            var score = 0.0
            for (w, f) in zip(weights, features) { score += w * f }
            if score > bestScore {
                bestScore = score
                best = rank
                bestNeverLearned = count == 0
            }
        }
        // 勝出者若被守門擋下就維持原第 1（不改選次高者，同 discrim.py）
        if best > 0, topCount >= learnedGuard, bestNeverLearned { return 0 }
        return best
    }

    private static let tones: Set<Character> = ["ˉ", "ˊ", "ˇ", "ˋ", "˙"]

    /// 按鍵音節與讀音（`-` 分隔）是否相容：去聲調後按鍵符號依序出現在讀音音節中。
    /// strict 另要求按了聲調者聲調相同（讀音無標記視為一聲 ˉ）；loose 容許 ㄜ 當 ㄝ；
    /// abbreviated 為按鍵比讀音少符號（簡拼）的音節數。任一音節不相容時三者皆為 false／0。
    /// 與 discrim.py 的 syl_match 相同
    static func syllableMatch(_ typed: [String], _ reading: String) -> (strict: Bool, loose: Bool, abbreviated: Int) {
        let parts = reading.split(separator: "-", omittingEmptySubsequences: false)
        guard !typed.isEmpty, typed.count == parts.count else { return (false, false, 0) }
        var strict = true, abbreviated = 0
        for (unit, part) in zip(typed, parts) {
            let typedTone = unit.last.flatMap { tones.contains($0) ? $0 : nil }
            let readingTone: Character = part.last.flatMap { tones.contains($0) ? $0 : nil } ?? "ˉ"
            let t = unit.filter { !tones.contains($0) }.map { $0 }
            let r = part.filter { !tones.contains($0) }.map { $0 }
            let ok = isSubsequence(t, of: r)
            guard ok || isSubsequence(t.map { $0 == "ㄜ" ? "ㄝ" : $0 }, of: r) else { return (false, false, 0) }
            if !ok || (typedTone != nil && typedTone != readingTone) { strict = false }
            if t.count < r.count { abbreviated += 1 }
        }
        return (strict, true, abbreviated)
    }

    private static func isSubsequence(_ t: [Character], of r: [Character]) -> Bool {
        var i = 0
        for ch in r where i < t.count && t[i] == ch { i += 1 }
        return i == t.count && !t.isEmpty
    }
}
