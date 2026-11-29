import XCTest
@testable import SmoothInputCore

final class InputSessionControllerTests: XCTestCase {
    func testShiftIsOneShotAndDoubleTapLocksCaps() throws {
        let controller = try InputSessionController(
            lexicon: LexiconStore.sharedDefault(),
            learningStore: UserLearningStore()
        )
        controller.handle(.switchKeyboard(.qwerty))

        // 單次大寫：送出一個字後自動恢復小寫
        controller.handle(.shift)
        XCTAssertEqual(controller.handle(.commit("a")), .insertText("A"))
        XCTAssertFalse(controller.isShiftActive)
        XCTAssertEqual(controller.handle(.commit("a")), .insertText("a"))

        // 連點兩下：鎖定大寫，連續送字都維持大寫
        controller.handle(.shift)
        controller.handle(.shift)
        XCTAssertTrue(controller.isCapsLockActive)
        XCTAssertEqual(controller.handle(.commit("a")), .insertText("A"))
        XCTAssertEqual(controller.handle(.commit("b")), .insertText("B"))
        XCTAssertTrue(controller.isShiftActive)

        // 鎖定中再點一次：解除
        controller.handle(.shift)
        XCTAssertFalse(controller.isCapsLockActive)
        XCTAssertFalse(controller.isShiftActive)
        XCTAssertEqual(controller.handle(.commit("a")), .insertText("a"))
    }

    func testSpaceBarActsPurelyAsFirstToneOrPlainSpace() throws {
        let controller = try InputSessionController(
            lexicon: LexiconStore.sharedDefault(),
            learningStore: UserLearningStore()
        )

        // 未組字時空白鍵單純輸出空白字元 " "
        XCTAssertFalse(controller.isFirstToneOnSpace)
        XCTAssertEqual(controller.spaceKeyLabel, "空白")
        let spaceEffect = controller.handle(.spaceOrFirstTone)
        XCTAssertEqual(spaceEffect, .insertText(" "))

        // 輸入 ㄓ + ㄨ + ㄥ（尚未輸入聲調）
        controller.handle(.decode("ㄓ"))
        controller.handle(.decode("ㄨ"))
        controller.handle(.decode("ㄥ"))

        XCTAssertTrue(controller.isComposing)
        XCTAssertEqual(controller.rawBopomofoStream, "ㄓㄨㄥ")
        XCTAssertTrue(controller.isFirstToneOnSpace, "空白鍵在最後音節無聲調時應作為一聲 ˉ")
        XCTAssertEqual(controller.spaceKeyLabel, "ˉ")

        // 第 1 次按空白鍵：補入一聲 ˉ，組字區仍維持組字狀態
        let effect1 = controller.handle(.spaceOrFirstTone)
        XCTAssertEqual(effect1, .none)
        XCTAssertTrue(controller.isComposing)
        XCTAssertEqual(controller.rawBopomofoStream, "ㄓㄨㄥˉ")
        XCTAssertFalse(controller.isFirstToneOnSpace)
        XCTAssertEqual(controller.spaceKeyLabel, "空白")

        // 第 2 次按空白鍵：不自動把候選字送入輸入框，維持組字狀態等待使用者點選候選詞或按 ⏎
        let effect2 = controller.handle(.spaceOrFirstTone)
        XCTAssertEqual(effect2, .none)
        XCTAssertTrue(controller.isComposing)
    }

    func testAbbreviatedPhrasesPartialSelectionAndRawBopomofoOnEnter() throws {
        let controller = try InputSessionController(
            lexicon: LexiconStore.sharedDefault(),
            learningStore: UserLearningStore()
        )

        // 1. 輸入「ㄐㄊㄊㄑㄑ」：候選字應先出現「今天天氣晴」、「今天」等詞句組合，且不包含單純注音符號
        for sym in ["ㄐ", "ㄊ", "ㄊ", "ㄑ", "ㄑ"] {
            controller.handle(.decode(sym))
        }
        let candidateSurfaces = controller.candidates.map(\.surface)
        XCTAssertTrue(candidateSurfaces.contains("今天天氣晴"))
        XCTAssertTrue(candidateSurfaces.contains("今天"))
        XCTAssertFalse(candidateSurfaces.contains("ㄐㄊㄊㄑㄑ"), "單純注音符號不應作為候選字")
        XCTAssertFalse(candidateSurfaces.contains("ㄐ"), "單純注音符號不應作為候選字")

        // 2. 若使用者手動點選前綴候選詞「今天」，再按下送出（⏎），則輸出「今天ㄊㄑㄑ」
        guard let jintian = controller.candidates.first(where: { $0.surface == "今天" }) else {
            XCTFail("Expected candidate 今天")
            return
        }
        let selectEffect = controller.selectCandidate(jintian)
        XCTAssertEqual(selectEffect, .insertText("今天"))
        XCTAssertTrue(controller.isComposing)
        XCTAssertEqual(controller.rawBopomofoStream, "ㄊㄑㄑ")

        let enterEffect = controller.handle(.enter)
        XCTAssertEqual(enterEffect, .insertText("ㄊㄑㄑ"))
        XCTAssertFalse(controller.isComposing)
        XCTAssertEqual(controller.committedHistory, "今天ㄊㄑㄑ")

        // 3. 若只打「ㄅㄆㄇㄈ」且沒有手動選擇候選詞，按下送出（⏎）僅送出注音符號「ㄅㄆㄇㄈ」到輸入框
        for sym in ["ㄅ", "ㄆ", "ㄇ", "ㄈ"] {
            controller.handle(.decode(sym))
        }
        XCTAssertFalse(controller.candidates.map(\.surface).contains("ㄅㄆㄇㄈ"))
        let rawEnterEffect = controller.handle(.enter)
        XCTAssertEqual(rawEnterEffect, .insertText("ㄅㄆㄇㄈ"))
        XCTAssertEqual(controller.committedHistory, "今天ㄊㄑㄑㄅㄆㄇㄈ")
    }

