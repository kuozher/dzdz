import XCTest
@testable import SmoothInputCore

final class GramambularEngineTests: XCTestCase {
    func testViterbiDecodesFullSentenceCorrectly() throws {
        let store = try LexiconStore.sharedDefault()
        let learning = UserLearningStore()
        var engine = GramambularEngine(lexicon: store, learningStore: learning)

        // 今天天氣很好: ㄐㄧㄣ ㄊㄧㄢ ㄊㄧㄢ ㄑㄧˋ ㄏㄣˇ ㄏㄠˇ
        engine.setSyllables(["ㄐㄧㄣ", "ㄊㄧㄢ", "ㄊㄧㄢ", "ㄑㄧˋ", "ㄏㄣˇ", "ㄏㄠˇ"])
        XCTAssertEqual(engine.composedText, "今天天氣很好")

        // 台北車站: ㄊㄞˊ ㄅㄟˇ ㄔㄜ ㄓㄢˋ
        engine.setSyllables(["ㄊㄞˊ", "ㄅㄟˇ", "ㄔㄜ", "ㄓㄢˋ"])
        XCTAssertEqual(engine.composedText, "台北車站")
    }

    func testTonelessSentenceDecoding() throws {
        let store = try LexiconStore.sharedDefault()
        let learning = UserLearningStore()
        var engine = GramambularEngine(lexicon: store, learningStore: learning)

        // Toneless: ㄓㄨㄥ ㄨㄣ ㄕㄨ ㄖㄨ ㄈㄚ -> 中文輸入法
        engine.setSyllables(["ㄓㄨㄥ", "ㄨㄣ", "ㄕㄨ", "ㄖㄨ", "ㄈㄚ"])
        XCTAssertEqual(engine.composedText, "中文輸入法")
    }

    func testCandidateEnumerationAndUserOverridePlusLearning() throws {
        let store = try LexiconStore.sharedDefault()
        let learning = UserLearningStore()
        var engine = GramambularEngine(lexicon: store, learningStore: learning)

        // 輸入 ㄅㄚˉ -> 候選詞清單不為空且包含常見字（如 八、吧、巴）
        engine.setSyllables(["ㄅㄚˉ"])
        let candidates = engine.candidatesAtCursor()
        XCTAssertFalse(candidates.isEmpty)
        XCTAssertTrue(candidates.map(\.surface).contains("巴"))
        XCTAssertTrue(candidates.map(\.surface).contains("芭"))

        // 當使用者手動選取較後面的候選字「芭」時：
        guard let baTarget = candidates.first(where: { $0.surface == "芭" }) else {
            XCTFail("Expected candidate 芭")
            return
        }
        // 明確點選即記錄學習權重（正式流程由 InputSessionController 記錄），下次再輸入 ㄅㄚˉ 時「芭」應排在第一順位的候選詞
        learning.recordSelection(reading: baTarget.reading, surface: baTarget.surface)
        XCTAssertEqual(learning.learnedPhraseCount, 1)

        var nextEngine = GramambularEngine(lexicon: store, learningStore: learning)
        nextEngine.setSyllables(["ㄅㄚˉ"])
        XCTAssertEqual(nextEngine.composedText, "芭")
        XCTAssertEqual(nextEngine.candidatesAtCursor().first?.surface, "芭")

        // 支援一鍵清除學習記錄
        learning.clear()
        var resetEngine = GramambularEngine(lexicon: store, learningStore: learning)
        resetEngine.setSyllables(["ㄅㄚˉ"])
        XCTAssertNotEqual(resetEngine.composedText, "芭")
    }
}
