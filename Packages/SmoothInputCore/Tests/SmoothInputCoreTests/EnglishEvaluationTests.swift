import XCTest
@testable import SmoothInputCore

/// 英文拼字建議評測（`eval/english_eval.tsv`，產生器 `tools/build_english_eval.py`）。
///
/// - 指標：top-1／top-3（比對不分大小寫；原樣候選不算命中）、每次查詢延遲 p50／p95／max（毫秒）。
/// - 預設只跑 dev；`EVAL_SPLIT=test` 跑保留測試（每階段只看一次）。
/// - 基準線 `eval/english_baseline.json`：任一類別 top-1 或 top-3 掉超過 0.5 個百分點即失敗；
///   `EVAL_UPDATE_BASELINE=1` 以本次結果覆寫（確認數字後才用）。報告寫到 `eval/reports/english_latest.json`。
/// - 延遲請用 release：`swift test -c release -Xswiftc -enable-testing --filter EnglishEvaluationTests`
final class EnglishEvaluationTests: XCTestCase {
    private struct Case {
        let id, category, typed, expected: String
    }

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../..").standardized
    }

    /// 調參用：`EN_GRID=1` 時逐組參數只算 dev 的命中率並列出（不寫報告、不比基準線）
    func testEnglishParameterGrid() throws {
        guard ProcessInfo.processInfo.environment["EN_GRID"] == "1" else { return }
        let text = try String(contentsOf: repoRoot.appendingPathComponent("eval/english_eval.tsv"), encoding: .utf8)
        let cases = text.split(separator: "\n").compactMap { line -> Case? in
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard !line.hasPrefix("#"), f.count == 5, f[2] == "dev" else { return nil }
            return Case(id: f[0], category: f[1], typed: f[3], expected: f[4])
        }
        let lexicon = try XCTUnwrap(EnglishLexicon.loadBundled())
        var results: [(Double, String)] = []
        for edit in [3.0, 3.5, 4.0, 5.0] {
            for cp in [0.6, 1.0, 1.4] {
                for per in [0.0, 0.02, 0.04] {
                    for adj in [0.55, 0.7] {
                        var p = EnglishSuggestionEngine.Parameters()
                        p.editWeight = edit; p.completionPenalty = cp; p.completionPerLetter = per; p.adjacentSubstitution = adj
                        let engine = EnglishSuggestionEngine(lexicon: lexicon, parameters: p)
                        var hit: [String: (Int, Int)] = [:]
                        for c in cases {
                            let ranked = engine.suggestions(for: c.typed).filter { $0.kind != .literal }.map { $0.text.lowercased() }
                            let rank = ranked.firstIndex(of: c.expected.lowercased())
                            let ok = c.category == "en_prefix" ? (rank.map { $0 < 3 } ?? false) : rank == 0
                            let old = hit[c.category, default: (0, 0)]
                            hit[c.category] = (old.0 + (ok ? 1 : 0), old.1 + 1)
                        }
                        let rates = hit.mapValues { 100 * Double($0.0) / Double($0.1) }
                        let mean = rates.values.reduce(0, +) / Double(rates.count)
                        let line = String(format: "edit %.1f cp %.1f per %.2f adj %.2f | exact %.1f typo %.1f typo2 %.1f prefix3 %.1f | mean %.2f",
                                          edit, cp, per, adj, rates["en_exact"] ?? 0, rates["en_typo"] ?? 0, rates["en_typo2"] ?? 0, rates["en_prefix"] ?? 0, mean)
                        results.append((mean, line))
                    }
                }
            }
        }
        for (_, line) in results.sorted(by: { $0.0 > $1.0 }).prefix(15) { print(line) }
    }

    func testEnglishEvaluation() throws {
        let env = ProcessInfo.processInfo.environment
        let split = env["EVAL_SPLIT"] ?? "dev"
        let text = try String(contentsOf: repoRoot.appendingPathComponent("eval/english_eval.tsv"), encoding: .utf8)
        let cases = text.split(separator: "\n").compactMap { line -> Case? in
            guard !line.hasPrefix("#") else { return nil }
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count == 5, f[2] == split else { return nil }
            return Case(id: f[0], category: f[1], typed: f[3], expected: f[4])
        }
        XCTAssertFalse(cases.isEmpty)
        let lexicon = try XCTUnwrap(EnglishLexicon.loadBundled(), "english.bin 未打包")
        let engine = EnglishSuggestionEngine(lexicon: lexicon)

        struct Tally { var n = 0, top1 = 0, top3 = 0 }
        var tallies: [String: Tally] = [:]
        var latencies: [Double] = []
        var failures: [[String: String]] = []
        _ = engine.suggestions(for: "warmup")
        for c in cases {
            let start = DispatchTime.now().uptimeNanoseconds
            let list = engine.suggestions(for: c.typed)
            latencies.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            let ranked = list.filter { $0.kind != .literal }.map { $0.text.lowercased() }
            let rank = ranked.firstIndex(of: c.expected.lowercased())
            var t = tallies[c.category, default: Tally()]
            t.n += 1
            if rank == 0 { t.top1 += 1 }
            if let rank, rank < 3 { t.top3 += 1 }
            tallies[c.category] = t
            if rank != 0 && failures.count < 400 {
                failures.append([
                    "id": c.id, "typed": c.typed, "expected": c.expected,
                    "rank": rank.map { String($0 + 1) } ?? "-", "got": ranked.prefix(3).joined(separator: " "),
                ])
            }
        }

        latencies.sort()
        func pct(_ p: Double) -> Double { latencies[min(latencies.count - 1, Int(Double(latencies.count) * p))] }
        var metrics: [String: [String: Double]] = [:]
        print("英文評測（\(split)，\(cases.count) 筆）")
        for (category, t) in tallies.sorted(by: { $0.key < $1.key }) {
            let top1 = 100 * Double(t.top1) / Double(t.n), top3 = 100 * Double(t.top3) / Double(t.n)
            metrics[category] = ["n": Double(t.n), "top1": (top1 * 100).rounded() / 100, "top3": (top3 * 100).rounded() / 100]
            print(String(format: "  %-10@ n=%3d  top-1 %6.2f  top-3 %6.2f", category as NSString, t.n, top1, top3))
        }
        print(String(format: "  延遲 p50 %.3f ms  p95 %.3f ms  max %.3f ms", pct(0.5), pct(0.95), latencies.last ?? 0))

        let report: [String: Any] = [
            "split": split, "metrics": metrics, "failures": failures,
            "latency_ms": ["p50": pct(0.5), "p95": pct(0.95), "max": latencies.last ?? 0],
        ]
        let reports = repoRoot.appendingPathComponent("eval/reports")
        try? FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true)
        let suffix = split == "dev" ? "" : "_\(split)"
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: reports.appendingPathComponent("english_latest\(suffix).json"))

        guard split == "dev" else { return }
        let baselineURL = repoRoot.appendingPathComponent("eval/english_baseline.json")
        if env["EVAL_UPDATE_BASELINE"] == "1" {
            try JSONSerialization.data(withJSONObject: metrics, options: [.prettyPrinted, .sortedKeys]).write(to: baselineURL)
            return
        }
        guard let data = try? Data(contentsOf: baselineURL),
              let baseline = try JSONSerialization.jsonObject(with: data) as? [String: [String: Double]] else { return }
        for (category, base) in baseline {
            guard let now = metrics[category] else { continue }
            for key in ["top1", "top3"] {
                XCTAssertGreaterThanOrEqual(now[key] ?? 0, (base[key] ?? 0) - 0.5, "\(category) \(key) 退步")
            }
        }
    }
}
