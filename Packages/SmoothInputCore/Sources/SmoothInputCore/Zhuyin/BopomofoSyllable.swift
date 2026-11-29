import Foundation

public enum BopomofoCategory: Int, Comparable, Equatable, Sendable {
    case consonant = 0
    case medial = 1
    case vowel = 2
    case tone = 3

    public static func < (lhs: BopomofoCategory, rhs: BopomofoCategory) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public enum BopomofoSymbol {
    public static let consonants: Set<String> = [
        "ㄅ", "ㄆ", "ㄇ", "ㄈ",
        "ㄉ", "ㄊ", "ㄋ", "ㄌ",
        "ㄍ", "ㄎ", "ㄏ",
        "ㄐ", "ㄑ", "ㄒ",
        "ㄓ", "ㄔ", "ㄕ", "ㄖ",
        "ㄗ", "ㄘ", "ㄙ"
    ]

    public static let medials: Set<String> = [
        "ㄧ", "ㄨ", "ㄩ"
    ]

    public static let vowels: Set<String> = [
        "ㄚ", "ㄛ", "ㄜ", "ㄝ",
        "ㄞ", "ㄟ", "ㄠ", "ㄡ",
        "ㄢ", "ㄣ", "ㄤ", "ㄥ",
        "ㄦ"
    ]

    public static let tones: Set<String> = [
        "ˉ", "ˊ", "ˇ", "ˋ", "˙"
    ]

    /// 逐鍵解碼的熱點：直接比對單一 Unicode 碼位，不走 `Set<String>` 雜湊（結果與上方四個集合一致）
    public static func category(of symbol: String) -> BopomofoCategory? {
        var scalars = symbol.unicodeScalars.makeIterator()
        guard let scalar = scalars.next(), scalars.next() == nil else { return nil }
        return category(of: scalar)
    }

    static func category(of scalar: Unicode.Scalar) -> BopomofoCategory? {
        switch scalar.value {
        case 0x3105...0x3119: return .consonant   // ㄅ…ㄙ
        case 0x3127...0x3129: return .medial      // ㄧㄨㄩ
        case 0x311A...0x3126: return .vowel       // ㄚ…ㄦ
        case 0x02C9, 0x02CA, 0x02C7, 0x02CB, 0x02D9: return .tone   // ˉˊˇˋ˙
        default: return nil
        }
    }

    /// 聲調符號（ˉˊˇˋ˙）
    static func isTone(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x02C9, 0x02CA, 0x02C7, 0x02CB, 0x02D9: return true
        default: return false
        }
    }

    public static func isValid(_ symbol: String) -> Bool {
        category(of: symbol) != nil
    }
}

public struct BopomofoSyllable: Equatable, Hashable, Sendable {
    public private(set) var consonant: String?
    public private(set) var medial: String?
    public private(set) var vowel: String?
    public private(set) var tone: String?

    public init(
        consonant: String? = nil,
        medial: String? = nil,
        vowel: String? = nil,
        tone: String? = nil
    ) {
        self.consonant = consonant
        self.medial = medial
        self.vowel = vowel
        self.tone = tone
    }

    public var isEmpty: Bool {
        consonant == nil && medial == nil && vowel == nil && tone == nil
    }

    public var hasPhoneme: Bool {
        consonant != nil || medial != nil || vowel != nil
    }

    public var hasExplicitTone: Bool {
        tone != nil
    }

    public var highestCategory: BopomofoCategory? {
        if tone != nil { return .tone }
        if vowel != nil { return .vowel }
        if medial != nil { return .medial }
        if consonant != nil { return .consonant }
        return nil
    }

    /// 單一音節內是否可接納此注音符號（支援大千式單音節亂序補入）
    public func canAccept(_ symbol: String) -> Bool {
        guard let cat = BopomofoSymbol.category(of: symbol) else { return false }
        if tone != nil { return false }
        switch cat {
        case .consonant:
            return consonant == nil
        case .medial:
            return medial == nil
        case .vowel:
            return vowel == nil
        case .tone:
            return hasPhoneme && tone == nil
        }
    }

