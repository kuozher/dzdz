import Foundation
import XCTest
@testable import SmoothInputCore

/// 逐鍵延遲剖析：重打實機紀錄（`tools/typing_log_to_touch_replay.py` 的輸出），依「第幾鍵」分組，
/// 分開量「按鍵處理（解碼＋同步引擎）」與「候選計算」，對應實機紀錄的「解碼」「候選計算」分段。
///
/// 資料含個人打字內容，放在 repo 外；未設定 `LATENCY_REPLAY_FILE` 時略過。
///     LATENCY_REPLAY_FILE=~/SmoothInputData/touch_replay.tsv swift test -c release -Xswiftc -enable-testing \
///         --filter LatencyProfileTests
/// `LATENCY_BIGRAM_FILE`／`LATENCY_BIGRAM`：改用指定的 bigram 檔與加成。
/// `LATENCY_MIN_KEYS`：只重打按鍵數不少於此值的組字（預設 0）；`LATENCY_LIMIT`：最多幾次組字。
/// `LATENCY_TOUCH=1`：連同觸點座標重打（實機按鍵都帶觸點，會走觸控容錯）。
/// `LATENCY_CONTEXT=1`：每次組字前以先前送出文字（最後 40 字）當前文，語言模型選字才會運作；
/// `EVAL_NO_RERANK=1`：關閉語言模型選字（對照）。
final class LatencyProfileTests: XCTestCase {
    func testLatencyProfile() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["LATENCY_REPLAY_FILE"] else {
            throw XCTSkip("未設定 LATENCY_REPLAY_FILE")
        }
        let minKeys = env["LATENCY_MIN_KEYS"].flatMap(Int.init) ?? 0
        let limit = env["LATENCY_LIMIT"].flatMap(Int.init) ?? Int.max
        let text = try String(contentsOfFile: (path as NSString).expandingTildeInPath, encoding: .utf8)
        let useTouch = env["LATENCY_TOUCH"] != nil
        var expecteds: [String] = []
        let cases: [[(key: String, touch: TouchPoint?)]] = text.split(separator: "\n").dropFirst().compactMap { line in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 4 else { return nil }
            let keys = fields[1].split(separator: " ").map(String.init)
            let touches: [TouchPoint?] = fields[2].split(separator: " ").map { item in
                let parts = item.split(separator: ",").compactMap { Double($0) }
                return useTouch && parts.count == 2 ? TouchPoint(dx: parts[0], dy: parts[1]) : nil
            }
            guard keys.count >= minKeys else { return nil }
            expecteds.append(String(fields[3]))
            return keys.enumerated().map { ($1, $0 < touches.count ? touches[$0] : nil) }
        }.prefix(limit).map { $0 }

