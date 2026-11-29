import Foundation

/// 大千式注音 4x10 + 第 5 排鍵位規格（ㄦ 與退格移到第 5 排，第 1～4 排每排 10 鍵）
/// 每顆鍵上方是注音、下方小字是下滑輸出的字元，上滑輸出大寫或符號
public struct ZhuyinKeyboardLayout: Equatable, Sendable {
    public static let primaryHeightRatio: Double = 0.63
    public static let footerHeightRatio: Double = 0.37
    public static let primaryFontSizePt: Double = 17.0
    public static let footerFontSizePt: Double = 10.5

    /// 第 5 排最左側「?123」符號面板切換鍵寬度權重
    public static let symbolToggleWidthWeight: Double = 130.0
    /// 第 5 排空白鍵寬度權重（含符號鍵讓出的寬度）
    public static let spaceWidthWeight: Double = 370.0

    /// 逗號鍵長按選單欄數
    public static let commaLongPressColumnCount = 7
    /// 逗號鍵長按選單（由上而下；最下列最靠近手指）
    public static let commaLongPressRows: [[String]] = [
        ["～", "^_^", ":)", ":(", "XD", ":P", ":D"],
        ["「", "」", "『", "』", "（", "）", "…"],
        ["，", "。", "、", "？", "！", "：", "；"]
    ]

    public let mainRows: [[KeySpec]]
    public let bottomRow: [KeySpec]
    public let qwertyRows: [[KeySpec]]
    public let symbolRows: [[KeySpec]]

    public init(
        mainRows: [[KeySpec]],
        bottomRow: [KeySpec],
        qwertyRows: [[KeySpec]],
        symbolRows: [[KeySpec]]
    ) {
        self.mainRows = mainRows
        self.bottomRow = bottomRow
        self.qwertyRows = qwertyRows
        self.symbolRows = symbolRows
    }

    public func rows(for page: KeyboardPage) -> [[KeySpec]] {
        switch page {
        case .zhuyin:
            return mainRows + [bottomRow]
        case .qwerty:
            return qwertyRows
        case .symbols:
            return symbolRows
        }
    }

