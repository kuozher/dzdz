import Foundation
import XCTest
@testable import SmoothInputCore

/// 選字歸因重播：依時間順序重打實機紀錄（`typing_log_to_touch_replay.py` 的輸出），逐筆輸出第 1 候選、答案排名，
/// 以及關掉語言模型、關掉學習時的第 1 候選，供 `tools/miss_attribution.py` 分類每一次選錯的原因。
///
/// 資料含個人打字內容，放在 repo 外；未設定 `ATTRIB_REPLAY_FILE` 時略過。
/// 輸出 `ATTRIB_DUMP`（預設 ~/SmoothInputData/analysis/miss_dump.tsv）。
/// 三輪重播各自累積學習與觸控模型（同實機流程）；`REPLAY_CONTEXT_GAP` 預設 120 秒（同觸控重播實驗）。
final class MissAttributionTests: XCTestCase {
    private struct ReplayCase {
        let timestamp: Int
        let keys: [String]
        let touches: [TouchPoint?]
        let expected: String
    }

    private struct Row {
        var top = ""
        var topReading = ""
        var rank = -1
        var candidateCount = 0
        var expectedReading = ""
        var reachable = false
        var replacedByLM = ""
    }

    func testMissAttributionDump() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["ATTRIB_REPLAY_FILE"] else { throw XCTSkip("未設定 ATTRIB_REPLAY_FILE") }
        let cases = try Self.load(URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        let lexicon = try LexiconStore.sharedDefault()
        let gap = env["REPLAY_CONTEXT_GAP"].flatMap(Int.init) ?? 120

        let full = replay(cases, lexicon: lexicon, neural: true, learning: true, contextGap: gap)
        let noLM = env["ATTRIB_SKIP_ABLATION"] == nil
            ? replay(cases, lexicon: lexicon, neural: false, learning: true, contextGap: gap) : full
        let noLearn = env["ATTRIB_SKIP_ABLATION"] == nil
            ? replay(cases, lexicon: lexicon, neural: true, learning: false, contextGap: gap) : full

        var lines = ["ts\tkeys\texpected\ttop\ttop_reading\trank\tn_cands\texpected_reading\treachable\tlm_replaced\ttop_nolm\ttop_nolearn"]
        for i in cases.indices {
            let c = cases[i], f = full[i]
            lines.append([String(c.timestamp), c.keys.joined(separator: " "), c.expected, f.top, f.topReading,
                          String(f.rank), String(f.candidateCount), f.expectedReading, f.reachable ? "1" : "0",
                          f.replacedByLM, noLM[i].top, noLearn[i].top].joined(separator: "\t"))
        }
        let output = env["ATTRIB_DUMP"].map { ($0 as NSString).expandingTildeInPath }
            ?? (NSHomeDirectory() as NSString).appendingPathComponent("SmoothInputData/analysis/miss_dump.tsv")
        try lines.joined(separator: "\n").write(toFile: output, atomically: true, encoding: .utf8)
        print("ATTRIB 組字 \(cases.count) 筆 → \(output)")
    }

    private func replay(_ cases: [ReplayCase], lexicon: LexiconStore, neural: Bool, learning: Bool, contextGap: Int) -> [Row] {
        let store = UserLearningStore()
        let controller = InputSessionController(lexicon: lexicon, learningStore: store)
        controller.touchModel = TouchKeyModel(config: TouchKeyModel.Config())
        controller.isNeuralRerankEnabled = neural
        var rows: [Row] = []
        var lastTimestamp: Int?
        for c in cases {
            controller.resetComposing()
            if let last = lastTimestamp, c.timestamp - last > contextGap || c.timestamp < last {
                controller.replaceCommittedHistory(with: nil)
            }
            lastTimestamp = c.timestamp
            if !learning { store.clear() }
            for (key, touch) in zip(c.keys, c.touches) {
                if key == "ˉ" { controller.handle(.spaceOrFirstTone) } else { controller.handle(.decode(key), touch: touch) }
            }
            let candidates = controller.candidates
            var row = Row()
            row.top = candidates.first?.surface ?? ""
            row.topReading = candidates.first?.reading ?? ""
            row.candidateCount = candidates.count
            if let index = candidates.firstIndex(where: { $0.surface == c.expected }) {
                row.rank = index
                row.expectedReading = candidates[index].reading
            }
            row.replacedByLM = controller.neuralRerankReplacedTop ?? ""
            row.reachable = simulateSelection(controller, expected: c.expected)
            rows.append(row)
        }
        return rows
    }

    /// 以送出文字模擬使用者選字（同 `TouchReplayTests`）；回傳是否完整選出答案
    private func simulateSelection(_ controller: InputSessionController, expected: String) -> Bool {
        var remaining = expected
        while controller.isComposing && !remaining.isEmpty {
            let candidates = controller.candidates
            let pick = candidates.first { $0.surface == remaining }
                ?? candidates.filter { remaining.hasPrefix($0.surface) && !$0.surface.isEmpty }
                    .max { $0.surface.count < $1.surface.count }
            guard let pick else { break }
            controller.selectCandidate(pick)
            remaining.removeFirst(pick.surface.count)
        }
        let ok = remaining.isEmpty
        controller.resetComposing()
        controller.clearAssociatedCandidates()
        return ok
    }

    private static func load(_ url: URL) throws -> [ReplayCase] {
        let text = try String(contentsOf: url, encoding: .utf8)
        return text.split(separator: "\n").dropFirst().compactMap { line in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 4 else { return nil }
            let keys = fields[1].split(separator: " ").map(String.init)
            let touches: [TouchPoint?] = fields[2].split(separator: " ").map { item in
                let parts = item.split(separator: ",").compactMap { Double($0) }
                return parts.count == 2 ? TouchPoint(dx: parts[0], dy: parts[1]) : nil
            }
            guard keys.count == touches.count else { return nil }
            return ReplayCase(timestamp: Int(fields[0]) ?? 0, keys: keys, touches: touches, expected: String(fields[3]))
        }
    }
}
