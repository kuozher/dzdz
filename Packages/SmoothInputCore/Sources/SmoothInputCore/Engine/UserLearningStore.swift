import Foundation
import os

public struct LearnedEntry: Codable, Equatable, Sendable {
    public let reading: String
    public let surface: String
    public var count: Int
    public var lastUsedTimestamp: TimeInterval

    public init(reading: String, surface: String, count: Int, lastUsedTimestamp: TimeInterval) {
        self.reading = reading
        self.surface = surface
        self.count = count
        self.lastUsedTimestamp = lastUsedTimestamp
    }
}

/// 個人學習詞庫：僅記錄使用者「明確點選」的候選詞。
///
/// - 容量上限：以 (讀音, 詞彙) 為一筆，超過 `capacity` 時依 `lastUsedTimestamp` 淘汰最久未使用者（LRU），
///   並同步清除無聲調／聲母簡拼次索引，確保記憶體與查詢成本有上限。
/// - 持久化：寫檔一律在私有序列佇列（`ioQueue`）上背景執行，並以 `writeDelay`（預設 2 秒）合併多次變更；
///   快照於鎖內取得、編碼與原子寫入在鎖外進行。鍵盤消失時請呼叫 `flushPendingWrites()` 立即落盤。
/// - 執行緒安全：所有可變狀態皆封裝於 `OSAllocatedUnfairLock<LearningState>`，類別本身只有不可變屬性，
///   因此可由編譯器檢查 `Sendable`。鎖內絕不進行檔案 I/O，也不在鎖內同步派送至 `ioQueue`，避免死結。
public final class UserLearningStore: Sendable {
    /// 預設容量上限（筆）
    public static let defaultCapacity = 2_000
    /// 預設寫檔合併延遲（秒）
    public static let defaultWriteDelay: TimeInterval = 2.0
    /// 時間衰減半衰期：有效次數 = 次數 × 0.5^(未使用天數 / 30)
    public static let decayHalfLife: TimeInterval = 30 * 24 * 3600
    /// 有效次數低於此值的詞條不再參與排序（點 1 次約 60 天後失效；點 10 次約 160 天）
    public static let minimumEffectiveCount = 0.25

    public let capacity: Int
    private let storageURL: URL?
    private let writeDelay: TimeInterval
    private let now: @Sendable () -> TimeInterval
    private let state = OSAllocatedUnfairLock(initialState: LearningState())
    /// 專責檔案 I/O 的序列佇列；寫檔快照在此佇列內才取得，因此較晚的寫入必然帶著較新的內容
    private let ioQueue = DispatchQueue(label: "com.example.dzdz.UserLearningStore.io", qos: .utility)

    public init(
        storageURL: URL? = nil,
        capacity: Int = UserLearningStore.defaultCapacity,
        writeDelay: TimeInterval = UserLearningStore.defaultWriteDelay,
        now: @escaping @Sendable () -> TimeInterval = { Date().timeIntervalSince1970 }
    ) {
        self.now = now
        self.storageURL = storageURL
        self.capacity = max(1, capacity)
        self.writeDelay = max(0, writeDelay)
        if let storageURL {
            loadFromDisk(url: storageURL)
        }
    }

    /// 學習檔案預設位置：鍵盤擴充功能自己的沙盒 `Documents/user_learning_v2.json`。
    /// 免費 Apple ID 無法使用 App Group，因此不再依賴共享容器。
    /// v2：修正聲母比對後重新開始學習；舊版 `user_learning.json` 含聲母比對誤學的詞，由 `removeLegacyFiles()` 刪除。
    public static func defaultSandboxURL() -> URL {
        sandboxDocuments().appendingPathComponent("user_learning_v2.json")
    }

    /// 刪除舊版學習檔（只清一次：檔案不存在時不做事）
    public static func removeLegacyFiles() {
        let legacy = sandboxDocuments().appendingPathComponent("user_learning.json")
        try? FileManager.default.removeItem(at: legacy)
    }

