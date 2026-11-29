import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// 詞庫索引種類（對應 `lexicon.bin` 內四組索引的排列順序）
enum LexiconIndexKind: Int, Sendable, CaseIterable {
    case exact = 0
    case toneless = 1
    case initials = 2
    /// 保留槽位：原為詞面前綴聯想索引，2026-11 起聯想詞改由 `NextWordModel` 提供，編譯器寫入空索引（不改檔案版面）
    case associated = 3
}

/// 以 `mmap(2)` 唯讀映射 `lexicon.bin`（由 `tools/lexicon_binary.py` 產生，格式說明見該腳本開頭註解）。
///
/// 只保留映射起點指標與標頭欄位，不在載入時建立任何字典或解碼任何詞條；
/// 查詢時以二分搜尋定位索引鍵，再解碼該鍵實際用到的資料列。
/// 映射的檔案分頁為乾淨分頁（clean pages），系統可隨時回收，不計入鍵盤擴充功能的
/// 記憶體占用（phys_footprint）。
final class MappedLexicon: @unchecked Sendable {
    // `@unchecked Sendable`：映射區為 PROT_READ 唯讀且初始化後所有屬性皆不可變，可安全跨執行緒共用。

    static let magic: [UInt8] = Array("SILX".utf8)
    static let version: UInt32 = 2
    static let headerSize = 128
    private static let builderVersionOffset = 76
    private static let sourceSHA256Offset = 80
    private static let entryStride = 16
    private static let keyRecordStride = 8

    private struct IndexSection {
        let keyCount: Int
        let keyTableOffset: Int
        let postingsOffset: Int
        let postingCount: Int
    }

    private let base: UnsafeRawPointer
    private let length: Int
    private let poolOffset: Int
    private let poolLength: Int
    private let entryCount: Int
    private let entryTableOffset: Int
    private let sections: [IndexSection]
    private let cache = DecodedListCache()
    /// 清掉已解碼詞條清單的快取（記憶體警告用）
    func releaseCaches() { cache.removeAll() }
    /// 標頭記錄的編譯器版本（`tools/lexicon_binary.py` 的 BUILDER_VERSION）
    let builderVersion: UInt32
    /// 標頭記錄的來源 `lexicon.tsv` SHA-256（小寫十六進位）
    let sourceSHA256: String

    init(fileURL: URL) throws(LexiconStoreError) {
        let fd = open(fileURL.path, O_RDONLY)
        guard fd >= 0 else { throw LexiconStoreError.resourceNotFound }
        defer { close(fd) }

        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size >= Self.headerSize else {
            throw LexiconStoreError.invalidFormat
        }
        let size = Int(info.st_size)
        guard let mapped = mmap(nil, size, PROT_READ, MAP_PRIVATE, fd, 0),
              mapped != MAP_FAILED else {
            throw LexiconStoreError.invalidFormat
        }
        let raw = UnsafeRawPointer(mapped)

        func u32(_ offset: Int) -> Int {
            Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
        }

        let magicOK = (0..<4).allSatisfy { raw.load(fromByteOffset: $0, as: UInt8.self) == Self.magic[$0] }
        guard magicOK, UInt32(u32(4)) == Self.version, u32(8) == size else {
            munmap(mapped, size)
            throw LexiconStoreError.invalidFormat
        }

        let poolOffset = u32(12)
        let poolLength = u32(16)
        let entryCount = u32(20)
        let entryTableOffset = u32(24)

        var sections: [IndexSection] = []
        var valid = poolOffset + poolLength <= size
            && entryTableOffset + entryCount * Self.entryStride <= size
        for i in 0..<LexiconIndexKind.allCases.count where valid {
            let descriptor = 28 + i * 12
            let keyCount = u32(descriptor)
            let keyTableOffset = u32(descriptor + 4)
            let postingsOffset = u32(descriptor + 8)
            guard keyTableOffset + (keyCount + 1) * Self.keyRecordStride <= size else {
                valid = false
                break
            }
            let postingCount = u32(keyTableOffset + keyCount * Self.keyRecordStride + 4)
            guard postingsOffset + postingCount * 4 <= size else {
                valid = false
                break
            }
            sections.append(
                IndexSection(
                    keyCount: keyCount,
                    keyTableOffset: keyTableOffset,
                    postingsOffset: postingsOffset,
                    postingCount: postingCount
                )
            )
        }
        guard valid else {
            munmap(mapped, size)
            throw LexiconStoreError.invalidFormat
        }

        self.base = raw
        self.length = size
        self.poolOffset = poolOffset
        self.poolLength = poolLength
        self.entryCount = entryCount
        self.entryTableOffset = entryTableOffset
        self.sections = sections
        self.builderVersion = UInt32(u32(Self.builderVersionOffset))
        self.sourceSHA256 = (0..<32).map {
            let byte = raw.load(fromByteOffset: Self.sourceSHA256Offset + $0, as: UInt8.self)
            let hex = String(byte, radix: 16)
            return byte < 0x10 ? "0" + hex : hex
        }.joined()
    }

