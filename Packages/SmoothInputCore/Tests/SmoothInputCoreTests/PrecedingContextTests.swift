import XCTest
@testable import SmoothInputCore

/// 選字參考前文：游標前已送出文字的最後一個詞當第一個詞的 bigram 前詞
final class PrecedingContextTests: XCTestCase {
    private func composed(_ keys: String, after context: String?, enabled: Bool = true) throws -> String {
        let c = try InputSessionController(lexicon: LexiconStore.sharedDefault(), learningStore: UserLearningStore())
        c.isPrecedingContextEnabled = enabled
        c.isNeuralRerankEnabled = false   // 驗的是 bigram 前詞規則；語言模型選字另見 NeuralRerankerTests
        c.replaceCommittedHistory(with: context)
        for ch in keys { _ = c.handle(.decode(String(ch))) }
        return c.composedPreviewText
    }

    func testContextPicksHomophone() throws {
        XCTAssertNotEqual(try composed("ㄉㄞˋㄙㄢ", after: nil), "帶傘", "前提：沒有前文時不是帶傘")
        XCTAssertEqual(try composed("ㄉㄞˋㄙㄢ", after: "記得"), "帶傘")
    }

    /// 單音節依候選列第 1 個（學過的字、再依字頻），不看前一個詞，與按標點送出一致（見 `InputSessionController.singleUnitTopCandidate`）
    func testSingleSyllableFollowsCandidateList() throws {
        XCTAssertEqual(try composed("ㄩㄝ", after: "總預算"), try composed("ㄩㄝ", after: nil))
    }

    func testNoContextAfterPunctuationOrWhenDisabled() throws {
        let plain = try composed("ㄉㄞˋㄙㄢ", after: nil)
        XCTAssertEqual(try composed("ㄉㄞˋㄙㄢ", after: "記得。"), plain, "前文結尾是標點時不參考")
        XCTAssertEqual(try composed("ㄉㄞˋㄙㄢ", after: "記得", enabled: false), plain, "關閉時不參考")
    }

    /// 送出後的文字成為下一次組字的前文
    func testCommittedTextBecomesContext() throws {
        let c = try InputSessionController(lexicon: LexiconStore.sharedDefault(), learningStore: UserLearningStore())
        for ch in "ㄗㄨㄥˇㄩˋㄙㄨㄢˋ" { _ = c.handle(.decode(String(ch))) }
        let pick = try XCTUnwrap(c.candidates.first { $0.surface == "總預算" })
        _ = c.selectCandidate(pick)
        for ch in "ㄩㄝ" { _ = c.handle(.decode(String(ch))) }
        XCTAssertEqual(c.composedPreviewText, "約")
    }
}
