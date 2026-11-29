import XCTest
@testable import SmoothInputCore

final class ZhuyinKeyboardLayoutTests: XCTestCase {
    func testZhuyin4x10GridStructureAndCounts() {
        let layout = ZhuyinKeyboardLayout.standard
        XCTAssertEqual(layout.mainRows.count, 4)
        for row in layout.mainRows {
            XCTAssertEqual(row.count, 10, "Each main Zhuyin row must have exactly 10 keys")
        }
        XCTAssertEqual(layout.bottomRow.count, 6, "第 5 排為 ?123、逗號、空白、ㄦ、⌫、⏎（無地球鍵）")
    }

    func testRow1TapSlideDownDigitAndSlideUpSymbol() {
        let row1 = ZhuyinKeyboardLayout.standard.mainRows[0]
        // ㄅ -> Tap: ㄅ (decode), SlideDown: 1 (commit), SlideUp: ! (commit)
        XCTAssertEqual(row1[0].primaryLabel, "ㄅ")
        XCTAssertEqual(row1[0].footerLabel, "1")
        XCTAssertEqual(row1[0].tapAction, .decode("ㄅ"))
        XCTAssertEqual(row1[0].slideDownAction, .commit("1"))
        XCTAssertEqual(row1[0].slideUpAction, .commit("!"))

        // ㄢ (col 10) -> Tap: ㄢ, SlideDown: 0, SlideUp: )
        XCTAssertEqual(row1[9].primaryLabel, "ㄢ")
        XCTAssertEqual(row1[9].footerLabel, "0")
        XCTAssertEqual(row1[9].slideDownAction, .commit("0"))
        XCTAssertEqual(row1[9].slideUpAction, .commit(")"))
    }

    func testRows2To4LowercaseDownAndUppercaseUpAndPunctuation() {
        let row2 = ZhuyinKeyboardLayout.standard.mainRows[1]
        XCTAssertEqual(row2[0].primaryLabel, "ㄆ")
        XCTAssertEqual(row2[0].footerLabel, "q")
        XCTAssertEqual(row2[0].slideDownAction, .commit("q"))
        XCTAssertEqual(row2[0].slideUpAction, .commit("Q"))

        let row3 = ZhuyinKeyboardLayout.standard.mainRows[2]
        XCTAssertEqual(row3[9].primaryLabel, "ㄤ")
        XCTAssertEqual(row3[9].footerLabel, "：")
        XCTAssertEqual(row3[9].slideDownAction, .commit("："))
        XCTAssertEqual(row3[9].slideUpAction, .commit("；"))

        let row4 = ZhuyinKeyboardLayout.standard.mainRows[3]
        XCTAssertEqual(row4[7].primaryLabel, "ㄝ")
        XCTAssertEqual(row4[7].slideDownAction, .commit("…"))
        XCTAssertEqual(row4[7].slideUpAction, .commit(","))
        XCTAssertEqual(row4[8].primaryLabel, "ㄡ")
        XCTAssertEqual(row4[8].slideDownAction, .commit("！"))
        XCTAssertEqual(row4[8].slideUpAction, .commit("."))
        XCTAssertEqual(row4[9].primaryLabel, "ㄥ")
        XCTAssertEqual(row4[9].slideDownAction, .commit("？"))
        XCTAssertEqual(row4[9].slideUpAction, .commit("/"))
    }

    func testBottomRowAndErKey() {
        let bottom = ZhuyinKeyboardLayout.standard.bottomRow
        // 最左側改為符號面板切換鍵；中／En 由頂部列切換
        XCTAssertEqual(bottom[0].id, "r5_symbols")
        XCTAssertEqual(bottom[0].tapAction, .switchKeyboard(.symbols))
        XCTAssertNil(bottom[0].slideUpAction)
        XCTAssertEqual(bottom[1].primaryLabel, "，")
        XCTAssertEqual(bottom[1].tapAction, .commit("，"))
        XCTAssertEqual(bottom[1].footerLabel, "。")
        XCTAssertEqual(bottom[1].slideUpAction, .commit("、"))
        XCTAssertEqual(bottom[1].slideDownAction, .commit("。"))
        XCTAssertFalse(bottom[1].longPressPopupItems.isEmpty)
        XCTAssertEqual(bottom[2].tapAction, .spaceOrFirstTone)
        XCTAssertEqual(bottom[3].primaryLabel, "ㄦ")
        XCTAssertEqual(bottom[3].footerLabel, "-")
        XCTAssertEqual(bottom[3].tapAction, .decode("ㄦ"))
        XCTAssertEqual(bottom[3].slideDownAction, .commit("-"))
        XCTAssertEqual(bottom[4].tapAction, .backspace)
        XCTAssertEqual(bottom[5].tapAction, .enter)
    }

