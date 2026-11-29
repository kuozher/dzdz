import Foundation

/// 英文頁「游標前正在打的字」追蹤（鍵盤端用）。
///
/// 字母直接送進輸入框，但 Safari 等網頁欄位的前文會延遲回報，所以正在打的字由鍵盤自己記：
/// 打字母、撇號就接在後面，打空白或標點就結束這個字；退格刪掉最後一個字母。
/// 外部變動（點選別處、換欄位）或退格退到前一個字時，等宿主回報可靠的前文再用 `reset(contextBefore:)` 重抓。
///
/// 學習延後一步：打完一個字按空白時先記為待學習，等開始打下一個字（沒有回頭修改）才交出去學，
/// 避免打錯、按空白、再退格修改的字被學進去。
public struct EnglishInputTracker: Equatable, Sendable {
    /// 游標前正在打的字（只含英文字母與字中撇號）
    public private(set) var word = ""
    /// 鍵盤自己送出的最近幾個字元（判斷句首大寫用；宿主前文不可靠時以此為準）
    public private(set) var recentTail = ""
    /// 打完、等待確認的字
    public private(set) var pendingLearning: String?
    /// 目前的字不知道（退格退到前一個字），要等宿主前文重抓
    public private(set) var needsContextRefresh = false

    private static let tailLength = 8

    public init() {}

    /// 送出文字後更新；回傳可以學習的字（上一個打完、且沒有回頭修改的字）
    @discardableResult
    public mutating func didInsert(_ text: String) -> String? {
        var learned: String?
        for ch in text {
            if Self.isWordCharacter(ch) && !(ch == "'" && word.isEmpty) {
                if word.isEmpty, let pending = pendingLearning {
                    learned = pending
                    pendingLearning = nil
                }
                word.append(ch)
            } else {
                finishWord()
            }
        }
        appendTail(text)
        needsContextRefresh = false
        return learned
    }

    /// 退格：刪掉正在打的字的最後一個字母；字已空時（退到前一個字）丟掉待學習並等重抓
    public mutating func didDeleteBackward() {
        if word.isEmpty {
            pendingLearning = nil
            needsContextRefresh = true
        } else {
            word.removeLast()
        }
        if !recentTail.isEmpty { recentTail.removeLast() }
    }

    /// 選了建議：正在打的字換成 `replacement`（含補上的空白）。學習由呼叫端直接記錄，這裡不再列為待學習
    public mutating func didReplaceWord(with replacement: String) {
        recentTail = String(recentTail.dropLast(min(word.count, recentTail.count)))
        word = ""
        pendingLearning = nil
        needsContextRefresh = false
        appendTail(replacement)
    }

    /// 以宿主回報的前文重抓（外部變動、換頁）。`contextBefore` 為 nil 表示讀不到，正在打的字視為空
    public mutating func reset(contextBefore: String?) {
        word = contextBefore.map(Self.trailingWord(of:)) ?? ""
        recentTail = contextBefore.map { String($0.suffix(Self.tailLength)) } ?? ""
        pendingLearning = nil
        needsContextRefresh = false
    }

    /// 是否在句首：前面沒有字、換行後，或句點、問號、驚嘆號加空白之後
    public func isAtSentenceStart(contextBefore: String?) -> Bool {
        let context = recentTail.isEmpty ? (contextBefore ?? "") : recentTail
        if context.isEmpty { return true }
        if context.last?.isNewline == true { return true }
        guard context.last?.isWhitespace == true else { return false }
        // 只有空白（文件開頭打了空白）也算句首
        guard let mark = context.reversed().first(where: { !$0.isWhitespace }) else { return true }
        return mark == "." || mark == "!" || mark == "?"
    }

    private mutating func finishWord() {
        if !word.isEmpty {
            // 結尾的撇號（引號）不算字的一部分
            let trimmed = String(word.reversed().drop(while: { $0 == "'" }).reversed())
            pendingLearning = trimmed.isEmpty ? nil : trimmed
        }
        word = ""
    }

    private mutating func appendTail(_ text: String) {
        recentTail = String((recentTail + text).suffix(Self.tailLength))
    }

    static func isWordCharacter(_ ch: Character) -> Bool {
        ch == "'" || ch == "\u{2019}" || (ch.isASCII && ch.isLetter)
    }

    /// 字串結尾的英文字（字母與字中撇號；開頭的撇號是引號，不算）
    static func trailingWord(of text: String) -> String {
        let tail = text.reversed().prefix(while: isWordCharacter)
        return String(String(tail.reversed()).drop(while: { $0 == "'" || $0 == "\u{2019}" }))
    }
}
