import XCTest
@testable import SmoothInputCore

/// 英文拼字建議：詞表編碼、補完、更正、大小寫、學習、系統詞庫
final class EnglishSuggestionTests: XCTestCase {
    private let words: [(String, Double)] = [
        ("the", -1.3), ("then", -2.9), ("they", -2.4), ("there", -2.6), ("ten", -3.9), ("tech", -4.6),
        ("hello", -4.5), ("help", -3.5), ("helpful", -4.4), ("hell", -4.8), ("held", -4.0),
        ("beautiful", -4.0), ("because", -3.0), ("google", -5.5), ("Google", -4.2), ("iPhone", -5.0),
        ("don't", -3.2), ("dont", -7.0), ("it's", -2.8), ("its", -3.3), ("polish", -5.5), ("Polish", -5.2),
        ("receive", -4.3), ("recipe", -4.7), ("a", -1.6), ("i", -4.0), ("I", -2.0),
    ]

    private func engine(learning: EnglishLearningStore? = nil) -> EnglishSuggestionEngine {
        EnglishSuggestionEngine(lexicon: EnglishLexicon(entries: words), learning: learning)
    }

    private func texts(_ typed: String, _ e: EnglishSuggestionEngine) -> [String] {
        e.suggestions(for: typed).map(\.text)
    }

    func testLexiconEncodingAndLookup() {
        let lex = EnglishLexicon(entries: words)
        XCTAssertEqual(lex.count, words.count)
        let polish = lex.indices(ofKey: "polish").map { lex.surface($0) }
        XCTAssertEqual(polish, ["Polish", "polish"], "同鍵依分數由高到低")
        XCTAssertTrue(lex.indices(ofKey: "pol").isEmpty)
        XCTAssertEqual(lex.indices(ofKey: "don't").map { lex.surface($0) }, ["don't"])
        // 排序：鍵的位元組順序
        let keys = (0..<lex.count).map { lex.key($0) }
        XCTAssertEqual(keys, keys.sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) })
    }

    func testBinaryMatchesPythonCompiler() throws {
        // Python 編譯器與 Swift 編碼同格式：以同一份輸入比對位元組
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let tsv = tmp.appendingPathComponent("english.tsv")
        let bin = tmp.appendingPathComponent("english.bin")
        try (["# 註解"] + words.map { "\($0.0)\t\($0.1)" }).joined(separator: "\n").write(to: tsv, atomically: true, encoding: .utf8)
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../../tools/english_binary.py").standardized
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", "-B", repo.path, tsv.path, bin.path]
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(Array(try Data(contentsOf: bin)), EnglishLexicon.encode(words))
        let mapped = try EnglishLexicon(fileURL: bin)
        XCTAssertEqual(mapped.surface(mapped.indices(ofKey: "iphone").first!), "iPhone")
    }

    func testCompletionPrefersFrequentWords() {
        let e = engine()
        XCTAssertEqual(texts("th", e).first, "the")
        XCTAssertTrue(texts("hel", e).prefix(4).contains("help"))
        XCTAssertTrue(texts("beau", e).prefix(2).contains("beautiful"))
    }

    func testCorrections() {
        let e = engine()
        XCTAssertEqual(texts("teh", e).first, "the", "前後對調")
        XCTAssertEqual(texts("beautigul", e).first, "beautiful", "鄰鍵打錯")
        XCTAssertEqual(texts("recieve", e).first, "receive")
        XCTAssertEqual(texts("becuase", e).first, "because")
    }

    func testExactKnownWordStaysFirstWhenFrequent() {
        let e = engine()
        XCTAssertEqual(texts("the", e).first, "the")
        XCTAssertEqual(texts("help", e).first, "help")
    }

    func testCasing() {
        let e = engine()
        XCTAssertEqual(texts("Teh", e).first, "The")
        XCTAssertEqual(texts("TEH", e).first, "THE")
        XCTAssertTrue(texts("iphone", e).contains("iPhone"))
        XCTAssertTrue(texts("google", e).contains("Google"))
        XCTAssertEqual(EnglishSuggestionEngine.applyCase(of: "Ipho", to: "iPhone"), "iPhone")
    }

    func testLiteralForUnknownWord() {
        let e = engine()
        let list = e.suggestions(for: "Kuozher")
        XCTAssertEqual(list.first?.kind, .literal, "沒有其他建議時原樣排第一")
        let near = e.suggestions(for: "helpx")
        XCTAssertEqual(near.first?.text, "help")
        XCTAssertEqual(near[1].kind, .literal, "有建議時原樣排第二")
        XCTAssertFalse(e.suggestions(for: "help").contains { $0.kind == .literal }, "詞表內的字不附原樣")
    }

    func testApostropheVariants() {
        let e = engine()
        XCTAssertTrue(texts("dont", e).prefix(2).contains("don't"))
        XCTAssertEqual(texts("don\u{2019}t", e).first, "don't", "彎撇號視同直撇號")
    }

    func testLearningActivatesOutOfVocabularyAfterTwoUses() {
        let store = EnglishLearningStore()
        let e = engine(learning: store)
        store.record("Kuozher", isOutOfVocabulary: true)
        XCTAssertFalse(texts("kuoz", e).contains("Kuozher"), "只打過一次還不算學會")
        store.record("Kuozher", isOutOfVocabulary: true)
        XCTAssertTrue(texts("kuoz", e).contains("Kuozher"))
        XCTAssertTrue(texts("kuozher", e).contains("Kuozher"))
        store.forget("kuozher")
        XCTAssertFalse(texts("kuoz", e).contains("Kuozher"))
    }

    func testLearningBoostsChosenWord() {
        let store = EnglishLearningStore()
        let e = engine(learning: store)
        XCTAssertNotEqual(texts("he", e).first, "held")
        for _ in 0..<8 { store.record("held", isOutOfVocabulary: false) }
        XCTAssertEqual(texts("hel", e).first, "held")
    }

    func testLearningKeepsLowercaseSurface() {
        XCTAssertTrue(EnglishLearningStore.prefersSurface("swift", over: "Swift"))
        XCTAssertFalse(EnglishLearningStore.prefersSurface("Swift", over: "swift"))
        XCTAssertTrue(EnglishLearningStore.prefersSurface("iPhone", over: "Iphone"))
    }

    func testLearningPersistsAndCapacity() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("en-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = EnglishLearningStore(storageURL: url, capacity: 2, writeDelay: 0)
        store.record("one", isOutOfVocabulary: false)
        store.record("two", isOutOfVocabulary: false)
        store.record("three", isOutOfVocabulary: false)
        store.flushPendingWrites()
        XCTAssertEqual(store.count, 2)
        let reloaded = EnglishLearningStore(storageURL: url)
        XCTAssertEqual(reloaded.count, 2)
        XCTAssertTrue(reloaded.hasEntry("three"))
    }

    func testSystemLexiconShortcutAndNames() {
        let e = engine()
        e.setSystemLexicon(words: ["Zhang", "Google"], shortcuts: [("omw", "On my way!")])
        XCTAssertEqual(e.suggestions(for: "omw").first?.text, "On my way!")
        XCTAssertEqual(e.suggestions(for: "omw").first?.kind, .shortcut)
        XCTAssertTrue(texts("zhan", e).contains("Zhang"))
        XCTAssertTrue(e.isKnownWord("zhang"))
    }

    func testRejectsNonLetters() {
        let e = engine()
        XCTAssertTrue(e.suggestions(for: "").isEmpty)
        XCTAssertTrue(e.suggestions(for: "123").isEmpty)
        XCTAssertTrue(e.suggestions(for: "'").isEmpty)
        XCTAssertTrue(e.suggestions(for: "café").isEmpty)
    }
}

