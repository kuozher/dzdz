import XCTest
@testable import SmoothInputCore

/// 游標處組字的宿主同步：以字串模擬輸入框，執行 `HostComposingState` 要求的操作，檢查輸入框內容與游標
final class HostComposingStateTests: XCTestCase {
    /// 假宿主：字元陣列＋游標位置
    private final class FakeHost {
        var content: [Character]
        var caret: Int
        var queries = 0
        var text: String { String(content) }

        init(content: [Character] = [], caret: Int = 0) {
            self.content = content
            self.caret = caret
        }

        func endsWith(_ text: String) -> Bool {
            queries += 1
            return String(content[..<caret]).hasSuffix(text)
        }

        func run(_ operation: HostComposingState.Operation) {
            switch operation {
            case .insert(let text):
                content.insert(contentsOf: Array(text), at: caret)
                caret += text.count
            case .deleteBackward:
                guard caret > 0 else { return }
                content.remove(at: caret - 1)
                caret -= 1
            case .moveCaret(let offset):
                caret = min(max(0, caret + offset), content.count)
            }
        }
    }

    /// 套用並回傳執行過的操作
    @discardableResult
    private func apply(_ effect: InputEffect, target: String, tail: Int = 0,
                       _ state: inout HostComposingState, _ host: FakeHost) -> [HostComposingState.Operation] {
        var operations: [HostComposingState.Operation] = []
        state.apply(effect, target: target, tail: tail, hostEndsWith: host.endsWith) {
            operations.append($0)
            host.run($0)
        }
        return operations
    }

    func testTypingAndBackspaceChangeOneCharacter() {
        var state = HostComposingState()
        let host = FakeHost()
        XCTAssertEqual(apply(.none, target: "ㄋ", &state, host), [.insert("ㄋ")])
        XCTAssertEqual(apply(.none, target: "ㄋㄧ", &state, host), [.insert("ㄧ")])
        XCTAssertEqual(host.queries, 0, "只補字時不讀宿主前文")
        XCTAssertEqual(apply(.none, target: "ㄋ", &state, host), [.deleteBackward])
        XCTAssertEqual(host.text, "ㄋ")
        XCTAssertEqual(state.text, "ㄋ")
    }

    func testCommitReplacesComposingAndPartialCommitKeepsRemainder() {
        var state = HostComposingState()
        let host = FakeHost()
        apply(.none, target: "ㄋㄧˇㄏㄠˇ", &state, host)
        apply(.insertText("你"), target: "ㄏㄠˇ", &state, host)
        XCTAssertEqual(host.text, "你ㄏㄠˇ")
        XCTAssertEqual(state.text, "ㄏㄠˇ", "確定的字已是正文，只追蹤剩餘注音")
        apply(.insertText("好"), target: "", &state, host)
        XCTAssertEqual(host.text, "你好")
        XCTAssertEqual(state.text, "")
    }

    func testDoesNotDeleteWhenHostNoLongerEndsWithComposing() {
        var state = HostComposingState()
        let host = FakeHost()
        apply(.none, target: "ㄋ", &state, host)
        host.content.append("x"); host.caret += 1   // 使用者在別處改了文字
        XCTAssertEqual(apply(.insertText("你"), target: "", &state, host), [.insert("你")], "寧可留下舊注音也不誤刪")
        XCTAssertEqual(host.text, "ㄋx你")
    }

    func testCaretInsideComposition() {
        var state = HostComposingState()
        let host = FakeHost()
        apply(.none, target: "ㄋㄧ", &state, host)
        XCTAssertEqual(apply(.none, target: "ㄋㄧ", tail: 1, &state, host), [.moveCaret(-1)])
        XCTAssertTrue(state.caretMovedInsideComposition)
        XCTAssertEqual(apply(.none, target: "ㄋㄏㄧ", tail: 1, &state, host), [.insert("ㄏ")], "游標在中間：直接在游標處插入")
        XCTAssertEqual(apply(.none, target: "ㄋㄧ", tail: 1, &state, host), [.deleteBackward])
        XCTAssertEqual(host.text, "ㄋㄧ")
        XCTAssertEqual(host.caret, 1)
        // 其他變動（例如自動修正改了前面的注音）：移回尾端整段刪補，再放回游標
        apply(.none, target: "ㄌㄧ", tail: 1, &state, host)
        XCTAssertEqual(host.text, "ㄌㄧ")
        XCTAssertEqual(host.caret, 1)
        // 送字：先把游標移回尾端（相信自己的紀錄），換成選定的字
        apply(.insertText("你"), target: "", &state, host)
        XCTAssertEqual(host.text, "你")
        XCTAssertEqual(host.caret, 1)
        XCTAssertEqual(state.caretTail, 0)
    }

    func testUncommitRestoresReading() {
        var state = HostComposingState()
        let host = FakeHost()
        apply(.none, target: "ㄋㄧˇㄏㄠˇ", &state, host)
        apply(.insertText("你"), target: "ㄏㄠˇ", &state, host)
        apply(.uncommit("你"), target: "ㄋㄧˇㄏㄠˇ", &state, host)
        XCTAssertEqual(host.text, "ㄋㄧˇㄏㄠˇ")
        XCTAssertEqual(state.text, "ㄋㄧˇㄏㄠˇ")
    }

    func testDeleteBackwardOutsideCompositionAndReset() {
        var state = HostComposingState()
        let host = FakeHost(content: Array("你好"), caret: 2)
        XCTAssertEqual(apply(.deleteBackward, target: "", &state, host), [.deleteBackward])
        XCTAssertEqual(host.text, "你")
        apply(.none, target: "ㄅ", &state, host)
        state.reset()
        XCTAssertEqual(state, HostComposingState(), "重設只清紀錄，輸入框中的注音原樣留下")
        XCTAssertEqual(host.text, "你ㄅ")
    }

    /// 關閉游標處組字：注音從輸入框移走（游標在中間時先移回尾端，讀到的是移動後的前文）；再開啟時放回去
    func testRelayoutWhenSettingChanges() {
        var state = HostComposingState()
        let host = FakeHost()
        apply(.none, target: "ㄋㄧ", &state, host)
        apply(.none, target: "ㄋㄧ", tail: 1, &state, host)
        state.relayout(target: "", tail: 0, hostEndsWith: host.endsWith, perform: host.run)
        XCTAssertEqual(host.text, "")
        XCTAssertEqual(state, HostComposingState())
        state.relayout(target: "ㄋㄧ", tail: 1, hostEndsWith: host.endsWith, perform: host.run)
        XCTAssertEqual(host.text, "ㄋㄧ")
        XCTAssertEqual(host.caret, 1)
    }
}
