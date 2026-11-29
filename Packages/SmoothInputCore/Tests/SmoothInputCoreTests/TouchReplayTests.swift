import Foundation
import XCTest
@testable import SmoothInputCore

/// 觸控各機適應（第 3 步）的實機紀錄重播：依時間順序重打每次組字（含觸點），比較模型開／關的第 1 候選正確率。
///
/// 資料由 `tools/typing_log_to_touch_replay.py` 產生，含個人打字內容，放在 repo 外；未設定 `TOUCH_REPLAY_FILE` 時略過。
/// 重播時以送出文字模擬使用者選字（整句候選優先，否則逐段選最長的相符候選），讓使用者學習與觸控模型都照實際流程累積。
/// 報告寫到 `TOUCH_REPLAY_REPORT`（預設 ~/SmoothInputData/analysis/touch_replay_report.txt）。
/// 參數實驗：`TOUCH_WEIGHT`、`TOUCH_REF`、`TOUCH_SIGMA_X`、`TOUCH_SIGMA_Y`、`TOUCH_MIN_SAMPLES`、`TOUCH_STRONGEST`。
/// `REPLAY_CONTEXT_GAP`＝秒數：與前一次組字相隔超過此值時清空前文（近似實機換欄位／新訊息，同離線實驗的 120 秒）；
/// `TOUCH_REPLAY_SKIP_OFF`：略過觸控模型關閉的那一輪（只比較其他開關時省一半時間）。
final class TouchReplayTests: XCTestCase {
    private struct ReplayCase {
        let timestamp: Int
        let keys: [String]
        let touches: [TouchPoint?]
        let expected: String
    }

    private struct Outcome {
        var correct: [Bool] = []
        var outputs: [String] = []
        var keyLatencies: [Double] = []
    }

    func testTouchReplay() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["TOUCH_REPLAY_FILE"] else {
            throw XCTSkip("未設定 TOUCH_REPLAY_FILE")
        }
        let cases = try Self.load(URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        var config = TouchKeyModel.Config()
        if let v = env["TOUCH_WEIGHT"].flatMap(Double.init) { config.weight = v }
        if let v = env["TOUCH_REF"].flatMap(Double.init) { config.referenceLogRatio = v }
        if let v = env["TOUCH_SIGMA_X"].flatMap(Double.init) { config.sigmaX = v }
        if let v = env["TOUCH_SIGMA_Y"].flatMap(Double.init) { config.sigmaY = v }
        if let v = env["TOUCH_MIN_SAMPLES"].flatMap(Double.init) { config.minSamples = v }
        if let v = env["TOUCH_STRONGEST"].flatMap(Double.init) { config.strongestCost = v }

        let lexicon = try LexiconStore.sharedDefault()
        var finalModel: TouchKeyModel?
        let on = replay(cases, lexicon: lexicon, model: TouchKeyModel(config: config), finalModel: &finalModel)
        let off = env["TOUCH_REPLAY_SKIP_OFF"] == nil ? replay(cases, lexicon: lexicon, model: nil) : on

        var report: [String] = []
        func print(_ line: String) { report.append(line) }
        defer {
            let output = env["TOUCH_REPLAY_REPORT"].map { ($0 as NSString).expandingTildeInPath }
                ?? (NSHomeDirectory() as NSString).appendingPathComponent("SmoothInputData/analysis/touch_replay_report.txt")
            try? report.joined(separator: "\n").write(toFile: output, atomically: true, encoding: .utf8)
        }
        let n = cases.count
        let offHits = off.correct.filter { $0 }.count
        let onHits = on.correct.filter { $0 }.count
        var fixed: [String] = []
        var broken: [String] = []
        for index in cases.indices where off.correct[index] != on.correct[index] {
            let line = "  \(cases[index].keys.joined())\t預期 \(cases[index].expected)\t關 \(off.outputs[index])\t開 \(on.outputs[index])"
            if on.correct[index] { fixed.append(line) } else { broken.append(line) }
        }
        func pct(_ x: Int) -> String { String(format: "%.2f%%", Double(x) * 100 / Double(max(n, 1))) }
        func latency(_ xs: [Double]) -> String {
            let sorted = xs.sorted()
            let p = { (q: Double) in sorted[min(sorted.count - 1, Int(Double(sorted.count) * q))] }
            return String(format: "p50 %.2f／p95 %.2f／p99 %.2f ms", p(0.5), p(0.95), p(0.99))
        }
        print("觸控重播：\(n) 次組字；參數 weight \(config.weight)、ref \(config.referenceLogRatio)、σ \(config.sigmaX)/\(config.sigmaY)、minSamples \(config.minSamples)、strongest \(config.strongestCost)")
        print("  第 1 候選正確：關 \(offHits)（\(pct(offHits))）→ 開 \(onHits)（\(pct(onHits))）；修好 \(fixed.count)、改壞 \(broken.count)")
        print("  逐鍵延遲：關 \(latency(off.keyLatencies))；開 \(latency(on.keyLatencies))")
        if let finalModel {
            let learned = finalModel.stats.filter { $0.value.count >= config.minSamples }
                .sorted { abs($0.value.meanX) > abs($1.value.meanX) }
                .prefix(8)
                .map { String(format: "%@ (%.2f, %.2f) n=%.0f", $0.key, $0.value.meanX, $0.value.meanY, $0.value.count) }
            print("  偏移最大的鍵：\(learned.joined(separator: "；"))")
        }
        if let dump = env["TOUCH_REPLAY_DUMP"] {
            let lines = cases.indices.map { "\(cases[$0].keys.joined())\t\(cases[$0].expected)\t\(on.outputs[$0])" }
            try? lines.joined(separator: "\n").write(toFile: (dump as NSString).expandingTildeInPath, atomically: true, encoding: .utf8)
        }
        print("修好：\n" + fixed.prefix(40).joined(separator: "\n"))
        print("改壞：\n" + broken.prefix(40).joined(separator: "\n"))
    }

