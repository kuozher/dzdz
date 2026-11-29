import XCTest
@testable import SmoothInputCore

final class LexiconStoreTests: XCTestCase {
    func testExactSingleAndMultiSyllableLookupSortedByScore() throws {
        let store = try LexiconStore.sharedDefault()

        // Single syllable: ㄅㄚ or ㄅㄚˉ -> 八, 吧, 巴...
        let baEntries = store.entries(forReading: "ㄅㄚ")
        XCTAssertFalse(baEntries.isEmpty)
        XCTAssertTrue(baEntries.map(\.surface).contains("八"))

        let baWithFirstTone = store.entries(forReading: "ㄅㄚˉ")
        XCTAssertEqual(baEntries, baWithFirstTone)

        // Multi-syllable exact readings
        let taipei = store.entries(forReading: "ㄊㄞˊ-ㄅㄟˇ")
        XCTAssertFalse(taipei.isEmpty)
        XCTAssertEqual(taipei.first?.surface, "台北")

        let zhongwen = store.entries(forReading: "ㄓㄨㄥ-ㄨㄣˊ")
        XCTAssertFalse(zhongwen.isEmpty)
        XCTAssertEqual(zhongwen.first?.surface, "中文")

        let shurufa = store.entries(forReading: "ㄕㄨ-ㄖㄨˋ-ㄈㄚˇ")
        XCTAssertFalse(shurufa.isEmpty)
        XCTAssertEqual(shurufa.first?.surface, "輸入法")

        // Verify descending score order
        for i in 1..<baEntries.count {
            XCTAssertGreaterThanOrEqual(baEntries[i - 1].score, baEntries[i].score)
        }
    }

    func testTonelessAndMixedLookup() throws {
        let store = try LexiconStore.sharedDefault()

        // Toneless lookup: ㄊㄞ-ㄅㄟ -> 台北
        let taipeiToneless = store.entriesMatchingSyllables(["ㄊㄞ", "ㄅㄟ"])
        XCTAssertTrue(taipeiToneless.map(\.surface).contains("台北"))

        // Toneless lookup: ㄓㄨㄥ-ㄨㄣ -> 中文
        let zhongwenToneless = store.entriesMatchingSyllables(["ㄓㄨㄥ", "ㄨㄣ"])
        XCTAssertTrue(zhongwenToneless.map(\.surface).contains("中文"))
    }
}
