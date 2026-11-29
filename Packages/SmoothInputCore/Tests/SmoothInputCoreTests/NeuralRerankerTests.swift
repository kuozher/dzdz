import XCTest
@testable import SmoothInputCore

/// 語言模型選字：模型推論與 PyTorch 一致、特徵與決策與 tools/neural_lm/discrim.py 一致
final class NeuralRerankerTests: XCTestCase {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }

    /// 公開例句的 PyTorch 分數（tools/neural_lm 的 rerank.score_rows，fp32 權重；2026-11-21 起為 6 萬步的 v2）；
    /// 內建模型以 fp16 存檔，容差 0.05（離線量到最大差 0.015）
    func testLanguageModelMatchesPyTorch() throws {
        let lm = try XCTUnwrap(CharLM.sharedDefault(), "lm.bin 未打包")
        let golden: [(String, [String], [Float])] = [
            ("今天天氣很好，我們", ["去公園", "曲公園", "趣公園"], [-10.7829, -30.6700, -25.2391]),
            ("請問這附近有", ["便利商店", "變例商店"], [-10.3476, -29.7304]),
            ("", ["時候", "社會", "事後"], [-10.9957, -8.7860, -9.6503]),
            ("我明天要去台北", ["開會", "開回", "凱薈"], [-11.9035, -14.0532, -21.7711]),
            ("這個問題", ["很重要", "很中要", "恨重要"], [-6.3423, -23.6523, -24.0090]),
            ("謝謝你的", ["幫忙", "幫芒"], [-3.2401, -20.0421]),
            ("他已經", ["一", "依", "衣"], [-4.8067, -8.3074, -10.6473]),
            ("ABC 測試", ["一下", "以下"], [-7.0771, -8.2484]),
        ]
        for (context, candidates, expected) in golden {
            let scores = lm.score(lm.prepare(context), candidates)
            for (candidate, (score, want)) in zip(candidates, zip(scores, expected)) {
                XCTAssertEqual(score, want, accuracy: 0.05, "\(context)｜\(candidate)")
            }
        }
    }

    /// 一次打多個候選（共用前文最後位置的輸出）與逐個打分逐位相同
    func testBatchScoresMatchSingle() throws {
        let lm = try XCTUnwrap(CharLM.sharedDefault(), "lm.bin 未打包")
        let context = lm.prepare("今天天氣很好，我們")
        let candidates = ["去公園", "去", "曲公園", "", "趣公園玩", "ABC", "去公園"]
        let batch = lm.score(context, candidates)
        for (candidate, score) in zip(candidates, batch) {
            XCTAssertEqual(score, lm.score(context, [candidate])[0], candidate)
        }
        XCTAssertEqual(batch[0], batch[6])
        XCTAssertEqual(batch[3], -.infinity)
    }

    func testSyllableMatch() {
        let m = NeuralReranker.syllableMatch
        XCTAssertTrue(m(["ㄕˊ", "ㄏㄡˋ"], "ㄕˊ-ㄏㄡˋ").strict)
        XCTAssertEqual(m(["ㄕ", "ㄏ"], "ㄕˊ-ㄏㄡˋ").abbreviated, 1, "ㄕ 對 ㄕˊ 不算簡拼（符號相同），ㄏ 對 ㄏㄡˋ 算")
        XCTAssertFalse(m(["ㄕˋ", "ㄏㄡˋ"], "ㄕˊ-ㄏㄡˋ").strict, "按了不同聲調")
        XCTAssertTrue(m(["ㄕˋ", "ㄏㄡˋ"], "ㄕˊ-ㄏㄡˋ").loose)
        XCTAssertTrue(m(["ㄧㄜˇ"], "ㄧㄝˇ").loose, "ㄜ 當 ㄝ")
        XCTAssertFalse(m(["ㄧㄜˇ"], "ㄧㄝˇ").strict)
        XCTAssertFalse(m(["ㄅ"], "ㄕ").loose)
        XCTAssertFalse(m(["ㄕ"], "ㄕ-ㄏㄡˋ").loose, "音節數不同")
    }

    private struct FixtureRow: Decodable {
        let id: String, keys: String, context: String, top: String, pick: String, margin: Double
    }

    /// 公開評測集上與 Python 上線版決策（含守門）比對（`discrim.py fixture` 產生）：
    /// real_sentences 拆出的有前文題（context_eval.py）與無前文的 zhuyin_eval，各含全部「模型想換第 1」的題。
    /// 權重相同、模型為 fp16 存檔，差距極小的題（margin < 0.05）可能翻轉，不計入
    func testDecisionsMatchPython() throws {
        let rows = try fixture()
        let lexicon = try LexiconStore.sharedDefault()
        var checked = 0, mismatches: [String] = []
        for row in rows {
            let controller = InputSessionController(lexicon: lexicon, learningStore: UserLearningStore(),
                                                    bigram: BigramModel.sharedDefault())
            if !row.context.isEmpty { controller.replaceCommittedHistory(with: row.context) }
            type(row.keys, into: controller)
            controller.isNeuralRerankEnabled = false
            let base = controller.candidates.first?.surface
            controller.isNeuralRerankEnabled = true
            let reranked = controller.candidates.first?.surface
            guard row.margin >= 0.05 else { continue }
            checked += 1
            if base != row.top || reranked != row.pick {
                mismatches.append("\(row.id) \(row.keys)｜前文「\(row.context)」：引擎 \(base ?? "-")（Python \(row.top)），"
                                  + "重排 \(reranked ?? "-")（Python \(row.pick)）")
            }
        }
        if !mismatches.isEmpty { print(mismatches.joined(separator: "\n")) }
        XCTAssertGreaterThan(checked, 600)
        XCTAssertGreaterThan(rows.filter { !$0.context.isEmpty && $0.top != $0.pick }.count, 30, "有前文且換掉第 1 的題太少")
        XCTAssertLessThanOrEqual(Double(mismatches.count), Double(checked) * 0.01, "與 Python 決策不一致超過 1%")
    }

    /// 重排換掉第 1 時，候選列、組字結果與按標點送出一致
    func testPreviewAndCommitFollowRerankedTop() throws {
        let row = try XCTUnwrap(fixture().first { $0.top != $0.pick && $0.margin > 0.5 && !$0.context.isEmpty })
        let controller = InputSessionController(lexicon: try LexiconStore.sharedDefault(), learningStore: UserLearningStore(),
                                                bigram: BigramModel.sharedDefault())
        controller.replaceCommittedHistory(with: row.context)
        type(row.keys, into: controller)
        XCTAssertEqual(controller.candidates.first?.surface, row.pick)
        XCTAssertEqual(controller.composedPreviewText, row.pick)
        XCTAssertEqual(controller.neuralRerankReplacedTop, row.top)
        let effect = controller.handle(.commit("，"))
        XCTAssertEqual(effect, .insertText(row.pick + "，"))

        // 下一次組字被守門擋下（無前文）時，不沿用上一次換字的結果
        controller.replaceCommittedHistory(with: nil)
        type(row.keys, into: controller)
        XCTAssertNil(controller.neuralRerankReplacedTop, "守門不重排時不可留著上一次的原第 1")
        XCTAssertEqual(controller.candidates.first?.surface, row.top)
        XCTAssertEqual(controller.composedPreviewText, row.top)
    }

    /// 背景預算的前文與當場計算逐位相同；連續要求時只留最新的前文
    func testPrefetchedContextMatchesDirect() throws {
        let lm = try XCTUnwrap(CharLM.sharedDefault(), "lm.bin 未打包")
        let prefetcher = LanguageModelContextPrefetcher(model: lm)
        let candidates = ["去公園", "曲公園", "趣公園", "ABC"]
        for text in ["今天天氣很好，我們", "請問這附近有", "ABC 測試"] {
            prefetcher.request(text)
            try waitUntil { prefetcher.isReady(text) }
            let prefetched = try XCTUnwrap(prefetcher.take(text))
            XCTAssertNil(prefetcher.take(text), "取走後不再保留")
            XCTAssertEqual(lm.score(prefetched, candidates), lm.score(lm.prepare(text), candidates), text)
        }
        for text in ["一", "一二", "一二三"] { prefetcher.request(text) }
        try waitUntil { prefetcher.isReady("一二三") }
        XCTAssertNil(prefetcher.take("一二"))
    }

    /// 鍵盤開啟背景預算時：組字第 1 鍵取用預算結果，選字與當場計算相同
    func testRerankUsesPrefetchedContext() throws {
        let rows = try fixture().filter { $0.top != $0.pick && $0.margin > 0.5 && !$0.context.isEmpty }.prefix(20)
        XCTAssertFalse(rows.isEmpty)
        let lexicon = try LexiconStore.sharedDefault()
        for row in rows {
            let controller = InputSessionController(lexicon: lexicon, learningStore: UserLearningStore(),
                                                    bigram: BigramModel.sharedDefault())
            controller.prefetchesLanguageModelContext = true
            controller.replaceCommittedHistory(with: row.context)
            let contextText = String(controller.committedHistory.suffix(NeuralReranker.contextLength))
            let prefetcher = try XCTUnwrap(controller.contextPrefetcher)
            try waitUntil { prefetcher.isReady(contextText) }
            type(row.keys, into: controller)
            XCTAssertEqual(controller.candidates.first?.surface, row.pick, row.id)
            XCTAssertFalse(prefetcher.isReady(contextText), "預算結果應已被取用：\(row.id)")
        }
    }

    /// 記憶體警告清快取：組字中途清掉後，之後每一鍵的候選與沒清的完全相同（快取只是記住算過的結果）
    func testReleaseCachesKeepsResults() throws {
        let rows = try fixture().filter { !$0.context.isEmpty && $0.keys.count >= 4 }.prefix(60)
        XCTAssertGreaterThan(rows.count, 30)
        let lexicon = try LexiconStore.sharedDefault()
        for row in rows {
            let make = {
                let controller = InputSessionController(lexicon: lexicon, learningStore: UserLearningStore(),
                                                        bigram: BigramModel.sharedDefault())
                controller.prefetchesLanguageModelContext = true
                controller.replaceCommittedHistory(with: row.context)
                return controller
            }
            let plain = make(), released = make()
            let keys = Array(row.keys).map(String.init)
            let half = keys.count / 2
            for (i, key) in keys.enumerated() {
                if i == half { released.releaseCaches() }
                for c in [plain, released] {
                    _ = key == "ˉ" ? c.handle(.spaceOrFirstTone) : c.handle(.decode(key))
                }
                XCTAssertEqual(plain.candidates.prefix(10).map(\.surface), released.candidates.prefix(10).map(\.surface),
                               "\(row.id) 第 \(i + 1) 鍵")
            }
        }
    }

    private func waitUntil(timeout: TimeInterval = 10, _ condition: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { throw NSError(domain: "背景計算逾時", code: 0) }
            Thread.sleep(forTimeInterval: 0.002)
        }
    }

    /// 守門：沒有前文不換；原第 1 學過 ≥1.5 次、勝出者從沒選過也不換
    func testGuards() throws {
        let row = try XCTUnwrap(fixture().first { $0.top != $0.pick && $0.margin > 0.5 && !$0.context.isEmpty })
        let lexicon = try LexiconStore.sharedDefault()

        let noContext = InputSessionController(lexicon: lexicon, learningStore: UserLearningStore(),
                                               bigram: BigramModel.sharedDefault())
        type(row.keys, into: noContext)
        XCTAssertNil(noContext.neuralRerankReplacedTop, "無前文不換")

        let learning = UserLearningStore()
        let controller = InputSessionController(lexicon: lexicon, learningStore: learning,
                                                bigram: BigramModel.sharedDefault())
        controller.replaceCommittedHistory(with: row.context)
        type(row.keys, into: controller)
        controller.isNeuralRerankEnabled = false
        let top = try XCTUnwrap(controller.candidates.first)
        XCTAssertEqual(top.surface, row.top)
        learning.recordSelection(reading: top.reading, surface: top.surface)
        learning.recordSelection(reading: top.reading, surface: top.surface)
        controller.isNeuralRerankEnabled = true
        XCTAssertEqual(controller.candidates.first?.surface, row.top, "原第 1 選過兩次，從沒選過的 \(row.pick) 不可取代")
        XCTAssertNil(controller.neuralRerankReplacedTop)
    }

    private func fixture() throws -> [FixtureRow] {
        let url = repoRoot.appendingPathComponent("eval/neural_rerank_fixture.json")
        return try JSONDecoder().decode([FixtureRow].self, from: Data(contentsOf: url))
    }

    private func type(_ keys: String, into controller: InputSessionController) {
        for ch in keys {
            let key = String(ch)
            _ = key == "ˉ" ? controller.handle(.spaceOrFirstTone) : controller.handle(.decode(key))
        }
    }
}
