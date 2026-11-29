import XCTest
@testable import SmoothInputCore

/// 介音簡拼扣分制與拆開合成音節的簡拼候選
final class AbbreviationResegmentTests: XCTestCase {
    private func controller(_ learning: UserLearningStore = UserLearningStore()) throws -> InputSessionController {
        try InputSessionController(lexicon: LexiconStore.sharedDefault(), learningStore: learning)
    }

    private func rank(of surface: String, in controller: InputSessionController) -> Int? {
        controller.candidates.firstIndex { $0.surface == surface }.map { $0 + 1 }
    }

    func testMedialAbbreviationRanksBehindFullReading() throws {
        let c = try controller()
        type("ㄓㄨㄥㄨ", into: c)
        XCTAssertEqual(c.composedPreviewText, "中午", "照打優先：完整讀音的詞排第 1")
        XCTAssertLessThanOrEqual(try XCTUnwrap(rank(of: "中文", in: c)), 5)
    }

    func testMergedSyllablesSplitIntoAbbreviation() throws {
        for (keys, expected) in [("ㄇㄧ", "沒有"), ("ㄧㄅㄧ", "要不要"), ("ㄉㄧㄘ", "第一次"), ("ㄅㄧㄧ", "不一樣")] {
            let c = try controller()
            type(keys, into: c)
            let r = try XCTUnwrap(rank(of: expected, in: c), "\(keys) 應列出 \(expected)")
            XCTAssertTrue((2...5).contains(r), "\(keys)：\(expected) 應在第 2～5 名（實際第 \(r) 名）")
        }
    }

    /// 同一組按鍵重新同步後組字單位數改變（例如修正設定改變），拆音節簡拼候選的 spanLength 要跟著更新：
    /// 否則點選後只送出部分、組字區殘留注音（表演藝術＋ㄕㄨ）
    func testResegmentCandidatesFollowUnitChanges() throws {
        let c = try controller()
        type("ㄅㄧㄧㄕㄨ", into: c)
        _ = c.candidates
        let before = c.compositionUnits.count
        c.isKeyLevelCorrectionEnabled = false
        XCTAssertNotEqual(c.compositionUnits.count, before, "前提：關掉修正後單位數改變")
        for candidate in c.candidates where candidate.startIndex == 0 {
            XCTAssertLessThanOrEqual(candidate.spanLength, c.compositionUnits.count, candidate.surface)
        }
        let pick = try XCTUnwrap(c.candidates.first { $0.surface == "表演藝術" })
        XCTAssertEqual(pick.spanLength, c.compositionUnits.count)
        _ = c.selectCandidate(pick)
        XCTAssertFalse(c.isComposing, "點選整段候選後不應殘留注音")
    }

    func testNoSplitWhenToneTyped() throws {
        let c = try controller()
        type("ㄑㄩˋ", into: c)
        XCTAssertNil(rank(of: "區域", in: c), "按了聲調表示逐字打完整讀音，不拆成 ㄑ＋ㄩ")
    }

    /// 拆音節候選最多排第 2；原本排在後面的詞（ㄅㄧㄧ 拆成 ㄅ＋ㄧ＋ㄧ 的不要有）選過後升到第 2
    func testSelectedSplitAbbreviationMovesForward() throws {
        let learning = UserLearningStore()
        let first = try controller(learning)
        type("ㄅㄧㄧ", into: first)
        XCTAssertGreaterThan(try XCTUnwrap(rank(of: "不要有", in: first)), 2, "前提：學習前不要有不在第 2")
        let pick = try XCTUnwrap(first.candidates.first { $0.surface == "不要有" })
        XCTAssertEqual(first.selectCandidate(pick), .insertText("不要有"))

        let second = try controller(learning)
        type("ㄅㄧㄧ", into: second)
        XCTAssertEqual(rank(of: "不要有", in: second), 2, "選過的拆音節候選排第 2")
    }

    private func pick(_ surface: String, typing keys: String, learning: UserLearningStore, times: Int) throws {
        for _ in 0..<times {
            let c = try controller(learning)
            type(keys, into: c)
            let candidate = try XCTUnwrap(c.candidates.first { $0.surface == surface }, "\(keys) 應列出 \(surface)")
            XCTAssertEqual(c.selectCandidate(candidate), .insertText(surface))
        }
    }