    deinit {
        munmap(UnsafeMutableRawPointer(mutating: base), length)
    }

    // MARK: - 查詢

    /// 讀音類索引（exact／toneless／initials）查詢，最多解碼 `limit` 筆詞條。
    /// 逐鍵輸入時引擎會對相同的音節區間重複查詢，故以小型快取保存最近解碼過的清單。
    func entries(in kind: LexiconIndexKind, readingKey: String, limit: Int = .max) -> [LexiconEntry] {
        guard kind != .associated else { return [] }
        let cacheKey = DecodedListCache.Key(kind: kind, readingKey: readingKey, limit: limit)
        if let cached = cache.lookup(cacheKey) {
            return cached
        }
        let decoded = decodeEntries(in: kind, readingKey: readingKey, limit: limit)
        cache.store(decoded, for: cacheKey)
        return decoded
    }

    private func decodeEntries(in kind: LexiconIndexKind, readingKey: String, limit: Int) -> [LexiconEntry] {
        guard let encoded = CompactReading.encode(readingKey) else { return [] }
        return entries(in: kind, encodedKey: encoded, limit: limit)
    }

    /// 以已編碼的讀音鍵直接查詢（不經字串編碼與清單快取；按鍵層級解碼自有快取）
    func entries(in kind: LexiconIndexKind, encodedKey encoded: [UInt8], limit: Int) -> [LexiconEntry] {
        guard let range = postingRange(in: kind, key: encoded) else { return [] }
        let section = sections[kind.rawValue]
        let count = min(range.count, max(limit, 0))
        var out: [LexiconEntry] = []
        out.reserveCapacity(count)
        for i in range.lowerBound..<(range.lowerBound + count) {
            let entryID = u32(section.postingsOffset + i * 4)
            if let entry = entry(at: entryID) {
                out.append(entry)
            }
        }
        return out
    }

    /// 是否有任何索引鍵以 `prefix`（`CompactReading` 編碼，以音節為單位）開頭。
    /// 緊湊編碼每個音節固定 2 位元組且鍵表依位元組序排列，同前綴的鍵必定相鄰，
    /// 以下界二分搜尋找到第一個不小於前綴的鍵後比對開頭即可，不需額外記憶體。
    func hasKey(in kind: LexiconIndexKind, withEncodedPrefix prefix: [UInt8]) -> Bool {
        let section = sections[kind.rawValue]
        var low = 0
        var high = section.keyCount
        return prefix.withUnsafeBytes { prefixBuffer -> Bool in
            while low < high {
                let mid = (low + high) / 2
                guard let candidate = poolBytes(at: u32(section.keyTableOffset + mid * Self.keyRecordStride)) else {
                    return false
                }
                if Self.compare(candidate, prefixBuffer) < 0 { low = mid + 1 } else { high = mid }
            }
            guard low < section.keyCount,
                  let first = poolBytes(at: u32(section.keyTableOffset + low * Self.keyRecordStride)),
                  first.count >= prefixBuffer.count else { return false }
            return prefixBuffer.count == 0
                || memcmp(first.baseAddress!, prefixBuffer.baseAddress!, prefixBuffer.count) == 0
        }
    }

    /// 測試用：各索引的鍵數量
    func keyCount(of kind: LexiconIndexKind) -> Int {
        sections[kind.rawValue].keyCount
    }

    // MARK: - 低階讀取