    private static let consonantsAllowingYi: Set<String> = [
        "ㄅ", "ㄆ", "ㄇ", "ㄉ", "ㄊ", "ㄋ", "ㄌ", "ㄐ", "ㄑ", "ㄒ"
    ]
    private static let consonantsAllowingWu: Set<String> = [
        "ㄅ", "ㄆ", "ㄇ", "ㄈ", "ㄉ", "ㄊ", "ㄋ", "ㄌ",
        "ㄍ", "ㄎ", "ㄏ", "ㄓ", "ㄔ", "ㄕ", "ㄖ", "ㄗ", "ㄘ", "ㄙ"
    ]
    private static let consonantsAllowingYu: Set<String> = [
        "ㄋ", "ㄌ", "ㄐ", "ㄑ", "ㄒ"
    ]
    private static let labialConsonants: Set<String> = [
        "ㄅ", "ㄆ", "ㄇ", "ㄈ"
    ]

    /// 連續串流輸入時，判定此符號是否順接於目前音節（順序為：聲母 -> 介音 -> 韻母 -> 聲調，且須符合國語聲韻拼合規則，避免如「ㄓㄕㄧㄌ」將「ㄕ」與「ㄧ」誤併為單一音節）
    public func canAcceptInSequentialStream(_ symbol: String) -> Bool {
        guard let cat = BopomofoSymbol.category(of: symbol) else { return false }
        guard let highest = highestCategory else {
            return cat != .tone
        }
        guard cat > highest else { return false }

        if cat == .medial, let c = consonant {
            switch symbol {
            case "ㄧ":
                return Self.consonantsAllowingYi.contains(c)
            case "ㄨ":
                return Self.consonantsAllowingWu.contains(c)
            case "ㄩ":
                return Self.consonantsAllowingYu.contains(c)
            default:
                break
            }
        }

        // ㄦ 只會單獨成音節（詞庫沒有聲母或介音＋ㄦ 的讀音）；併進前面會讓 ㄉㄦ（第二）變成不合法音節，聲母被當成多按刪掉
        if symbol == "ㄦ", consonant != nil || medial != nil {
            return false
        }

        if cat == .vowel, medial == "ㄨ", let c = consonant, Self.labialConsonants.contains(c) {
            // ㄅㄨ、ㄆㄨ、ㄇㄨ、ㄈㄨ 後不可再接其他韻母
            return false
        }

        return true
    }

    @discardableResult
    public mutating func append(_ symbol: String) -> Bool {
        guard let cat = BopomofoSymbol.category(of: symbol) else { return false }
        switch cat {
        case .consonant:
            consonant = symbol
        case .medial:
            medial = symbol
        case .vowel:
            vowel = symbol
        case .tone:
            tone = symbol
        }
        return true
    }

    /// UI 顯示用字串（保留顯式輸入的一聲 `ˉ`）
    public var displayString: String {
        (consonant ?? "") + (medial ?? "") + (vowel ?? "") + (tone ?? "")
    }

    /// 詞庫標準查詢讀音（一聲省略 `ˉ`，與 McBopomofo 格式一致）
    public var lexiconReading: String {
        let base = (consonant ?? "") + (medial ?? "") + (vowel ?? "")
        guard let tone, tone != "ˉ" else {
            return base
        }
        return base + tone
    }

    /// 無聲調讀音（供無調模糊匹配使用）
    public var tonelessReading: String {
        (consonant ?? "") + (medial ?? "") + (vowel ?? "")
    }
}

public enum BopomofoSyllableParser {
    /// 將連續輸入的注音字串切分為音節陣列
    public static func parse(_ rawStream: String) -> [BopomofoSyllable] {
        var result: [BopomofoSyllable] = []
        var current = BopomofoSyllable()

        for ch in rawStream {
            let symbol = String(ch)
            guard let cat = BopomofoSymbol.category(of: symbol) else { continue }

            if current.isEmpty {
                if cat == .tone {
                    if var last = result.popLast() {
                        last.append(symbol)
                        result.append(last)
                    }
                } else {
                    current.append(symbol)
                }
                continue
            }

            if current.canAcceptInSequentialStream(symbol) {
                current.append(symbol)
                if cat == .tone {
                    result.append(current)
                    current = BopomofoSyllable()
                }
            } else {
                result.append(current)
                current = BopomofoSyllable()
                if cat != .tone {
                    current.append(symbol)
                }
            }
        }

        if !current.isEmpty {
            result.append(current)
        }

        return result
    }

    /// 判定在目前音節陣列狀態下，空白鍵是否應作為「一聲 `ˉ`」
    public static func shouldSpaceActAsFirstTone(for syllables: [BopomofoSyllable]) -> Bool {
        guard let last = syllables.last else { return false }
        return last.hasPhoneme && !last.hasExplicitTone
    }
}