    private func replay(_ cases: [ReplayCase], lexicon: LexiconStore, model: TouchKeyModel?) -> Outcome {
        var unused: TouchKeyModel?
        return replay(cases, lexicon: lexicon, model: model, finalModel: &unused)
    }

    private func replay(
        _ cases: [ReplayCase], lexicon: LexiconStore, model: TouchKeyModel?, finalModel: inout TouchKeyModel?
    ) -> Outcome {
        let controller = InputSessionController(lexicon: lexicon, learningStore: UserLearningStore())
        controller.touchModel = model
        // EVAL_NO_RERANK：關閉語言模型選字，作為對照
        controller.isNeuralRerankEnabled = ProcessInfo.processInfo.environment["EVAL_NO_RERANK"] == nil
        // CONTEXT_MARGIN：照打優先下改採修正讀音的門檻（實驗用，見 `KeyEditCosts.contextMargin`）
        if let v = ProcessInfo.processInfo.environment["CONTEXT_MARGIN"].flatMap(Double.init) {
            controller.keyEditCosts.contextMargin = v
        }
        let clock = ContinuousClock()
        var outcome = Outcome()
        let contextGap = ProcessInfo.processInfo.environment["REPLAY_CONTEXT_GAP"].flatMap(Int.init)
        var lastTimestamp: Int?
        for replayCase in cases {
            controller.resetComposing()
            if let contextGap, let last = lastTimestamp,
               replayCase.timestamp - last > contextGap || replayCase.timestamp < last {
                controller.replaceCommittedHistory(with: nil)
            }
            lastTimestamp = replayCase.timestamp
            for (key, touch) in zip(replayCase.keys, replayCase.touches) {
                let start = clock.now
                if key == "ˉ" {
                    controller.handle(.spaceOrFirstTone)
                } else {
                    controller.handle(.decode(key), touch: touch)
                }
                let elapsed = (clock.now - start).components
                outcome.keyLatencies.append(Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15)
            }
            let top = controller.candidates.first?.surface ?? ""
            outcome.outputs.append(top)
            outcome.correct.append(top == replayCase.expected)
            simulateSelection(controller, expected: replayCase.expected)
        }
        finalModel = controller.touchModel
        return outcome
    }

    /// 以送出文字模擬使用者選字：整句相符的候選優先，否則選最長、且是剩餘文字開頭的候選
    private func simulateSelection(_ controller: InputSessionController, expected: String) {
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
        controller.resetComposing()
        controller.clearAssociatedCandidates()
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
