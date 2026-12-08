import Foundation

public struct LexiconEntry: Equatable, Hashable, Sendable {
    public let reading: String
    public let surface: String
    public let score: Double

    public init(reading: String, surface: String, score: Double) {
        self.reading = reading
        self.surface = surface
        self.score = score
    }
}

public enum LexiconStoreError: Error, CustomStringConvertible {
    case resourceNotFound
    /// `lexicon.bin` 標頭或區段範圍不符（檔案毀損或版本不符）
    case invalidFormat
    /// `lexicon.bin` 與本次建置的來源 TSV／編譯器版本不一致（過期或錯置的詞庫）
    case sourceMismatch(expected: String, actual: String)

    public var description: String {
        switch self {
        case .resourceNotFound:
            return "找不到內建詞庫 lexicon.bin（應由 LexiconBinaryPlugin 於建置時產生並打包進 Bundle.module）"
        case .invalidFormat:
            return "lexicon.bin 格式不符（magic／版本／長度或區段範圍錯誤，可能毀損或為舊版格式）"
        case let .sourceMismatch(expected, actual):
            return "lexicon.bin 與來源 lexicon.tsv 不一致（預期 \(expected)，實際 \(actual)），請清除建置產物後重新建置"
        }
    }
}

public final class LexiconStore: Sendable {
    /// 詞庫儲存後端：正式環境以 `mmap` 映射預先編譯的 `lexicon.bin`；
    /// `init(entries:)`／`init(tsvFileURL:)`（測試與小型詞庫）則在記憶體中建立同語意的字典索引。
    private enum Backend: Sendable {
        case mapped(MappedLexicon)
        case inMemory(InMemoryLexiconIndex)
    }

    private let backend: Backend
    /// 簡拼片語表（`abbrev_phrases.bin`，詞庫沒有的跨詞片語如「在這個」）：只在聲母簡拼查詢使用，不進完整讀音查詢
    private let abbreviationPhrases: MappedLexicon?

    private static let cachedShared: Result<LexiconStore, LexiconStoreError> = Result { () throws(LexiconStoreError) in
        try LexiconStore.loadBundled(includingAbbreviationPhrases: true)
    }

    /// 共用的內建詞庫。載入失敗時拋出錯誤；debug 建置另以 `assertionFailure` 立即中止，
    /// 避免呼叫端以空詞庫默默降級而沒人發現（release 建置僅拋出錯誤）。
    public static func sharedDefault() throws -> LexiconStore {
        switch cachedShared {
        case .success(let store):
            return store
        case .failure(let error):
            #if DEBUG
            assertionFailure("內建詞庫載入失敗：\(error)")
            #endif
            throw error
        }
    }

    /// 載入隨套件打包的 `lexicon.bin`（由建置外掛 `LexiconBinaryPlugin` 從 `LexiconSource/lexicon.tsv` 編譯，
    /// 以 `mmap` 映射，不解析全部詞條），並驗證標頭記錄的來源 SHA-256 與編譯器版本等於本次建置產生的常數。
    /// `includingAbbreviationPhrases`：一併載入簡拼片語表（找不到時略過）；預設不載入，讓詞庫一致性測試只比對 `lexicon.tsv`。
    public static func loadBundled(includingAbbreviationPhrases: Bool = false) throws(LexiconStoreError) -> LexiconStore {
        guard let url = CoreResources.url(forResource: "lexicon", withExtension: "bin") else {
            throw .resourceNotFound
        }
        let mapped = try MappedLexicon(fileURL: url)
        let expected = "\(GeneratedLexiconBuildInfo.sourceSHA256)/v\(GeneratedLexiconBuildInfo.builderVersion)"
        let actual = "\(mapped.sourceSHA256)/v\(mapped.builderVersion)"
        guard GeneratedLexiconBuildInfo.formatVersion == MappedLexicon.version, actual == expected else {
            throw .sourceMismatch(expected: expected, actual: actual)
        }
        let phrases = includingAbbreviationPhrases
            ? CoreResources.url(forResource: "abbrev_phrases", withExtension: "bin").flatMap { try? MappedLexicon(fileURL: $0) }
            : nil
        return LexiconStore(mapped: mapped, abbreviationPhrases: phrases)
    }

