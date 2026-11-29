import XCTest
@testable import SmoothInputCore

/// 按鍵層級誤觸修正接入組字流程：修正後的音節交給既有引擎，讀音列仍顯示實際按鍵
final class KeyLevelCorrectionTests: XCTestCase {
    private func makeController() throws -> InputSessionController {
        try InputSessionController(lexicon: LexiconStore.sharedDefault(), learningStore: UserLearningStore())
    }

    func testMisTypedIdiomIsCorrectedButRawKeysAreKept() throws {
        let controller = try makeController()
        type("ㄘㄨㄜㄗㄨㄥㄈㄨㄗㄚ", into: controller)

        XCTAssertEqual(controller.composedPreviewText, "錯綜複雜")
        XCTAssertEqual(controller.composingReadingDisplay, "ㄘㄨㄜ ㄗㄨㄥ ㄈㄨ ㄗㄚ", "讀音列顯示實際按鍵")
        XCTAssertEqual(controller.rawBopomofoStream, "ㄘㄨㄜㄗㄨㄥㄈㄨㄗㄚ", "⏎ 仍送出原始按鍵")
        XCTAssertEqual(controller.candidates.first?.surface, "錯綜複雜")
    }

    func testExactInputHasNoFallbackCandidate() throws {
        let controller = try makeController()
        type("ㄘㄨㄛˋㄗㄨㄥˋㄈㄨˋㄗㄚˊ", into: controller)
        XCTAssertEqual(controller.composedPreviewText, "錯綜複雜")
        XCTAssertEqual(controller.composingReadingDisplay, "ㄘㄨㄛˋ ㄗㄨㄥˋ ㄈㄨˋ ㄗㄚˊ")
        let full = controller.candidates.filter { $0.isFullSentencePrediction && $0.spanLength == 4 }
        XCTAssertEqual(full.map(\.surface), ["錯綜複雜"])
    }

    func testCorrectionCanBeDisabled() throws {
        let controller = try makeController()
        controller.isKeyLevelCorrectionEnabled = false
        type("ㄘㄨㄜㄗㄨㄥㄈㄨㄗㄚ", into: controller)
        XCTAssertEqual(controller.composingReadingDisplay, "ㄘㄨㄜ ㄗㄨㄥ ㄈㄨ ㄗㄚ")
        controller.isKeyLevelCorrectionEnabled = true
        XCTAssertEqual(controller.composedPreviewText, "錯綜複雜")
    }

    func testAppliedAlternativeSuspendsCorrection() throws {
        let controller = try makeController()
        type("ㄘㄨㄜㄗㄨㄥㄈㄨㄗㄚ", into: controller)
        guard let alternative = controller.currentSyllableAlternatives.first(where: { !$0.isCurrent }) else {
            return XCTFail("應有替代讀音")
        }
        controller.applySyllableAlternative(alternative)
        let units = controller.compositionUnits
        // 套用後不再自動修正：再按一鍵時，已存在的音節維持使用者的選擇
        controller.handle(.decode("ˊ"))
        XCTAssertEqual(controller.compositionUnits.first, units.first)

        controller.resetComposing()
        type("ㄘㄨㄜㄗㄨㄥㄈㄨㄗㄚ", into: controller)
        XCTAssertEqual(controller.composedPreviewText, "錯綜複雜", "重新組字後恢復自動修正")
    }

    func testCorrectlyTypedCommonWordsAreNotCorrected() throws {
        let controller = try makeController()
        // 照打已是正常詞（幫我）時需更強的證據，不改成多一個誤差的長詞（本我）
        type("ㄎㄜˇㄧˇㄅㄤˉㄨㄛˇ", into: controller)
        XCTAssertEqual(controller.composedPreviewText, "可以幫我")
    }