    @inline(__always)
    private func u32(_ offset: Int) -> Int {
        Int(UInt32(littleEndian: base.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
    }

    /// 字串池中長度前綴字串的內容（越界時回傳 nil）
    private func poolBytes(at ref: Int) -> UnsafeRawBufferPointer? {
        guard ref < poolLength else { return nil }
        let start = poolOffset + ref
        let count = Int(base.load(fromByteOffset: start, as: UInt8.self))
        guard ref + 1 + count <= poolLength else { return nil }
        return UnsafeRawBufferPointer(start: base + start + 1, count: count)
    }

    private func entry(at id: Int) -> LexiconEntry? {
        guard id < entryCount else { return nil }
        let row = entryTableOffset + id * Self.entryStride
        guard let readingBytes = poolBytes(at: u32(row)),
              let surfaceBytes = poolBytes(at: u32(row + 4)) else { return nil }
        let bits = UInt64(littleEndian: base.loadUnaligned(fromByteOffset: row + 8, as: UInt64.self))
        return LexiconEntry(
            reading: CompactReading.decode(readingBytes),
            surface: String(decoding: surfaceBytes, as: UTF8.self),
            score: Double(bitPattern: bits)
        )
    }

    /// 以二分搜尋找出索引鍵（位元組序）對應的清單範圍
    private func postingRange(in kind: LexiconIndexKind, key: [UInt8]) -> Range<Int>? {
        let section = sections[kind.rawValue]
        var low = 0
        var high = section.keyCount
        let found: Int? = key.withUnsafeBytes { keyBuffer -> Int? in
            while low < high {
                let mid = (low + high) / 2
                guard let candidate = poolBytes(at: u32(section.keyTableOffset + mid * Self.keyRecordStride)) else {
                    return nil
                }
                let order = Self.compare(candidate, keyBuffer)
                if order == 0 { return mid }
                if order < 0 { low = mid + 1 } else { high = mid }
            }
            return nil
        }
        guard let index = found else { return nil }
        let record = section.keyTableOffset + index * Self.keyRecordStride
        let start = u32(record + 4)
        let end = u32(record + Self.keyRecordStride + 4)
        guard start <= end, end <= section.postingCount else { return nil }
        return start..<end
    }

    private static func compare(_ lhs: UnsafeRawBufferPointer, _ rhs: UnsafeRawBufferPointer) -> Int {
        let common = min(lhs.count, rhs.count)
        if common > 0, let l = lhs.baseAddress, let r = rhs.baseAddress {
            let result = memcmp(l, r, common)
            if result != 0 { return Int(result) }
        }
        return lhs.count - rhs.count
    }
}

/// 最近解碼清單的有界快取：以快取的詞條總數為上限（空清單以 1 計），超過時先進先出淘汰。
/// 上限 8,192 筆約占 1MB 以內，換取逐鍵重複查詢時免再二分搜尋與解碼字串。
final class DecodedListCache: @unchecked Sendable {
    // `@unchecked Sendable`：所有可變狀態皆由 `lock` 保護。

    struct Key: Hashable {
        let kind: LexiconIndexKind
        let readingKey: String
        let limit: Int
    }

    static let entryBudget = 8_192

    private let lock = FastLock()
    private var storage: [Key: [LexiconEntry]] = [:]
    private var insertionOrder: [Key] = []
    private var evictionCursor = 0
    private var cachedWeight = 0

    func lookup(_ key: Key) -> [LexiconEntry]? {
        lock.lock()
        defer { lock.unlock() }
        return storage[key]
    }

    func store(_ list: [LexiconEntry], for key: Key) {
        let weight = max(list.count, 1)
        guard weight <= Self.entryBudget else { return }
        lock.lock()
        defer { lock.unlock() }
        guard storage[key] == nil else { return }

        while cachedWeight + weight > Self.entryBudget, evictionCursor < insertionOrder.count {
            let victim = insertionOrder[evictionCursor]
            evictionCursor += 1
            if let removed = storage.removeValue(forKey: victim) {
                cachedWeight -= max(removed.count, 1)
            }
        }
        // 已淘汰的鍵累積過多時壓縮佇列，避免無限成長
        if evictionCursor > 1_024 && evictionCursor * 2 > insertionOrder.count {
            insertionOrder.removeFirst(evictionCursor)
            evictionCursor = 0
        }

        storage[key] = list
        insertionOrder.append(key)
        cachedWeight += weight
    }

    /// 收到記憶體警告時清空（之後查詢照常重新解碼）
    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        storage = [:]
        insertionOrder = []
        evictionCursor = 0
        cachedWeight = 0
    }
}

/// 緊湊注音編碼：每個音節 2 位元組（大端序 UInt16），
/// code = 聲母 + 22 × (介音 + 4 × (韻母 + 14 × 聲調))，須與 `tools/lexicon_binary.py` 完全一致。
enum CompactReading {
    static let consonants: [Unicode.Scalar] = [
        "ㄅ", "ㄆ", "ㄇ", "ㄈ", "ㄉ", "ㄊ", "ㄋ", "ㄌ", "ㄍ", "ㄎ", "ㄏ",
        "ㄐ", "ㄑ", "ㄒ", "ㄓ", "ㄔ", "ㄕ", "ㄖ", "ㄗ", "ㄘ", "ㄙ"
    ]
    static let medials: [Unicode.Scalar] = ["ㄧ", "ㄨ", "ㄩ"]
    static let vowels: [Unicode.Scalar] = [
        "ㄚ", "ㄛ", "ㄜ", "ㄝ", "ㄞ", "ㄟ", "ㄠ", "ㄡ", "ㄢ", "ㄣ", "ㄤ", "ㄥ", "ㄦ"
    ]
    static let tones: [Unicode.Scalar] = ["ˊ", "ˇ", "ˋ", "˙", "ˉ"]

