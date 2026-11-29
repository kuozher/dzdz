import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// 前後文加成（bigram）：前一個詞之後，哪個詞比較常見。
///
/// 資料來自新酷音 chewing_v4 static_lm（libchewing-data，CC BY 4.0），由 `tools/build_bigram_pmi.py`
/// 以本專案詞庫篩選、算出 PMI（log10 P(後詞|前詞) − log10 P(後詞)），`tools/bigram_binary.py` 編成 `bigram.bin`（格式見該腳本）。
/// 正式環境以 `mmap` 唯讀映射，不在載入時解碼任何資料列；測試可用 `init(rows:)` 在記憶體中建立。
///
/// 計分：後詞分數 = min(原分數 + 加成 × PMI, −0.05)，與原分數取較高者（只加分）。
/// PMI 只依字面計算，不分讀音；同一詞段內字面不重複，所以以字面比對即可。
public final class BigramModel: @unchecked Sendable {
    // `@unchecked Sendable`：映射區唯讀且初始化後所有屬性皆不可變，可安全跨執行緒共用。

    static let magic: [UInt8] = Array("SIBG".utf8)
    static let version: UInt32 = 2
    private static let headerSize = 40
    private static let previousRecordStride = 12
    private static let rowStride = 5
    /// 強度以 1 位元組量化：PMI × 31
    private static let strengthScale = 31.0

    /// 預設加成（評測：新酷音 static_lm 在 2.0 最佳，2.5 起鄰鍵誤觸類別開始退步）
    public static let defaultBoost: Double = 2.0
    /// bigram 分數上限（log10 機率須為負值）
    static let scoreCeiling: Double = -0.05

    /// 加成值：越大越容易讓前後文推翻單詞頻率
    public let boost: Double

    /// 某個前詞的所有後詞（依字面 UTF-8 位元組序排列，二分搜尋）
    public struct Successors: Sendable {
        fileprivate enum Rows: Sendable {
            case mapped(start: Int, end: Int)
            case inMemory([String: Double])
        }

        fileprivate let rows: Rows
        /// 這個前詞之後最大的強度，供呼叫端提早停止（候選依分數由高到低時，加上它仍贏不了就不必再找）
        public let maxStrength: Double
        fileprivate unowned let model: BigramModel

        /// 後詞的強度（PMI）；沒有資料為 nil
        public func strength(of surface: String) -> Double? {
            switch rows {
            case .inMemory(let map):
                return map[surface]
            case .mapped(let start, let end):
                return model.mappedStrength(of: surface, rows: start..<end)
            }
        }

        public var count: Int {
            switch rows {
            case .inMemory(let map): return map.count
            case .mapped(let start, let end): return end - start
            }
        }

        /// 所有後詞依強度由高到低（同強度依字面 UTF-8 位元組序）；供下一個詞預測，每個前詞只有數筆
        public func ranked() -> [String] {
            let pairs: [(surface: String, strength: Double)]
            switch rows {
            case .inMemory(let map):
                pairs = map.map { ($0.key, $0.value) }
            case .mapped(let start, let end):
                pairs = (start..<end).compactMap { model.mappedRow(at: $0) }
            }
            return pairs.sorted {
                $0.strength != $1.strength ? $0.strength > $1.strength
                    : Array($0.surface.utf8).lexicographicallyPrecedes(Array($1.surface.utf8))
            }.map(\.surface)
        }
    }

    private enum Storage {
        case mapped(base: UnsafeRawPointer, length: Int, previousCount: Int, previousTableOffset: Int,
                    rowCount: Int, rowTableOffset: Int, poolOffset: Int, poolLength: Int)
        case inMemory([String: [String: Double]])
    }

    private let storage: Storage

    private static let cachedShared: BigramModel? = {
        guard let url = CoreResources.url(forResource: "bigram", withExtension: "bin") else { return nil }
        return try? BigramModel(fileURL: url)
    }()

    /// 隨套件打包的 bigram（`bigram.bin`）；找不到或格式錯誤時為 nil，引擎退回只用單詞頻率
    public static func sharedDefault() -> BigramModel? {
        cachedShared
    }

    /// 以不同加成值載入內建 bigram（評測調參用）
    public static func loadBundled(boost: Double) -> BigramModel? {
        guard let url = CoreResources.url(forResource: "bigram", withExtension: "bin") else { return nil }
        return try? BigramModel(fileURL: url, boost: boost)
    }

    /// 評測用：載入任意 bigram 檔（例如比較不同來源）
    public static func load(fileURL: URL, boost: Double? = nil) -> BigramModel? {
        try? BigramModel(fileURL: fileURL, boost: boost)
    }

