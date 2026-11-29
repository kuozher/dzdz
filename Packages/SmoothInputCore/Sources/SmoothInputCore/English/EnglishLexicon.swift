import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// 英文詞表（`english.bin`，由 `tools/english_binary.py` 從 `LexiconSource/english.tsv` 編成，格式見該腳本）。
///
/// 詞條依小寫查詢鍵的位元組順序排序，同一前綴的詞是連續區段，可當成字典樹逐層走訪（見 `EnglishSuggestionEngine`）。
/// 以 mmap 唯讀映射，不在載入時解碼任何詞條；測試可用 `init(entries:)` 在記憶體中建立同格式資料。
public final class EnglishLexicon: @unchecked Sendable {
    // `@unchecked Sendable`：資料區唯讀，初始化後屬性皆不可變。

    static let magic: [UInt8] = Array("SIEN".utf8)
    static let version: UInt32 = 1
    static let headerSize = 32
    static let entryStride = 12

    private let base: UnsafeRawPointer
    private let length: Int
    private let isMapped: Bool
    private let entryTableOffset: Int
    private let poolOffset: Int
    /// 詞條數
    public let count: Int

    /// 隨套件打包的英文詞表；找不到或格式錯誤時為 nil
    public static func loadBundled() -> EnglishLexicon? {
        guard let url = CoreResources.url(forResource: "english", withExtension: "bin") else { return nil }
        return try? EnglishLexicon(fileURL: url)
    }

    public init(fileURL: URL) throws(LexiconStoreError) {
        let fd = open(fileURL.path, O_RDONLY)
        guard fd >= 0 else { throw LexiconStoreError.resourceNotFound }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size >= Self.headerSize else { throw LexiconStoreError.invalidFormat }
        let size = Int(info.st_size)
        guard let mapped = mmap(nil, size, PROT_READ, MAP_PRIVATE, fd, 0), mapped != MAP_FAILED else {
            throw LexiconStoreError.invalidFormat
        }
        let raw = UnsafeRawPointer(mapped)
        guard let layout = Self.validate(raw, size: size) else {
            munmap(mapped, size)
            throw LexiconStoreError.invalidFormat
        }
        base = raw
        length = size
        isMapped = true
        (count, entryTableOffset, poolOffset) = layout
    }

    /// 由 (寫法, 分數) 在記憶體中建立詞表（測試與工作台用；規則同 `tools/english_binary.py`）
    public convenience init(entries: [(String, Double)]) {
        self.init(bytes: Self.encode(entries))!
    }

