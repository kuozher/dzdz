import XCTest
@testable import SmoothInputCore

/// 組字中英數混輸（英數段為硬邊界）與目前音節替代讀音
final class MixedLatinAndAlternativesTests: XCTestCase {
    private func makeController(
        learningStore: UserLearningStore = UserLearningStore(),
        limits: CompositionLimits = .default
    ) throws -> InputSessionController {
        try InputSessionController(
            lexicon: LexiconStore.sharedDefault(),
            learningStore: learningStore,
            compositionLimits: limits
        )
    }

    /// `ˉ` 代表空白鍵；ASCII 英數字元模擬上下滑輸出（`.commit`）；其餘為注音鍵
    // MARK: - 英數混輸

    func testLatinRunStaysInsideCompositionAndZhuyinRunsDecodeIndependently() throws {
        let controller = try makeController()
        type("ㄓㄨㄥㄨgoogleㄕㄨㄖㄨㄈㄚ", into: controller, literal: .ascii)

        XCTAssertTrue(controller.isComposing)
        XCTAssertEqual(controller.rawBopomofoStream, "ㄓㄨㄥㄨgoogleㄕㄨㄖㄨㄈㄚ")
        XCTAssertEqual(controller.composedPreviewText, "中午google輸入法")
        XCTAssertEqual(controller.compositionUnits.count, 6, "英數段整段算 1 個單位")
        XCTAssertEqual(controller.compositionUnits[2], .literal("google"))
        XCTAssertEqual(controller.syllables.count, 5, "syllables 只含注音音節")
        XCTAssertEqual(controller.composingReadingDisplay, "ㄓㄨㄥ ㄨ google ㄕㄨ ㄖㄨ ㄈㄚ")

        // 硬邊界：游標 0 的候選除整句外，沒有任何詞跨越英數段
        for candidate in controller.candidates where !candidate.isFullSentencePrediction {
            XCTAssertLessThanOrEqual(candidate.startIndex + candidate.spanLength, 2, "\(candidate.surface) 跨越英數段")
        }
        XCTAssertEqual(controller.candidates.first?.surface, "中午google輸入法")

        // 游標位於英數段時唯一候選即原文字
        let atLiteral = controller.engine.candidatesAtCursor(at: 2)
        XCTAssertEqual(atLiteral.map(\.surface), ["google"])
    }

    func testCaseIsPreservedAndDigitsAreLiterals() throws {
        let controller = try makeController()
        type("ㄊㄞˊㄅㄟˇ101ㄉㄚˋㄌㄡˊ", into: controller, literal: .ascii)
        XCTAssertEqual(controller.composedPreviewText, "台北101大樓")

        controller.resetComposing()
        type("ㄨㄛˇㄉㄜ˙iPhone", into: controller, literal: .ascii)
        XCTAssertEqual(controller.composedPreviewText, "我的iPhone")
    }

    func testSelectionSkipsLiteralRunAndTrailingLiteralCompletesComposition() throws {
        let store = UserLearningStore()
        let controller = try makeController(learningStore: store)
        type("ㄓㄨㄥㄨgoogleㄕㄨㄖㄨㄈㄚ", into: controller, literal: .ascii)

        guard let noon = controller.candidates.first(where: { $0.surface == "中午" && $0.spanLength == 2 }) else {
            return XCTFail("缺少候選詞 中午")
        }
        XCTAssertEqual(controller.selectCandidate(noon), .insertText("中午google"))
        XCTAssertTrue(controller.isComposing)
        XCTAssertEqual(controller.rawBopomofoStream, "ㄕㄨㄖㄨㄈㄚ")

        guard let ime = controller.candidates.first(where: { $0.surface == "輸入法" }) else {
            return XCTFail("缺少候選詞 輸入法")
        }
        XCTAssertEqual(controller.selectCandidate(ime), .insertText("輸入法"))
        XCTAssertFalse(controller.isComposing)
        XCTAssertEqual(controller.committedHistory, "中午google輸入法")

        // 最後一段注音之後是英數段：選完該段即完成組字
        type("ㄊㄞˊㄅㄟˇ101", into: controller, literal: .ascii)
        guard let taipei = controller.candidates.first(where: { $0.surface == "台北" && $0.spanLength == 2 }) else {
            return XCTFail("缺少候選詞 台北")
        }
        XCTAssertEqual(controller.selectCandidate(taipei), .insertText("台北101"))
        XCTAssertFalse(controller.isComposing)
        XCTAssertTrue(controller.associatedCandidates.isEmpty)

        XCTAssertFalse(
            store.allEntries().contains { ($0.surface + $0.reading).contains { $0.isASCII && ($0.isLetter || $0.isNumber) } },
            "英數段不得寫入學習庫"
        )
    }

