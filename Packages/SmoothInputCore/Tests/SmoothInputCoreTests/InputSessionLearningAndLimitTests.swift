import XCTest
@testable import SmoothInputCore

/// 「只學習明確點選」與「組字長度上限」行為測試
final class InputSessionLearningAndLimitTests: XCTestCase {
    // MARK: - 只學習明確點選

    func testCommitPathsWithoutExplicitSelectionDoNotLearn() throws {
        let learning = UserLearningStore()
        let controller = try InputSessionController(lexicon: LexiconStore.sharedDefault(), learningStore: learning)

        // 標點／上下滑送出
        _ = type("ㄊㄞˊㄅㄟˇ", into: controller)
        XCTAssertEqual(controller.handle(.commit("，")), .insertText("台北，"))

        // flushComposing（例如鍵盤消失時）
        _ = type("ㄓㄨㄥㄨㄣˊ", into: controller)
        XCTAssertEqual(controller.flushComposing(), .insertText("中文"))

        // ⏎ 送出原始注音
        _ = type("ㄐㄧㄣㄊㄧㄢ", into: controller)
        _ = controller.handle(.enter)

        // 切換至英文鍵盤
        _ = type("ㄏㄠˇ", into: controller)
        _ = controller.handle(.switchKeyboard(.qwerty))

        XCTAssertEqual(learning.learnedPhraseCount, 0, "未經點選的預設組字不應寫入學習庫")
    }

    /// 單音節時候選列第 1 個、游標處顯示與按標點送出一致（學過同音的兩個字、或前文讓組字改選別的字時，原本會不同）
    func testSingleSyllableCommitMatchesTopCandidate() throws {
        let learning = UserLearningStore()
        let controller = try InputSessionController(lexicon: LexiconStore.sharedDefault(), learningStore: learning,
                                                    bigram: BigramModel.sharedDefault())
        for (keys, surface) in [("ㄏㄠˋ", "號"), ("ㄏㄠˇ", "好"), ("ㄕˋ", "是"), ("ㄕㄤˋ", "上"), ("ㄕㄤˋ", "上")] {
            _ = type(keys, into: controller)
            let pick = try XCTUnwrap(controller.candidates.first { $0.surface == surface }, surface)
            _ = controller.selectCandidate(pick)
            controller.resetComposing()
        }
        var checked = 0
        for (context, keys) in [("", "ㄏㄠ"), ("", "ㄕ"), ("記得帶", "ㄙㄢ"), ("", "ㄧ"), ("", "ㄩㄝ")] {
            controller.replaceCommittedHistory(with: context.isEmpty ? nil : context)
            _ = type(keys, into: controller)
            let top = try XCTUnwrap(controller.candidates.first?.surface, keys)
            XCTAssertEqual(controller.composedPreviewText, top, keys)
            XCTAssertEqual(controller.handle(.commit("，")), .insertText(top + "，"), keys)
            checked += 1
        }
        XCTAssertEqual(checked, 5)
    }

    func testExplicitSelectionIsLearned() throws {
        let learning = UserLearningStore()
        let controller = try InputSessionController(lexicon: LexiconStore.sharedDefault(), learningStore: learning)

        _ = type("ㄐㄧㄣㄊㄧㄢ", into: controller)
        guard let jintian = controller.candidates.first(where: { $0.surface == "今天" }) else {
            return XCTFail("Expected candidate 今天")
        }
        _ = controller.selectCandidate(jintian)
        XCTAssertEqual(learning.allEntries().map(\.surface), ["今天"])
    }

    // MARK: - 學習比對：聲母簡拼只用在只打聲母的音節

    /// 實機紀錄：學過「選擇」後完整打出 ㄒㄧㄢㄗㄞ，第 1 候選變成「選擇」（只因聲母同為 ㄒ-ㄗ）
    func testLearnedWordDoesNotOverrideFullySpelledDifferentReading() throws {
        let learning = UserLearningStore()
        learning.recordSelection(reading: "ㄒㄩㄢˇ-ㄗㄜˊ", surface: "選擇")
        learning.recordSelection(reading: "ㄕˋ-ㄈㄡˇ", surface: "是否")
        let controller = try InputSessionController(lexicon: LexiconStore.sharedDefault(), learningStore: learning)

        _ = type("ㄒㄧㄢㄗㄞ", into: controller)
        XCTAssertEqual(controller.candidates.first?.surface, "現在")
        XCTAssertFalse(controller.candidates.contains { $0.surface == "選擇" }, "讀音不符的學習詞不應出現")
        controller.resetComposing()

        _ = type("ㄕㄨㄈㄨ", into: controller)
        XCTAssertNotEqual(controller.candidates.first?.surface, "是否")
    }

    /// 只打聲母的音節仍可比對學習詞（簡拼照常可用）
    func testLearnedWordStillMatchesInitialAbbreviation() throws {
        let learning = UserLearningStore()
        learning.recordSelection(reading: "ㄒㄩㄢˇ-ㄗㄜˊ", surface: "選擇")
        let controller = try InputSessionController(lexicon: LexiconStore.sharedDefault(), learningStore: learning)

        _ = type("ㄒㄗ", into: controller)
        XCTAssertEqual(controller.candidates.first?.surface, "選擇")
        controller.resetComposing()

        // 完整音節與聲母混打：第 1 音節完整且相符、第 2 音節只打聲母
        _ = type("ㄒㄩㄢㄗ", into: controller)
        XCTAssertEqual(controller.candidates.first?.surface, "選擇")
    }

