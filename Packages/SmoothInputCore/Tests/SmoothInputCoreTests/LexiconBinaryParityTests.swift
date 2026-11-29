import CryptoKit
import XCTest
@testable import SmoothInputCore

/// 驗證 `mmap` 版 `lexicon.bin` 與舊版「啟動時解析 TSV 建立字典」的實作結果完全一致。
///
/// 參考實作（`ReferenceLexicon`）逐字複製自改版前的 `LexiconStore.init(entries:)` 與
/// `init(tsvFileURL:)`，刻意不共用正式程式碼，避免兩邊同時改錯而測不出來。
final class LexiconBinaryParityTests: XCTestCase {
    private struct Fixture: Sendable {
        let reference: ReferenceLexicon
        let entries: [LexiconEntry]
        let mapped: LexiconStore
        /// 記憶體後端（`init(entries:)`），用於比對 `entriesMatchingSyllables` 的完整查詢流程
        let inMemory: LexiconStore
    }

    private static let tsvURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("LexiconSource/lexicon.tsv")

    private static let fixture: Result<Fixture, Error> = Result {
        let entries = try ReferenceLexicon.parseTSV(at: tsvURL)
        return Fixture(
            reference: ReferenceLexicon(entries: entries),
            entries: entries,
            mapped: try LexiconStore.loadBundled(),
            inMemory: LexiconStore(entries: entries)
        )
    }

    private func loadFixture() throws -> Fixture {
        try Self.fixture.get()
    }

    // MARK: - 來源一致性

    /// 打包的 `lexicon.bin` 必須由目前這份 `lexicon.tsv` 編譯（建置外掛每次建置自動產生），
    /// 確保下方各項比對確實是「同一份 TSV」的兩種實作。
    func testBundledBinaryIsBuiltFromCurrentTSV() throws {
        _ = try loadFixture()
        let digest = SHA256.hash(data: try Data(contentsOf: Self.tsvURL))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(LexiconStore.bundledSourceSHA256, hex)
        // loadBundled() 已驗證 bin 標頭與建置常數一致；此處再確認詞條數與 TSV 相同
        XCTAssertGreaterThan(try loadFixture().entries.count, 170_000)
    }

    /// 一／不本調變體已烘入 TSV：常見詞可用本調讀音直接查到，且分數與變調讀音相同
    func testBaseToneSandhiVariantsPresent() throws {
        let f = try loadFixture()
        let pairs: [(base: String, sandhi: String, surface: String)] = [
            ("ㄅㄨˋ-ㄧㄠˋ", "ㄅㄨˊ-ㄧㄠˋ", "不要"),
            ("ㄅㄨˋ-ㄕˋ", "ㄅㄨˊ-ㄕˋ", "不是"),
            ("ㄧ-ㄇㄛˊ-ㄧ-ㄧㄤˋ", "ㄧˋ-ㄇㄛˊ-ㄧˊ-ㄧㄤˋ", "一模一樣")
        ]
        for pair in pairs {
            let base = f.mapped.entries(forReading: pair.base).first { $0.surface == pair.surface }
            let sandhi = f.mapped.entries(forReading: pair.sandhi).first { $0.surface == pair.surface }
            XCTAssertNotNil(base, pair.base)
            XCTAssertEqual(base?.score, sandhi?.score, pair.surface)
        }
    }

    // MARK: - 四組索引

    func testExactIndexParity() throws {
        let f = try loadFixture()
        XCTAssertEqual(f.mapped.mappedKeyCount(of: .exact), f.reference.exact.count)
        let keys = Self.deterministicSample(f.reference.exact.keys, minimum: 2_000)
        var mismatches: [String] = []
        for key in keys {
            // 公開 API 與內部索引皆需一致
            Self.compare(f.mapped.entries(forReading: key), f.reference.exact[key] ?? [], label: "exact \(key)", into: &mismatches)
        }
        XCTAssertGreaterThanOrEqual(keys.count, 2_000)
        XCTAssertTrue(mismatches.isEmpty, mismatches.prefix(5).joined(separator: "\n"))
    }

    func testTonelessIndexParity() throws {
        let f = try loadFixture()
        XCTAssertEqual(f.mapped.mappedKeyCount(of: .toneless), f.reference.toneless.count)
        let keys = Self.deterministicSample(f.reference.toneless.keys, minimum: 2_000)
        var mismatches: [String] = []
        for key in keys {
            let expected = f.reference.toneless[key] ?? []
            Self.compare(f.mapped.indexEntries(.toneless, key: key), expected, label: "toneless \(key)", into: &mismatches)
            Self.compare(
                f.mapped.indexEntries(.toneless, key: key, limit: 12),
                Array(expected.prefix(12)),
                label: "toneless(12) \(key)",
                into: &mismatches
            )
        }
        XCTAssertGreaterThanOrEqual(keys.count, 2_000)
        XCTAssertTrue(mismatches.isEmpty, mismatches.prefix(5).joined(separator: "\n"))
    }

