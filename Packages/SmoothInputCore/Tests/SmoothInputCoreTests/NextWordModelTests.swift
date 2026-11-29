import XCTest
@testable import SmoothInputCore

final class NextWordModelTests: XCTestCase {
    private let model = NextWordModel(rows: [
        (previous: "今天", next: "下午", strength: 6.2),
        (previous: "今天", next: "的", strength: 7.0),
        (previous: "今天", next: "早上", strength: 6.1),
        (previous: "天", next: "氣", strength: 5.0),
        (previous: "呢", next: "個", strength: 6.0)
    ])

    func testRankedByStrength() {
        XCTAssertEqual(model.predictions(after: "今天"), ["的", "下午", "早上"])
        XCTAssertEqual(model.predictions(after: "今天", limit: 2), ["的", "下午"])
    }

    func testUsesLongestSuffixWithData() {
        // 「我今天」最長有資料的結尾是「今天」，不再看「天」
        XCTAssertEqual(model.predictions(after: "我今天"), ["的", "下午", "早上"])
        // 「明天」沒有資料，退到「天」
        XCTAssertEqual(model.predictions(after: "明天"), ["氣"])
        XCTAssertEqual(model.predictions(after: "沒有"), [])
    }

    func testPunctuationFirstThenPredictions() {
        XCTAssertEqual(model.predictions(after: "呢"), ["？", "！", "個"])
        XCTAssertEqual(model.predictions(after: "  "), [])
        XCTAssertEqual(model.predictions(after: "今天 "), ["的", "下午", "早上"], "前後空白不影響")
    }

    func testBundledTableLoads() {
        let bundled = NextWordModel.sharedDefault()
        let thanks = bundled.predictions(after: "謝謝")
        XCTAssertFalse(thanks.isEmpty, "nextword.bin 應已打包")
        XCTAssertLessThanOrEqual(thanks.count, 8)
        XCTAssertTrue(thanks.contains("大家"), "\(thanks)")
    }
}
