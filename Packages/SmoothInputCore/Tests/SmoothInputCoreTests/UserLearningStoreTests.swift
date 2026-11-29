import Foundation
import XCTest
@testable import SmoothInputCore

final class UserLearningStoreTests: XCTestCase {
    private static let consonants = ["ㄅ", "ㄆ", "ㄇ", "ㄈ", "ㄉ", "ㄊ", "ㄋ", "ㄌ", "ㄍ", "ㄎ", "ㄏ",
                                     "ㄐ", "ㄑ", "ㄒ", "ㄓ", "ㄔ", "ㄕ", "ㄖ", "ㄗ", "ㄘ", "ㄙ"]
    private static let tones = ["", "ˊ", "ˇ", "ˋ"]

    /// 產生第 i 筆測試詞條：讀音在有限組合中循環（讓次索引的鍵彼此碰撞），詞彙則各不相同
    private func syntheticEntry(_ i: Int) -> (reading: String, surface: String) {
        let c = Self.consonants
        let first = c[i % c.count] + "ㄚ" + Self.tones[(i / c.count) % Self.tones.count]
        let second = c[(i / 7) % c.count] + "ㄧ"
        return ("\(first)-\(second)", "詞\(i)")
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UserLearningStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testCapacityIsBoundedWithLRUEvictionAndIndexesStayBounded() {
        // 測試用的時間戳很小，「現在」固定在最後一筆附近，避免時間衰減影響 LRU 驗證
        let store = UserLearningStore(now: { 22_000 })
        XCTAssertEqual(store.capacity, 2_000)

        for i in 0..<2_000 {
            let e = syntheticEntry(i)
            store.recordSelection(reading: e.reading, surface: e.surface, timestamp: TimeInterval(i))
        }
        XCTAssertEqual(store.learnedPhraseCount, 2_000)
        let sizesAtCapacity = store.indexSizes()
        XCTAssertEqual(sizesAtCapacity.records, 2_000)
        XCTAssertEqual(sizesAtCapacity.toneless, 2_000)
        XCTAssertEqual(sizesAtCapacity.initials, 2_000)

        // 重新點選第 0 筆使其變為最近使用，接著新增 1 筆：應淘汰第 1 筆（最久未使用）而保留第 0 筆
        let e0 = syntheticEntry(0)
        let e1 = syntheticEntry(1)
        store.recordSelection(reading: e0.reading, surface: e0.surface, timestamp: 5_000)
        let extra = syntheticEntry(2_000)
        store.recordSelection(reading: extra.reading, surface: extra.surface, timestamp: 5_001)
        XCTAssertEqual(store.learnedPhraseCount, 2_000)
        XCTAssertGreaterThan(store.scoreBoost(reading: e0.reading, surface: e0.surface), 0)
        XCTAssertEqual(store.scoreBoost(reading: e1.reading, surface: e1.surface), 0)

        for i in 2_001..<12_000 {
            let e = syntheticEntry(i)
            store.recordSelection(reading: e.reading, surface: e.surface, timestamp: TimeInterval(10_000 + i))
            XCTAssertLessThanOrEqual(store.learnedPhraseCount, 2_000)
        }

        // 筆數與三個索引大小皆維持在上限內：查詢成本不會隨歷史輸入量成長
        XCTAssertEqual(store.learnedPhraseCount, 2_000)
        let sizesAfter = store.indexSizes()
        XCTAssertEqual(sizesAfter.records, 2_000)
        XCTAssertEqual(sizesAfter.toneless, 2_000)
        XCTAssertEqual(sizesAfter.initials, 2_000)

        // 被淘汰的詞條必須同時從無聲調與聲母簡拼索引移除
        let evicted = syntheticEntry(2_000)
        let evictedSyllables = evicted.reading.split(separator: "-").map(String.init)
        XCTAssertEqual(store.scoreBoost(reading: evicted.reading, surface: evicted.surface), 0)
        XCTAssertFalse(store.learnedEntries(matchingSyllables: evictedSyllables).contains { $0.surface == evicted.surface })
        let tonelessQuery = evictedSyllables.map { LexiconStore.stripTones(fromReadingKey: $0) }
        XCTAssertFalse(store.learnedEntries(matchingSyllables: tonelessQuery).contains { $0.surface == evicted.surface })

        // 最近的詞條仍可經由三種索引查到
        let newest = syntheticEntry(11_999)
        let newestSyllables = newest.reading.split(separator: "-").map(String.init)
        XCTAssertTrue(store.learnedEntries(matchingSyllables: newestSyllables).contains { $0.surface == newest.surface })
        XCTAssertGreaterThan(
            store.scoreBoost(reading: LexiconStore.stripTones(fromReadingKey: newest.reading), surface: newest.surface),
            0
        )
        XCTAssertGreaterThan(
            store.scoreBoost(reading: UserLearningStore.initialsKey(fromReading: newest.reading), surface: newest.surface),
            0
        )

        // 保留的必定是最近使用的 2,000 筆
        let oldestKept = store.allEntries().map(\.lastUsedTimestamp).min() ?? 0
        XCTAssertEqual(oldestKept, TimeInterval(10_000 + 12_000 - 2_000))
    }

    func testRecordSelectionDoesNotWriteSynchronouslyAndFlushPersists() throws {
        let dir = try makeTempDirectory()
        let url = dir.appendingPathComponent("nested/user_learning.json")
        let store = UserLearningStore(storageURL: url, writeDelay: 60)

        store.recordSelection(reading: "ㄅㄚ", surface: "芭")
        store.recordSelection(reading: "ㄊㄞˊ-ㄅㄟˇ-ㄕˋ", surface: "台北市", weight: 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "選字時不應在呼叫端同步寫檔")

        store.flushPendingWrites()
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))