    func testFullSentenceCandidateAcrossLiteralIsNotLearned() throws {
        let store = UserLearningStore()
        let controller = try makeController(learningStore: store)
        type("ㄓㄨㄥㄨokㄅㄚ", into: controller, literal: .ascii)
        guard let full = controller.candidates.first(where: \.isFullSentencePrediction) else {
            return XCTFail("缺少整句候選")
        }
        XCTAssertTrue(full.surface.contains("ok"))
        XCTAssertEqual(controller.selectCandidate(full), .insertText(full.surface))
        XCTAssertFalse(controller.isComposing)
        XCTAssertEqual(store.learnedPhraseCount, 0)
    }

    func testEnterFlushesRawStreamWithLiteralsAndBackspaceRemovesLastCharacter() throws {
        let controller = try makeController()
        type("ㄓㄨㄥokㄅ", into: controller, literal: .ascii)

        controller.handle(.backspace)
        XCTAssertEqual(controller.rawBopomofoStream, "ㄓㄨㄥok")
        controller.handle(.backspace)
        XCTAssertEqual(controller.rawBopomofoStream, "ㄓㄨㄥo")
        XCTAssertEqual(controller.compositionUnits.last, .literal("o"))
        controller.handle(.backspace)
        XCTAssertEqual(controller.rawBopomofoStream, "ㄓㄨㄥ")
        XCTAssertTrue(controller.isFirstToneOnSpace)

        type("okㄅ", into: controller, literal: .ascii)
        XCTAssertEqual(controller.handle(.enter), .insertText("ㄓㄨㄥokㄅ"))
        XCTAssertFalse(controller.isComposing)
    }

    func testSpaceAfterLiteralExtendsRunAndKeepsComposing() throws {
        let controller = try makeController()
        type("ㄧㄠˋㄎㄢˋgoogleˉmapˉㄉㄧˋㄊㄨˊ", into: controller, literal: .ascii)
        XCTAssertTrue(controller.isComposing)
        XCTAssertEqual(controller.rawBopomofoStream, "ㄧㄠˋㄎㄢˋgoogle map ㄉㄧˋㄊㄨˊ")
        XCTAssertEqual(controller.compositionUnits[2], .literal("google map "), "空白併入同一英數段，不另成單位")
        XCTAssertTrue(controller.composedPreviewText.hasSuffix("google map 地圖"))

        // ㄉㄧˋㄊㄨˊ 共 6 鍵，加上結尾空白共 7 次退格
        for _ in 0..<7 {
            controller.handle(.backspace)
        }
        XCTAssertEqual(controller.rawBopomofoStream, "ㄧㄠˋㄎㄢˋgoogle map", "退格逐一刪除注音與空白")
    }

    func testToneAfterLiteralIsIgnoredAndPunctuationStillCommits() throws {
        let controller = try makeController()
        type("ㄓㄨㄥwifi", into: controller, literal: .ascii)
        XCTAssertFalse(controller.isFirstToneOnSpace)
        XCTAssertEqual(controller.spaceKeyLabel, "空白")
        XCTAssertEqual(controller.handle(.decode("ˊ")), .none)
        XCTAssertEqual(controller.rawBopomofoStream, "ㄓㄨㄥwifi")

        // 多字元的長按項目（如 XD）與標點一樣先送出組字
        let effect = controller.handle(.commit("。"))
        XCTAssertEqual(effect, .insertText(controller.committedHistory))
        XCTAssertTrue(controller.committedHistory.hasSuffix("wifi。"))
        XCTAssertFalse(controller.isComposing)

        type("ㄓㄨㄥ", into: controller, literal: .ascii)
        XCTAssertEqual(controller.handle(.commit("XD")), .insertText("中XD"))
    }

    func testLiteralRunCountsAsOneUnitForHardLimit() throws {
        let limits = CompositionLimits(softSyllableLimit: 100, stableKeyPressCount: 3, hardSyllableLimit: 3)
        let controller = try makeController(limits: limits)
        type("ㄅㄚˋㄅㄚˋline", into: controller, literal: .ascii)
        XCTAssertEqual(controller.compositionUnits.count, 3)

        // 下一個注音會形成第 4 個單位：先送出整句
        let effect = controller.handle(.decode("ㄇ"))
        guard case .insertText(let text) = effect else {
            return XCTFail("應先送出整句，實際為 \(effect)")
        }
        XCTAssertTrue(text.hasSuffix("line"))
        XCTAssertEqual(controller.rawBopomofoStream, "ㄇ")
    }

    // MARK: - 鍵盤幾何相鄰

    func testGeometricAdjacencyIncludesVerticalNeighbors() {
        XCTAssertEqual(ZhuyinKeyAdjacency.neighbors["ㄅ"], ["ㄉ", "ㄆ"])
        XCTAssertEqual(ZhuyinKeyAdjacency.sameCategoryNeighbors(of: "ㄓ"), ["ㄔ"])
        XCTAssertEqual(Set(ZhuyinKeyAdjacency.sameCategoryNeighbors(of: "ㄔ")), ["ㄐ", "ㄗ", "ㄓ", "ㄕ"])
        XCTAssertEqual(Set(ZhuyinKeyAdjacency.neighbors["ㄥ"] ?? []), ["ㄡ", "ㄤ"])
    }