    /// 內建詞庫的來源 TSV SHA-256（建置時產生，供測試與診斷）
    static var bundledSourceSHA256: String { GeneratedLexiconBuildInfo.sourceSHA256 }

    /// 清掉查詢快取（記憶體警告用；詞庫本身是 mmap 乾淨分頁，由系統自行回收）
    func releaseCaches() {
        if case .mapped(let mapped) = backend { mapped.releaseCaches() }
        abbreviationPhrases?.releaseCaches()
    }

    private init(mapped: MappedLexicon, abbreviationPhrases: MappedLexicon?) {
        self.backend = .mapped(mapped)
        self.abbreviationPhrases = abbreviationPhrases
    }

    public init(entries: [LexiconEntry]) {
        self.backend = .inMemory(InMemoryLexiconIndex(entries: entries))
        self.abbreviationPhrases = nil
    }

    public convenience init(tsvFileURL: URL) throws {
        self.init(entries: try Self.parseTSV(at: tsvFileURL))
    }

    /// 解析 `lexicon.tsv`（略過空行與 `#` 開頭行，欄數 >= 3 且分數可解析）
    static func parseTSV(at url: URL) throws -> [LexiconEntry] {
        let mappedData = try Data(contentsOf: url, options: .mappedIfSafe)
        let content = String(decoding: mappedData, as: UTF8.self)
        var parsed: [LexiconEntry] = []
        parsed.reserveCapacity(52_000)

        content.enumerateLines { line, _ in
            if line.isEmpty || line.hasPrefix("#") { return }
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard cols.count >= 3,
                  let score = Double(cols[2]) else { return }
            parsed.append(
                LexiconEntry(
                    reading: String(cols[0]),
                    surface: String(cols[1]),
                    score: score
                )
            )
        }
        return parsed
    }

    // MARK: - 索引存取（兩種後端語意一致）

    /// 讀音類索引查詢，最多回傳 `limit` 筆（已依分數由高到低排序）
    func indexEntries(_ kind: LexiconIndexKind, key: String, limit: Int = .max) -> [LexiconEntry] {
        switch backend {
        case .mapped(let mapped):
            return mapped.entries(in: kind, readingKey: key, limit: limit)
        case .inMemory(let index):
            return index.entries(in: kind, key: key, limit: limit)
        }
    }

    /// 是否有任何詞條的無調讀音以 `encodedPrefix`（`CompactReading` 編碼的完整音節）開頭；供按鍵層級解碼剪枝。
    /// 記憶體後端（測試與小型詞庫）不建前綴索引，一律回傳 true（只影響剪枝效率，不影響結果）。
    func hasTonelessKey(withEncodedPrefix encodedPrefix: [UInt8]) -> Bool {
        switch backend {
        case .mapped(let mapped):
            return mapped.hasKey(in: .toneless, withEncodedPrefix: encodedPrefix)
        case .inMemory:
            return true
        }
    }

    /// 以 `CompactReading` 編碼的無調讀音查詢詞條（依分數由高到低，最多 `limit` 筆）
    func tonelessEntries(encodedKey: [UInt8], limit: Int) -> [LexiconEntry] {
        switch backend {
        case .mapped(let mapped):
            return mapped.entries(in: .toneless, encodedKey: encodedKey, limit: limit)
        case .inMemory(let index):
            let key = encodedKey.withUnsafeBytes { CompactReading.decode($0) }
            return index.entries(in: .toneless, key: key, limit: limit)
        }
    }

    /// 測試用：`mmap` 後端各索引的鍵數量（記憶體後端回傳 nil）
    func mappedKeyCount(of kind: LexiconIndexKind) -> Int? {
        if case .mapped(let mapped) = backend {
            return mapped.keyCount(of: kind)
        }
        return nil
    }

    /// 精確讀音查詢（自動將一聲 `ˉ` 正規化為無標記，與 McBopomofo 格式對齊）
    public func entries(forReading reading: String) -> [LexiconEntry] {
        let key = Self.normalizeReadingKey(reading)
        return indexEntries(.exact, key: key)
    }