    init?(bytes: [UInt8]) {
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: max(bytes.count, 1), alignment: 8)
        bytes.withUnsafeBytes { buffer.copyMemory(from: $0.baseAddress!, byteCount: bytes.count) }
        guard let layout = Self.validate(UnsafeRawPointer(buffer), size: bytes.count) else {
            buffer.deallocate()
            return nil
        }
        base = UnsafeRawPointer(buffer)
        length = bytes.count
        isMapped = false
        (count, entryTableOffset, poolOffset) = layout
    }

    deinit {
        if isMapped {
            munmap(UnsafeMutableRawPointer(mutating: base), length)
        } else {
            UnsafeMutableRawPointer(mutating: base).deallocate()
        }
    }

    private static func validate(_ raw: UnsafeRawPointer, size: Int) -> (Int, Int, Int)? {
        guard size >= headerSize else { return nil }
        func u32(_ offset: Int) -> Int {
            Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
        }
        let magicOK = (0..<4).allSatisfy { raw.load(fromByteOffset: $0, as: UInt8.self) == magic[$0] }
        guard magicOK, UInt32(u32(4)) == version, u32(8) == size else { return nil }
        let count = u32(12), entries = u32(16), pool = u32(20), poolLength = u32(24)
        guard entries >= headerSize, pool >= headerSize,
              entries + count * entryStride <= size, pool + poolLength <= size else { return nil }
        // 逐筆檢查查詢鍵與寫法都落在字串池內：讀取時不再檢查，壞檔要在這裡擋下（只在載入時一次，約 14.5 萬筆、掃過約 1.7MB 詞條表）
        for i in 0..<count {
            let e = entries + i * entryStride
            let keyEnd = u32(e) + Int(raw.load(fromByteOffset: e + 8, as: UInt8.self))
            let surfaceEnd = u32(e + 4) + Int(raw.load(fromByteOffset: e + 9, as: UInt8.self))
            guard keyEnd <= poolLength, surfaceEnd <= poolLength else { return nil }
        }
        return (count, entries, pool)
    }

    // MARK: - 讀取

    @inline(__always) private func entry(_ i: Int) -> Int { entryTableOffset + i * Self.entryStride }

    @inline(__always) private func u32(_ offset: Int) -> Int {
        Int(UInt32(littleEndian: base.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
    }

    /// 查詢鍵長度（位元組）
    @inline(__always) func keyLength(_ i: Int) -> Int {
        Int(base.load(fromByteOffset: entry(i) + 8, as: UInt8.self))
    }

    /// 查詢鍵第 `position` 個位元組（呼叫端保證 position < keyLength）
    @inline(__always) func keyByte(_ i: Int, _ position: Int) -> UInt8 {
        base.load(fromByteOffset: poolOffset + u32(entry(i)) + position, as: UInt8.self)
    }

    /// log10 相對詞頻
    @inline(__always) public func score(_ i: Int) -> Double {
        Double(Int16(littleEndian: base.loadUnaligned(fromByteOffset: entry(i) + 10, as: Int16.self))) / 100
    }

    public func key(_ i: Int) -> String {
        string(offset: u32(entry(i)), length: keyLength(i))
    }

    /// 詞的寫法（保留大小寫，如 iPhone、Google）
    public func surface(_ i: Int) -> String {
        let e = entry(i)
        return string(offset: u32(e + 4), length: Int(base.load(fromByteOffset: e + 9, as: UInt8.self)))
    }

    private func string(offset: Int, length: Int) -> String {
        let pointer = base.advanced(by: poolOffset + offset).assumingMemoryBound(to: UInt8.self)
        return String(decoding: UnsafeBufferPointer(start: pointer, count: length), as: UTF8.self)
    }

    /// 區段 [lo, hi) 內（都以同一個長 depth 的前綴開頭）第 depth 個位元組 > `byte` 的第一個位置
    func upperBound(_ lo: Int, _ hi: Int, depth: Int, byte: UInt8) -> Int {
        var lo = lo, hi = hi
        while lo < hi {
            let mid = (lo + hi) >> 1
            if keyLength(mid) > depth && keyByte(mid, depth) > byte { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }

    /// 查詢鍵完全等於 `key` 的詞條索引（同鍵依分數由高到低）
    public func indices(ofKey key: String) -> Range<Int> {
        let bytes = Array(key.utf8)
        var lo = 0, hi = count
        for (depth, byte) in bytes.enumerated() {
            lo = lowerBound(lo, hi, depth: depth, byte: byte)
            hi = upperBound(lo, hi, depth: depth, byte: byte)
            if lo >= hi { return 0..<0 }
        }
        var end = lo
        while end < hi && keyLength(end) == bytes.count { end += 1 }
        return lo..<end
    }

    func lowerBound(_ lo: Int, _ hi: Int, depth: Int, byte: UInt8) -> Int {
        var lo = lo, hi = hi
        while lo < hi {
            let mid = (lo + hi) >> 1
            if keyLength(mid) <= depth || keyByte(mid, depth) < byte { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    // MARK: - 編碼（與 tools/english_binary.py 相同）

    static func normalizeKey(_ word: String) -> String {
        word.replacingOccurrences(of: "\u{2019}", with: "'").lowercased()
    }

    static func isValidKey(_ key: String) -> Bool {
        !key.isEmpty && key.utf8.count <= 255 && key.utf8.allSatisfy { ($0 >= 97 && $0 <= 122) || $0 == 39 }
    }

    static func encode(_ entries: [(String, Double)]) -> [UInt8] {
        var best: [String: (key: String, score: Double)] = [:]
        for (word, score) in entries {
            let surface = word.replacingOccurrences(of: "\u{2019}", with: "'")
            let key = normalizeKey(word)
            guard isValidKey(key), surface.utf8.count <= 255 else { continue }
            if let old = best[surface], old.score >= score { continue }
            best[surface] = (key, score)
        }
        let sorted = best.map { (key: $0.value.key, surface: $0.key, score: $0.value.score) }.sorted {
            let a = Array($0.key.utf8), b = Array($1.key.utf8)
            if a != b { return a.lexicographicallyPrecedes(b) }
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.surface < $1.surface
        }
        var pool: [UInt8] = []
        var offsets: [String: Int] = [:]
        func intern(_ s: String) -> Int {
            if let o = offsets[s] { return o }
            offsets[s] = pool.count
            pool.append(contentsOf: Array(s.utf8))
            return pool.count - s.utf8.count
        }
        var table: [UInt8] = []
        func put32(_ v: Int, into a: inout [UInt8]) { withUnsafeBytes(of: UInt32(v).littleEndian) { a.append(contentsOf: $0) } }
        for item in sorted {
            let k = intern(item.key)
            let s = item.surface == item.key ? k : intern(item.surface)
            put32(k, into: &table)
            put32(s, into: &table)
            table.append(UInt8(item.key.utf8.count))
            table.append(UInt8(item.surface.utf8.count))
            let q = Int16(max(-32768, min(32767, (item.score * 100).rounded())))
            withUnsafeBytes(of: q.littleEndian) { table.append(contentsOf: $0) }
        }
        let entriesOffset = headerSize
        let poolStart = entriesOffset + table.count
        let total = poolStart + pool.count
        var out: [UInt8] = magic
        put32(Int(version), into: &out)
        put32(total, into: &out)
        put32(sorted.count, into: &out)
        put32(entriesOffset, into: &out)
        put32(poolStart, into: &out)
        put32(pool.count, into: &out)
        put32(0, into: &out)
        return out + table + pool
    }
}