        let lexicon = try LexiconStore.sharedDefault()
        // LATENCY_BIGRAM_FILE：改用指定的 bigram.bin（LATENCY_BIGRAM 為加成），比較不同 bigram 的延遲
        let bigram = env["LATENCY_BIGRAM_FILE"].map {
            BigramModel.load(fileURL: URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath),
                             boost: env["LATENCY_BIGRAM"].flatMap(Double.init))
        } ?? BigramModel.sharedDefault()
        let controller = InputSessionController(lexicon: lexicon, learningStore: UserLearningStore(), bigram: bigram)
        controller.isNeuralRerankEnabled = env["EVAL_NO_RERANK"] == nil
        let useContext = env["LATENCY_CONTEXT"] != nil
        var history = ""
        let clock = ContinuousClock()
        func ms(_ d: Duration) -> Double {
            Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
        }
        // 依第幾鍵分組（0–4、5–9…、30+）
        var handleByBucket: [Int: [Double]] = [:]
        var candidatesByBucket: [Int: [Double]] = [:]
        for (caseIndex, keys) in cases.enumerated() {
            controller.resetComposing()
            controller.clearAssociatedCandidates()
            if useContext {
                controller.replaceCommittedHistory(with: String(history.suffix(40)))
                history += expecteds[caseIndex]
            }
            for (index, item) in keys.enumerated() {
                let t0 = clock.now
                if item.key == "ˉ" {
                    controller.handle(.spaceOrFirstTone)
                } else {
                    controller.handle(.decode(item.key), touch: item.touch)
                }
                let t1 = clock.now
                _ = controller.candidates
                let t2 = clock.now
                let bucket = min(index / 5 * 5, 30)
                handleByBucket[bucket, default: []].append(ms(t1 - t0))
                candidatesByBucket[bucket, default: []].append(ms(t2 - t1))
            }
        }

        func p(_ xs: [Double], _ q: Double) -> Double {
            let s = xs.sorted()
            return s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count) * q))]
        }
        var lines = ["延遲剖析：\(cases.count) 次組字（按鍵數 ≥ \(minKeys)）；前文 \(useContext ? "有" : "無")、"
                     + "語言模型選字 \(controller.isNeuralRerankEnabled ? "開" : "關")；單位 ms，p50/p95"]
        let all = handleByBucket.values.flatMap { $0 }
        let allCand = candidatesByBucket.values.flatMap { $0 }
        lines.append(String(format: "  全部：按鍵處理 %.2f/%.2f；候選計算 %.2f/%.2f；鍵數 %d",
                            p(all, 0.5), p(all, 0.95), p(allCand, 0.5), p(allCand, 0.95), all.count))
        for bucket in handleByBucket.keys.sorted() {
            let h = handleByBucket[bucket]!, c = candidatesByBucket[bucket]!
            lines.append(String(format: "  第 %2d 鍵起：按鍵處理 %.2f/%.2f；候選計算 %.2f/%.2f（%d 鍵）",
                                bucket + 1, p(h, 0.5), p(h, 0.95), p(c, 0.5), p(c, 0.95), h.count))
        }
        // 拆開：按鍵層級解碼器（KeyLatticeDecoder.resolve）與選字引擎整句解碼（GramambularEngine），各自獨立實例逐鍵重打
        if env["LATENCY_SPLIT"] != nil {
            let decoder = KeyLatticeDecoder(lexicon: lexicon)
            var engine = GramambularEngine(lexicon: lexicon, learningStore: UserLearningStore(), bigram: BigramModel.sharedDefault())
            var decoderByBucket: [Int: [Double]] = [:]
            var engineByBucket: [Int: [Double]] = [:]
            for keys in cases {
                engine.clear()
                for end in 1...keys.count {
                    let prefix = keys[0..<end].map(\.key)
                    let t0 = clock.now
                    let resolved = decoder.resolve(keys: prefix)
                    let syllables = decoder.syllables(for: resolved.best, keys: prefix)
                    let t1 = clock.now
                    engine.setUnits(syllables.map(CompositionUnit.syllable))
                    engine.prepareComposedSegments()
                    let t2 = clock.now
                    let bucket = min((end - 1) / 5 * 5, 30)
                    decoderByBucket[bucket, default: []].append(ms(t1 - t0))
                    engineByBucket[bucket, default: []].append(ms(t2 - t1))
                }
            }
            lines.append("拆開（獨立實例）：")
            for bucket in decoderByBucket.keys.sorted() {
                let d = decoderByBucket[bucket]!, e = engineByBucket[bucket]!
                lines.append(String(format: "  第 %2d 鍵起：按鍵解碼器 %.2f/%.2f；引擎整句 %.2f/%.2f",
                                    bucket + 1, p(d, 0.5), p(d, 0.95), p(e, 0.5), p(e, 0.95)))
            }
        }
        let report = lines.joined(separator: "\n")
        print(report)
        if let out = env["LATENCY_REPORT"] {
            try? report.write(toFile: (out as NSString).expandingTildeInPath, atomically: true, encoding: .utf8)
        }
    }
}
