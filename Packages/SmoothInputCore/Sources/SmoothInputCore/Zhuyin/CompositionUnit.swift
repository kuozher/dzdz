import Foundation

/// 組字區的單一按鍵記錄：注音符號（含聲調與空白鍵一聲 `ˉ`）或組字中滑出的英數字元（原樣保留大小寫）
enum CompositionToken: Equatable, Hashable, Sendable {
    case zhuyin(String)
    case literal(Character)

    var text: String {
        switch self {
        case .zhuyin(let symbol):
            return symbol
        case .literal(let character):
            return String(character)
        }
    }

    var isLiteral: Bool {
        if case .literal = self { return true }
        return false
    }

    /// 組字中可併入組字區的英數字元：僅限單一 ASCII 英文字母或數字（標點仍走「先送出組字再輸出」）
    static func literalCharacter(from text: String) -> Character? {
        guard text.count == 1, let ch = text.first, ch.isASCII, ch.isLetter || ch.isNumber else {
            return nil
        }
        return ch
    }
}

/// 組字區的解碼單位：一個注音音節，或一段連續英數字（整段視為 1 個單位，是解碼的硬邊界）
public enum CompositionUnit: Equatable, Hashable, Sendable {
    case syllable(BopomofoSyllable)
    case literal(String)

    /// 顯示字串：音節為輸入時的注音（含聲調符號），英數段原樣
    public var displayString: String {
        switch self {
        case .syllable(let syllable):
            return syllable.displayString
        case .literal(let text):
            return text
        }
    }

    public var isLiteral: Bool {
        if case .literal = self { return true }
        return false
    }

    public var syllable: BopomofoSyllable? {
        if case .syllable(let syllable) = self { return syllable }
        return nil
    }

    /// 依按鍵記錄切分解碼單位：每段連續注音各自切分音節（預設以 `BopomofoSyllableParser` 貪婪切分，
    /// 或由 `segmenter` 以按鍵層級解碼修正誤觸），每段連續英數字成為 1 個單位
    static func units(
        from tokens: [CompositionToken],
        segmenter: (([String]) -> [BopomofoSyllable])? = nil
    ) -> [CompositionUnit] {
        var units: [CompositionUnit] = []
        var zhuyinRun = ""
        var literalRun = ""

        func flushZhuyin() {
            guard !zhuyinRun.isEmpty else { return }
            let syllables = segmenter?(zhuyinRun.map(String.init)) ?? BopomofoSyllableParser.parse(zhuyinRun)
            units.append(contentsOf: syllables.map { .syllable($0) })
            zhuyinRun = ""
        }
        func flushLiteral() {
            guard !literalRun.isEmpty else { return }
            units.append(.literal(literalRun))
            literalRun = ""
        }

        for token in tokens {
            switch token {
            case .zhuyin(let symbol):
                flushLiteral()
                zhuyinRun.append(symbol)
            case .literal(let ch):
                flushZhuyin()
                literalRun.append(ch)
            }
        }
        flushZhuyin()
        flushLiteral()
        return units
    }

    /// 將解碼單位還原為按鍵記錄（音節以顯示字串逐符號還原，與既有「剩餘音節重組」行為一致）
    static func tokens(from units: some Sequence<CompositionUnit>) -> [CompositionToken] {
        var tokens: [CompositionToken] = []
        for unit in units {
            switch unit {
            case .syllable(let syllable):
                tokens.append(contentsOf: syllable.displayString.map { .zhuyin(String($0)) })
            case .literal(let text):
                tokens.append(contentsOf: text.map { .literal($0) })
            }
        }
        return tokens
    }
}