    // MARK: - 目前音節替代讀音

    func testSyllableAlternativesOrderAndApply() throws {
        let controller = try makeController()
        type("ㄓㄨㄥ", into: controller, literal: .ascii)

        let alternatives = controller.currentSyllableAlternatives
        XCTAssertEqual(controller.currentSyllableUnitIndex, 0)
        XCTAssertLessThanOrEqual(alternatives.count, InputSessionController.maxSyllableAlternatives)
        XCTAssertEqual(alternatives.first?.displayString, "ㄓㄨㄥ")
        XCTAssertEqual(alternatives.first?.kind, .original)
        XCTAssertEqual(alternatives.first?.isCurrent, true)
        XCTAssertEqual(alternatives.filter(\.isCurrent).count, 1)
        XCTAssertEqual(Set(alternatives.map(\.displayString)).count, alternatives.count, "應已去重")

        // 順序：原輸入 ▸ 近似音 ▸ 鄰鍵
        let kinds = alternatives.map(\.kind)
        XCTAssertEqual(kinds, kinds.sorted { order($0) < order($1) })
        let phonetic = try XCTUnwrap(alternatives.first { $0.displayString == "ㄗㄨㄥ" })
        XCTAssertEqual(phonetic.kind, .phonetic)
        XCTAssertTrue(alternatives.contains { $0.displayString == "ㄔㄨㄥ" && $0.kind == .spatial }, "ㄓ 正下方為 ㄔ")
        XCTAssertFalse(alternatives.contains { $0.displayString.contains(where: \.isASCII) })

        XCTAssertEqual(controller.applySyllableAlternative(phonetic), .none)
        XCTAssertEqual(controller.rawBopomofoStream, "ㄗㄨㄥ")
        XCTAssertTrue(controller.candidates.contains { $0.surface == "宗" })

        // 套用後清單仍以原輸入為基準，isCurrent 移到替代讀音
        let after = controller.currentSyllableAlternatives
        XCTAssertEqual(after.first?.displayString, "ㄓㄨㄥ")
        XCTAssertEqual(after.first { $0.isCurrent }?.displayString, "ㄗㄨㄥ")

        // 換回原輸入
        controller.applySyllableAlternative(after[0])
        XCTAssertEqual(controller.rawBopomofoStream, "ㄓㄨㄥ")

        // 一般按鍵後重設基準
        type("ˉ", into: controller, literal: .ascii)
        XCTAssertEqual(controller.currentSyllableAlternatives.first?.displayString, "ㄓㄨㄥˉ")
    }

    func testAbbreviatedInitialAlternativesAreConsonantsAndSkipLiterals() throws {
        let controller = try makeController()
        type("ㄓ", into: controller, literal: .ascii)
        let alternatives = controller.currentSyllableAlternatives
        XCTAssertEqual(alternatives.map(\.displayString).first, "ㄓ")
        XCTAssertTrue(alternatives.allSatisfy {
            $0.syllable.medial == nil && $0.syllable.vowel == nil && $0.syllable.consonant != nil
        })
        XCTAssertTrue(alternatives.contains { $0.displayString == "ㄗ" && $0.kind == .phonetic })
        XCTAssertTrue(alternatives.contains { $0.displayString == "ㄔ" && $0.kind == .spatial })

        // 選完前段後，目前音節為英數段之後的第一個注音音節
        controller.resetComposing()
        type("ㄓㄨㄥㄨgoogleㄕㄨ", into: controller, literal: .ascii)
        guard let noon = controller.candidates.first(where: { $0.surface == "中午" && $0.spanLength == 2 }) else {
            return XCTFail("缺少候選詞 中午")
        }
        controller.selectCandidate(noon)
        XCTAssertEqual(controller.currentSyllableUnitIndex, 0)
        XCTAssertEqual(controller.currentSyllableAlternatives.first?.displayString, "ㄕㄨ")
        XCTAssertTrue(controller.currentSyllableAlternatives.contains { $0.displayString == "ㄙㄨ" })
    }

    func testAlternativeThatWouldMergeWithNeighborIsSkipped() throws {
        let controller = try makeController()
        // ㄖ-ㄧ：ㄖ 的近似音 ㄌ 會與後面的 ㄧ 合併為 ㄌㄧ（改變切分），必須略過
        type("ㄖㄧ", into: controller, literal: .ascii)
        XCTAssertEqual(controller.compositionUnits.count, 2)
        let alternatives = controller.currentSyllableAlternatives
        XCTAssertEqual(alternatives.first?.displayString, "ㄖ")
        XCTAssertFalse(alternatives.contains { $0.displayString == "ㄌ" })
        for alternative in alternatives {
            controller.applySyllableAlternative(alternative)
            XCTAssertEqual(controller.compositionUnits.count, 2, alternative.displayString)
        }
    }

    private func order(_ kind: SyllableAlternative.Kind) -> Int {
        switch kind {
        case .original: return 0
        case .phonetic: return 1
        case .spatial: return 2
        }
    }
}
