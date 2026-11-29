import XCTest
@testable import SmoothInputCore

/// 游標處組字的刪補與自身修改辨識
final class HostTextSyncTests: XCTestCase {
    private func edit(_ old: String, _ new: String, hostEndsWithOld: Bool = true) -> HostTextSync.Edit? {
        HostTextSync.composingEdit(from: old, to: new, hostEndsWithOld: { hostEndsWithOld })
    }

    func testTypingAppendsOnlyNewKey() {
        XCTAssertEqual(edit("ㄓㄨ", "ㄓㄨㄥ"), .init(deleteCount: 0, insertion: "ㄥ"))
    }

    func testBackspaceDeletesOnlyLastKey() {
        XCTAssertEqual(edit("ㄓㄨㄥ", "ㄓㄨ"), .init(deleteCount: 1, insertion: ""))
    }

    func testSelectingLeadingPartReplacesOnlyThatPart() {
        // 打「ㄊㄅㄕㄕㄓ」後選「台北市」：輸入框應變成「台北市ㄕㄓ」
        XCTAssertEqual(edit("ㄊㄅㄕㄕㄓ", "台北市ㄕㄓ"), .init(deleteCount: 5, insertion: "台北市ㄕㄓ"))
    }

    func testCommitWholeComposition() {
        XCTAssertEqual(edit("ㄋㄏ", "你好"), .init(deleteCount: 2, insertion: "你好"))
    }

    func testCancelClearsComposition() {
        XCTAssertEqual(edit("ㄋㄏ", ""), .init(deleteCount: 2, insertion: ""))
    }

    func testIdenticalTextNeedsNoEdit() {
        XCTAssertNil(edit("ㄋㄏ", "ㄋㄏ"))
    }

    func testHostNotEndingWithOldNeverDeletes() {
        // 使用者移動過游標：不刪字，寧可留下舊注音
        XCTAssertEqual(edit("ㄋㄏ", "你好", hostEndsWithOld: false), .init(deleteCount: 0, insertion: "你好"))
    }

    func testHostCheckSkippedWhenNothingToDelete() {
        var checked = false
        _ = HostTextSync.composingEdit(from: "ㄋ", to: "ㄋㄏ", hostEndsWithOld: { checked = true; return true })
        XCTAssertFalse(checked)
    }

    private func classify(
        _ previous: (String?, String?), _ current: (String?, String?),
        withinWindow: Bool = false, composing: String = ""
    ) -> HostTextSync.ContextChange {
        HostTextSync.classifyContextChange(
            previousBefore: previous.0, previousAfter: previous.1,
            currentBefore: current.0, currentAfter: current.1,
            isWithinEchoWindow: withinWindow, hostComposingText: composing
        )
    }

    func testUnchangedContext() {
        XCTAssertEqual(classify(("你好", nil), ("你好", nil)), .unchanged)
    }

    func testLateEchoWithinWindowIsOwn() {
        XCTAssertEqual(classify(("你", nil), ("你好", nil), withinWindow: true), .ownEcho)
    }

    func testBeforeEndingWithComposingIsOwn() {
        XCTAssertEqual(classify(("你", ""), ("你ㄏㄠ", ""), composing: "ㄏㄠ"), .ownEcho)
    }

    func testAfterContextChangeIsExternalEvenInsideWindow() {
        // 游標後文字變了代表使用者點了別處
        XCTAssertEqual(classify(("你好", ""), ("你", "好"), withinWindow: true), .external)
    }

    func testUnrelatedChangeOutsideWindowIsExternal() {
        XCTAssertEqual(classify(("你好", nil), ("", nil), composing: "ㄏㄠ"), .external)
    }

    func testCaretInsideCompositionCountsAsOwnWhenAtExpectedSpot() {
        // 輸入框「你好ㄒㄩ│ㄧ」：注音 ㄒㄩㄧ、游標後 1 個字元
        let own = HostTextSync.classifyContextChange(
            previousBefore: "你好ㄒㄩㄧ", previousAfter: "",
            currentBefore: "你好ㄒㄩ", currentAfter: "ㄧ",
            isWithinEchoWindow: false, hostComposingText: "ㄒㄩㄧ",
            hostCaretTail: 1, caretMovedInsideComposition: true
        )
        XCTAssertEqual(own, .ownEcho)
        let tappedElsewhere = HostTextSync.classifyContextChange(
            previousBefore: "你好ㄒㄩ", previousAfter: "ㄧ",
            currentBefore: "你", currentAfter: "好ㄒㄩㄧ",
            isWithinEchoWindow: false, hostComposingText: "ㄒㄩㄧ",
            hostCaretTail: 1, caretMovedInsideComposition: true
        )
        XCTAssertEqual(tappedElsewhere, .external)
    }
}