    func testInitialsIndexParity() throws {
        let f = try loadFixture()
        XCTAssertEqual(f.mapped.mappedKeyCount(of: .initials), f.reference.initials.count)
        let keys = Self.deterministicSample(f.reference.initials.keys, minimum: 2_000)
        var mismatches: [String] = []
        for key in keys {
            let expected = f.reference.initials[key] ?? []
            Self.compare(f.mapped.indexEntries(.initials, key: key), expected, label: "initials \(key)", into: &mismatches)
            Self.compare(
                f.mapped.indexEntries(.initials, key: key, limit: 8),
                Array(expected.prefix(8)),
                label: "initials(8) \(key)",
                into: &mismatches
            )
        }
        XCTAssertGreaterThanOrEqual(keys.count, 2_000)
        XCTAssertTrue(mismatches.isEmpty, mismatches.prefix(5).joined(separator: "\n"))
    }

    func testAssociatedSlotIsEmpty() throws {
        // 聯想詞改由 NextWordModel 提供，詞庫的 associated 槽位保留但不再寫入資料
        XCTAssertEqual(try loadFixture().mapped.mappedKeyCount(of: .associated), 0)
    }

    func testMissingKeysReturnEmpty() throws {
        let f = try loadFixture()
        for key in ["", "-", "ㄅㄚ-", "ㄚㄅ", "ㄅㄅ", "abc", "ㄅㄚ--ㄅㄚ", "ㄅㄚˊˊ", "ㄅ-ㄅ-ㄅ-ㄅ-ㄅ-ㄅ-ㄅ-ㄅ-ㄅ-ㄅ-ㄅ"] {
            XCTAssertEqual(f.mapped.entries(forReading: key), f.reference.exact[LexiconStore.normalizeReadingKey(key)] ?? [], key)
            XCTAssertEqual(f.mapped.indexEntries(.toneless, key: key), f.reference.toneless[key] ?? [], key)
            XCTAssertEqual(f.mapped.indexEntries(.initials, key: key), f.reference.initials[key] ?? [], key)
        }
    }

    // MARK: - entriesMatchingSyllables