    private static func sandboxDocuments() -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
    }

    public static func initialsKey(fromReading reading: String) -> String {
        let toneless = LexiconStore.stripTones(fromReadingKey: LexiconStore.normalizeReadingKey(reading))
        return toneless
            .split(separator: "-")
            .compactMap { $0.first.map(String.init) }
            .joined(separator: "-")
    }

    /// 隨時間衰減後的有效次數（上限 100）
    static func effectiveCount(_ entry: LearnedEntry, at time: TimeInterval) -> Double {
        let age = max(0, time - entry.lastUsedTimestamp)
        return Double(min(entry.count, 100)) * pow(0.5, age / decayHalfLife)
    }

    /// 輸入音節只打了聲母（簡拼）；ㄓㄔㄕㄖㄗㄘㄙ 單獨成音節時兩種解讀都成立，也視為可簡拼。
    /// 有標聲調（ˊˇˋ˙）的音節是完整音節（ㄓˋ 智），不算簡拼。
    static func isInitialOnly(_ syllable: String) -> Bool {
        syllable.count == 1 && BopomofoSymbol.consonants.contains(syllable)
    }

    /// 學習詞讀音與輸入是否相容：只打聲母的音節比對聲母，其餘音節的無聲調讀音必須相同。
    /// 避免完整打出的讀音（ㄒㄧㄢ-ㄗㄞ 現在）因聲母相同而被學過的詞（ㄒㄩㄢˇ-ㄗㄜˊ 選擇）蓋掉。
    /// `query` 為輸入音節（可含聲調）。
    static func isCompatible(query: [String], entryReading: String) -> Bool {
        let entrySyllables = LexiconStore.stripTones(fromReadingKey: entryReading).split(separator: "-")
        guard entrySyllables.count == query.count else { return false }
        for (raw, entry) in zip(query, entrySyllables) {
            let query = LexiconStore.stripTones(fromReadingKey: raw)
            if isInitialOnly(raw) {
                guard entry.first.map(String.init) == query else { return false }
            } else if query != entry {
                return false
            }
        }
        return true
    }

    public func recordSelection(
        reading: String,
        surface: String,
        weight: Int = 1,
        timestamp: TimeInterval? = nil
    ) {
        // 未指定時用學習庫的時鐘（與計算衰減的 `now` 一致，重播與測試可替換）
        let timestamp = timestamp ?? now()
        let normKey = LexiconStore.normalizeReadingKey(reading)
        guard !normKey.isEmpty,
              !surface.isEmpty,
              !surface.contains(where: { BopomofoSymbol.isValid(String($0)) }) else { return }
        let increment = max(1, weight)
        let capacity = self.capacity
        let persists = storageURL != nil

        let shouldSchedule = state.withLock { s -> Bool in
            var entry = s.records[normKey]?[surface]
                ?? LearnedEntry(reading: normKey, surface: surface, count: 0, lastUsedTimestamp: timestamp)
            entry.count += increment
            entry.lastUsedTimestamp = timestamp
            s.upsert(entry)
            s.evictLeastRecentlyUsed(toCapacity: capacity)
            s.generation &+= 1
            return persists && s.markDirtyNeedsScheduling()
        }
        if shouldSchedule {
            scheduleCoalescedWrite()
        }
    }

    /// 學習記錄對上查詢的層級：讀音完全相同 ▸ 無調讀音相同 ▸ 聲母相同且相容
    private enum MatchTier {
        case exact, toneless, initials
    }

    /// 依層級找出某讀音與詞彙的學習記錄（`scoreBoost` 與 `segmentBonus` 共用，兩者對上的必須是同一筆）。
    /// 逐鍵解碼的熱點：沒學過任何詞時不必查；聲母索引的查詢鍵只在前兩種都沒對上時才計算
    private static func matchedEntry(
        in s: LearningState, normKey: String, tonelessKey: String, surface: String
    ) -> (entry: LearnedEntry, tier: MatchTier)? {
        guard !s.records.isEmpty else { return nil }
        if let entry = s.records[normKey]?[surface] { return (entry, .exact) }
        if let entry = s.resolve(s.tonelessIndex[tonelessKey]?[surface], surface: surface) { return (entry, .toneless) }
        let initKey = initialsKey(fromReading: normKey)
        if !initKey.isEmpty, let entry = s.resolve(s.initialsIndex[initKey]?[surface], surface: surface),
           isCompatible(query: normKey.split(separator: "-").map(String.init), entryReading: entry.reading) {
            return (entry, .initials)
        }
        return nil
    }

    /// 長詞學習的超線性加分（確保長詞學習永遠壓過多個短詞學習總和）
    private static func spanBonus(_ span: Double) -> Double {
        pow(span, 1.85) * 6.0
    }

    /// 計算個人學習加權分數（依音節數超線性放大，確保長詞學習永遠壓過多個短詞學習總和）
    public func scoreBoost(reading: String, surface: String) -> Double {
        let normKey = LexiconStore.normalizeReadingKey(reading)
        let tonelessKey = LexiconStore.stripTones(fromReadingKey: normKey)
        let span = Double(max(1, normKey.split(separator: "-").count))
        let spanBonus = Self.spanBonus(span)
        let time = now()

        return state.withLock { s -> Double in
            guard let (entry, tier) = Self.matchedEntry(in: s, normKey: normKey, tonelessKey: tonelessKey, surface: surface)
            else { return 0.0 }
            let count = Self.effectiveCount(entry, at: time)
            guard count >= Self.minimumEffectiveCount else { return 0.0 }
            switch tier {
            case .exact:
                return (24.0 + count * 2.0) * span + spanBonus
            case .toneless:
                return (22.0 + count * 1.8) * span + spanBonus
            case .initials:
                // 單音節若僅為聲母簡拼（例如只打「ㄍ」查詢「ㄍㄨㄛ 郭」），僅給微幅加權，避免單字壓過多字詞組
                if span == 1 && tonelessKey != LexiconStore.stripTones(fromReadingKey: entry.reading) {
                    return min(2.0, 0.8 + min(count, 10) * 0.15)
                }
                return (20.0 + count * 1.6) * span + spanBonus
            }
        }
    }

    /// 組句（逐段計分）用的學習加分，單位與詞庫分數相同（log10）：
    /// 基本 +1.0，次數每加倍再 +0.5，上限 +3.0。
    /// 舊版直接加上 `scoreBoost`（每音節約 +30），遠大於詞與詞之間 1～3 的分差，
    /// 學過的單字（是、在、號）會把多字詞拆散（超市 → 超是）；整段讀音完全相同時的「排第 1」改由整句候選清單負責。
    public static let segmentBonusBase = 1.0
    public static let segmentBonusPerDoubling = 0.5
    public static let segmentBonusCap = 3.0

    public func segmentBonus(reading: String, surface: String) -> Double {
        let normKey = LexiconStore.normalizeReadingKey(reading)
        let tonelessKey = LexiconStore.stripTones(fromReadingKey: normKey)
        let time = now()
        let count = state.withLock { s -> Double in
            guard let (entry, _) = Self.matchedEntry(in: s, normKey: normKey, tonelessKey: tonelessKey, surface: surface)
            else { return 0 }
            return Self.effectiveCount(entry, at: time)
        }
        guard count >= Self.minimumEffectiveCount else { return 0 }
        return min(Self.segmentBonusCap, Self.segmentBonusBase + Self.segmentBonusPerDoubling * log2(max(1, count)))
    }

    /// 直接回傳與目前輸入音節（含聲母簡拼如 `["ㄍ", "ㄒ", "ㄕ"]`、`["ㄅ", "ㄇ", "ㄙ", "ㄍ"]`）相符的個人學習詞條
    public func learnedEntries(matchingSyllables rawSyllables: [String]) -> [LexiconEntry] {
        guard !rawSyllables.isEmpty else { return [] }
        let parsed = rawSyllables.map { BopomofoSyllableParser.parse($0).first ?? BopomofoSyllable() }
        let exactKey = parsed.map(\.lexiconReading).joined(separator: "-")
        let tonelessKey = parsed.map(\.tonelessReading).joined(separator: "-")
        let initKey = parsed.compactMap { $0.tonelessReading.first.map(String.init) }.joined(separator: "-")
        let syllableCount = rawSyllables.count
        let span = Double(syllableCount)
        let spanBonus = Self.spanBonus(span)
        let querySyllables = parsed.map(\.lexiconReading)
        let time = now()

        let matched = state.withLock { s -> [String: LearnedEntry] in
            var matched: [String: LearnedEntry] = [:]
            if let exactMap = s.records[exactKey] {
                for (k, v) in exactMap { matched[k] = v }
            }
            if let tonelessMap = s.tonelessIndex[tonelessKey] {
                for (k, keys) in tonelessMap where matched[k] == nil {
                    if let v = s.resolve(keys, surface: k) { matched[k] = v }
                }
            }
            if !initKey.isEmpty, let initMap = s.initialsIndex[initKey] {
                for (k, keys) in initMap where matched[k] == nil {
                    guard let v = s.resolve(keys, surface: k) else { continue }
                    // 單音節僅聲母簡拼（如只打「ㄍ」而非「ㄍㄨㄛ」）不直接由 learnedEntries 注入高分，避免單字拆碎多字詞
                    if syllableCount == 1 {
                        let entryToneless = LexiconStore.stripTones(fromReadingKey: v.reading)
                        if entryToneless != tonelessKey {
                            continue
                        }
                    }
                    if v.surface.count == syllableCount,
                       Self.isCompatible(query: querySyllables, entryReading: v.reading) {
                        matched[k] = v
                    }
                }
            }
            return matched
        }

        // 依衰減後的有效次數排序（與整句組字的學習加分同一個量）：用原始次數時，單音節的候選列第 1（取這裡的第一筆）
        // 會與按標點送出的組字結果不同（在／再交替選時，畫面「再」、送出「在」）
        return matched.values
            .map { (entry: $0, count: Self.effectiveCount($0, at: time)) }
            .filter { $0.count >= Self.minimumEffectiveCount }
            .sorted {
                if $0.count != $1.count { return $0.count > $1.count }
                return $0.entry.lastUsedTimestamp > $1.entry.lastUsedTimestamp
            }
            .map { item in
                LexiconEntry(
                    reading: item.entry.reading,
                    surface: item.entry.surface,
                    score: (22.0 + item.count * 2.0) * span + spanBonus
                )
            }
    }

    /// 某讀音與詞彙目前的學習記錄（選字前先取，供撤銷選字時還原）
    public func entry(reading: String, surface: String) -> LearnedEntry? {
        let normKey = LexiconStore.normalizeReadingKey(reading)
        return state.withLock { $0.records[normKey]?[surface] }
    }

    /// 這個讀音與詞彙的有效選字次數（隨時間衰減，見 `decayHalfLife`）；沒有記錄為 0
    public func effectiveSelectionCount(reading: String, surface: String) -> Double {
        guard let entry = entry(reading: reading, surface: surface) else { return 0 }
        return Self.effectiveCount(entry, at: now())
    }

    /// 撤銷一次選字的學習：還原成選字前的記錄（`previous` 為 nil 表示選字前沒有記錄，直接移除）
    public func restoreEntry(reading: String, surface: String, to previous: LearnedEntry?) {
        let normKey = LexiconStore.normalizeReadingKey(reading)
        guard !normKey.isEmpty, !surface.isEmpty else { return }
        let persists = storageURL != nil
        let shouldSchedule = state.withLock { s -> Bool in
            if let previous {
                s.upsert(previous)
            } else {
                s.remove(reading: normKey, surface: surface)
            }
            s.generation &+= 1
            return persists && s.markDirtyNeedsScheduling()
        }
        if shouldSchedule {
            scheduleCoalescedWrite()
        }
    }

    /// 這個詞是否有學習記錄（同字形、無調讀音相同者都算；長按候選選單判斷是否顯示「忘記學習」）
    public func hasLearnedEntry(reading: String, surface: String) -> Bool {
        let tonelessKey = LexiconStore.stripTones(fromReadingKey: LexiconStore.normalizeReadingKey(reading))
        return state.withLock { !($0.tonelessIndex[tonelessKey]?[surface]?.isEmpty ?? true) }
    }

    /// 忘記這個詞的學習記錄：刪除同字形、無調讀音相同的所有記錄（不同聲調、分段組合記憶都一併刪除）；回傳刪除筆數
    @discardableResult
    public func forget(reading: String, surface: String) -> Int {
        let tonelessKey = LexiconStore.stripTones(fromReadingKey: LexiconStore.normalizeReadingKey(reading))
        let persists = storageURL != nil
        let (removed, shouldSchedule) = state.withLock { s -> (Int, Bool) in
            let readings = s.tonelessIndex[tonelessKey]?[surface] ?? []
            for reading in readings { s.remove(reading: reading, surface: surface) }
            guard !readings.isEmpty else { return (0, false) }
            s.generation &+= 1
            return (readings.count, persists && s.markDirtyNeedsScheduling())
        }
        if shouldSchedule {
            scheduleCoalescedWrite()
        }
        return removed
    }

    /// 目前學習詞筆數（以 (讀音, 詞彙) 計）
    public var learnedPhraseCount: Int {
        state.withLock { $0.entryCount }
    }

    public func allEntries() -> [LearnedEntry] {
        state.withLock { s in
            s.records.values
                .flatMap(\.values)
                .sorted { $0.lastUsedTimestamp > $1.lastUsedTimestamp }
        }
    }

    /// 清除全部學習記錄並刪除檔案（同步等待先前排入的寫檔完成後才刪除，確保檔案不會被舊快照覆寫回來）
    public func clear() {
        state.withLock { s in
            s.removeAll()
            s.generation &+= 1
            s.isDirty = false
        }
        guard let storageURL else { return }
        ioQueue.sync {
            try? FileManager.default.removeItem(at: storageURL)
        }
    }

    /// 立即將尚未寫入的變更同步落盤（例如鍵盤 `viewWillDisappear` 時於主執行緒呼叫）。
    /// 會等待 I/O 佇列上進行中的寫檔完成；無待寫變更時幾乎不耗時。
    public func flushPendingWrites() {
        guard storageURL != nil else { return }
        ioQueue.sync {
            writeSnapshotIfDirty()
        }
    }

    // MARK: - 內部（供引擎快取與測試使用）

    /// 每次學習內容變動即遞增，供 `GramambularEngine` 判斷組字快取是否失效
    var generation: UInt64 {
        state.withLock { $0.generation }
    }

    /// 主表與兩個次索引中（鍵, 詞彙, 讀音）三元組的總數，用於驗證索引大小有上限
    func indexSizes() -> (records: Int, toneless: Int, initials: Int) {
        state.withLock { s in
            (
                s.entryCount,
                s.tonelessIndex.values.reduce(0) { $0 + $1.values.reduce(0) { $0 + $1.count } },
                s.initialsIndex.values.reduce(0) { $0 + $1.values.reduce(0) { $0 + $1.count } }
            )
        }
    }

    // MARK: - 持久化

    private func scheduleCoalescedWrite() {
        ioQueue.asyncAfter(deadline: .now() + writeDelay) { [self] in
            self.writeSnapshotIfDirty()
        }
    }

    /// 僅能在 `ioQueue` 上執行：鎖內取快照，鎖外編碼並原子寫入
    private func writeSnapshotIfDirty() {
        dispatchPrecondition(condition: .onQueue(ioQueue))
        guard let storageURL else { return }
        let snapshot = state.withLock { s -> [String: [String: LearnedEntry]]? in
            s.isWriteScheduled = false
            guard s.isDirty else { return nil }
            s.isDirty = false
            return s.records
        }
        guard let snapshot else { return }
        do {
            let data = try JSONEncoder().encode(snapshot)
            try FileManager.default.createDirectory(
                at: storageURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: storageURL, options: .atomic)
        } catch {
            // 寫檔失敗時保留髒標記，待下一次變更或 flushPendingWrites() 再重試
            state.withLock { $0.isDirty = true }
        }
    }

    private func loadFromDisk(url: URL) {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: [String: LearnedEntry]].self, from: data) else {
            return
        }
        var loaded: [LearnedEntry] = []
        for (normKey, bucket) in decoded {
            for (surface, entry) in bucket {
                guard !surface.isEmpty,
                      !surface.contains(where: { BopomofoSymbol.isValid(String($0)) }) else {
                    continue
                }
                // 以外層鍵與內層鍵為準，避免檔案內容不一致時索引錯置
                loaded.append(LearnedEntry(
                    reading: normKey,
                    surface: surface,
                    count: entry.count,
                    lastUsedTimestamp: entry.lastUsedTimestamp
                ))
            }
        }
        // 檔案超過容量時（例如舊版無上限的檔案）只保留最近使用的 `capacity` 筆
        let trimmed = loaded.count > capacity
        if trimmed {
            loaded.sort(by: LearningState.isMoreRecent)
            loaded.removeLast(loaded.count - capacity)
        }
        let persists = storageURL != nil
        let shouldSchedule = state.withLock { [loaded] s -> Bool in
            s.removeAll()
            for entry in loaded { s.upsert(entry) }
            s.generation &+= 1
            return trimmed && persists && s.markDirtyNeedsScheduling()
        }
        if shouldSchedule {
            scheduleCoalescedWrite()
        }
    }
}

