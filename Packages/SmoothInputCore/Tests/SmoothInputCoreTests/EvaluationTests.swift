import Foundation
import XCTest
@testable import SmoothInputCore

/// 候選品質評測：讀取 `eval/zhuyin_eval.tsv`，以與真實打字相同的路徑
/// （`InputSessionController.handle(_:)`）逐案餵入按鍵，統計各類別 top-1/3/10 與延遲。
///
/// - 若任一類別 top-1 比 `eval/baseline.json` 低超過 1 個百分點則失敗。
/// - 設定環境變數 `EVAL_UPDATE_BASELINE=1` 可用目前結果覆寫 baseline。
/// - 報告寫入 `eval/reports/latest.json`。
/// - 另讀取 `eval/real_sentences.tsv`（Common Voice 真人句子，`real_dev` 調參用、`real_test` 最後確認用），
///   以及 `eval/abbrev_eval.tsv`（簡拼片語：abbrev_initial／vowel／mixed 調參用、abbrev_test 最後確認用）、
///   `eval/abbrev_naer_eval.tsv`（abbrev_naer：答案取國教院詞頻，與 twngrams 無關的獨立檢查），
///   `eval/abbrev_ambiguous_eval.tsv`（abbrev_fullread：按鍵本身是完整讀音；abbrev_merge：相鄰按鍵會合成音節；看 top-5），
///   `eval/context_dev_eval.tsv`（context_dev：real_dev 句拆出的有前文單詞題，`tools/neural_lm/context_eval.py` 產生），
///   都不計入 ALL，讓既有整體數字可前後比較。`EVAL_CATEGORIES=real_dev,sentence` 只跑指定類別（調參加速）。
/// - real_test、abbrev_test 已被看過多次（11/17～11/21 調參時反覆檢視），不再是乾淨的測試集：預設不跑，
///   `EVAL_INCLUDE_TEST=1` 或 `EVAL_CATEGORIES` 指定時才跑。
/// - `top1Commit`（嚴格）：只看按標點直接送出的文字是否正確。舊的 `top1` 在組字結果錯、但候選列第 1 個對時也算對，
///   量不出「畫面第 1 個與送出不同」；判斷改善以 `top1Commit` 為準，`top1` 保留供與歷史數字比較。
/// - 閘門（與 `eval/baseline.json` 比）：各類別 top1 與 top1Commit 退步不超過 1 個百分點；
///   照打正確的類別（`cleanCategories`）誤修正率增加不超過 0.5 個百分點。
/// - 誤修正率（`autocorrect%`）：結果採用的讀音與實際按鍵不同的比例；在照打正確的類別（exact、base_tone、sentence、real_*）即為改壞的比例。
///   失敗清單標註 `cause`：`reading`（讀音被改）或 `homophone`（讀音沒變、選錯字）。
/// - 異體字（臺／台等日常互通字形）評分時視為相同。逐鍵延遲另列 p50／p95／p99（`swift test -c release` 量 release 建置）。
/// - 各案彼此獨立，預設平行執行（約快 4 倍）；平行時 CPU 互搶，延遲欄位偏高且不可與序列結果比較，
///   要看延遲請設 `EVAL_SERIAL=1`（release 建置）。
/// - bigram 一律開啟（內建 bigram.bin）。
final class EvaluationTests: XCTestCase {
    private struct EvalCase {
        let id: String
        let category: String
        let keys: String
        let expected: String
        let note: String
        /// 前文（游標前已送出的文字，第 6 欄，可省略）
        var context: String = ""
    }

    private struct CaseResult {
        let evalCase: EvalCase
        let top1Text: String
        /// 預期答案在候選清單中的名次（1 起算）；不在清單中為 nil
        let rank: Int?
        let latencyMs: Double
        /// 結束時採用的讀音與實際按鍵不同（被自動修正）
        let readingChanged: Bool
        /// 每次按鍵 `handle` 的耗時
        let keyLatenciesMs: [Double]
        /// 按標點直接送出的文字（含長句自動送出的前段）
        let commitText: String
    }