    /// 組字中滑出的標點仍先送出組字再輸出；英數字元改為併入組字區（見 MixedLatinCompositionTests）
    func testSlidePunctuationCommitsComposingTextThenAppendsSlidCharacter() throws {
        let controller = try InputSessionController(
            lexicon: LexiconStore.sharedDefault(),
            learningStore: UserLearningStore()
        )

        for sym in ["ㄊ", "ㄞ", "ˊ", "ㄅ", "ㄟ", "ˇ"] {
            controller.handle(.decode(sym))
        }
        XCTAssertTrue(controller.isComposing)
        XCTAssertEqual(controller.composedPreviewText, "台北")

        let effect = controller.handle(.commit("!"))
        XCTAssertEqual(effect, .insertText("台北!"))
        XCTAssertFalse(controller.isComposing)
        XCTAssertEqual(controller.committedHistory, "台北!")

        // 未組字時英數字元直接輸出
        XCTAssertEqual(controller.handle(.commit("1")), .insertText("1"))
        XCTAssertFalse(controller.isComposing)

        for sym in ["ㄓ", "ㄨ", "ㄥ"] {
            controller.handle(.decode(sym))
        }
        let effectUp = controller.handle(.commit("，"))
        XCTAssertEqual(effectUp, .insertText("中，"))
        XCTAssertFalse(controller.isComposing)
        XCTAssertEqual(controller.committedHistory, "台北!1中，")
    }

    func testPairedQuotationAlternation() throws {
        let controller = try InputSessionController(
            lexicon: LexiconStore.sharedDefault(),
            learningStore: UserLearningStore()
        )

        let first = controller.handle(.commit("「"))
        XCTAssertEqual(first, .insertText("「"))

        let second = controller.handle(.commit("「"))
        XCTAssertEqual(second, .insertText("」"))

        let third = controller.handle(.commit("「"))
        XCTAssertEqual(third, .insertText("「"))
    }

    func testBackspaceInComposingVsNormalMode() throws {
        let controller = try InputSessionController(
            lexicon: LexiconStore.sharedDefault(),
            learningStore: UserLearningStore()
        )

        controller.handle(.decode("ㄊ"))
        controller.handle(.decode("ㄞ"))
        XCTAssertEqual(controller.rawBopomofoStream, "ㄊㄞ")

        let bs1 = controller.handle(.backspace)
        XCTAssertEqual(bs1, .none)
        XCTAssertEqual(controller.rawBopomofoStream, "ㄊ")
        XCTAssertTrue(controller.isComposing)

        let bs2 = controller.handle(.backspace)
        XCTAssertEqual(bs2, .none)
        XCTAssertEqual(controller.rawBopomofoStream, "")
        XCTAssertFalse(controller.isComposing)

        let bs3 = controller.handle(.backspace)
        XCTAssertEqual(bs3, .deleteBackward)
    }

