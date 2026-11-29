import Foundation
import os

/// 英文個人學習：記錄使用者打完或選用的字，提高排序；也讓詞表外的字（人名、專有名詞、俚語）出現在建議中。
///
/// - 詞表外的字要打完兩次（或明確點選原樣候選一次，權重 2）才算學會，避免把打錯的字學進來。
/// - 容量上限 `capacity` 筆，超過時淘汰最久未使用者；次數隨時間衰減（半衰期 30 天，同中文學習）。
/// - 存檔在背景序列佇列合併寫入；鍵盤收起時呼叫 `flushPendingWrites()`。
public final class EnglishLearningStore: Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        /// 寫法（保留大小寫，如 Kuo、SwiftUI）
        public var surface: String
        public var count: Int
        public var lastUsed: TimeInterval
        /// 是否為詞表外的字
        public var isOutOfVocabulary: Bool
    }

    public static let defaultCapacity = 1_000
    /// 詞表外的字學會所需次數
    public static let activationCount = 2
    public static let decayHalfLife: TimeInterval = 30 * 24 * 3600
    /// 加分：每倍增一次有效次數加多少（log10 詞頻單位），上限 `maxBoost`
    public static let boostPerDoubling = 0.5
    public static let maxBoost = 3.0

    public let capacity: Int
    private let storageURL: URL?
    private let writeDelay: TimeInterval
    private let now: @Sendable () -> TimeInterval
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let ioQueue = DispatchQueue(label: "com.example.dzdz.EnglishLearningStore.io", qos: .utility)

    private struct State: Sendable {
        /// 小寫鍵 → 詞條
        var entries: [String: Entry] = [:]
        var isDirty = false
        var isWriteScheduled = false
    }

    public init(
        storageURL: URL? = nil,
        capacity: Int = EnglishLearningStore.defaultCapacity,
        writeDelay: TimeInterval = 2.0,
        now: @escaping @Sendable () -> TimeInterval = { Date().timeIntervalSince1970 }
    ) {
        self.storageURL = storageURL
        self.capacity = max(1, capacity)
        self.writeDelay = max(0, writeDelay)
        self.now = now
        if let storageURL { load(from: storageURL) }
    }

    /// 預設存檔位置：鍵盤擴充功能沙盒 `Documents/english_learning_v1.json`
    public static func defaultSandboxURL() -> URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return documents.appendingPathComponent("english_learning_v1.json")
    }

    // MARK: - 記錄

    /// 記錄使用一次。`surface` 為實際送出的寫法；全大寫或句首大寫的打法不覆蓋原本記住的寫法
    public func record(_ surface: String, isOutOfVocabulary: Bool, weight: Int = 1) {
        let key = EnglishLexicon.normalizeKey(surface)
        guard EnglishLexicon.isValidKey(key) else { return }
        let time = now()
        let capacity = self.capacity
        let schedule = state.withLock { s -> Bool in
            var entry = s.entries[key] ?? Entry(surface: surface, count: 0, lastUsed: time, isOutOfVocabulary: isOutOfVocabulary)
            entry.count = min(entry.count + max(1, weight), 10_000)
            entry.lastUsed = time
            entry.isOutOfVocabulary = isOutOfVocabulary
            if Self.prefersSurface(surface, over: entry.surface) { entry.surface = surface }
            s.entries[key] = entry
            if s.entries.count > capacity, let oldest = s.entries.min(by: { $0.value.lastUsed < $1.value.lastUsed })?.key {
                s.entries.removeValue(forKey: oldest)
            }
            s.isDirty = true
            guard self.storageURL != nil, !s.isWriteScheduled else { return false }
            s.isWriteScheduled = true
            return true
        }
        if schedule { scheduleWrite() }
    }

    /// 忘記一個字（長按候選選單）
    @discardableResult
    public func forget(_ word: String) -> Bool {
        let key = EnglishLexicon.normalizeKey(word)
        let (removed, schedule) = state.withLock { s -> (Bool, Bool) in
            guard s.entries.removeValue(forKey: key) != nil else { return (false, false) }
            s.isDirty = true
            guard self.storageURL != nil, !s.isWriteScheduled else { return (true, false) }
            s.isWriteScheduled = true
            return (true, true)
        }
        if schedule { scheduleWrite() }
        return removed
    }

    public func clear() {
        state.withLock { $0 = State(isDirty: true) }
        if storageURL != nil { ioQueue.async { self.writeIfDirty() } }
    }

    // MARK: - 查詢

    /// 是否有學過（含尚未學會的詞表外字）
    public func hasEntry(_ word: String) -> Bool {
        let key = EnglishLexicon.normalizeKey(word)
        return state.withLock { $0.entries[key] != nil }
    }

    /// 已學會：詞表內的字有記錄即算；詞表外的字次數要達到 `activationCount`
    public func isActive(key: String) -> Bool {
        state.withLock { s in
            guard let e = s.entries[key] else { return false }
            return !e.isOutOfVocabulary || e.count >= Self.activationCount
        }
    }

    /// 已學會的詞表外字
    public func activeOutOfVocabulary() -> [(key: String, surface: String)] {
        state.withLock { s in
            s.entries.compactMap { key, e in
                e.isOutOfVocabulary && e.count >= Self.activationCount ? (key, e.surface) : nil
            }
        }
    }

    /// 排序加分（未學會的詞表外字為 0）
    public func boost(key: String) -> Double {
        let time = now()
        return state.withLock { s in
            guard let e = s.entries[key], !e.isOutOfVocabulary || e.count >= Self.activationCount else { return 0 }
            let age = max(0, time - e.lastUsed)
            let effective = Double(min(e.count, 100)) * pow(0.5, age / Self.decayHalfLife)
            guard effective >= 0.25 else { return 0 }
            return min(Self.maxBoost, Self.boostPerDoubling * log2(1 + effective) + 0.5)
        }
    }

    public var count: Int { state.withLock { $0.entries.count } }

    /// 首字大寫或全大寫的寫法多半是句首或強調，不取代原本記住的小寫寫法
    static func prefersSurface(_ new: String, over old: String) -> Bool {
        if new == old { return false }
        let newLower = new == new.lowercased()
        let oldLower = old == old.lowercased()
        if newLower { return true }
        if oldLower { return false }
        // 兩者都有大寫：有內部大寫（iPhone、McDonald）者優先
        return new.dropFirst().contains(where: \.isUppercase)
    }

    // MARK: - 存檔

    public func flushPendingWrites() {
        guard storageURL != nil else { return }
        ioQueue.sync { writeIfDirty() }
    }

    private func scheduleWrite() {
        ioQueue.asyncAfter(deadline: .now() + writeDelay) { [self] in writeIfDirty() }
    }

    private func writeIfDirty() {
        guard let storageURL else { return }
        let snapshot = state.withLock { s -> [String: Entry]? in
            s.isWriteScheduled = false
            guard s.isDirty else { return nil }
            s.isDirty = false
            return s.entries
        }
        guard let snapshot else { return }
        do {
            let data = try JSONEncoder().encode(snapshot)
            try FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: storageURL, options: .atomic)
        } catch {
            state.withLock { $0.isDirty = true }
        }
    }

    private func load(from url: URL) {
        guard let data = try? Data(contentsOf: url),
              var decoded = try? JSONDecoder().decode([String: Entry].self, from: data) else { return }
        decoded = decoded.filter { EnglishLexicon.isValidKey($0.key) }
        if decoded.count > capacity {
            let keep = decoded.sorted { $0.value.lastUsed > $1.value.lastUsed }.prefix(capacity)
            decoded = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        let loaded = decoded
        state.withLock { $0.entries = loaded }
    }
}