    public static let standard: ZhuyinKeyboardLayout = {
        // Row 1: ㄅ ㄉ ˇ ˋ ㄓ ˊ ˙ ㄚ ㄞ ㄢ
        // SlideDown: 1..0 | SlideUp: ! @ # $ % ^ & * ( )
        let row1Specs: [(String, String, String)] = [
            ("ㄅ", "1", "!"),
            ("ㄉ", "2", "@"),
            ("ˇ", "3", "#"),
            ("ˋ", "4", "$"),
            ("ㄓ", "5", "%"),
            ("ˊ", "6", "^"),
            ("˙", "7", "&"),
            ("ㄚ", "8", "*"),
            ("ㄞ", "9", "("),
            ("ㄢ", "0", ")")
        ]
        let row1 = row1Specs.enumerated().map { idx, item in
            KeySpec(
                id: "r1_c\(idx + 1)_\(item.0)",
                primaryLabel: item.0,
                footerLabel: item.1,
                widthWeight: 100.0,
                tapAction: .decode(item.0),
                slideUpAction: .commit(item.2),
                slideDownAction: .commit(item.1)
            )
        }

        // Row 2: ㄆ ㄊ ㄍ ㄐ ㄔ ㄗ ㄧ ㄛ ㄟ ㄣ
        // SlideDown: q..p | SlideUp: Q..P
        let row2Specs: [(String, String, String)] = [
            ("ㄆ", "q", "Q"),
            ("ㄊ", "w", "W"),
            ("ㄍ", "e", "E"),
            ("ㄐ", "r", "R"),
            ("ㄔ", "t", "T"),
            ("ㄗ", "y", "Y"),
            ("ㄧ", "u", "U"),
            ("ㄛ", "i", "I"),
            ("ㄟ", "o", "O"),
            ("ㄣ", "p", "P")
        ]
        let row2 = row2Specs.enumerated().map { idx, item in
            KeySpec(
                id: "r2_c\(idx + 1)_\(item.0)",
                primaryLabel: item.0,
                footerLabel: item.1,
                widthWeight: 100.0,
                tapAction: .decode(item.0),
                slideUpAction: .commit(item.2),
                slideDownAction: .commit(item.1)
            )
        }

        // Row 3: ㄇ ㄋ ㄎ ㄑ ㄕ ㄘ ㄨ ㄜ ㄠ ㄤ
        // SlideDown: a..l, ： | SlideUp: A..L, ；
        let row3Specs: [(String, String, String)] = [
            ("ㄇ", "a", "A"),
            ("ㄋ", "s", "S"),
            ("ㄎ", "d", "D"),
            ("ㄑ", "f", "F"),
            ("ㄕ", "g", "G"),
            ("ㄘ", "h", "H"),
            ("ㄨ", "j", "J"),
            ("ㄜ", "k", "K"),
            ("ㄠ", "l", "L"),
            ("ㄤ", "：", "；")
        ]
        let row3 = row3Specs.enumerated().map { idx, item in
            KeySpec(
                id: "r3_c\(idx + 1)_\(item.0)",
                primaryLabel: item.0,
                footerLabel: item.1,
                widthWeight: 100.0,
                tapAction: .decode(item.0),
                slideUpAction: .commit(item.2),
                slideDownAction: .commit(item.1)
            )
        }

        // Row 4: ㄈ ㄌ ㄏ ㄒ ㄖ ㄙ ㄩ ㄝ ㄡ ㄥ
        // SlideDown: z..m, … ！ ？ | SlideUp: Z..M, , . /
        let row4Specs: [(String, String, String)] = [
            ("ㄈ", "z", "Z"),
            ("ㄌ", "x", "X"),
            ("ㄏ", "c", "C"),
            ("ㄒ", "v", "V"),
            ("ㄖ", "b", "B"),
            ("ㄙ", "n", "N"),
            ("ㄩ", "m", "M"),
            ("ㄝ", "…", ","),
            ("ㄡ", "！", "."),
            ("ㄥ", "？", "/")
        ]
        let row4 = row4Specs.enumerated().map { idx, item in
            KeySpec(
                id: "r4_c\(idx + 1)_\(item.0)",
                primaryLabel: item.0,
                footerLabel: item.1,
                widthWeight: 100.0,
                tapAction: .decode(item.0),
                slideUpAction: .commit(item.2),
                slideDownAction: .commit(item.1)
            )
        }

        // Row 5 (Bottom Row, total weight 1000)：
        // 1. ?123 符號面板切換 (130)（中／En 改由頂部列切換；不設地球鍵）
        // 2. ， (100) - Tap: ，, SlideUp: 、, SlideDown: 。, LongPress: 7 欄 × 3 列常用標點與顏文字
        // 3. Space / ˉ (370)（取得符號鍵讓出的寬度）
        // 4. ㄦ (100) - Tap: ㄦ, SlideDown: -
        // 5. ⌫ (150)
        // 6. ⏎ (150)
        // ㄦ、⌫、⏎ 的位置與寬度維持不變（左側三鍵總寬仍為 600）
        let bottomRow: [KeySpec] = [
            KeySpec(
                id: "r5_symbols",
                primaryLabel: "?123",
                footerLabel: nil,
                widthWeight: symbolToggleWidthWeight,
                style: .functional,
                tapAction: .switchKeyboard(.symbols)
            ),
            KeySpec(
                id: "r5_comma",
                primaryLabel: "，",
                footerLabel: "。",
                widthWeight: 100.0,
                style: .functional,
                tapAction: .commit("，"),
                slideUpAction: .commit("、"),
                slideDownAction: .commit("。"),
                longPressPopupItems: commaLongPressRows.flatMap { $0 },
                longPressPopupColumnCount: commaLongPressColumnCount
            ),
            KeySpec(
                id: "r5_space",
                primaryLabel: "SmoothInput",
                footerLabel: nil,
                widthWeight: spaceWidthWeight,
                style: .regular,
                tapAction: .spaceOrFirstTone
            ),
            KeySpec(
                id: "r5_er",
                primaryLabel: "ㄦ",
                footerLabel: "-",
                widthWeight: 100.0,
                style: .regular,
                tapAction: .decode("ㄦ"),
                slideUpAction: .commit("_"),
                slideDownAction: .commit("-")
            ),
            KeySpec(
                id: "r5_backspace",
                primaryLabel: "⌫",
                footerLabel: nil,
                widthWeight: 150.0,
                style: .functional,
                tapAction: .backspace
            ),
            KeySpec(
                id: "r5_enter",
                primaryLabel: "⏎",
                footerLabel: nil,
                widthWeight: 150.0,
                style: .primaryAction,
                tapAction: .enter
            )
        ]

        // Standard English QWERTY Page
        let qRow1Letters = ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"]
        let qRow1Digits  = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]
        let qRow1 = zip(qRow1Letters, qRow1Digits).map { ch, digit in
            KeySpec(
                id: "qwerty_\(ch)",
                primaryLabel: ch,
                footerLabel: digit,
                widthWeight: 100.0,
                tapAction: .commit(ch),
                slideUpAction: .commit(ch.uppercased()),
                slideDownAction: .commit(digit)
            )
        }

        // 英文鍵面：下方小字即下滑符號，上滑一律大寫
        let qRow2Letters = ["a", "s", "d", "f", "g", "h", "j", "k", "l"]
        let qRow2Symbols = ["@", "*", "+", "-", "=", "/", "#", "(", ")"]
        let qRow2 = zip(qRow2Letters, qRow2Symbols).map { ch, sym in
            KeySpec(
                id: "qwerty_\(ch)",
                primaryLabel: ch,
                footerLabel: sym,
                widthWeight: 100.0,
                tapAction: .commit(ch),
                slideUpAction: .commit(ch.uppercased()),
                slideDownAction: .commit(sym)
            )
        }

