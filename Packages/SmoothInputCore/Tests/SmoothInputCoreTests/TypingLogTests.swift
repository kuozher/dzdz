import XCTest
@testable import SmoothInputCore

final class TypingLogTests: XCTestCase {
    private var fileURL: URL!

    override func setUp() {
        super.setUp()
        fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("TypingLogTests-\(UUID().uuidString)")
            .appendingPathComponent("typing_log.jsonl")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent())
        super.tearDown()
    }

    private func records(_ log: TypingLog) throws -> [[String: Any]] {
        try log.exportText().split(separator: "\n").map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
    }

    func testRecordsTapsAndCommitAsOneLine() throws {
        let log = TypingLog(fileURL: fileURL, isEnabled: true)
        log.recordTap(keyID: "r2_c1_ㄅ", direction: "t", dx: 0.12345, dy: -0.2, at: 10.0)
        log.noteKeyTiming(decode: 0.00234, total: 0.0101)
        log.noteKeyTiming(decode: 1, total: 1)
        log.recordTap(keyID: "r1_c4_ˋ", direction: "t", dx: 0, dy: 0, at: 10.25)
        log.buildTag = "release"
        log.fieldInfo = ["kb": "webSearch", "ret": "search", "ac": "no"]
        log.recordCommit(kind: .pick, raw: "ㄅˋ", used: "ㄅˋ", output: "不", rank: 1, top: "步", compositionEnded: true)

        let lines = try records(log)
        XCTAssertEqual(lines.count, 1)
        let record = try XCTUnwrap(lines.first)
        XCTAssertEqual(record["kind"] as? String, "pick")
        XCTAssertEqual(record["out"] as? String, "不")
        XCTAssertEqual(record["rank"] as? Int, 1)
        XCTAssertEqual(record["top"] as? String, "步")
        XCTAssertEqual(record["field"] as? [String: String], ["kb": "webSearch", "ret": "search", "ac": "no"])
        let taps = try XCTUnwrap(record["taps"] as? [[Any]])
        XCTAssertEqual(taps.count, 2)
        XCTAssertEqual(taps[0][2] as? Int, 123)
        XCTAssertEqual(taps[0][3] as? Int, -200)
        XCTAssertFalse(log.exportText().contains("0.1"), "座標存整數，不輸出浮點雜訊")
        XCTAssertEqual(taps[0][4] as? Int, -1, "第一鍵沒有前一鍵")
        XCTAssertEqual(taps[1][4] as? Int, 250)
        XCTAssertEqual(taps[0].count, 7, "同一鍵只補一次耗時")
        XCTAssertEqual(taps[0][5] as? Int, 23)
        XCTAssertEqual(taps[0][6] as? Int, 101)
        XCTAssertEqual(taps[1].count, 5)
        XCTAssertEqual(record["build"] as? String, "release")
        log.waitForPendingWrites()
        XCTAssertGreaterThan(log.byteCount, 0)
        XCTAssertNil(record["lm"], "沒設定語言模型開關時不寫")
    }

    func testRecordsMemoryFootprintAndLanguageModelSetting() throws {
        let log = TypingLog(fileURL: fileURL, isEnabled: true)
        log.isLanguageModelEnabled = true
        log.recordTap(keyID: "r2_c1_ㄅ", direction: "t", dx: 0, dy: 0, at: 1)
        log.recordCommit(kind: .commit, raw: "ㄅ", used: "ㄅ", output: "不", compositionEnded: true)
        log.isLanguageModelEnabled = false
        log.recordTap(keyID: "r2_c1_ㄅ", direction: "t", dx: 0, dy: 0, at: 2)
        log.recordCommit(kind: .commit, raw: "ㄅ", used: "ㄅ", output: "不", compositionEnded: true)

        let lines = try records(log)
        XCTAssertEqual(lines.map { $0["lm"] as? Bool }, [true, false])
        for record in lines {
            let memory = try XCTUnwrap(record["mem"] as? [Int])
            XCTAssertEqual(memory.count, 3)
            XCTAssertGreaterThan(memory[0], 0)
            XCTAssertGreaterThanOrEqual(memory[1], memory[0], "最高值不小於目前值")
            XCTAssertGreaterThan(memory[2], 0, "malloc 在用量")
        }
    }

    func testDisabledLogWritesNothing() throws {
        let log = TypingLog(fileURL: fileURL, isEnabled: false)
        log.recordTap(keyID: "r2_c1_ㄅ", direction: "t", dx: 0, dy: 0, at: 1)
        log.recordCommit(kind: .commit, raw: "ㄅ", used: "ㄅ", output: "不", compositionEnded: true)
        XCTAssertEqual(log.exportText(), "")
        XCTAssertEqual(log.byteCount, 0)
    }

    func testCompositionIDAdvancesOnlyWhenCompositionEnds() throws {
        let log = TypingLog(fileURL: fileURL, isEnabled: true)
        log.recordTap(keyID: "a", direction: "t", dx: 0, dy: 0, at: 1)
        log.noteAlternativeApplied()
        log.recordCommit(kind: .pick, raw: "ㄐㄧㄣ ㄊㄧㄢ", used: "ㄐㄧㄣ ㄊㄧㄢ", output: "今", rank: 0, compositionEnded: false)
        log.recordCommit(kind: .pick, raw: "ㄊㄧㄢ", used: "ㄊㄧㄢ", output: "天", rank: 0, top: "天", compositionEnded: true)
        log.recordTap(keyID: "b", direction: "t", dx: 0, dy: 0, at: 2)
        log.recordCommit(kind: .abandon, raw: "ㄅ", used: "ㄅ", output: "", compositionEnded: true)

        let lines = try records(log)
        XCTAssertEqual(lines.map { $0["cid"] as? Int }, [0, 0, 1])
        XCTAssertEqual(lines.map { $0["alt"] as? Bool }, [true, true, false])
        XCTAssertNil(lines[1]["top"], "點第 1 候選時不重複記 top")
    }

    /// 組字之間直接輸入的標點與換行記在下一筆的 `pre`（只留標點、最後 8 個），寫入後清空
    func testDirectPunctuationIsRecordedOnNextRecord() throws {
        let log = TypingLog(fileURL: fileURL, isEnabled: true)
        log.recordTap(keyID: "a", direction: "t", dx: 0, dy: 0, at: 1)
        log.recordCommit(kind: .commit, raw: "ㄏㄠ", used: "ㄏㄠˇ", output: "好", compositionEnded: true)
        log.noteDirectText("。")
        log.noteDirectText("abc 1")
        log.noteDirectText("\n")
        log.recordTap(keyID: "b", direction: "t", dx: 0, dy: 0, at: 2)
        log.recordCommit(kind: .commit, raw: "ㄨㄛ", used: "ㄨㄛˇ", output: "我", compositionEnded: true)
        log.noteDirectText("，，，，，，，，！")
        log.recordTap(keyID: "c", direction: "t", dx: 0, dy: 0, at: 3)
        log.recordCommit(kind: .commit, raw: "ㄋㄧ", used: "ㄋㄧˇ", output: "你", compositionEnded: true)
        log.recordTap(keyID: "d", direction: "t", dx: 0, dy: 0, at: 4)
        log.recordCommit(kind: .commit, raw: "ㄊㄚ", used: "ㄊㄚ", output: "他", compositionEnded: true)

        let lines = try records(log)
        XCTAssertEqual(lines.map { $0["pre"] as? String }, [nil, "。\n", "，，，，，，，！", nil])

        log.noteDirectText("。")
        log.isEnabled = false
        log.isEnabled = true
        log.recordTap(keyID: "e", direction: "t", dx: 0, dy: 0, at: 5)
        log.recordCommit(kind: .commit, raw: "ㄧ", used: "ㄧ", output: "一", compositionEnded: true)
        XCTAssertNil(try records(log).last?["pre"], "關閉紀錄時丟掉未寫入的標點")
    }

    func testClearRemovesFileAndResetsSize() {
        let log = TypingLog(fileURL: fileURL, isEnabled: true)
        log.recordTap(keyID: "a", direction: "t", dx: 0, dy: 0, at: 1)
        log.recordCommit(kind: .commit, raw: "ㄅ", used: "ㄅ", output: "不", compositionEnded: true)
        log.clear()
        XCTAssertEqual(log.byteCount, 0)
        XCTAssertEqual(log.exportText(), "")
        XCTAssertEqual(TypingLog(fileURL: fileURL, isEnabled: true).byteCount, 0)
    }

    func testSizeIsRestoredFromExistingFile() {
        let log = TypingLog(fileURL: fileURL, isEnabled: true)
        log.recordTap(keyID: "a", direction: "t", dx: 0, dy: 0, at: 1)
        log.recordCommit(kind: .commit, raw: "ㄅ", used: "ㄅ", output: "不", compositionEnded: true)
        log.waitForPendingWrites()
        XCTAssertEqual(TypingLog(fileURL: fileURL, isEnabled: false).byteCount, log.byteCount)
    }

    func testOldestRecordsAreTrimmedWhenOverCapacity() throws {
        let log = TypingLog(fileURL: fileURL, isEnabled: true, capacity: 1_000)
        for index in 0..<20 {
            log.recordTap(keyID: "k\(index)", direction: "t", dx: 0, dy: 0, at: Double(index))
            log.recordCommit(kind: .commit, raw: "ㄅ", used: "ㄅ", output: "\(index)", compositionEnded: true)
        }
        log.waitForPendingWrites()
        XCTAssertLessThanOrEqual(log.byteCount, 1_000)
        let outputs = try records(log).compactMap { $0["out"] as? String }
        XCTAssertEqual(outputs.last, "19", "保留最新的紀錄")
        XCTAssertFalse(outputs.contains("0"), "最舊的紀錄被刪除")
        XCTAssertEqual(log.byteCount, log.exportText().utf8.count)
    }
}
