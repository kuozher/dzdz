import XCTest
@testable import SmoothInputCore

/// 分段選字後按退格：剛選的詞還原成注音（比照原生注音與 Gboard）
final class SelectionUndoTests: XCTestCase {
    private func makeController(_ learning: UserLearningStore = UserLearningStore()) throws -> InputSessionController {
        try InputSessionController(lexicon: LexiconStore.sharedDefault(), learningStore: learning)
    }

    /// 選前段的候選（只涵蓋前 2 個音節、且不是全部），回傳它
    private func selectPrefix(_ controller: InputSessionController, spanLength: Int = 2) throws -> Candidate {
        let candidate = try XCTUnwrap(controller.candidates.first {
            $0.startIndex == 0 && $0.spanLength == spanLength && $0.spanLength < controller.compositionUnits.count
        })
        XCTAssertEqual(controller.selectCandidate(candidate), .insertText(candidate.surface))
        return candidate
    }

    func testBackspaceRightAfterSelectionRestoresReading() throws {
        let learning = UserLearningStore()
        let controller = try makeController(learning)
        type("ㄧㄕㄥㄕㄡˇㄏㄨˋ", into: controller)
        let raw = controller.rawBopomofoStream
        let picked = try selectPrefix(controller)
        XCTAssertTrue(controller.canUndoSelection)

        XCTAssertEqual(controller.handle(.backspace), .uncommit(picked.surface))
        XCTAssertEqual(controller.rawBopomofoStream, raw)
        XCTAssertFalse(controller.committedHistory.hasSuffix(picked.surface))
        XCTAssertEqual(learning.learnedPhraseCount, 0, "撤銷後不應留下選錯的學習記錄")

        // 還原後再按退格，照常刪掉最後一個注音
        XCTAssertEqual(controller.handle(.backspace), .none)
        XCTAssertEqual(controller.rawBopomofoStream, String(raw.dropLast()))
    }

    func testTypingAfterSelectionDisablesUndo() throws {
        let controller = try makeController()
        type("ㄧㄕㄥㄕㄡˇㄏㄨˋ", into: controller)
        _ = try selectPrefix(controller)
        type("ㄋ", into: controller)
        XCTAssertFalse(controller.canUndoSelection)
        let before = controller.rawBopomofoStream
        XCTAssertEqual(controller.handle(.backspace), .none)
        XCTAssertEqual(controller.rawBopomofoStream, String(before.dropLast()))
    }

    func testConsecutiveSelectionsUndoInReverseOrder() throws {
        let controller = try makeController()
        type("ㄧㄕㄥㄕㄡˇㄏㄨˋㄋㄧㄣˊ", into: controller)
        let raw0 = controller.rawBopomofoStream
        let first = try selectPrefix(controller)
        let raw1 = controller.rawBopomofoStream
        let second = try selectPrefix(controller)

        XCTAssertEqual(controller.handle(.backspace), .uncommit(second.surface))
        XCTAssertEqual(controller.rawBopomofoStream, raw1)
        XCTAssertEqual(controller.handle(.backspace), .uncommit(first.surface))
        XCTAssertEqual(controller.rawBopomofoStream, raw0)
        XCTAssertFalse(controller.canUndoSelection)
    }

    func testCompletedCompositionIsNotUndone() throws {
        let controller = try makeController()
        type("ㄧㄕㄥ", into: controller)
        let whole = try XCTUnwrap(controller.candidates.first { $0.spanLength == controller.compositionUnits.count })
        XCTAssertEqual(controller.selectCandidate(whole), .insertText(whole.surface))
        XCTAssertFalse(controller.isComposing)
        XCTAssertEqual(controller.handle(.backspace), .deleteBackward)
    }

    /// 撤銷時還原選字前已有的學習記錄（不是直接刪掉）
    func testUndoRestoresPreviousLearning() throws {
        let learning = UserLearningStore()
        let controller = try makeController(learning)
        type("ㄧㄕㄥㄕㄡˇㄏㄨˋ", into: controller)
        let picked = try selectPrefix(controller)
        _ = controller.handle(.backspace)
        learning.recordSelection(reading: picked.reading, surface: picked.surface)
        let before = learning.entry(reading: picked.reading, surface: picked.surface)
        _ = try selectPrefix(controller)
        _ = controller.handle(.backspace)
        XCTAssertEqual(learning.entry(reading: picked.reading, surface: picked.surface), before)
    }
}