    func testBottomRowWidthsKeepRightKeysAndGiveExtraToSpace() {
        let bottom = ZhuyinKeyboardLayout.standard.bottomRow
        XCTAssertEqual(bottom.reduce(0.0) { $0 + $1.widthWeight }, 1000.0, accuracy: 0.001)
        // ㄦ、⌫、⏎ 維持原寬度與位置（左側三鍵總寬仍為 600）
        XCTAssertEqual(bottom[3].widthWeight, 100.0)
        XCTAssertEqual(bottom[4].widthWeight, 150.0)
        XCTAssertEqual(bottom[5].widthWeight, 150.0)
        XCTAssertEqual(bottom[0].widthWeight + bottom[1].widthWeight + bottom[2].widthWeight, 600.0, accuracy: 0.001)
        // 符號鍵讓出的寬度全部給空白鍵
        XCTAssertLessThan(bottom[0].widthWeight, 150.0)
        XCTAssertEqual(bottom[2].widthWeight, 350.0 + (150.0 - bottom[0].widthWeight), accuracy: 0.001)
    }

    func testCommaLongPressMenuIsSevenByThreeWithPunctuationNearestFinger() {
        let comma = ZhuyinKeyboardLayout.standard.bottomRow[1]
        XCTAssertEqual(comma.longPressPopupColumnCount, 7)
        let rows = comma.longPressPopupRows
        XCTAssertEqual(rows.count, 3)
        XCTAssertTrue(rows.allSatisfy { $0.count == 7 })
        XCTAssertEqual(rows[2], ["，", "。", "、", "？", "！", "：", "；"])
        XCTAssertEqual(rows[1], ["「", "」", "『", "』", "（", "）", "…"])
        XCTAssertEqual(rows[0], ["～", "^_^", ":)", ":(", "XD", ":P", ":D"])
    }

    func testSingleRowLongPressDefaultsToOneRow() {
        let spec = KeySpec(id: "t", primaryLabel: "t", tapAction: .commit("t"), longPressPopupItems: ["a", "b", "c"])
        XCTAssertEqual(spec.longPressPopupColumnCount, 3)
        XCTAssertEqual(spec.longPressPopupRows, [["a", "b", "c"]])
    }

    func testQwertyFootersAreSlideDownSymbolsAndSlideUpIsUppercase() {
        let rows = ZhuyinKeyboardLayout.standard.qwertyRows
        let row2 = rows[1]
        XCTAssertEqual(row2.map(\.footerLabel), ["@", "*", "+", "-", "=", "/", "#", "(", ")"])
        let row3Letters = rows[2].filter { if case .commit = $0.tapAction { return true } else { return false } }
        XCTAssertEqual(row3Letters.map(\.footerLabel), ["'", ":", "\"", "?", "!", "~", "…"])
        for spec in row2 + row3Letters {
            XCTAssertEqual(spec.slideDownAction, .commit(spec.footerLabel!))
            XCTAssertEqual(spec.slideUpAction, .commit(spec.primaryLabel.uppercased()))
        }
        // 底排逗號與句號只有點按
        let bottom = rows[3]
        for id in ["qwerty_comma", "qwerty_period"] {
            let spec = bottom.first { $0.id == id }!
            XCTAssertNil(spec.footerLabel)
            XCTAssertNil(spec.slideUpAction)
            XCTAssertNil(spec.slideDownAction)
            XCTAssertTrue(spec.longPressPopupItems.isEmpty)
        }
        XCTAssertEqual(bottom.reduce(0.0) { $0 + $1.widthWeight }, 1000.0, accuracy: 0.001)
    }

    func testQwertyAndSymbolsPagesExist() {
        let layout = ZhuyinKeyboardLayout.standard
        XCTAssertFalse(layout.qwertyRows.isEmpty)
        XCTAssertFalse(layout.symbolRows.isEmpty)
    }
}