    init(fileURL: URL, boost: Double? = nil) throws(LexiconStoreError) {
        let fd = open(fileURL.path, O_RDONLY)
        guard fd >= 0 else { throw .resourceNotFound }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size >= Self.headerSize else { throw .invalidFormat }
        let size = Int(info.st_size)
        guard let mapped = mmap(nil, size, PROT_READ, MAP_PRIVATE, fd, 0), mapped != MAP_FAILED else {
            throw .invalidFormat
        }
        let raw = UnsafeRawPointer(mapped)
        func u32(_ offset: Int) -> Int {
            Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
        }
        let magicOK = (0..<4).allSatisfy { raw.load(fromByteOffset: $0, as: UInt8.self) == Self.magic[$0] }
        let previousCount = u32(12), previousTableOffset = u32(16)
        let rowCount = u32(20), rowTableOffset = u32(24)
        let poolOffset = u32(28), poolLength = u32(32)
        guard magicOK, UInt32(u32(4)) == Self.version, u32(8) == size,
              previousTableOffset + (previousCount + 1) * Self.previousRecordStride <= size,
              rowTableOffset + rowCount * Self.rowStride <= size,
              poolOffset + poolLength <= size else {
            munmap(mapped, size)
            throw .invalidFormat
        }
        self.storage = .mapped(base: raw, length: size, previousCount: previousCount,
                               previousTableOffset: previousTableOffset, rowCount: rowCount,
                               rowTableOffset: rowTableOffset, poolOffset: poolOffset, poolLength: poolLength)
        self.boost = boost ?? Self.defaultBoost
    }

    /// 測試用：在記憶體中建立（strength 為 PMI）
    public init(rows: [(previous: String, surface: String, strength: Double)], boost: Double = BigramModel.defaultBoost) {
        var map: [String: [String: Double]] = [:]
        for row in rows {
            map[row.previous, default: [:]][row.surface] = row.strength
        }
        self.storage = .inMemory(map)
        self.boost = boost
    }

    deinit {
        if case .mapped(let base, let length, _, _, _, _, _, _) = storage {
            munmap(UnsafeMutableRawPointer(mutating: base), length)
        }
    }

    /// 某候選接在前詞之後的分數；`unigramScore` 為候選原本（含學習加成）的分數
    func score(unigramScore: Double, strength: Double) -> Double {
        min(unigramScore + boost * strength, max(unigramScore, Self.scoreCeiling))
    }

    /// 前詞之後的後詞；沒有資料為 nil
    public func successors(of previous: String) -> Successors? {
        switch storage {
        case .inMemory(let map):
            guard let rows = map[previous], !rows.isEmpty else { return nil }
            return Successors(rows: .inMemory(rows), maxStrength: rows.values.max() ?? 0, model: self)
        case .mapped(let base, _, let previousCount, let previousTableOffset, let rowCount, _, _, _):
            let key = Array(previous.utf8)
            var low = 0
            var high = previousCount
            var found: Int?
            key.withUnsafeBytes { keyBuffer in
                while low < high {
                    let mid = (low + high) / 2
                    guard let candidate = poolBytes(u32(base, previousTableOffset + mid * Self.previousRecordStride)) else { return }
                    let order = Self.compare(candidate, keyBuffer)
                    if order == 0 { found = mid; return }
                    if order < 0 { low = mid + 1 } else { high = mid }
                }
            }
            guard let index = found else { return nil }
            let record = previousTableOffset + index * Self.previousRecordStride
            let start = u32(base, record + 4)
            let end = u32(base, record + Self.previousRecordStride + 4)
            guard start < end, end <= rowCount else { return nil }
            let maxStrength = Double(base.load(fromByteOffset: record + 8, as: UInt8.self)) / Self.strengthScale
            return Successors(rows: .mapped(start: start, end: end), maxStrength: maxStrength, model: self)
        }
    }

    // MARK: - 映射區讀取

    private func u32(_ base: UnsafeRawPointer, _ offset: Int) -> Int {
        Int(UInt32(littleEndian: base.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
    }

    private func poolBytes(_ ref: Int) -> UnsafeRawBufferPointer? {
        guard case .mapped(let base, _, _, _, _, _, let poolOffset, let poolLength) = storage, ref < poolLength else {
            return nil
        }
        let count = Int(base.load(fromByteOffset: poolOffset + ref, as: UInt8.self))
        guard ref + 1 + count <= poolLength else { return nil }
        return UnsafeRawBufferPointer(start: base + poolOffset + ref + 1, count: count)
    }

    fileprivate func mappedRow(at index: Int) -> (surface: String, strength: Double)? {
        guard case .mapped(let base, _, _, _, _, let rowTableOffset, _, _) = storage else { return nil }
        let offset = rowTableOffset + index * Self.rowStride
        guard let bytes = poolBytes(u32(base, offset)) else { return nil }
        let strength = Double(base.load(fromByteOffset: offset + 4, as: UInt8.self)) / Self.strengthScale
        return (String(decoding: bytes, as: UTF8.self), strength)
    }

    fileprivate func mappedStrength(of surface: String, rows: Range<Int>) -> Double? {
        guard case .mapped(let base, _, _, _, _, let rowTableOffset, _, _) = storage else { return nil }
        var low = rows.lowerBound
        var high = rows.upperBound
        var result: Double?
        var key = surface
        key.withUTF8 { keyBytes in
            let keyBuffer = UnsafeRawBufferPointer(keyBytes)
            while low < high {
                let mid = (low + high) / 2
                let offset = rowTableOffset + mid * Self.rowStride
                guard let candidate = poolBytes(u32(base, offset)) else { return }
                let order = Self.compare(candidate, keyBuffer)
                if order == 0 {
                    result = Double(base.load(fromByteOffset: offset + 4, as: UInt8.self)) / Self.strengthScale
                    return
                }
                if order < 0 { low = mid + 1 } else { high = mid }
            }
        }
        return result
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
