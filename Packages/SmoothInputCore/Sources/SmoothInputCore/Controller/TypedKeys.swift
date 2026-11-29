import Foundation

/// 本次組字的按鍵記錄與對應觸點。兩者一一對應，只能透過這裡的方法改動，避免改了按鍵卻漏改觸點
struct TypedKeys {
    /// 按鍵記錄（注音符號或英數字元）
    private(set) var tokens: [CompositionToken] = []
    /// 與 `tokens` 一一對應的觸點（沒有觸點或已被改寫的按鍵為 nil）
    private(set) var touches: [TouchPoint?] = []
    /// 按鍵是否都還是使用者實際按下的（自動送出、選字後剩餘音節重組會改寫按鍵，之後不再學習觸點）
    private(set) var isIntact = true

    mutating func append(_ token: CompositionToken, touch: TouchPoint?) {
        tokens.append(token)
        touches.append(touch)
    }

    mutating func insert(_ token: CompositionToken, touch: TouchPoint?, at index: Int) {
        tokens.insert(token, at: index)
        touches.insert(touch, at: index)
    }

    mutating func remove(at index: Int) {
        tokens.remove(at: index)
        touches.remove(at: index)
    }

    mutating func removeLast() {
        tokens.removeLast()
        touches.removeLast()
    }

    /// 改寫按鍵（非使用者逐鍵輸入）：觸點一律清空，本次組字不再學習觸點
    mutating func rewrite(_ newTokens: [CompositionToken]) {
        tokens = newTokens
        touches = Array(repeating: nil, count: newTokens.count)
        isIntact = false
    }

    mutating func removeAll() {
        self = TypedKeys()
    }
}