        let reloaded = UserLearningStore(storageURL: url)
        XCTAssertEqual(reloaded.learnedPhraseCount, 2)
        XCTAssertEqual(reloaded.allEntries().first { $0.surface == "台北市" }?.count, 2)

        // 無待寫變更時 flush 不應出錯
        reloaded.flushPendingWrites()

        store.clear()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(store.learnedPhraseCount, 0)
    }

    func testCoalescedBackgroundWriteHappensAfterDelay() throws {
        let dir = try makeTempDirectory()
        let url = dir.appendingPathComponent("user_learning.json")
        let store = UserLearningStore(storageURL: url, writeDelay: 0.05)

        for i in 0..<50 {
            let e = syntheticEntry(i)
            store.recordSelection(reading: e.reading, surface: e.surface, timestamp: TimeInterval(i))
        }

        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if UserLearningStore(storageURL: url).learnedPhraseCount == 50 {
                return
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTFail("背景合併寫檔未在期限內完成")
    }

    func testLoadTrimsOversizedFileToCapacityKeepingMostRecent() throws {
        let dir = try makeTempDirectory()
        let url = dir.appendingPathComponent("user_learning.json")

        var payload: [String: [String: LearnedEntry]] = [:]
        for i in 0..<2_500 {
            let e = syntheticEntry(i)
            let key = LexiconStore.normalizeReadingKey(e.reading)
            payload[key, default: [:]][e.surface] = LearnedEntry(
                reading: key, surface: e.surface, count: 1, lastUsedTimestamp: TimeInterval(i)
            )
        }
        try JSONEncoder().encode(payload).write(to: url)

        let store = UserLearningStore(storageURL: url, writeDelay: 60)
        XCTAssertEqual(store.learnedPhraseCount, 2_000)
        XCTAssertEqual(store.indexSizes().toneless, 2_000)
        XCTAssertEqual(store.indexSizes().initials, 2_000)
        XCTAssertEqual(store.allEntries().map(\.lastUsedTimestamp).min(), 500)

        // 裁切後應排程回寫，flush 後檔案也只剩 2,000 筆
        store.flushPendingWrites()
        let reloaded = UserLearningStore(storageURL: url)
        XCTAssertEqual(reloaded.learnedPhraseCount, 2_000)
    }

    func testDefaultSandboxURLIgnoresAppGroup() {
        let url = UserLearningStore.defaultSandboxURL()
        XCTAssertEqual(url.lastPathComponent, "user_learning_v2.json")
        XCTAssertFalse(url.path.contains("group.com.example.dzdz"))
    }

    // MARK: - 時間衰減

    func testStaleSingleSelectionExpiresButFrequentOneSurvives() {
        let day: TimeInterval = 24 * 3600
        let start: TimeInterval = 1_800_000_000
        let store = UserLearningStore(now: { start + 61 * day })
        store.recordSelection(reading: "ㄕㄡ-ㄏㄨㄛˋ", surface: "收或", timestamp: start)
        store.recordSelection(reading: "ㄕㄡ-ㄉㄠˋ", surface: "收到", weight: 10, timestamp: start)

        XCTAssertEqual(store.scoreBoost(reading: "ㄕㄡ-ㄏㄨㄛˋ", surface: "收或"), 0, "點 1 次、61 天未用應失效")
        XCTAssertGreaterThan(store.scoreBoost(reading: "ㄕㄡ-ㄉㄠˋ", surface: "收到"), 0, "點 10 次的詞 61 天後仍有效")
        XCTAssertEqual(store.learnedEntries(matchingSyllables: ["ㄕㄡ", "ㄏㄨㄛˋ"]).map(\.surface), [])
    }

    func testRecentSelectionKeepsFullBoost() {
        let start: TimeInterval = 1_800_000_000
        let store = UserLearningStore(now: { start })
        store.recordSelection(reading: "ㄕㄡ-ㄏㄨㄛˋ", surface: "收或", timestamp: start)
        XCTAssertEqual(store.learnedEntries(matchingSyllables: ["ㄕㄡ", "ㄏㄨㄛˋ"]).map(\.surface), ["收或"])
    }

    // MARK: - 聲母比對相容性

    func testCompatibilityRequiresFullSyllablesToMatch() {
        XCTAssertFalse(UserLearningStore.isCompatible(query: ["ㄒㄧㄢ", "ㄗㄞ"], entryReading: "ㄒㄩㄢˇ-ㄗㄜˊ"))
        XCTAssertTrue(UserLearningStore.isCompatible(query: ["ㄒ", "ㄗ"], entryReading: "ㄒㄩㄢˇ-ㄗㄜˊ"))
        XCTAssertTrue(UserLearningStore.isCompatible(query: ["ㄒㄩㄢ", "ㄗ"], entryReading: "ㄒㄩㄢˇ-ㄗㄜˊ"))
        XCTAssertFalse(UserLearningStore.isCompatible(query: ["ㄒㄧ", "ㄗ"], entryReading: "ㄒㄩㄢˇ-ㄗㄜˊ"))
        // ㄕ 單獨成音節（是）與聲母簡拼兩種解讀都接受
        XCTAssertTrue(UserLearningStore.isCompatible(query: ["ㄕ", "ㄈㄡ"], entryReading: "ㄕˋ-ㄈㄡˇ"))
        // 有標聲調就是完整音節：ㄓˋ（智）不可對到 ㄓㄨㄢˋ（撰）
        XCTAssertFalse(UserLearningStore.isCompatible(query: ["ㄓˋ", "ㄒㄧㄝˋ"], entryReading: "ㄓㄨㄢˋ-ㄒㄧㄝˇ"))
        XCTAssertTrue(UserLearningStore.isCompatible(query: ["ㄓˋ", "ㄒㄧㄝˋ"], entryReading: "ㄓˋ-ㄒㄧㄝˋ"))
    }

    func testForgetRemovesAllTonesOfSameSurface() {
        let store = UserLearningStore()
        store.recordSelection(reading: "ㄒㄩˋ-ㄧˋ", surface: "蓄意")
        store.recordSelection(reading: "ㄒㄩ-ㄧ", surface: "蓄意")
        store.recordSelection(reading: "ㄒㄩ-ㄧㄠˋ", surface: "需要")
        XCTAssertTrue(store.hasLearnedEntry(reading: "ㄒㄩˋ-ㄧˋ", surface: "蓄意"))
        XCTAssertEqual(store.forget(reading: "ㄒㄩˋ-ㄧˋ", surface: "蓄意"), 2)
        XCTAssertFalse(store.hasLearnedEntry(reading: "ㄒㄩˋ-ㄧˋ", surface: "蓄意"))
        XCTAssertTrue(store.hasLearnedEntry(reading: "ㄒㄩ-ㄧㄠˋ", surface: "需要"), "其他詞不受影響")
        XCTAssertEqual(store.forget(reading: "ㄒㄩˋ-ㄧˋ", surface: "蓄意"), 0)
    }
}