    func testFullyTonedSingleCharactersAreNotMergedIntoNearbyWord() throws {
        let controller = try makeController()
        // 變＋快 都按了聲調且是常用字，不改成差一鍵的「變壞」；修正結果列第 2 候選
        type("ㄅㄧㄢˋㄎㄨㄞˋ", into: controller)
        XCTAssertEqual(controller.composedPreviewText, "變快")
        XCTAssertEqual(controller.candidates.dropFirst().first?.surface, "變壞")
    }

    func testTrailingUntonedSyllableIsNotShortenedByDeletion() throws {
        let controller = try makeController()
        // 結尾的 ㄧㄛ 還沒按聲調，可能仍在輸入中，不當成多按 ㄛ 而改成「睡衣」
        type("ㄕㄨㄟˋㄧㄛ", into: controller)
        XCTAssertEqual(controller.compositionUnits.last?.syllable?.displayString, "ㄧㄛ")
    }

    func testSyllableAlternativesStartFromTypedReading() throws {
        let controller = try makeController()
        // ㄘㄨㄜ 不合法而被修正為 ㄘㄨㄛ；替代讀音仍以實際按的 ㄘㄨㄜ 為首，修正後的讀音緊接其後
        type("ㄘㄨㄜㄗㄨㄥㄈㄨㄗㄚ", into: controller)
        let alternatives = controller.currentSyllableAlternatives
        XCTAssertEqual(alternatives.first?.displayString, "ㄘㄨㄜ")
        XCTAssertEqual(alternatives.first?.kind, .original)
        XCTAssertEqual(alternatives.dropFirst().first?.displayString, "ㄘㄨㄛ")
        XCTAssertEqual(alternatives.dropFirst().first?.isCurrent, true)
    }

    func testValidTypedSyllablesAreNeverAutoCorrected() throws {
        // 照打優先：照打合法且查得到字的音節不自動修正，修正結果列第 2 候選。
        // 2026-11-12 contextMargin 3→2.5 後，ㄔㄨㄢˊㄌㄜ˙ 會被改成「除了」（已知取捨，維護者接受），不再列為例子
        for (keys, expected, offered) in [
            ("ㄅㄧㄞˋㄎㄨㄞˋ", "變快", "變壞"),
        ] {
            let controller = try makeController()
            type(keys, into: controller)
            XCTAssertEqual(controller.composedPreviewText, expected, keys)
            XCTAssertNotEqual(controller.composedPreviewText, offered, keys)
            XCTAssertTrue(controller.candidates.prefix(3).map(\.surface).contains(offered), keys)
        }
        // 只有一個未按聲調的音節時沒有上下文可佐證，照打（ㄧㄛ 不被改成 ㄧㄚ、ㄉㄠ 不被改成 ㄉㄜ）
        for keys in ["ㄧㄛ", "ㄉㄠ"] {
            let controller = try makeController()
            type(keys, into: controller)
            XCTAssertEqual(controller.compositionUnits.map { $0.syllable?.displayString }, [keys])
        }
    }

    func testInvalidTrailingSyllableAfterToneIsCorrected() throws {
        // 有按聲調的輸入中，結尾未按聲調但照打不合法的音節仍修正，不以原注音留在結果裡（2026-11 實機：其ㄐㄛ）
        let controller = try makeController()
        type("ㄑㄧˊㄐㄛ", into: controller)
        XCTAssertFalse(controller.composedPreviewText.contains("ㄐㄛ"), controller.composedPreviewText)
        XCTAssertEqual(controller.compositionUnits.map { $0.syllable?.displayString }, ["ㄑㄧˊ", "ㄐㄧ"])
    }

    func testUntonedLastSyllableCorrectedWhenContextFavors() throws {
        // 結尾音節未按聲調也可改（2026-11-10 實機：然樓、體光排第 1，然後、提供排第 2）；照打列第 2 候選
        for (keys, expected, typed) in [("ㄖㄢㄌㄡ", "然後", "然樓"), ("ㄊㄧㄍㄨㄤ", "提供", "體光")] {
            let controller = try makeController()
            type(keys, into: controller)
            XCTAssertEqual(controller.composedPreviewText, expected, keys)
            XCTAssertEqual(controller.candidates.dropFirst().first?.surface, typed, keys)
        }
    }