/// 受鎖保護的學習狀態。次索引只存放「主表讀音鍵」，實際詞條一律回主表取得，淘汰時不會殘留過期副本。
struct LearningState: Sendable {
    /// 主儲存表：normReadingKey -> (surface -> LearnedEntry)
    var records: [String: [String: LearnedEntry]] = [:]
    /// 無聲調索引：tonelessKey -> (surface -> 主表讀音鍵集合)
    var tonelessIndex: [String: [String: Set<String>]] = [:]
    /// 聲母簡拼索引（如 "ㄅ-ㄇ-ㄙ-ㄍ"）-> (surface -> 主表讀音鍵集合)
    var initialsIndex: [String: [String: Set<String>]] = [:]
    var entryCount = 0
    var generation: UInt64 = 0
    var isDirty = false
    var isWriteScheduled = false

    /// LRU 排序：較近使用者在前；時間相同時依次數、讀音、詞彙排序以保持決定性
    static func isMoreRecent(_ a: LearnedEntry, _ b: LearnedEntry) -> Bool {
        if a.lastUsedTimestamp != b.lastUsedTimestamp { return a.lastUsedTimestamp > b.lastUsedTimestamp }
        if a.count != b.count { return a.count > b.count }
        if a.reading != b.reading { return a.reading < b.reading }
        return a.surface < b.surface
    }