    private static let slotTables: [[Unicode.Scalar]] = [consonants, medials, vowels, tones]
    private static let slotRadix = [1, 22, 22 * 4, 22 * 4 * 14]
    /// 每個音節解碼後的最大 UTF-8 位元組數（3 個注音符號 × 3 + 聲調 2）再加分隔號
    private static let maxBytesPerSyllable = 12

    /// 符號 -> (欄位, 編碼值) 的快速對照（避免逐一線性搜尋）
    private struct SymbolCode {
        let slot: Int
        let value: Int
    }

    private static let symbolCodes: [UInt32: SymbolCode] = {
        var map: [UInt32: SymbolCode] = [:]
        for (slot, table) in slotTables.enumerated() {
            for (idx, scalar) in table.enumerated() {
                map[scalar.value] = SymbolCode(slot: slot, value: (idx + 1) * slotRadix[slot])
            }
        }
        return map
    }()

    /// 各欄位符號的 UTF-8 位元組（索引 0 為「無」）
    private static let slotUTF8: [[[UInt8]]] = slotTables.map { table in
        [[]] + table.map { Array(String($0).utf8) }
    }

    /// 以 `-` 分隔的讀音字串 -> 緊湊位元組。任一音節不符「聲母、介音、韻母、聲調依序各至多一個且非空」
    /// 時回傳 nil（此類字串不可能等於詞庫中的任何索引鍵）。
    static func encode(_ reading: String) -> [UInt8]? {
        var out: [UInt8] = []
        out.reserveCapacity(8)
        var code = 0
        var nextSlot = 0

        for scalar in reading.unicodeScalars {
            if scalar == "-" {
                guard code != 0 else { return nil }
                out.append(UInt8(code >> 8))
                out.append(UInt8(code & 0xFF))
                code = 0
                nextSlot = 0
                continue
            }
            guard let symbol = symbolCodes[scalar.value], symbol.slot >= nextSlot else { return nil }
            code += symbol.value
            nextSlot = symbol.slot + 1
        }
        guard code != 0 else { return nil }
        out.append(UInt8(code >> 8))
        out.append(UInt8(code & 0xFF))
        return out
    }

    static func decode(_ bytes: UnsafeRawBufferPointer) -> String {
        let syllableCount = bytes.count / 2
        guard syllableCount > 0 else { return "" }
        // 先寫入堆疊暫存區再建立字串，讓 15 位元組以內的讀音直接成為免配置的小字串
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: syllableCount * maxBytesPerSyllable) { buffer in
            var written = 0
            func emit(_ slot: Int, _ idx: Int) {
                guard idx > 0, idx < slotUTF8[slot].count else { return }
                for byte in slotUTF8[slot][idx] {
                    buffer[written] = byte
                    written += 1
                }
            }
            for s in 0..<syllableCount {
                if s > 0 {
                    buffer[written] = UInt8(ascii: "-")
                    written += 1
                }
                let code = Int(bytes[s * 2]) << 8 | Int(bytes[s * 2 + 1])
                emit(0, code % 22)
                emit(1, (code / 22) % 4)
                emit(2, (code / 88) % 14)
                emit(3, code / 1232)
            }
            return String(decoding: UnsafeBufferPointer(rebasing: buffer[..<written]), as: UTF8.self)
        }
    }
}