/// 英文頁正在打的字追蹤、延後學習、句首判斷
final class EnglishInputTrackerTests: XCTestCase {
    func testTracksWordAndDefersLearning() {
        var t = EnglishInputTracker()
        for ch in "helo" { t.didInsert(String(ch)) }
        XCTAssertEqual(t.word, "helo")
        XCTAssertNil(t.didInsert(" "))
        XCTAssertEqual(t.pendingLearning, "helo")
        XCTAssertEqual(t.word, "")
        // 開始打下一個字才交出去學
        XCTAssertEqual(t.didInsert("w"), "helo")
        XCTAssertNil(t.pendingLearning)
    }

    func testBackspaceIntoPreviousWordDropsPendingLearning() {
        var t = EnglishInputTracker()
        for ch in "teh " { t.didInsert(String(ch)) }
        t.didDeleteBackward()
        XCTAssertNil(t.pendingLearning, "退回去修改的字不學")
        XCTAssertTrue(t.needsContextRefresh)
        t.reset(contextBefore: "I said teh")
        XCTAssertEqual(t.word, "teh")
        XCTAssertFalse(t.needsContextRefresh)
    }

    func testApostrophes() {
        var t = EnglishInputTracker()
        t.didInsert("'")
        XCTAssertEqual(t.word, "", "開頭的撇號是引號")
        for ch in "don't" { t.didInsert(String(ch)) }
        XCTAssertEqual(t.word, "don't")
        t.didInsert("'")
        t.didInsert(" ")
        XCTAssertEqual(t.pendingLearning, "don't", "結尾的撇號不算")
        XCTAssertEqual(EnglishInputTracker.trailingWord(of: "say 'hello"), "hello")
        XCTAssertEqual(EnglishInputTracker.trailingWord(of: "abc123"), "")
        XCTAssertEqual(EnglishInputTracker.trailingWord(of: "中文word"), "word")
    }

    func testReplaceWord() {
        var t = EnglishInputTracker()
        for ch in "teh" { t.didInsert(String(ch)) }
        t.didReplaceWord(with: "the ")
        XCTAssertEqual(t.word, "")
        XCTAssertNil(t.pendingLearning)
        XCTAssertEqual(t.recentTail, "the ")
    }

    func testSentenceStart() {
        var t = EnglishInputTracker()
        XCTAssertTrue(t.isAtSentenceStart(contextBefore: nil))
        XCTAssertTrue(t.isAtSentenceStart(contextBefore: ""))
        XCTAssertTrue(t.isAtSentenceStart(contextBefore: "Hi.\n"))
        XCTAssertFalse(t.isAtSentenceStart(contextBefore: "Hi."), "句點後還沒空白")
        XCTAssertTrue(t.isAtSentenceStart(contextBefore: "Really? "))
        XCTAssertFalse(t.isAtSentenceStart(contextBefore: "hello "))
        t.reset(contextBefore: "Done")
        t.didInsert(".")
        t.didInsert(" ")
        XCTAssertTrue(t.isAtSentenceStart(contextBefore: "Done"), "宿主前文還沒更新時以自己送出的為準")
    }
}