    mutating func upsert(_ entry: LearnedEntry) {
        if records[entry.reading]?[entry.surface] == nil {
            entryCount += 1
            let tonelessKey = LexiconStore.stripTones(fromReadingKey: entry.reading)
            tonelessIndex[tonelessKey, default: [:]][entry.surface, default: []].insert(entry.reading)
            let initKey = UserLearningStore.initialsKey(fromReading: entry.reading)
            if !initKey.isEmpty {
                initialsIndex[initKey, default: [:]][entry.surface, default: []].insert(entry.reading)
            }
        }
        records[entry.reading, default: [:]][entry.surface] = entry
    }

    mutating func remove(reading: String, surface: String) {
        guard records[reading]?.removeValue(forKey: surface) != nil else { return }
        if records[reading]?.isEmpty == true {
            records.removeValue(forKey: reading)
        }
        entryCount -= 1
        Self.unindex(&tonelessIndex, key: LexiconStore.stripTones(fromReadingKey: reading), surface: surface, reading: reading)
        let initKey = UserLearningStore.initialsKey(fromReading: reading)
        if !initKey.isEmpty {
            Self.unindex(&initialsIndex, key: initKey, surface: surface, reading: reading)
        }
    }

    /// 超過容量時淘汰最久未使用的詞條（每次新增最多超出 1 筆，線性掃描 2,000 筆成本可忽略）
    mutating func evictLeastRecentlyUsed(toCapacity capacity: Int) {
        while entryCount > capacity {
            var oldest: LearnedEntry?
            for bucket in records.values {
                for entry in bucket.values where oldest.map({ Self.isMoreRecent($0, entry) }) ?? true {
                    oldest = entry
                }
            }
            guard let oldest else { return }
            remove(reading: oldest.reading, surface: oldest.surface)
        }
    }

