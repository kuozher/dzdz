/// 游標處組字時，輸入框中「鍵盤放進去、尚未選字的注音」與游標位置的紀錄，以及每次變動要對輸入框做的操作。
/// 不依賴 UIKit：系統鍵盤與工作台共用（`KeyboardSessionDriver` 以 `perform` 立即執行每個操作），以假宿主單元測試。
///
/// 操作立即執行而非先收集：設定切換時先移游標、再讀宿主前文確認，讀到的必須是移動後的輸入框。
///
/// 規則（2026-11-24 自 `KeyboardSessionDriver` 原樣搬出）：
/// - 組字中（未送字）：游標在尾端時照 `HostTextSync.composingEdit` 刪補差異；游標在注音中間時，插入、退格直接對應
///   輸入框本身的插入／退格，只移游標時只移游標，其他變動先把游標移回尾端整段刪補，再放回去。
/// - 送字、撤銷前先把游標移回注音尾端（剛移過游標時相信自己的紀錄，不再讀宿主前文），處理完再放回去。
public struct HostComposingState: Equatable, Sendable {
    /// 對輸入框的操作
    public enum Operation: Equatable, Sendable {
        case insert(String)
        case deleteBackward
        /// 游標移動（正數往後）
        case moveCaret(Int)
    }

    /// 目前放在宿主游標前、尚未選字的注音；空字串表示輸入框中沒有組字內容
    public private(set) var text = ""
    /// 宿主游標後面還有幾個 `text` 的字元（組字中移動游標時 > 0）
    public private(set) var caretTail = 0
    /// 本次組字曾把宿主游標移進注音中間；外部變動判斷時允許游標後文字跟著自身修改改變
    public private(set) var caretMovedInsideComposition = false

    public init() {}

    /// 放棄追蹤（外部變動、重設組字）：輸入框中的注音原樣留下，不送任何操作
    public mutating func reset() {
        self = HostComposingState()
    }

    /// 套用控制器結果。`target`：輸入框中應呈現的未選字注音（關閉游標處組字或沒有組字時為空）；
    /// `tail`：游標應在注音尾端往前幾個字元；`hostEndsWith`：游標前是否確實是這段文字（需要刪字時才呼叫）；
    /// `perform`：立即對輸入框執行一個操作
    public mutating func apply(_ effect: InputEffect, target: String, tail: Int,
                               hostEndsWith: (String) -> Bool, perform: (Operation) -> Void) {
        if case .none = effect {
            sync(to: target, tail: tail, hostEndsWith: hostEndsWith, perform)
            return
        }
        let trusting = caretTail > 0
        moveCaretToEnd(perform)
        switch effect {
        case .none:
            break
        case .insertText(let committed):
            replace(with: committed + target, trusting: trusting, hostEndsWith: hostEndsWith, perform)
            // 確定的字已是正文，之後只追蹤剩餘注音
            text = target
        case .deleteBackward:
            perform(.deleteBackward)
        case .uncommit(let restored):
            // 撤銷分段選字：游標前是「剛送出的字＋輸入框中的注音」，整段換成還原後的注音
            // （游標前已不是這段文字時不刪，寧可留下也不誤刪，見 HostTextSync.composingEdit）
            text = restored + text
            replace(with: target, trusting: trusting, hostEndsWith: hostEndsWith, perform)
        }
        placeCaret(tail: tail, perform)
    }

    /// 切換「游標處組字」設定時：游標移回注音尾端，整段換成 `target`（照常讀宿主前文確認），再把游標放回 `tail`
    public mutating func relayout(target: String, tail: Int, hostEndsWith: (String) -> Bool, perform: (Operation) -> Void) {
        moveCaretToEnd(perform)
        replace(with: target, trusting: false, hostEndsWith: hostEndsWith, perform)
        placeCaret(tail: tail, perform)
    }

    /// 組字中（未送字）把輸入框的注音與游標同步成 `newText`／`tail`
    private mutating func sync(to newText: String, tail: Int, hostEndsWith: (String) -> Bool, _ perform: (Operation) -> Void) {
        let old = text
        let oldTail = caretTail
        guard oldTail > 0 || tail > 0 else {
            replace(with: newText, trusting: false, hostEndsWith: hostEndsWith, perform)
            return
        }
        caretMovedInsideComposition = true
        if newText == old {
            if oldTail != tail { perform(.moveCaret(oldTail - tail)) }
            caretTail = tail
            return
        }
        if oldTail == tail, old.count >= tail, newText.count >= tail, old.suffix(tail) == newText.suffix(tail) {
            let oldHead = old.dropLast(tail)
            let newHead = newText.dropLast(tail)
            if newHead.count == oldHead.count + 1, newHead.hasPrefix(oldHead), let inserted = newHead.last {
                perform(.insert(String(inserted)))
                text = newText
                return
            }
            if newHead.count + 1 == oldHead.count, oldHead.hasPrefix(newHead) {
                perform(.deleteBackward)
                text = newText
                return
            }
        }
        // 其他變動：游標移回尾端整段刪補，再把游標放回去（輸入框剛被自己移過，相信自己的紀錄）
        moveCaretToEnd(perform)
        replace(with: newText, trusting: true, hostEndsWith: hostEndsWith, perform)
        placeCaret(tail: tail, perform)
    }

    private mutating func moveCaretToEnd(_ perform: (Operation) -> Void) {
        guard caretTail > 0 else { return }
        perform(.moveCaret(caretTail))
        caretTail = 0
    }

    private mutating func placeCaret(tail: Int, _ perform: (Operation) -> Void) {
        guard tail > 0, caretTail == 0, tail <= text.count else { return }
        perform(.moveCaret(-tail))
        caretTail = tail
        caretMovedInsideComposition = true
    }

    /// 把游標前的組字注音換成 `newText`（刪補規則見 `HostTextSync.composingEdit`）
    private mutating func replace(with newText: String, trusting: Bool, hostEndsWith: (String) -> Bool,
                                  _ perform: (Operation) -> Void) {
        let old = text
        guard let edit = HostTextSync.composingEdit(from: old, to: newText, hostEndsWithOld: { trusting || hostEndsWith(old) }) else { return }
        for _ in 0..<edit.deleteCount { perform(.deleteBackward) }
        if !edit.insertion.isEmpty { perform(.insert(edit.insertion)) }
        text = newText
        if newText.isEmpty { caretMovedInsideComposition = false }
    }
}
