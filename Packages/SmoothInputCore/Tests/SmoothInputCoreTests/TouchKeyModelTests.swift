import XCTest
@testable import SmoothInputCore

final class TouchKeyModelTests: XCTestCase {
    /// 觸點越偏向鄰鍵，換成鄰鍵的代價越小；按在鍵中央則比預設更不容易被換
    func testCostFollowsTouchPosition() {
        let model = TouchKeyModel()
        let base = KeyEditCosts.default.substitution
        // ㄞ 右鄰為 ㄢ
        let center = model.substitutionCost(hit: "ㄞ", neighbor: "ㄢ", touch: TouchPoint(dx: 0, dy: 0), base: base)
        let edge = model.substitutionCost(hit: "ㄞ", neighbor: "ㄢ", touch: TouchPoint(dx: 0.45, dy: 0), base: base)
        XCTAssertLessThan(center, base)
        XCTAssertGreaterThan(edge, base)
        XCTAssertLessThanOrEqual(edge, model.config.strongestCost)
    }

    /// 每鍵累積到 minSamples 才採用個人偏移，且偏移不超過半鍵寬
    func testOffsetNeedsSamplesAndIsCapped() {
        var model = TouchKeyModel()
        for _ in 0..<29 { model.learn(hit: "ㄢ", intended: "ㄢ", touch: TouchPoint(dx: -0.4, dy: 0)) }
        XCTAssertEqual(model.offset(of: "ㄢ").x, 0)
        // 按到左鄰 ㄞ、本意 ㄢ：相對 ㄢ 中心偏 -0.9，會被上限截成 -0.5
        for _ in 0..<200 { model.learn(hit: "ㄞ", intended: "ㄢ", touch: TouchPoint(dx: 0.1, dy: 0)) }
        XCTAssertEqual(model.offset(of: "ㄢ").x, -0.5, accuracy: 1e-9)
    }

    /// 學到「ㄢ 習慣按偏左」之後，按在 ㄞ 右半部時換成 ㄢ 的代價變小
    func testLearnedOffsetLowersNeighborCost() {
        var model = TouchKeyModel()
        let base = KeyEditCosts.default.substitution
        let touch = TouchPoint(dx: 0.3, dy: 0)
        let before = model.substitutionCost(hit: "ㄞ", neighbor: "ㄢ", touch: touch, base: base)
        for _ in 0..<50 { model.learn(hit: "ㄢ", intended: "ㄢ", touch: TouchPoint(dx: -0.35, dy: 0)) }
        let after = model.substitutionCost(hit: "ㄞ", neighbor: "ㄢ", touch: touch, base: base)
        XCTAssertGreaterThan(after, before)
    }

    /// 依選定讀音對齊：只學「同一鍵」與「實體鄰鍵」的位置，非鄰鍵與多按的鍵不學
    func testLearnFromReadingAlignsKeys() {
        var model = TouchKeyModel(config: { var c = TouchKeyModel.Config(); c.minSamples = 1; return c }())
        let touches: [TouchPoint?] = [TouchPoint(dx: 0, dy: 0), TouchPoint(dx: 0, dy: 0), TouchPoint(dx: 0.4, dy: 0)]
        model.learn(keys: ["ㄍ", "ㄨ", "ㄞ"], touches: touches, intendedReading: "ㄍㄨㄢ")
        XCTAssertNotNil(model.stats["ㄢ"])
        XCTAssertEqual(model.stats["ㄢ"]?.meanX ?? 0, -0.6, accuracy: 1e-9)
        XCTAssertNil(model.stats["ㄞ"])
    }

    func testSaveAndLoadRoundTrip() throws {
        var model = TouchKeyModel()
        model.learn(hit: "ㄢ", intended: "ㄢ", touch: TouchPoint(dx: -0.2, dy: 0.1))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("touch_model_test_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try XCTUnwrap(model.encoded()).write(to: url)
        XCTAssertEqual(TouchKeyModel.load(from: url).stats, model.stats)
    }

    /// 觸控模型關閉（nil）時，控制器與原本行為完全相同；開啟後帶觸點仍能正常組字
    func testControllerWithTouchModel() throws {
        let lexicon = try LexiconStore.sharedDefault()
        let plain = InputSessionController(lexicon: lexicon, learningStore: UserLearningStore())
        let touched = InputSessionController(lexicon: lexicon, learningStore: UserLearningStore())
        touched.touchModel = TouchKeyModel()
        for key in ["ㄍ", "ㄨ", "ㄢ", "ㄈ", "ㄤ"] {
            plain.handle(.decode(key))
            touched.handle(.decode(key), touch: TouchPoint(dx: 0, dy: 0))
        }
        XCTAssertEqual(plain.candidates.first?.surface, touched.candidates.first?.surface)
    }
}
