import XCTest
@testable import SmoothInputCore

/// 組字中移動游標：以按鍵為單位、頭尾停住、插入與退格在游標處
final class CompositionCursorTests: XCTestCase {
    private func controller() throws -> InputSessionController {
        try InputSessionController(lexicon: LexiconStore.sharedDefault(), learningStore: UserLearningStore())
    }

    func testNotComposingLeavesCursorToHost() throws {
        let c = try controller()
        XCTAssertFalse(c.moveCompositionCursor(by: -1))
    }

    func testMoveStopsAtEdgesAndReturnsToEnd() throws {
        let c = try controller()
        type("ㄒㄩㄧ", into: c)
        XCTAssertTrue(c.moveCompositionCursor(by: -10))
        XCTAssertEqual(c.compositionCursorTail, 3)
        XCTAssertEqual(c.composingReadingCursorOffset, 0)
        c.moveCompositionCursor(by: 10)
        XCTAssertFalse(c.isCompositionCursorInside)
        XCTAssertNil(c.composingReadingCursorOffset)
        XCTAssertEqual(c.rawBopomofoStream, "ㄒㄩㄧ", "移動游標不送字、不改組字")
    }

    func testInsertAtCursor() throws {
        let c = try controller()
        type("ㄒㄧㄝ", into: c)          // 想打 ㄒㄧㄝ 前面漏了一個音節
        c.moveCompositionCursor(by: -3)
        type("ㄉㄨㄛ", into: c)
        XCTAssertEqual(c.rawBopomofoStream, "ㄉㄨㄛㄒㄧㄝ")
        XCTAssertEqual(c.compositionCursorTail, 3, "游標跟著插入的符號往後")
        XCTAssertEqual(c.composedPreviewText, "多謝")
    }

    func testBackspaceDeletesBeforeCursorAndStopsAtFront() throws {
        let c = try controller()
        type("ㄒㄩㄅㄧ", into: c)
        c.moveCompositionCursor(by: -2)
        _ = c.handle(.backspace)
        XCTAssertEqual(c.rawBopomofoStream, "ㄒㄅㄧ")
        XCTAssertEqual(c.compositionCursorTail, 2)
        c.moveCompositionCursor(by: -5)
        XCTAssertEqual(c.handle(.backspace), .none)
        XCTAssertEqual(c.rawBopomofoStream, "ㄒㄅㄧ", "游標在最前面按退格不刪")
    }

    func testToneInsertedOnlyAfterSymbol() throws {
        let c = try controller()
        type("ㄏㄠㄉㄜ", into: c)
        c.moveCompositionCursor(by: -2)
        type("ˇ", into: c)
        XCTAssertEqual(c.rawBopomofoStream, "ㄏㄠˇㄉㄜ")
        c.moveCompositionCursor(by: -10)
        type("ˋ", into: c)
        XCTAssertEqual(c.rawBopomofoStream, "ㄏㄠˇㄉㄜ", "最前面不能插聲調")
    }

    func testSpaceInsertsFirstToneInside() throws {
        let c = try controller()
        type("ㄊㄧㄢㄑㄧ", into: c)
        c.moveCompositionCursor(by: -2)
        XCTAssertTrue(c.isFirstToneOnSpace)
        _ = c.handle(.spaceOrFirstTone)
        XCTAssertEqual(c.rawBopomofoStream, "ㄊㄧㄢˉㄑㄧ")
    }

    func testReadingCursorOffsetSkipsSyllableSpaces() throws {
        let c = try controller()
        type("ㄒㄩㄧ", into: c)   // 讀音列「ㄒㄩ ㄧ」
        c.moveCompositionCursor(by: -1)
        XCTAssertEqual(c.composingReadingCursorOffset, 2, "落在音節之間時緊接前一個音節")
        c.moveCompositionCursor(by: -1)
        XCTAssertEqual(c.composingReadingCursorOffset, 1)
    }

    func testSelectingCandidateResetsCursor() throws {
        let c = try controller()
        type("ㄒㄩㄧ", into: c)
        c.moveCompositionCursor(by: -2)
        let first = try XCTUnwrap(c.candidates.first)
        _ = c.selectCandidate(first)
        XCTAssertFalse(c.isCompositionCursorInside)
        XCTAssertEqual(c.compositionCursorTail, 0)
    }

    func testCursorMoveCancelsSelectionUndo() throws {
        let c = try controller()
        type("ㄐㄧㄣㄊㄧㄢㄊㄧㄢㄑㄧ", into: c)
        let prefix = try XCTUnwrap(c.candidates.first { $0.spanLength < c.compositionUnits.count && $0.startIndex == 0 })
        _ = c.selectCandidate(prefix)
        XCTAssertTrue(c.canUndoSelection)
        c.moveCompositionCursor(by: -1)
        XCTAssertFalse(c.canUndoSelection, "移動游標後退格不撤銷分段選字")
    }
}