    mutating func removeAll() {
        records.removeAll()
        tonelessIndex.removeAll()
        initialsIndex.removeAll()
        entryCount = 0
    }

    /// 標記有待寫入變更；若尚未排程寫檔則回傳 true，由呼叫端在鎖外排程
    mutating func markDirtyNeedsScheduling() -> Bool {
        isDirty = true
        guard !isWriteScheduled else { return false }
        isWriteScheduled = true
        return true
    }

    /// 由次索引的讀音鍵集合取回詞條；同一詞彙對應多個讀音時取最近使用者（與舊版「最後寫入者覆蓋」一致）
    func resolve(_ readings: Set<String>?, surface: String) -> LearnedEntry? {
        guard let readings else { return nil }
        var best: LearnedEntry?
        for reading in readings {
            guard let entry = records[reading]?[surface] else { continue }
            if best.map({ Self.isMoreRecent(entry, $0) }) ?? true {
                best = entry
            }
        }
        return best
    }

    private static func unindex(
        _ index: inout [String: [String: Set<String>]],
        key: String,
        surface: String,
        reading: String
    ) {
        index[key]?[surface]?.remove(reading)
        if index[key]?[surface]?.isEmpty == true {
            index[key]?.removeValue(forKey: surface)
        }
        if index[key]?.isEmpty == true {
            index.removeValue(forKey: key)
        }
    }
}
