/// 整句解碼共用的計分常數。
///
/// `GramambularEngine`（整句 Viterbi）、`KeyLatticeDecoder`（逐鍵容錯解碼）、`InputSessionController`（拆音節簡拼比較）
/// 與 `LexiconStore`（候選查詢）必須用同一組數值，才能互相比較分數；調整時只改這裡。
enum ScoringConstants {
    /// 長詞獎勵：詞每多一個音節加的分數（鼓勵長詞自然勝出）
    static let lengthBonusPerSyllable = 1.85
    /// 每個跨度轉移的固定節點懲罰（同時保留高頻短詞的競爭力）
    static let segmentTransitionPenalty = -1.5
    /// 查無此音節（或按鍵無法成為任何音節）時，以原注音保底的分數
    static let rawSyllableFallbackScore = -25.0
    /// 沒打聲調的查詢：候選讀音與查詢只差在省略的聲調時扣的分數
    static let inexactToneReadingPenalty = -0.15
    /// 以無調讀音查詢時只解碼分數最高的幾筆
    static let tonelessLookupLimit = 12
}