        // Shift、z～m、⌫ 共 9 顆等寬，與上排 a～l 上下對齊（Shift 在 a 下、z 在 s 下…⌫ 在 l 下）
        let qRow3KeyWeight = 100.0
        let qRow3Letters = ["z", "x", "c", "v", "b", "n", "m"]
        let qRow3Symbols = ["'", ":", "\"", "?", "!", "~", "…"]
        var qRow3: [KeySpec] = [
            KeySpec(
                id: "qwerty_shift",
                primaryLabel: "⇧",
                widthWeight: qRow3KeyWeight,
                style: .functional,
                tapAction: .shift
            )
        ]
        qRow3.append(contentsOf: zip(qRow3Letters, qRow3Symbols).map { ch, sym in
            KeySpec(
                id: "qwerty_\(ch)",
                primaryLabel: ch,
                footerLabel: sym,
                widthWeight: qRow3KeyWeight,
                tapAction: .commit(ch),
                slideUpAction: .commit(ch.uppercased()),
                slideDownAction: .commit(sym)
            )
        })
        qRow3.append(
            KeySpec(
                id: "qwerty_backspace",
                primaryLabel: "⌫",
                widthWeight: qRow3KeyWeight,
                style: .functional,
                tapAction: .backspace
            )
        )

        let qRow4: [KeySpec] = [
            KeySpec(
                id: "qwerty_to_symbols",
                primaryLabel: "?123",
                widthWeight: 125.0,
                style: .functional,
                tapAction: .switchKeyboard(.symbols)
            ),
            KeySpec(
                id: "qwerty_comma",
                primaryLabel: ",",
                widthWeight: 100.0,
                style: .functional,
                tapAction: .commit(",")
            ),
            KeySpec(
                id: "qwerty_space",
                primaryLabel: "English",
                // 中英切換改由頂部列負責，原「注音」鍵寬度併入空白鍵
                widthWeight: 525.0,
                style: .regular,
                tapAction: .commit(" ")
            ),
            KeySpec(
                id: "qwerty_period",
                primaryLabel: ".",
                widthWeight: 100.0,
                style: .functional,
                tapAction: .commit(".")
            ),
            KeySpec(
                id: "qwerty_enter",
                primaryLabel: "⏎",
                widthWeight: 150.0,
                style: .primaryAction,
                tapAction: .enter
            )
        ]

        // Symbols / Digits Page
        let sRow1 = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"].map { sym in
            KeySpec(
                id: "sym_\(sym)",
                primaryLabel: sym,
                widthWeight: 100.0,
                tapAction: .commit(sym)
            )
        }
        let sRow2 = ["-", "/", ":", ";", "(", ")", "$", "&", "@", "\""].map { sym in
            KeySpec(
                id: "sym_\(sym)",
                primaryLabel: sym,
                widthWeight: 100.0,
                tapAction: .commit(sym)
            )
        }
        let sRow3Symbols = ["「", "」", "『", "』", "…", "！", "？", "、"]
        var sRow3 = sRow3Symbols.map { sym in
            KeySpec(
                id: "sym_\(sym)",
                primaryLabel: sym,
                widthWeight: 100.0,
                tapAction: .commit(sym)
            )
        }
        sRow3.append(
            KeySpec(
                id: "sym_backspace",
                primaryLabel: "⌫",
                widthWeight: 200.0,
                style: .functional,
                tapAction: .backspace
            )
        )
        let sRow4: [KeySpec] = [
            KeySpec(
                id: "sym_to_zhuyin",
                primaryLabel: "注音",
                widthWeight: 150.0,
                style: .functional,
                tapAction: .switchKeyboard(.zhuyin)
            ),
            KeySpec(
                id: "sym_to_qwerty",
                primaryLabel: "ABC",
                widthWeight: 150.0,
                style: .functional,
                tapAction: .switchKeyboard(.qwerty)
            ),
            KeySpec(
                id: "sym_space",
                primaryLabel: "空白",
                widthWeight: 400.0,
                style: .regular,
                tapAction: .commit(" ")
            ),
            KeySpec(
                id: "sym_period",
                primaryLabel: "。",
                footerLabel: ".",
                widthWeight: 150.0,
                style: .functional,
                tapAction: .commit("。"),
                slideDownAction: .commit(".")
            ),
            KeySpec(
                id: "sym_enter",
                primaryLabel: "⏎",
                widthWeight: 150.0,
                style: .primaryAction,
                tapAction: .enter
            )
        ]

        return ZhuyinKeyboardLayout(
            mainRows: [row1, row2, row3, row4],
            bottomRow: bottomRow,
            qwertyRows: [qRow1, qRow2, qRow3, qRow4],
            symbolRows: [sRow1, sRow2, sRow3, sRow4]
        )
    }()
}
