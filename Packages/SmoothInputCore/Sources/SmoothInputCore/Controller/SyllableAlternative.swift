import Foundation

/// 展開候選面板左欄的「目前音節替代讀音」項目
public struct SyllableAlternative: Equatable, Hashable, Sendable {
    public enum Kind: String, Equatable, Hashable, Sendable {
        /// 使用者原本輸入的讀音
        case original
        /// 台灣常見近似音（ㄓ/ㄗ、ㄔ/ㄘ、ㄕ/ㄙ、ㄣ/ㄥ、ㄢ/ㄤ、ㄜ/ㄝ、ㄋ/ㄌ、ㄈ/ㄏ、ㄖ/ㄌ）
        case phonetic
        /// 4x10 鍵盤實體相鄰鍵（含上下相鄰）
        case spatial
    }

    /// 替代後的音節（聲調維持原輸入）
    public let syllable: BopomofoSyllable
    public let kind: Kind
    /// 是否為組字區目前採用的讀音
    public let isCurrent: Bool

    public init(syllable: BopomofoSyllable, kind: Kind, isCurrent: Bool) {
        self.syllable = syllable
        self.kind = kind
        self.isCurrent = isCurrent
    }

    /// 顯示字串（注音含聲調符號）
    public var displayString: String {
        syllable.displayString
    }
}