    /// 評分時視為相同的異體字（臺灣日常互通字形；左為詞庫可能出的字形，右為慣用字形）
    private static let variantCharacters: [Character: Character] = [
        "臺": "台", "汙": "污", "裏": "裡", "着": "著", "綫": "線", "麪": "麵", "峯": "峰"
    ]

    private static func normalizeVariants(_ text: String) -> String {
        String(text.map { variantCharacters[$0] ?? $0 }).replacingOccurrences(of: "充份", with: "充分")
    }

    /// top-1 容許的退步幅度（百分點）
    private let allowedTop1Drop = 1.0
    /// 照打正確的類別：讀音被改就是改壞，誤修正率不得上升超過 `allowedAutocorrectRise`
    private static let cleanCategories = ["exact", "base_tone", "sentence", "real_dev", "context_dev"]
    private let allowedAutocorrectRise = 0.5
    /// 已被看過多次、預設不跑的類別
    private static let heldOutCategories: Set<String> = ["real_test", "abbrev_test"]

    private var repoRoot: URL {
        // <root>/Packages/SmoothInputCore/Tests/SmoothInputCoreTests/EvaluationTests.swift
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url
    }

    /// 不計入 ALL 的類別：真實句子、簡拼片語（`eval/abbrev_eval.tsv`，由 `tools/build_abbrev_eval.py` 產生）
    private static let realSentenceCategories = ["real_dev", "real_test", "context_dev",
                                                 "abbrev_initial", "abbrev_vowel", "abbrev_mixed", "abbrev_test", "abbrev_naer",
                                                 "abbrev_fullread", "abbrev_merge"]