    /// 支援含調、無調、部分含調、聲母簡拼（如 `ㄐㄊㄊㄑㄑ` -> `今天天氣晴`）與模糊拼字（查詢期展開＋降權懲罰）
    public func entriesMatchingSyllables(
        _ rawSyllables: [String],
        fuzzyConfig: FuzzyZhuyinConfig = .default
    ) -> [LexiconEntry] {
        guard !rawSyllables.isEmpty else { return [] }

        let parsedSyllables: [BopomofoSyllable] = rawSyllables.map { raw in
            BopomofoSyllableParser.parse(raw).first ?? BopomofoSyllable()
        }

        let exactKey = parsedSyllables.map(\.lexiconReading).joined(separator: "-")
        let allHaveExplicitTone = parsedSyllables.allSatisfy(\.hasExplicitTone)

        if allHaveExplicitTone && !fuzzyConfig.isAnyEnabled {
            return indexEntries(.exact, key: exactKey)
        }

        var results: [LexiconEntry] = []
        var seenSurfaces = Set<String>()

        for item in indexEntries(.exact, key: exactKey) where seenSurfaces.insert(item.surface).inserted {
            results.append(item)
        }

        let parsedQuery = QueryReadings(parsedSyllables)
        let tonelessKey = parsedQuery.toneless.joined(separator: "-")
        let candidates = indexEntries(.toneless, key: tonelessKey)
        if !candidates.isEmpty {
            for item in candidates {
                let mismatchCount = Self.toneMismatchCount(
                    candidateReading: item.reading,
                    query: parsedQuery
                )
                if mismatchCount == 0 {
                    if seenSurfaces.insert(item.surface).inserted {
                        let penalty = exactKey == item.reading ? 0.0 : ScoringConstants.inexactToneReadingPenalty
                        results.append(
                            LexiconEntry(
                                reading: item.reading,
                                surface: item.surface,
                                score: item.score + penalty
                            )
                        )
                    }
                } else if fuzzyConfig.enableToneErrorTolerance {
                    if seenSurfaces.insert(item.surface).inserted {
                        let penalty = Double(mismatchCount) * fuzzyConfig.toneMismatchPenalty
                        results.append(
                            LexiconEntry(
                                reading: item.reading,
                                surface: item.surface,
                                score: item.score + penalty
                            )
                        )
                    }
                }
            }
        }

        // 支援聲母簡拼與混合簡拼（例如 ["ㄐ", "ㄊ", "ㄊ", "ㄑ", "ㄑ"] 或 ["ㄐ", "ㄊ"] 或單聲母 ["ㄐ"]）；
        // 多音節時單獨的 ㄧㄨㄩ 也可當簡拼（ㄧㄅㄧ 要不要、ㄨㄇ 我們），單音節的 ㄧ 仍只是「一」；
        // 照打優先：這段按鍵已能拼出完整讀音的詞（ㄓㄨㄥㄨ 中午）時，靠介音簡拼才對上的詞（中文）再扣分，排在照打之後
        let allowMedialAbbreviation = parsedSyllables.count >= 2
        let medialPenalty = results.isEmpty ? 0.0 : -Self.medialAbbreviationPenalty
        let hasAbbreviatedSyllable = parsedSyllables.contains {
            Self.isAbbreviated($0, allowMedial: allowMedialAbbreviation)
        }
        if hasAbbreviatedSyllable {
            let initKey = parsedSyllables.compactMap { syl -> String? in
                let toneless = syl.tonelessReading
                return toneless.first.map(String.init)
            }.joined(separator: "-")

            let phraseCandidates = abbreviationPhrases?.entries(in: .initials, readingKey: initKey) ?? []
            let initCandidates = indexEntries(.initials, key: initKey) + phraseCandidates
            if !initCandidates.isEmpty {
                for item in initCandidates {
                    if let extra = Self.abbreviationExtraPenalty(candidateReading: item.reading, query: parsedQuery,
                                                                 allowMedial: allowMedialAbbreviation, medialPenalty: medialPenalty) {
                        if seenSurfaces.insert(item.surface).inserted {
                            results.append(
                                LexiconEntry(
                                    reading: item.reading,
                                    surface: item.surface,
                                    score: item.score - 0.45 + extra
                                )
                            )
                        }
                    }
                }
            }
        }

        // 查詢期模糊拼字展開（Query-Time Fuzzy Expansion with Fuzz Penalty & Beam Pruning）
        if fuzzyConfig.enablePhoneticFuzzy {
            let fuzzySequences = FuzzyZhuyinExpander.expandSyllableSequence(
                parsedSyllables,
                config: fuzzyConfig
            )

            for seq in fuzzySequences {
                let seqQuery = QueryReadings(seq.syllables)
                let fuzzyTonelessKey = seq.syllables.map(\.tonelessReading).joined(separator: "-")
                // 僅解碼前 12 筆（與舊版 `prefix(12)` 相同）
                let fuzzyCandidates = indexEntries(.toneless, key: fuzzyTonelessKey, limit: ScoringConstants.tonelessLookupLimit)
                if !fuzzyCandidates.isEmpty {
                    for item in fuzzyCandidates {
                        let mismatchCount = Self.toneMismatchCount(
                            candidateReading: item.reading,
                            query: seqQuery
                        )
                        if mismatchCount == 0 || fuzzyConfig.enableToneErrorTolerance {
                            if seenSurfaces.insert(item.surface).inserted {
                                let tonePenalty = Double(mismatchCount) * fuzzyConfig.toneMismatchPenalty
                                results.append(
                                    LexiconEntry(
                                        reading: item.reading,
                                        surface: item.surface,
                                        score: item.score + seq.totalPenalty + tonePenalty
                                    )
                                )
                            }
                        }
                    }
                }

                // 若為多音節聲母簡拼（如打 `ㄗㄘ` 想找 `ㄓㄔ`「支持」），亦支援聲母近似音簡拼查詢
                if hasAbbreviatedSyllable && seq.syllables.count >= 2 {
                    let fuzzyInitKey = seq.syllables.compactMap { syl -> String? in
                        syl.tonelessReading.first.map(String.init)
                    }.joined(separator: "-")

                    let initCandidates = indexEntries(.initials, key: fuzzyInitKey, limit: 8)
                    if !initCandidates.isEmpty {
                        for item in initCandidates {
                            if let extra = Self.abbreviationExtraPenalty(candidateReading: item.reading, query: seqQuery,
                                                                         allowMedial: allowMedialAbbreviation, medialPenalty: medialPenalty) {
                                if seenSurfaces.insert(item.surface).inserted {
                                    results.append(
                                        LexiconEntry(
                                            reading: item.reading,
                                            surface: item.surface,
                                            score: item.score - 0.45 + seq.totalPenalty + extra
                                        )
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }

        results.sort { $0.score > $1.score }
        return results
    }

    /// 去掉一聲符號（ˉ）。逐鍵解碼的熱點：沒有 ˉ 時直接回傳原字串，不建新字串
    public static func normalizeReadingKey(_ reading: String) -> String {
        guard reading.unicodeScalars.contains("ˉ") else { return reading }
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: reading.unicodeScalars.lazy.filter { $0 != "ˉ" })
        return String(scalars)
    }

    /// 去掉所有聲調符號（ˉˊˇˋ˙）。逐鍵解碼的熱點：以碼位判斷，沒有聲調時直接回傳原字串
    public static func stripTones(fromReadingKey reading: String) -> String {
        guard reading.unicodeScalars.contains(where: BopomofoSymbol.isTone) else { return reading }
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: reading.unicodeScalars.lazy.filter { !BopomofoSymbol.isTone($0) })
        return String(scalars)
    }

    /// 查詢音節預先算好的讀音字串（逐鍵解碼的熱點：比對每個候選詞時不再重建字串）
    struct QueryReadings {
        let syllables: [BopomofoSyllable]
        let lexicon: [String]
        let toneless: [String]

        init(_ syllables: [BopomofoSyllable]) {
            self.syllables = syllables
            self.lexicon = syllables.map(\.lexiconReading)
            self.toneless = syllables.map(\.tonelessReading)
        }
    }

    /// 讀音各音節（`-` 分隔，略過空段，與 `split(separator: "-")` 相同）。
    /// 注音與聲調符號都是單一碼位、沒有標準等價分解，所以以碼位比對與 String 的字元比對結果相同，但快得多
    static func readingParts(_ reading: String) -> [Substring] {
        reading.split(separator: "-")
    }

    /// 碼位逐一相等（注音讀音用；見 `readingParts`）
    static func scalarsEqual(_ part: Substring, _ other: String) -> Bool {
        part.unicodeScalars.elementsEqual(other.unicodeScalars)
    }

    /// `part` 去掉聲調後是否等於 `toneless`（不建立新字串）
    static func tonelessEquals(_ part: Substring, _ toneless: String) -> Bool {
        var expected = toneless.unicodeScalars.makeIterator()
        for scalar in part.unicodeScalars where !BopomofoSymbol.isTone(scalar) {
            guard expected.next() == scalar else { return false }
        }
        return expected.next() == nil
    }

    /// 計算查詢音節中顯式指定的聲調與候選詞讀音不符的音節數量（0 代表完全相容）
    private static func toneMismatchCount(
        candidateReading: String,
        query: QueryReadings
    ) -> Int {
        let candParts = readingParts(candidateReading)
        guard candParts.count == query.syllables.count else { return query.syllables.count }
        var mismatches = 0
        for index in candParts.indices where query.syllables[index].hasExplicitTone {
            if !scalarsEqual(candParts[index], query.lexicon[index]) {
                mismatches += 1
            }
        }
        return mismatches
    }

    /// 簡拼音節：沒有聲調、只有聲母（ㄐ），或允許時只有介音（ㄧㄨㄩ）
    private static func isAbbreviated(_ syllable: BopomofoSyllable, allowMedial: Bool) -> Bool {
        guard syllable.vowel == nil, !syllable.hasExplicitTone else { return false }
        if syllable.consonant != nil { return syllable.medial == nil }
        return allowMedial && syllable.medial != nil
    }

    /// 按鍵已能拼出完整讀音的詞時，只靠介音簡拼（ㄧㄨㄩ）才對上的詞額外扣的分數。
    /// 比較過 0.5／1.0／1.5／2.5（abbrev_fullread）：1.5 讓 ㄓㄨㄥㄨ 維持中午第 1、中文第 2，
    /// 只有罕用的照打詞（蓄意、泰武）被常用簡拼詞（需要、台灣）超過；1.0 會連每一、義務、請勿也被超過
    static let medialAbbreviationPenalty = 1.5

    /// 簡拼候選相容時回傳額外分數（0 或介音簡拼扣分），不相容回傳 nil
    private static func abbreviationExtraPenalty(
        candidateReading: String,
        query: QueryReadings,
        allowMedial: Bool,
        medialPenalty: Double
    ) -> Double? {
        if candidateMatchesPrefixSyllables(candidateReading: candidateReading, query: query,
                                           allowMedial: false) {
            return 0
        }
        guard allowMedial, candidateMatchesPrefixSyllables(candidateReading: candidateReading,
                                                           query: query, allowMedial: true) else {
            return nil
        }
        return medialPenalty
    }

    private static func candidateMatchesPrefixSyllables(
        candidateReading: String,
        query: QueryReadings,
        allowMedial: Bool
    ) -> Bool {
        let candParts = readingParts(candidateReading)
        guard candParts.count == query.syllables.count else { return false }
        for index in candParts.indices {
            let candPart = candParts[index], qSyl = query.syllables[index]
            if isAbbreviated(qSyl, allowMedial: allowMedial) {
                // 只打一個符號的音節：候選讀音以它開頭即可（ㄧ 對 ㄧㄠˋ，ㄐ 對 ㄐㄧㄢˋ）
                if !candPart.unicodeScalars.starts(with: query.toneless[index].unicodeScalars) {
                    return false
                }
            } else if qSyl.hasExplicitTone {
                if !scalarsEqual(candPart, query.lexicon[index]) {
                    return false
                }
            } else {
                if !tonelessEquals(candPart, query.toneless[index]) {
                    return false
                }
            }
        }
        return true
    }
}
