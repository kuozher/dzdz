import XCTest
@testable import SmoothInputCore

/// bigram 載入與整句解碼依前詞改選同音詞
final class BigramModelTests: XCTestCase {
    func testBundledModelLoadsAndFindsSuccessors() throws {
        let model = try XCTUnwrap(BigramModel.sharedDefault(), "內建 bigram.bin 載入失敗")
        XCTAssertNotNil(model.successors(of: "說"))
        XCTAssertNil(model.successors(of: "不存在的前詞"))
    }

    func testBigramPromotesHomophoneAfterPreviousWord() {
        let lexicon = LexiconStore(entries: [
            LexiconEntry(reading: "ㄨㄛˇ", surface: "我", score: -2.0),
            LexiconEntry(reading: "ㄅㄤ", surface: "幫", score: -3.0),
            LexiconEntry(reading: "ㄅㄤ", surface: "邦", score: -2.5),
        ])
        let syllables = ["ㄨㄛˇ", "ㄅㄤ"]
        var plain = GramambularEngine(lexicon: lexicon)
        plain.setSyllables(syllables)
        XCTAssertEqual(plain.composedText, "我邦")

        let bigram = BigramModel(rows: [(previous: "我", surface: "幫", strength: 0.5)])
        var engine = GramambularEngine(lexicon: lexicon, bigram: bigram)
        engine.setSyllables(syllables)
        XCTAssertEqual(engine.composedText, "我幫")
    }
}