    /// 拆音節候選選過 2 次後排第 1（ㄅㄧㄧ 不一樣、ㄇㄧ 沒有）；只選 1 次仍排第 2
    func testSplitAbbreviationPickedTwiceMovesToFirst() throws {
        for (keys, surface) in [("ㄅㄧㄧ", "不一樣"), ("ㄇㄧ", "沒有")] {
            let learning = UserLearningStore()
            try pick(surface, typing: keys, learning: learning, times: 1)
            let once = try controller(learning)
            type(keys, into: once)
            XCTAssertEqual(rank(of: surface, in: once), 2, "\(keys)：選 1 次仍排第 2")

            try pick(surface, typing: keys, learning: learning, times: 1)
            let twice = try controller(learning)
            type(keys, into: twice)
            XCTAssertEqual(rank(of: surface, in: twice), 1, "\(keys)：選 2 次排第 1")
            XCTAssertEqual(twice.candidates.filter { $0.surface == surface }.count, 1, "不重複列出")
            // 直接按標點送出時與候選列第 1 個一致
            XCTAssertEqual(twice.handle(.decode("，")), .insertText(surface + "，"))
        }
    }

    /// 照打的詞選得比拆音節詞多時，維持照打第 1
    func testSplitAbbreviationStaysBehindMorePickedTypedWord() throws {
        let learning = UserLearningStore()
        try pick("沒有", typing: "ㄇㄧ", learning: learning, times: 2)
        try pick("密", typing: "ㄇㄧ", learning: learning, times: 3)
        let c = try controller(learning)
        type("ㄇㄧ", into: c)
        XCTAssertEqual(c.candidates.first?.surface, "密")
    }

    /// 讀音完全相容的學過詞（比一）不壓過選得更多、靠介音簡拼對上的組字結果（必要）；
    /// 2026-11-09 實機：必要選了十幾次仍排第 4（第 1 候選與按標點送出的文字不一致）
    func testMoreSelectedMedialAbbreviationBeatsCompatibleLearnedWord() throws {
        let learning = UserLearningStore()
        try pick("比一", typing: "ㄅㄧㄧ", learning: learning, times: 2)
        try pick("必要", typing: "ㄅㄧㄧ", learning: learning, times: 4)
        let c = try controller(learning)
        type("ㄅㄧㄧ", into: c)
        XCTAssertEqual(c.composedPreviewText, "必要")
        XCTAssertEqual(c.candidates.first?.surface, "必要", "第 1 候選與組字結果一致")
    }

    /// ㄅㄧㄧ 的必要是引擎內的介音簡拼（ㄅㄧ＋ㄧ），選過後成為組字結果
    func testSelectedMedialAbbreviationOnMergedKeysMovesToFirst() throws {
        let learning = UserLearningStore()
        let first = try controller(learning)
        type("ㄅㄧㄧ", into: first)
        let pick = try XCTUnwrap(first.candidates.first { $0.surface == "必要" })
        XCTAssertEqual(first.selectCandidate(pick), .insertText("必要"))

        let second = try controller(learning)
        type("ㄅㄧㄧ", into: second)
        XCTAssertEqual(second.composedPreviewText, "必要")
    }

    /// 介音簡拼選過後排第 1：學習庫以詞條的完整讀音（ㄓㄨㄥ-ㄨㄣˊ）記錄，整段候選以詞條讀音查加分，不需介音相容判斷
    func testSelectedMedialAbbreviationMovesToFirst() throws {
        let learning = UserLearningStore()
        let first = try controller(learning)
        type("ㄓㄨㄥㄨ", into: first)
        let pick = try XCTUnwrap(first.candidates.first { $0.surface == "中文" })
        XCTAssertEqual(first.selectCandidate(pick), .insertText("中文"))

        let second = try controller(learning)
        type("ㄓㄨㄥㄨ", into: second)
        XCTAssertEqual(second.composedPreviewText, "中文")
        XCTAssertEqual(rank(of: "中午", in: second), 2)
    }

    /// 長按選單「忘記學習」：選過的詞忘記後回到原本排序，組字不送出
    func testForgetLearningRestoresOriginalRanking() throws {
        let learning = UserLearningStore()
        let first = try controller(learning)
        type("ㄒㄩㄧ", into: first)
        XCTAssertEqual(first.composedPreviewText, "需要")
        let pick = try XCTUnwrap(first.candidates.first { $0.surface == "蓄意" })
        XCTAssertFalse(first.canForgetLearning(pick))
        XCTAssertEqual(first.readingDisplay(for: pick), "ㄒㄩˋ ㄧˋ")
        _ = first.selectCandidate(pick)

        let second = try controller(learning)
        type("ㄒㄩㄧ", into: second)
        XCTAssertEqual(second.composedPreviewText, "蓄意")
        let learned = try XCTUnwrap(second.candidates.first { $0.surface == "蓄意" })
        XCTAssertTrue(second.canForgetLearning(learned))
        second.forgetLearning(learned)
        XCTAssertTrue(second.isComposing, "忘記學習不送字")
        XCTAssertEqual(second.composedPreviewText, "需要")
        XCTAssertEqual(rank(of: "蓄意", in: second), 2)
    }
}