    private func loadCases() throws -> [EvalCase] {
        var cases: [EvalCase] = []
        // EVAL_EXTRA_FILE：額外的實驗評測檔（絕對路徑），其類別不計入 ALL 也不比對 baseline
        let extra = ProcessInfo.processInfo.environment["EVAL_EXTRA_FILE"].map { URL(fileURLWithPath: $0) }
        for url in [repoRoot.appendingPathComponent("eval/zhuyin_eval.tsv"),
                    repoRoot.appendingPathComponent("eval/real_sentences.tsv"),
                    repoRoot.appendingPathComponent("eval/abbrev_eval.tsv"),
                    repoRoot.appendingPathComponent("eval/abbrev_naer_eval.tsv"),
                    repoRoot.appendingPathComponent("eval/abbrev_ambiguous_eval.tsv"),
                    repoRoot.appendingPathComponent("eval/context_dev_eval.tsv")] + (extra.map { [$0] } ?? []) {
            let text = try String(contentsOf: url, encoding: .utf8)
            for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: true).enumerated() {
                if index == 0 { continue } // 標題列
                let cols = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                guard cols.count >= 4 else { continue }
                cases.append(EvalCase(
                    id: cols[0], category: cols[1], keys: cols[2], expected: cols[3],
                    note: cols.count > 4 ? cols[4] : "",
                    context: cols.count > 5 ? cols[5] : ""
                ))
            }
        }
        if let only = ProcessInfo.processInfo.environment["EVAL_CATEGORIES"] {
            let wanted = Set(only.split(separator: ",").map(String.init))
            cases = cases.filter { wanted.contains($0.category) }
        } else if ProcessInfo.processInfo.environment["EVAL_INCLUDE_TEST"] != "1" {
            cases = cases.filter { !Self.heldOutCategories.contains($0.category) }
        }
        return cases
    }

    /// 與真實打字相同：`ˉ` 代表空白鍵（一聲），ASCII 英數字元代表上下滑輸出（`.commit`），其餘注音符號走 `.decode`。
    private static func run(_ evalCase: EvalCase, lexicon: LexiconStore) -> CaseResult {
        let clock = ContinuousClock()
        let start = clock.now
        let controller = InputSessionController(
            lexicon: lexicon, learningStore: UserLearningStore(), bigram: BigramModel.sharedDefault()
        )
        // EVAL_NO_CONTEXT：關閉選字參考前文（含長句自動送出前段後的前文），作為對照
        controller.isPrecedingContextEnabled = ProcessInfo.processInfo.environment["EVAL_NO_CONTEXT"] == nil
        // EVAL_NO_RERANK：關閉語言模型選字，作為對照
        controller.isNeuralRerankEnabled = ProcessInfo.processInfo.environment["EVAL_NO_RERANK"] == nil
        // CONTEXT_MARGIN：照打優先下改採修正讀音的門檻（實驗用，見 `KeyEditCosts.contextMargin`）
        if let v = ProcessInfo.processInfo.environment["CONTEXT_MARGIN"].flatMap(Double.init) {
            controller.keyEditCosts.contextMargin = v
        }
        if !evalCase.context.isEmpty { controller.replaceCommittedHistory(with: evalCase.context) }
        // 長句超過組字上限時，控制器會自動送出穩定的前段；送出的文字也算在結果裡
        var committed = ""
        var keyLatencies: [Double] = []
        for ch in evalCase.keys {
            let keyStart = clock.now
            defer {
                let comps = (clock.now - keyStart).components
                keyLatencies.append(Double(comps.seconds) * 1000 + Double(comps.attoseconds) / 1e15)
            }
            let effect = controller.handle(TestKeys.action(for: ch, literal: .asciiAlphanumeric))
            if case .insertText(let text) = effect { committed += text }
        }
        let top1 = Self.normalizeVariants(committed + controller.composedPreviewText)
        let surfaces = controller.candidates.map { Self.normalizeVariants(committed + $0.surface) }
        let expected = Self.normalizeVariants(evalCase.expected)
        let readingChanged = controller.isReadingAutoCorrected
        // 按標點直接送出（最後才做：會清空組字區）
        var sent = ""
        if controller.isComposing, case .insertText(let text) = controller.handle(.commit("，")) {
            sent = String(text.dropLast())
        }
        let commitText = Self.normalizeVariants(committed + sent)
        let elapsed = clock.now - start
        let comps = elapsed.components
        let ms = Double(comps.seconds) * 1000 + Double(comps.attoseconds) / 1e15

        var rank: Int?
        if top1 == expected {
            rank = 1
        } else if let idx = surfaces.firstIndex(of: expected) {
            // 整句結果不在清單中時，top-1 仍以組字結果為準；其餘以清單名次計
            rank = idx + 1
        }
        return CaseResult(
            evalCase: evalCase, top1Text: top1, rank: rank, latencyMs: ms,
            readingChanged: readingChanged, keyLatenciesMs: keyLatencies, commitText: commitText
        )
    }

    /// 平行執行時各案結果的存放處（各索引只寫一次）
    private final class ResultSlots: @unchecked Sendable {
        // `@unchecked Sendable`：以 `lock` 保護
        private let lock = NSLock()
        private var storage: [CaseResult?]
        init(count: Int) { storage = Array(repeating: nil, count: count) }
        func set(_ index: Int, _ value: CaseResult) {
            lock.lock(); defer { lock.unlock() }
            storage[index] = value
        }
        var values: [CaseResult] {
            lock.lock(); defer { lock.unlock() }
            return storage.map { $0! }
        }
    }

    private func round2(_ v: Double) -> Double { (v * 100).rounded() / 100 }

    private func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let idx = min(sorted.count - 1, Int((Double(sorted.count) * p).rounded(.up)) - 1)
        return sorted[max(0, idx)]
    }

    private func summarize(_ results: [CaseResult]) -> [String: Any] {
        let n = Double(max(1, results.count)) // 只跑部分類別時 ALL 可能為空，避免 NaN 讓報告寫不出來
        let top1 = results.filter { $0.rank == 1 }.count
        let top1Commit = results.filter { $0.commitText == Self.normalizeVariants($0.evalCase.expected) }.count
        let top3 = results.filter { ($0.rank ?? 99) <= 3 }.count
        let top5 = results.filter { ($0.rank ?? 99) <= 5 }.count
        let top10 = results.filter { ($0.rank ?? 99) <= 10 }.count
        let lat = results.map(\.latencyMs).sorted()
        let mean = lat.reduce(0, +) / max(1, n)
        let keyLat = results.flatMap(\.keyLatenciesMs).sorted()
        let changed = results.filter(\.readingChanged).count
        let failed = results.filter { $0.rank != 1 }
        return [
            "autocorrectRate": round2(Double(changed) / n * 100),
            "failuresReadingChanged": failed.filter(\.readingChanged).count,
            "failuresHomophone": failed.filter { !$0.readingChanged }.count,
            "keyLatencyP50Ms": round2(percentile(keyLat, 0.50)),
            "keyLatencyP95Ms": round2(percentile(keyLat, 0.95)),
            "keyLatencyP99Ms": round2(percentile(keyLat, 0.99)),
            "keyLatencyMaxMs": round2(keyLat.last ?? 0),
            "count": results.count,
            "top1": round2(Double(top1) / n * 100),
            "top1Commit": round2(Double(top1Commit) / n * 100),
            "top3": round2(Double(top3) / n * 100),
            "top5": round2(Double(top5) / n * 100),
            "top10": round2(Double(top10) / n * 100),
            "latencyMeanMs": round2(mean),
            "latencyP95Ms": round2(percentile(lat, 0.95))
        ]
    }

    func testCandidateQualityAgainstBaseline() throws {
        let cases = try loadCases()
        XCTAssertGreaterThan(cases.count, 0, "評測集為空：請先執行 python3 -I tools/build_eval_set.py")
        let lexicon = try LexiconStore.loadBundled(includingAbbreviationPhrases: true)

        let serial = ProcessInfo.processInfo.environment["EVAL_SERIAL"] == "1"
        var results: [CaseResult]
        if serial {
            results = cases.map { Self.run($0, lexicon: lexicon) }
        } else {
            let slots = ResultSlots(count: cases.count)
            DispatchQueue.concurrentPerform(iterations: cases.count) { index in
                slots.set(index, Self.run(cases[index], lexicon: lexicon))
            }
            results = slots.values
        }
        print(serial ? "評測模式：序列（延遲可比較）" : "評測模式：平行（延遲欄位不可比較；看延遲請設 EVAL_SERIAL=1）")

        let knownCategories = ["exact", "abbrev", "tone_error", "phonetic", "missing_medial",
                               "spatial", "extra_key", "missing_key", "sentence", "base_tone", "mixed_latin"]
            + Self.realSentenceCategories
        var extraCategories: [String] = []
        for c in cases where !knownCategories.contains(c.category) && !extraCategories.contains(c.category) {
            extraCategories.append(c.category)
        }
        let categoryOrder = knownCategories + extraCategories
        var categories: [String: Any] = [:]
        var failures: [String: [[String: String]]] = [:]
        for cat in categoryOrder {
            let subset = results.filter { $0.evalCase.category == cat }
            guard !subset.isEmpty else { continue }
            categories[cat] = summarize(subset)
            failures[cat] = subset
                .filter { $0.rank != 1 }
                .map { r in [
                    "cause": r.readingChanged ? "reading" : "homophone",
                    "id": r.evalCase.id,
                    "keys": r.evalCase.keys,
                    "expected": r.evalCase.expected,
                    "got": r.top1Text,
                    "rank": r.rank.map(String.init) ?? "-",
                    "note": r.evalCase.note
                ] }
        }
        let overall = summarize(results.filter { knownCategories.contains($0.evalCase.category)
            && !Self.realSentenceCategories.contains($0.evalCase.category) })

        // 精簡表格
        var table = "\n類別              筆數   top1%  送出%   top3%   top5%  top10%  平均ms  p95ms 自動修正%  失敗:改讀音/選錯字  逐鍵p95/p99ms\n"
        func row(_ name: String, _ s: [String: Any]) -> String {
            String(
                format: "%@ %5d %7.2f %6.2f %7.2f %7.2f %7.2f %7.2f %6.2f %9.2f %8d/%-8d %7.2f/%.2f\n",
                name.padding(toLength: 16, withPad: " ", startingAt: 0) as NSString, s["count"] as! Int,
                s["top1"] as! Double, s["top1Commit"] as! Double, s["top3"] as! Double, s["top5"] as! Double, s["top10"] as! Double,
                s["latencyMeanMs"] as! Double, s["latencyP95Ms"] as! Double, s["autocorrectRate"] as! Double,
                s["failuresReadingChanged"] as! Int, s["failuresHomophone"] as! Int,
                s["keyLatencyP95Ms"] as! Double, s["keyLatencyP99Ms"] as! Double
            )
        }
        for cat in categoryOrder {
            guard let s = categories[cat] as? [String: Any] else { continue }
            table += row(cat, s)
        }
        table += row("ALL", overall)
        print(table)

        let evalDir = repoRoot.appendingPathComponent("eval")
        let reportDir = evalDir.appendingPathComponent("reports")
        try FileManager.default.createDirectory(at: reportDir, withIntermediateDirectories: true)
        let report: [String: Any] = [
            "categories": categories,
            "overall": overall,
            "failures": failures
        ]
        let opts: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try JSONSerialization.data(withJSONObject: report, options: opts)
            .write(to: reportDir.appendingPathComponent("latest.json"))

        // baseline 只保存各類別數字（不含失敗清單）
        let baselineURL = evalDir.appendingPathComponent("baseline.json")
        let baselineDoc: [String: Any] = ["categories": categories, "overall": overall]
        if ProcessInfo.processInfo.environment["EVAL_UPDATE_BASELINE"] == "1" {
            try JSONSerialization.data(withJSONObject: baselineDoc, options: opts).write(to: baselineURL)
            print("已更新 baseline：\(baselineURL.path)")
            return
        }

        guard let data = try? Data(contentsOf: baselineURL),
              let baseline = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let baseCats = baseline["categories"] as? [String: [String: Any]] else {
            XCTFail("找不到 eval/baseline.json；請以 EVAL_UPDATE_BASELINE=1 產生")
            return
        }
        for cat in categories.keys.sorted() where baseCats[cat] == nil && !extraCategories.contains(cat) {
            XCTFail("類別 \(cat) 不在 eval/baseline.json；請確認數字後以 EVAL_UPDATE_BASELINE=1 更新基準線")
        }
        let ran = Set(cases.map(\.category))
        for (cat, base) in baseCats {
            guard let baseTop1 = (base["top1"] as? NSNumber)?.doubleValue else { continue }
            guard let current = categories[cat] as? [String: Any],
                  let top1 = current["top1"] as? Double else {
                // 預設不跑的類別、或以 EVAL_CATEGORIES 只跑部分類別時不算缺席
                if !ran.isEmpty && (Self.heldOutCategories.contains(cat)
                    || ProcessInfo.processInfo.environment["EVAL_CATEGORIES"] != nil) { continue }
                XCTFail("類別 \(cat) 在本次評測中缺席")
                continue
            }
            XCTAssertGreaterThanOrEqual(
                top1, baseTop1 - allowedTop1Drop,
                "類別 \(cat) top-1 由 \(baseTop1)% 退步至 \(top1)%，超過 \(allowedTop1Drop) 個百分點"
            )
            if let baseCommit = (base["top1Commit"] as? NSNumber)?.doubleValue, let commit = current["top1Commit"] as? Double {
                XCTAssertGreaterThanOrEqual(
                    commit, baseCommit - allowedTop1Drop,
                    "類別 \(cat) 送出正確率由 \(baseCommit)% 退步至 \(commit)%，超過 \(allowedTop1Drop) 個百分點"
                )
            }
            if Self.cleanCategories.contains(cat),
               let baseRate = (base["autocorrectRate"] as? NSNumber)?.doubleValue,
               let rate = current["autocorrectRate"] as? Double {
                XCTAssertLessThanOrEqual(
                    rate, baseRate + allowedAutocorrectRise,
                    "類別 \(cat) 誤修正率由 \(baseRate)% 升至 \(rate)%，超過 \(allowedAutocorrectRise) 個百分點"
                )
            }
        }
    }
}
