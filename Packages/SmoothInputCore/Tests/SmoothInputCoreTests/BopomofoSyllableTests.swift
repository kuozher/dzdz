import XCTest
@testable import SmoothInputCore

final class BopomofoSyllableTests: XCTestCase {
    func testSymbolCategoryClassification() {
        XCTAssertEqual(BopomofoSymbol.category(of: "ㄅ"), .consonant)
        XCTAssertEqual(BopomofoSymbol.category(of: "ㄙ"), .consonant)
        XCTAssertEqual(BopomofoSymbol.category(of: "ㄧ"), .medial)
        XCTAssertEqual(BopomofoSymbol.category(of: "ㄨ"), .medial)
        XCTAssertEqual(BopomofoSymbol.category(of: "ㄩ"), .medial)
        XCTAssertEqual(BopomofoSymbol.category(of: "ㄚ"), .vowel)
        XCTAssertEqual(BopomofoSymbol.category(of: "ㄦ"), .vowel)
        XCTAssertEqual(BopomofoSymbol.category(of: "ˉ"), .tone)
        XCTAssertEqual(BopomofoSymbol.category(of: "ˊ"), .tone)
        XCTAssertEqual(BopomofoSymbol.category(of: "ˇ"), .tone)
        XCTAssertEqual(BopomofoSymbol.category(of: "ˋ"), .tone)
        XCTAssertEqual(BopomofoSymbol.category(of: "˙"), .tone)
        XCTAssertNil(BopomofoSymbol.category(of: "a"))
    }

    func testSyllableNormalizationAndLexiconReading() {
        var syllable = BopomofoSyllable()
        XCTAssertTrue(syllable.canAccept("ㄨ"))
        syllable.append("ㄨ")
        XCTAssertTrue(syllable.canAccept("ㄓ"))
        syllable.append("ㄓ")
        XCTAssertTrue(syllable.canAccept("ㄥ"))
        syllable.append("ㄥ")
        XCTAssertFalse(syllable.hasExplicitTone)
        XCTAssertEqual(syllable.displayString, "ㄓㄨㄥ")
        XCTAssertEqual(syllable.lexiconReading, "ㄓㄨㄥ")

        // Appending first tone ˉ
        XCTAssertTrue(syllable.canAccept("ˉ"))
        syllable.append("ˉ")
        XCTAssertTrue(syllable.hasExplicitTone)
        XCTAssertEqual(syllable.displayString, "ㄓㄨㄥˉ")
        // Standard McBopomofo lexicon omits ˉ for 1st tone
        XCTAssertEqual(syllable.lexiconReading, "ㄓㄨㄥ")
    }

    func testParseContinuousStreamWithExplicitTones() {
        let syllables = BopomofoSyllableParser.parse("ㄓㄨㄥˉㄨㄣˊㄕㄨˉㄖㄨˋㄈㄚˇ")
        XCTAssertEqual(syllables.map(\.displayString), ["ㄓㄨㄥˉ", "ㄨㄣˊ", "ㄕㄨˉ", "ㄖㄨˋ", "ㄈㄚˇ"])
        XCTAssertEqual(syllables.map(\.lexiconReading), ["ㄓㄨㄥ", "ㄨㄣˊ", "ㄕㄨ", "ㄖㄨˋ", "ㄈㄚˇ"])
        XCTAssertTrue(syllables.last?.hasExplicitTone == true)
    }

    func testParseContinuousStreamWithTonelessAndMixedSyllables() {
        // ㄊㄞˊㄅㄟˇ vs ㄊㄞㄅㄟ vs ㄓㄨㄥㄨㄣˊ
        let toneless = BopomofoSyllableParser.parse("ㄊㄞㄅㄟ")
        XCTAssertEqual(toneless.map(\.displayString), ["ㄊㄞ", "ㄅㄟ"])
        XCTAssertEqual(toneless.map(\.lexiconReading), ["ㄊㄞ", "ㄅㄟ"])
        XCTAssertFalse(toneless.last!.hasExplicitTone)

        let mixed = BopomofoSyllableParser.parse("ㄓㄨㄥㄨㄣ")
        XCTAssertEqual(mixed.map(\.displayString), ["ㄓㄨㄥ", "ㄨㄣ"])
        XCTAssertFalse(mixed.last!.hasExplicitTone)

        // Initial-only abbreviation: ㄊㄅ (台北)
        let abbrev = BopomofoSyllableParser.parse("ㄊㄅ")
        XCTAssertEqual(abbrev.map(\.displayString), ["ㄊ", "ㄅ"])
    }

    func testLastSyllableToneStateForSpacebarFirstToneMode() {
        // ㄓㄨㄥ -> waiting for first tone on space
        let s1 = BopomofoSyllableParser.parse("ㄓㄨㄥ")
        XCTAssertEqual(s1.count, 1)
        XCTAssertTrue(BopomofoSyllableParser.shouldSpaceActAsFirstTone(for: s1))

        // ㄓㄨㄥˉ -> already has explicit first tone, space should commit/select candidate
        let s2 = BopomofoSyllableParser.parse("ㄓㄨㄥˉ")
        XCTAssertEqual(s2.count, 1)
        XCTAssertFalse(BopomofoSyllableParser.shouldSpaceActAsFirstTone(for: s2))

        // ㄓㄨㄥˉㄨㄣ -> second syllable is toneless, so space acts as first tone again
        let s3 = BopomofoSyllableParser.parse("ㄓㄨㄥˉㄨㄣ")
        XCTAssertEqual(s3.count, 2)
        XCTAssertTrue(BopomofoSyllableParser.shouldSpaceActAsFirstTone(for: s3))
    }
}