    /// 點 1 次非第 1 候選，下次同樣讀音就排第 1
    func testSinglePickPromotesToFirst() throws {
        let learning = UserLearningStore()
        let controller = try InputSessionController(lexicon: LexiconStore.sharedDefault(), learningStore: learning)

        _ = type("ㄕㄡㄏㄨㄛ", into: controller)
        guard let first = controller.candidates.first,
              let other = controller.candidates.first(where: { $0.surface != first.surface && $0.surface.count == 2 }) else {
            return XCTFail("需要至少兩個雙字候選")
        }
        _ = controller.selectCandidate(other)
        _ = type("ㄕㄡㄏㄨㄛ", into: controller)
        XCTAssertEqual(controller.candidates.first?.surface, other.surface)
    }

    // MARK: - 組字長度上限

    func testLongCompositionAutoCommitsStableLeadingSegment() throws {
        let learning = UserLearningStore()
        let controller = try InputSessionController(lexicon: LexiconStore.sharedDefault(), learningStore: learning)
        let limits = controller.compositionLimits
        XCTAssertEqual(limits, CompositionLimits(softSyllableLimit: 12, stableKeyPressCount: 3, hardSyllableLimit: 24))

        // 今天天氣很好／台北車站／中文輸入法：共 15 個音節
        let keys = "ㄐㄧㄣˉㄊㄧㄢˉㄊㄧㄢˉㄑㄧˋㄏㄣˇㄏㄠˇ" + "ㄊㄞˊㄅㄟˇㄔㄜˉㄓㄢˋ" + "ㄓㄨㄥˉㄨㄣˊㄕㄨˉㄖㄨˋㄈㄚˇ"

        var autoCommitted: [String] = []
        var maxSyllables = 0
        for ch in keys {
            let before = controller.engine.composedSegments.first
            let beforeCount = controller.syllables.count
            let effect = ch == "ˉ" ? controller.handle(.spaceOrFirstTone) : controller.handle(.decode(String(ch)))
            maxSyllables = max(maxSyllables, controller.syllables.count)
            if case .insertText(let text) = effect {
                autoCommitted.append(text)
                // 送出的必須是送出前最佳路徑的首段，且音節數已超過軟上限
                XCTAssertGreaterThanOrEqual(beforeCount, limits.softSyllableLimit)
                XCTAssertEqual(text, before?.surface)
                XCTAssertTrue(controller.isComposing, "首段送出後其餘音節應繼續組字")
            }
        }

        XCTAssertFalse(autoCommitted.isEmpty, "超過 12 音節且首段穩定時應自動送出首段")
        XCTAssertLessThanOrEqual(maxSyllables, limits.softSyllableLimit + limits.stableKeyPressCount)
        XCTAssertEqual(controller.committedHistory, autoCommitted.joined())
        XCTAssertTrue("今天天氣很好台北車站".hasPrefix(controller.committedHistory))
        XCTAssertEqual(learning.learnedPhraseCount, 0, "自動送出不應寫入學習庫")

        // 剩餘組字仍可正常送出
        let rest = controller.flushComposing()
        guard case .insertText(let restText) = rest else { return XCTFail("Expected remaining text") }
        XCTAssertTrue((autoCommitted.joined() + restText).hasPrefix("今天天氣很好"))
    }

    func testShortCompositionNeverAutoCommits() throws {
        let controller = try InputSessionController(lexicon: LexiconStore.sharedDefault(), learningStore: UserLearningStore())
        let effects = type("ㄐㄧㄣˉㄊㄧㄢˉㄊㄧㄢˉㄑㄧˋㄏㄣˇㄏㄠˇㄊㄞˊㄅㄟˇㄔㄜˉㄓㄢˋ", into: controller)
        XCTAssertEqual(controller.syllables.count, 10)
        XCTAssertTrue(effects.allSatisfy { $0 == .none })
        XCTAssertEqual(controller.committedHistory, "")
    }

    func testHardCapCommitsWholeCompositionBeforeNextSyllable() throws {
        // 關閉穩定首段自動送出，單獨驗證 24 音節硬上限
        let limits = CompositionLimits(softSyllableLimit: 12, stableKeyPressCount: .max, hardSyllableLimit: 24)
        let learning = UserLearningStore()
        let controller = try InputSessionController(
            lexicon: LexiconStore.sharedDefault(),
            learningStore: learning,
            compositionLimits: limits
        )

        let effects = type(String(repeating: "ㄅ", count: 24), into: controller)
        XCTAssertTrue(effects.allSatisfy { $0 == .none })
        XCTAssertEqual(controller.syllables.count, 24)
        let previewAt24 = controller.composedPreviewText

        let effect = controller.handle(.decode("ㄅ"))
        XCTAssertEqual(effect, .insertText(previewAt24))
        XCTAssertEqual(controller.committedHistory, previewAt24)
        XCTAssertEqual(controller.rawBopomofoStream, "ㄅ")
        XCTAssertEqual(controller.syllables.count, 1)
        XCTAssertEqual(learning.learnedPhraseCount, 0)
    }

    func testHardCapDoesNotTriggerWhenSymbolExtendsLastSyllable() throws {
        let limits = CompositionLimits(softSyllableLimit: 12, stableKeyPressCount: .max, hardSyllableLimit: 24)
        let controller = try InputSessionController(
            lexicon: LexiconStore.sharedDefault(),
            learningStore: UserLearningStore(),
            compositionLimits: limits
        )
        _ = type(String(repeating: "ㄅ", count: 24), into: controller)
        // 「ㄚ」併入最後一個音節「ㄅ」成為「ㄅㄚ」，不形成第 25 個音節
        XCTAssertEqual(controller.handle(.decode("ㄚ")), .none)
        XCTAssertEqual(controller.syllables.count, 24)
    }
}