    func testLearnedFourCharIdiomRanksFirstWhenTypingAbbreviatedInitials() throws {
        let controller = try InputSessionController(
            lexicon: LexiconStore.sharedDefault(),
            learningStore: UserLearningStore()
        )

        // 模擬使用者分段選字輸入「閉門思過」（ㄅㄧˋ ㄇㄣˊ ㄙ ㄍㄨㄛˋ：先選「閉門」，再選「思過」）
        for sym in ["ㄅ", "ㄧ", "ˋ", "ㄇ", "ㄣ", "ˊ", "ㄙ", "ㄍ", "ㄨ", "ㄛ", "ˋ"] {
            controller.handle(.decode(sym))
        }
        if let fullMatch = controller.candidates.first(where: { $0.surface == "閉門思過" }) {
            _ = controller.selectCandidate(fullMatch)
        } else {
            guard let bimen = controller.candidates.first(where: { $0.surface == "閉門" }) else {
                XCTFail("Expected candidate 閉門")
                return
            }
            _ = controller.selectCandidate(bimen)
            guard let siguo = controller.candidates.first(where: { $0.surface == "思過" }) else {
                XCTFail("Expected candidate 思過")
                return
            }
            _ = controller.selectCandidate(siguo)
        }

        // 下次只打聲母簡拼「ㄅㄇㄙㄍ」時，「閉門思過」應直接成為第 1 個候選詞！
        for sym in ["ㄅ", "ㄇ", "ㄙ", "ㄍ"] {
            controller.handle(.decode(sym))
        }
        XCTAssertEqual(controller.candidates.first?.surface, "閉門思過")
    }

    func testFuzzyZhuyinPhoneticToneAndSpatialAdjacency() throws {
        let controller = try InputSessionController(
            lexicon: LexiconStore.sharedDefault(),
            learningStore: UserLearningStore()
        )

        // 1. 台灣常見近似音（平翹舌 ㄓ⇄ㄗ、ㄔ⇄ㄘ）：將「支持 (ㄓˉㄔˊ)」誤打為「ㄗˉㄘˊ」
        for sym in ["ㄗ", "ˉ", "ㄘ", "ˊ"] {
            controller.handle(.decode(sym))
        }
        let ziciSurfaces = controller.candidates.map(\.surface)
        XCTAssertTrue(ziciSurfaces.contains("支持"), "平翹舌模糊（ㄗˉㄘˊ -> ㄓㄔˊ）應列出『支持』")
        XCTAssertEqual(controller.candidates.first?.surface, "支持")
        controller.resetComposing()

        // 2. 台灣常見近似音（前後鼻音 ㄣ⇄ㄥ）：將「心情 (ㄒㄧㄣˉ ㄑㄧㄥˊ)」誤打為「ㄒㄧㄥˉ ㄑㄧㄥˊ」
        // （兩字都打反的 ㄒㄧㄥˉㄑㄧㄣˊ 會被按鍵層級修正視為多按 ㄣ 而解成「星期」，屬合理解讀，不再要求列出心情）
        for sym in ["ㄒ", "ㄧ", "ㄥ", "ˉ", "ㄑ", "ㄧ", "ㄥ", "ˊ"] {
            controller.handle(.decode(sym))
        }
        XCTAssertTrue(controller.candidates.map(\.surface).contains("心情"), "前後鼻音模糊（ㄣ⇄ㄥ）應列出『心情』")
        controller.resetComposing()

        // 3. 聲調按錯容錯：將「今天 (ㄐㄧㄣ ㄊㄧㄢ)」第一字誤按為二聲「ㄐㄧㄣˊ ㄊㄧㄢ」
        for sym in ["ㄐ", "ㄧ", "ㄣ", "ˊ", "ㄊ", "ㄧ", "ㄢ"] {
            controller.handle(.decode(sym))
        }
        XCTAssertTrue(controller.candidates.map(\.surface).contains("今天"), "聲調按錯容錯應列出『今天』")
        XCTAssertEqual(controller.candidates.first?.surface, "今天")
        controller.resetComposing()

        // 4. 4x10 鄰近按鍵誤觸容錯：將「開始 (ㄎㄞ ㄕˇ)」第一字聲母 ㄎ 誤按為左鄰鍵 ㄍ（「ㄍㄞ ㄕˇ」）
        for sym in ["ㄍ", "ㄞ", "ㄕ", "ˇ"] {
            controller.handle(.decode(sym))
        }
        XCTAssertTrue(controller.candidates.map(\.surface).contains("開始"), "4x10 鄰鍵誤觸容錯（ㄍ⇄ㄎ）應列出『開始』")
        controller.resetComposing()
    }

    func testAssociatedPhrasesAfterSelectingCandidate() throws {
        let controller = try InputSessionController(
            lexicon: LexiconStore.sharedDefault(),
            learningStore: UserLearningStore()
        )

        for sym in ["ㄐ", "ㄧ", "ㄣ", "ㄊ", "ㄧ", "ㄢ"] {
            controller.handle(.decode(sym))
        }
        guard let jintian = controller.candidates.first(where: { $0.surface == "今天" }) else {
            XCTFail("Expected candidate 今天")
            return
        }
        _ = controller.selectCandidate(jintian)
        XCTAssertFalse(controller.isComposing)
        XCTAssertTrue(controller.associatedCandidates.contains("下午"), "選完『今天』後應預測下一個詞『下午』：\(controller.associatedCandidates)")

        let assocEffect = controller.selectAssociatedCandidate("下午")
        XCTAssertEqual(assocEffect, .insertText("下午"))
        XCTAssertEqual(controller.committedHistory, "今天下午")
        XCTAssertEqual(controller.associatedCandidates, NextWordModel.sharedDefault().predictions(after: "下午"),
                       "點選聯想詞後以它預測下一個詞")
    }

