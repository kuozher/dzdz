import Foundation

/// 下一個詞預測：送出文字後候選列顯示的聯想詞（例如送出「謝謝」後推薦「你」「大家」）。
///
/// 資料來自新酷音 chewing_v4 static_lm（libchewing-data，CC BY 4.0）的 bigram 條件機率，
/// 由 `tools/build_nextword.py` 每個前詞留前 8 個寫成 `LexiconSource/nextword.tsv`，
/// 建置外掛以 `tools/bigram_binary.py` 編成 `nextword.bin`（與 `bigram.bin` 同格式，強度為 log10 機率 + 8），
/// 以 `mmap` 唯讀載入。評估見 `tools/nextword_eval.py`。
///
/// 規則：
/// 1. 送出文字以語氣詞結尾（嗎、呢、吧、啊…）時先給全形標點（？、！）。
/// 2. 再取送出文字最長且有資料的結尾（最多 `maxPreviousLength` 個字）當前詞，依條件機率由高到低列出後詞。
public final class NextWordModel: @unchecked Sendable {
    // `@unchecked Sendable`：內部的 `BigramModel` 唯讀且初始化後不可變，可安全跨執行緒共用。

    /// 前詞最多看送出文字的最後幾個字
    static let maxPreviousLength = 6

    /// 語氣詞後優先提供的全形標點
    static let sentenceFinalPunctuation: [Character: [String]] = {
        var table: [Character: [String]] = ["嗎": ["？", "！"], "呢": ["？", "！"], "吧": ["！", "？"]]
        for particle in "啊呀啦喔哦耶嘛唷囉" { table[particle] = ["！", "？"] }
        return table
    }()

    private let model: BigramModel?

    private static let cachedShared: NextWordModel = {
        let url = CoreResources.url(forResource: "nextword", withExtension: "bin")
        return NextWordModel(model: url.flatMap { BigramModel.load(fileURL: $0) })
    }()

    /// 隨套件打包的預測表（`nextword.bin`）；找不到檔案時只提供語氣詞標點
    public static func sharedDefault() -> NextWordModel {
        cachedShared
    }

    /// 測試用：`rows` 的 strength 越大越優先
    public convenience init(rows: [(previous: String, next: String, strength: Double)]) {
        self.init(model: BigramModel(rows: rows.map { (previous: $0.previous, surface: $0.next, strength: $0.strength) }))
    }

    init(model: BigramModel?) {
        self.model = model
    }

    /// 送出 `committedText` 之後的預測，最多 `limit` 筆
    public func predictions(after committedText: String, limit: Int = 12) -> [String] {
        let text = committedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = text.last, limit > 0 else { return [] }

        var results: [String] = []
        var seen = Set<String>()
        for mark in Self.sentenceFinalPunctuation[last] ?? [] where seen.insert(mark).inserted {
            results.append(mark)
        }

        if let model {
            let characters = Array(text)
            for length in stride(from: min(Self.maxPreviousLength, characters.count), through: 1, by: -1) {
                guard let successors = model.successors(of: String(characters.suffix(length))) else { continue }
                for word in successors.ranked() where seen.insert(word).inserted {
                    results.append(word)
                }
                break
            }
        }
        return Array(results.prefix(limit))
    }
}
