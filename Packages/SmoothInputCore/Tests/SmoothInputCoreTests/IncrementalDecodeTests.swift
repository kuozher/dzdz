import XCTest
@testable import SmoothInputCore

/// 整句解碼沿用前段路徑與詞段快取後，結果須與每次全新計算完全相同（含分數）
final class IncrementalDecodeTests: XCTestCase {
    private func fresh(_ lexicon: LexiconStore, _ units: [CompositionUnit]) -> (String, Double) {
        var engine = GramambularEngine(lexicon: lexicon, learningStore: UserLearningStore(), bigram: BigramModel.sharedDefault())
        let path = engine.bestPath(for: units)
        return (path.segments.map(\.surface).joined(), path.score)
    }

    func testIncrementalMatchesFreshDecode() throws {
        let lexicon = try LexiconStore.sharedDefault()
        var engine = GramambularEngine(lexicon: lexicon, learningStore: UserLearningStore(), bigram: BigramModel.sharedDefault())
        let sentences = [
            "ㄐㄧㄣ ㄊㄧㄢ ㄊㄧㄢ ㄑㄧˋ ㄏㄣˇ ㄏㄠˇ ㄨㄛˇ ㄇㄣ ㄑㄩˋ ㄍㄨㄥ ㄩㄢˊ ㄙㄢˋ ㄅㄨˋ",
            "ㄖㄣˊ ㄍㄨㄥ ㄓˋ ㄏㄨㄟˋ ㄉㄜ˙ ㄈㄚ ㄓㄢˇ ㄙㄨˋ ㄉㄨˋ ㄏㄣˇ ㄎㄨㄞˋ",
            "ㄐㄧˋ ㄉㄜˊ ㄉㄞˋ ㄙㄢˇ ㄧ ㄨㄢˇ ㄊㄤ ㄧ ㄐㄧㄢ ㄐㄧㄠˋ ㄕˋ",
            "ㄗ ㄌㄧㄠˋ ㄒㄩㄣˋ ㄌㄧㄢˋ ㄔㄨ ㄌㄞˊ ㄉㄜ˙ ㄩˇ ㄧㄢˊ ㄇㄛˊ ㄒㄧㄥˊ",
        ]
        for sentence in sentences {
            let syllables = sentence.split(separator: " ").map(String.init)
            var sequences: [[String]] = (1...syllables.count).map { Array(syllables[0..<$0]) }
            // 中間改一個音節、縮短、再加長（模擬誤觸修正改寫前段與退格）
            var edited = syllables
            edited[syllables.count / 2] = "ㄇㄚ"
            sequences.append(edited)
            sequences.append(Array(syllables.dropLast(3)))
            sequences.append(syllables)
            for units in sequences.map({ $0.compactMap { BopomofoSyllableParser.parse($0).first }.map(CompositionUnit.syllable) }) {
                engine.setUnits(units)
                engine.prepareComposedSegments()
                let incremental = engine.bestPath(for: units)
                let expected = fresh(lexicon, units)
                XCTAssertEqual(engine.composedText, expected.0, units.map(\.displayString).joined())
                XCTAssertEqual(incremental.segments.map(\.surface).joined(), expected.0)
                XCTAssertEqual(incremental.score, expected.1, accuracy: 1e-9)
            }
            engine.clear()
        }
    }
}