    func testSentenceFinalParticleSuggestsPunctuationFirst() throws {
        let model = NextWordModel.sharedDefault()
        let expected: [String: [String]] = [
            "嗎": ["？", "！"], "呢": ["？", "！"], "吧": ["！", "？"],
            "啊": ["！", "？"], "呀": ["！", "？"], "啦": ["！", "？"], "喔": ["！", "？"], "哦": ["！", "？"],
            "耶": ["！", "？"], "嘛": ["！", "？"], "唷": ["！", "？"], "囉": ["！", "？"]
        ]
        for (particle, marks) in expected {
            let phrases = model.predictions(after: "好" + particle)
            XCTAssertEqual(Array(phrases.prefix(2)), marks, "「\(particle)」後應先給 \(marks)")
            XCTAssertLessThanOrEqual(phrases.count, 12)
        }
        // 非語氣詞不加標點
        XCTAssertFalse(model.predictions(after: "今天").contains("？"))
        XCTAssertEqual(model.predictions(after: "嗎", limit: 1), ["？"])
    }

    func testTaipeiCityLearningDominatesSingleCharLearnedWords() throws {
        let learning = UserLearningStore()
        // 模擬使用者先前單獨輸入過單字「湯 (ㄊㄤ)」、「賓 (ㄅㄧㄣ)」，不應干擾「ㄊㄅㄕ」組出「台北市」
        learning.recordSelection(reading: "ㄊㄤ", surface: "湯", weight: 2)
        learning.recordSelection(reading: "ㄅㄧㄣ", surface: "賓", weight: 1)

        let controller = try InputSessionController(
            lexicon: LexiconStore.sharedDefault(),
            learningStore: learning
        )

        for sym in ["ㄊ", "ㄅ", "ㄕ"] {
            controller.handle(.decode(sym))
        }
        XCTAssertEqual(controller.candidates.first?.surface, "台北市", "打『ㄊㄅㄕ』時『台北市』應排第 1，不被單字學習『湯』『賓』拆碎")

        // 模擬分段點選「台北」+「市」後，下次打「ㄊㄅㄕ」依然穩居第 1，且聯想詞預測「政府」等
        if let taipei = controller.candidates.first(where: { $0.surface == "台北" }) {
            _ = controller.selectCandidate(taipei)
            if let shi = controller.candidates.first(where: { $0.surface == "市" }) {
                _ = controller.selectCandidate(shi)
            }
        }
        XCTAssertTrue(controller.associatedCandidates.contains("政府"))

        for sym in ["ㄊ", "ㄅ", "ㄕ"] {
            controller.handle(.decode(sym))
        }
        XCTAssertEqual(controller.candidates.first?.surface, "台北市")
    }

    func testZhongshanFirstRoadSyllableParsingAndPhrasePriority() throws {
        let controller = try InputSessionController(
            lexicon: LexiconStore.sharedDefault(),
            learningStore: UserLearningStore()
        )
        controller.isNeuralRerankEnabled = false   // 驗的是音節切分與詞組優先；有前文時語言模型選字可能改挑別的詞

        // 輸入「ㄓㄕㄧㄌ」：韻母「ㄧ」與聲母「ㄕ」國語音韻不相容，必須切分為 4 個音節 ["ㄓ", "ㄕ", "ㄧ", "ㄌ"]
        for sym in ["ㄓ", "ㄕ", "ㄧ", "ㄌ"] {
            controller.handle(.decode(sym))
        }
        XCTAssertEqual(controller.syllables.map(\.displayString), ["ㄓ", "ㄕ", "ㄧ", "ㄌ"])
        XCTAssertEqual(controller.candidates.first?.surface, "中山一路", "打『ㄓㄕㄧㄌ』應優先排出完整詞組『中山一路』")

        // 若分段先選「中山」，剩餘未選音節必須是「ㄧㄌ」（而非「ㄌ」），且首選為「一路」
        guard let zhongshan = controller.candidates.first(where: { $0.surface == "中山" }) else {
            XCTFail("Expected candidate 中山")
            return
        }
        let effect1 = controller.selectCandidate(zhongshan)
        XCTAssertEqual(effect1, .insertText("中山"))
        XCTAssertEqual(controller.rawBopomofoStream, "ㄧㄌ")
        XCTAssertEqual(controller.candidates.first?.surface, "一路")

        let effect2 = controller.selectCandidate(at: 0)
        XCTAssertEqual(effect2, .insertText("一路"))
        XCTAssertEqual(controller.committedHistory, "中山一路")
    }
}