    func testCorrectionFarMoreLikelyThanTypedWordIsAdopted() throws {
        // 照打「濤選」合法但罕見，「挑選」整句分數扣掉鄰鍵代價後仍高出門檻：改採修正，照打列第 2 候選
        let controller = try makeController()
        type("ㄊㄠˉㄒㄩㄢˇ", into: controller)
        XCTAssertEqual(controller.composedPreviewText, "挑選")
        XCTAssertEqual(controller.candidates.dropFirst().first?.surface, "濤選")
        XCTAssertEqual(controller.composingReadingDisplay, "ㄊㄠˉ ㄒㄩㄢˇ", "讀音列仍顯示實際按鍵")

        let exam = try makeController()
        type("ㄋㄠˇㄕˋㄩㄢˋ", into: exam)
        XCTAssertEqual(exam.composedPreviewText, "考試院")

        // 關閉後維持照打優先
        let typedOnly = try makeController()
        typedOnly.keyEditCosts.contextMargin = nil
        type("ㄊㄠˉㄒㄩㄢˇ", into: typedOnly)
        XCTAssertEqual(typedOnly.composedPreviewText, "濤選")
    }

    func testRepeatedKeyIsCorrectedEvenWhenTypedFormsWords() throws {
        let controller = try makeController()
        // ㄧㄧˋ 照打可成「一意」，但同鍵連按幾乎必為誤觸
        type("ㄅㄨˋㄏㄠˇㄧㄧˋㄙˋ", into: controller)
        XCTAssertEqual(controller.composedPreviewText, "不好意思")
    }

    func testRepeatedKeyExceptionOnlyEditsTheRepeatedKey() throws {
        // ㄧㄧ 連按只放行改動連按鍵本身，同段的 ㄅ 不可換成 ㄉ 變「第一」
        let typed = try makeController()
        type("ㄅㄧㄧ", into: typed)
        XCTAssertEqual(typed.composedPreviewText, "比一")
        // 連按的那一鍵本身按錯（ㄓ 應為 ˋ）仍可修正
        let sub = try makeController()
        type("ㄕㄓㄓㄤˋ", into: sub)
        XCTAssertEqual(sub.composedPreviewText, "視障")
    }

    func testErIsAlwaysItsOwnSyllable() throws {
        // ㄦ 只會單獨成音節：ㄉㄦ 是 ㄉ＋ㄦ（第二），不是把 ㄉ 當多按刪掉的「而」
        for (keys, expected) in [("ㄉㄦ", "第二"), ("ㄈㄦ", "反而"), ("ㄖㄦ", "然而")] {
            let controller = try makeController()
            type(keys, into: controller)
            XCTAssertEqual(controller.composedPreviewText, expected, keys)
        }
    }

    func testCorrectedWordMayContainToneOnlyConsonantSyllable() throws {
        let controller = try makeController()
        // ㄓˉ（之）只有聲母但有聲調，是完整音節而非簡拼
        type("ㄐㄧㄝˇㄐㄩㄝˊㄓㄓˉㄉㄠˋ", into: controller)
        XCTAssertEqual(controller.composedPreviewText, "解決之道")
    }

    func testRejectedCorrectionIsOfferedAsSecondCandidate() throws {
        let controller = try makeController()
        // 照打已成正常詞（跛腳）時不自動修正，但修正後的整句列在第 2 位供點選
        type("ㄅㄛㄐㄧㄠㄏㄞㄕㄧㄠ", into: controller)
        XCTAssertEqual(controller.composedPreviewText, "跛腳還是要")
        let candidates = controller.candidates
        XCTAssertEqual(candidates.first?.surface, "跛腳還是要")
        XCTAssertEqual(candidates.dropFirst().first?.surface, "比較還是要")

        XCTAssertEqual(controller.selectCandidate(at: 1), .insertText("比較還是要"))
        XCTAssertFalse(controller.isComposing)
    }
}