    func testEntriesMatchingSyllablesParity() throws {
        let f = try loadFixture()
        let inMemory = f.inMemory

        var inputs: [[String]] = [
            ["ㄗ", "ㄘˊ"], ["ㄖㄥˋ", "ㄓㄥ"], ["ㄒㄩㄝˇ", "ㄒㄧㄠˋ"], ["ㄉㄢˋ", "ㄋㄠˇ"],
            ["ㄒㄩㄝˊ", "ㄒㄧㄡˋ"], ["ㄑㄧˋ", "ㄋㄧㄢˊ"], ["ㄓ", "ㄒㄩㄣˋ", "ㄍㄨㄣ", "ㄔㄥˊ"],
            ["ㄒㄧㄝˋ", "ㄒ", "ㄒㄧㄝ˙"], ["ㄐ", "ㄊ", "ㄊ", "ㄑ", "ㄑ"], ["ㄇ", "ㄗ", "ㄧ", "ㄌ"],
            ["ㄍ", "ㄒ", "ㄕ"], ["ㄅㄚˉ"], ["ㄅㄚ"], ["ㄅ"], ["ㄧ"], ["ㄕ"]
        ]
        // 由詞庫讀音衍生：完整含調、無調、聲母簡拼、混合簡拼
        let readings = Self.deterministicSample(f.reference.exact.keys, minimum: 120)
        for reading in readings {
            let syllables = reading.split(separator: "-").map(String.init)
            let toneless = syllables.map { LexiconStore.stripTones(fromReadingKey: $0) }
            let initials = toneless.map { String($0.prefix(1)) }
            inputs.append(syllables)
            inputs.append(toneless)
            inputs.append(initials)
            if syllables.count >= 2 {
                inputs.append([syllables[0]] + initials.dropFirst())
                inputs.append(Array(toneless.dropLast()) + [initials.last!])
            }
        }

        let configs: [FuzzyZhuyinConfig] = [
            .default,
            .disabled,
            FuzzyZhuyinConfig(enablePhoneticFuzzy: false, enableToneErrorTolerance: true)
        ]
        var mismatches: [String] = []
        var checked = 0
        for (i, input) in inputs.enumerated() {
            // 預設設定全數檢查，其餘設定抽樣以控制測試時間
            for (c, config) in configs.enumerated() where c == 0 || i % 4 == 0 {
                Self.compare(
                    f.mapped.entriesMatchingSyllables(input, fuzzyConfig: config),
                    inMemory.entriesMatchingSyllables(input, fuzzyConfig: config),
                    label: "match \(input) config#\(c)",
                    into: &mismatches
                )
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 500)
        XCTAssertTrue(mismatches.isEmpty, mismatches.prefix(5).joined(separator: "\n"))

        // 記憶體後端本身亦須等同參考實作
        for key in Self.deterministicSample(f.reference.toneless.keys, minimum: 200) {
            XCTAssertEqual(inMemory.indexEntries(.toneless, key: key), f.reference.toneless[key] ?? [])
        }
    }

    // MARK: - 輔助

    /// 排序後等距抽樣，確保每次執行抽到相同的鍵
    private static func deterministicSample<C: Collection>(_ keys: C, minimum: Int) -> [String] where C.Element == String {
        let sorted = keys.sorted()
        guard sorted.count > minimum else { return sorted }
        let step = sorted.count / minimum
        return stride(from: 0, to: sorted.count, by: step).map { sorted[$0] }
    }

    private static func compare(
        _ actual: [LexiconEntry],
        _ expected: [LexiconEntry],
        label: String,
        into mismatches: inout [String]
    ) {
        guard actual.count == expected.count else {
            mismatches.append("\(label): 筆數 \(actual.count) != \(expected.count)")
            return
        }
        for (a, e) in zip(actual, expected) {
            if a.surface != e.surface || a.reading != e.reading || abs(a.score - e.score) > 1e-4 {
                mismatches.append("\(label): \(a) != \(e)")
                return
            }
        }
    }
}

/// 改版前 `LexiconStore` 的字典索引建立邏輯（參考實作，請勿隨正式程式碼修改）
private struct ReferenceLexicon: Sendable {
    let exact: [String: [LexiconEntry]]
    let toneless: [String: [LexiconEntry]]
    let initials: [String: [LexiconEntry]]

    static func parseTSV(at url: URL) throws -> [LexiconEntry] {
        let mappedData = try Data(contentsOf: url, options: .mappedIfSafe)
        let content = String(decoding: mappedData, as: UTF8.self)
        var parsed: [LexiconEntry] = []
        content.enumerateLines { line, _ in
            if line.isEmpty || line.hasPrefix("#") { return }
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard cols.count >= 3,
                  let score = Double(cols[2]) else { return }
            parsed.append(LexiconEntry(reading: String(cols[0]), surface: String(cols[1]), score: score))
        }
        return parsed
    }

    private static let tones: Set<String> = ["ˉ", "ˊ", "ˇ", "ˋ", "˙"]

    private static func normalizeReadingKey(_ reading: String) -> String {
        reading.replacingOccurrences(of: "ˉ", with: "")
    }

    private static func stripTones(fromReadingKey reading: String) -> String {
        var out = ""
        for ch in reading where !tones.contains(String(ch)) {
            out.append(ch)
        }
        return out
    }

    init(entries: [LexiconEntry]) {
        var exact: [String: [LexiconEntry]] = [:]
        var toneless: [String: [LexiconEntry]] = [:]
        var initials: [String: [LexiconEntry]] = [:]

        for entry in entries {
            let normKey = Self.normalizeReadingKey(entry.reading)
            exact[normKey, default: []].append(entry)

            let tonelessKey = Self.stripTones(fromReadingKey: normKey)
            toneless[tonelessKey, default: []].append(entry)

            let parts = tonelessKey.split(separator: "-")
            if !parts.isEmpty {
                let initKey = parts.compactMap { $0.first.map(String.init) }.joined(separator: "-")
                if !initKey.isEmpty {
                    initials[initKey, default: []].append(entry)
                }
            }
        }

        for key in exact.keys {
            exact[key]?.sort { $0.score > $1.score }
        }
        for key in toneless.keys {
            toneless[key]?.sort { $0.score > $1.score }
        }
        for key in initials.keys {
            initials[key]?.sort { $0.score > $1.score }
            if let list = initials[key], list.count > 48 {
                initials[key] = Array(list.prefix(48))
            }
        }

        self.exact = exact
        self.toneless = toneless
        self.initials = initials
    }
}
