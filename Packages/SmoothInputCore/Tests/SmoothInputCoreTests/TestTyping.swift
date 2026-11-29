@testable import SmoothInputCore

/// 測試與評測共用：把按鍵字串的一個字元轉成按鍵動作。
/// `ˉ` 一律是空白（一聲）；英數字元依 `literal` 決定直接送出或當注音按鍵。
enum TestKeys {
    enum Literal {
        /// 全部當注音按鍵
        case none
        /// 任何 ASCII 字元直接送出（英數混輸測試）
        case ascii
        /// ASCII 字母或數字直接送出（選字評測）
        case asciiAlphanumeric
    }

    static func action(for ch: Character, literal: Literal = .none) -> KeyAction {
        if ch == "ˉ" { return .spaceOrFirstTone }
        let isLiteral: Bool
        switch literal {
        case .none: isLiteral = false
        case .ascii: isLiteral = ch.isASCII
        case .asciiAlphanumeric: isLiteral = ch.isASCII && (ch.isLetter || ch.isNumber)
        }
        return isLiteral ? .commit(String(ch)) : .decode(String(ch))
    }
}

/// 逐字元打進控制器，回傳每個按鍵的效果
@discardableResult
func type(_ keys: String, into controller: InputSessionController, literal: TestKeys.Literal = .none) -> [InputEffect] {
    keys.map { controller.handle(TestKeys.action(for: $0, literal: literal)) }
}
