import Foundation
import XCTest
@testable import SmoothInputCore

/// 按鍵層級解碼原型的對照評測：同一份 `eval/zhuyin_eval.tsv` 分別以現行流程與 `KeyLatticeDecoder` 解碼，
/// 比較各類別 top-1，並列出新解決與新退步的案例（寫入 `eval/reports/key_lattice.json`）。
/// 執行較久，只在設定 `EVAL_LATTICE=1` 時執行。
final class KeyLatticeEvaluationTests: XCTestCase {
    private var repoRoot: URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url
    }

    private func loadCases() throws -> [(id: String, category: String, keys: String, expected: String)] {
        let text = try String(contentsOf: repoRoot.appendingPathComponent("eval/zhuyin_eval.tsv"), encoding: .utf8)
        return text.split(separator: "\n").dropFirst().compactMap { line in
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard cols.count >= 4 else { return nil }
            return (cols[0], cols[1], cols[2], cols[3])
        }
    }

    /// 現行流程（與 `EvaluationTests` 相同的按鍵餵入方式）
    private func currentTop1(_ keys: String, lexicon: LexiconStore) -> String {
        let controller = InputSessionController(lexicon: lexicon, learningStore: UserLearningStore())
        for ch in keys {
            if ch == "ˉ" {
                controller.handle(.spaceOrFirstTone)
            } else if ch.isASCII && (ch.isLetter || ch.isNumber) {
                controller.handle(.commit(String(ch)))
            } else {
                controller.handle(.decode(String(ch)))
            }
        }
        return controller.composedPreviewText
    }

    /// 英數段原樣保留（其後的 `ˉ` 視為空白併入英數段），注音段交給按鍵層級解碼
    private func latticeTop1(_ keys: String, decoder: KeyLatticeDecoder) -> String {
        var output = ""
        var run: [String] = []
        var inLiteral = false
        func flush() {
            if !run.isEmpty { output += decoder.bestResult(keys: run).text }
            run.removeAll()
        }
        for ch in keys {
            let symbol = String(ch)
            if ch.isASCII && (ch.isLetter || ch.isNumber) {
                flush()
                output += symbol
                inLiteral = true
            } else if ch == "ˉ" && inLiteral {
                output += " "
            } else if BopomofoSymbol.isValid(symbol) {
                run.append(symbol)
                inLiteral = false
            } else {
                flush()
                output += symbol
                inLiteral = false
            }
        }
        flush()
        return output
    }

    func testKeyLatticeAgainstCurrentEngine() throws {
        guard ProcessInfo.processInfo.environment["EVAL_LATTICE"] == "1" else {
            throw XCTSkip("設定 EVAL_LATTICE=1 才執行按鍵層級解碼對照評測")
        }
        let lexicon = try LexiconStore.loadBundled()
        // 可用 EVAL_LATTICE_COSTS="替換,刪除,補鍵" 調整誤差代價（例如 "-2.0,-2.4,-2.8"）
        var costs = KeyEditCosts.default
        if let raw = ProcessInfo.processInfo.environment["EVAL_LATTICE_COSTS"] {
            let v = raw.split(separator: ",").compactMap { Double($0) }
            if v.count == 3 { costs = KeyEditCosts(substitution: v[0], deletion: v[1], insertion: v[2]) }
        }
        if let margin = ProcessInfo.processInfo.environment["EVAL_LATTICE_MARGIN"].flatMap(Double.init) {
            costs.correctionMargin = margin
        }
        let decoder = KeyLatticeDecoder(lexicon: lexicon, editCosts: costs)
        print("誤差代價：\(costs)")
        let cases = try loadCases()
        let clock = ContinuousClock()

        struct Tally { var total = 0, oldHit = 0, newHit = 0, newMs = 0.0, maxMs = 0.0 }
        var tallies: [String: Tally] = [:]
        var fixed: [[String: String]] = []
        var broken: [[String: String]] = []

        for c in cases {
            let old = currentTop1(c.keys, lexicon: lexicon)
            let start = clock.now
            let new = latticeTop1(c.keys, decoder: decoder)
            let d = (clock.now - start).components
            let ms = Double(d.seconds) * 1000 + Double(d.attoseconds) / 1e15

            var t = tallies[c.category, default: Tally()]
            t.total += 1
            if old == c.expected { t.oldHit += 1 }
            if new == c.expected { t.newHit += 1 }
            t.newMs += ms
            t.maxMs = max(t.maxMs, ms)
            tallies[c.category] = t

            let row = ["id": c.id, "keys": c.keys, "expected": c.expected, "old": old, "new": new]
            if old != c.expected && new == c.expected { fixed.append(row) }
            if old == c.expected && new != c.expected { broken.append(row) }
        }

        var table = "\n類別              筆數  現行%   新版%   差     平均ms  最大ms\n"
        var all = Tally()
        for (cat, t) in tallies.sorted(by: { $0.key < $1.key }) {
            all.total += t.total; all.oldHit += t.oldHit; all.newHit += t.newHit
            all.newMs += t.newMs; all.maxMs = max(all.maxMs, t.maxMs)
            let o = Double(t.oldHit) / Double(t.total) * 100
            let n = Double(t.newHit) / Double(t.total) * 100
            table += String(format: "%@ %5d %6.1f %6.1f %+6.1f %8.2f %7.1f\n",
                            cat.padding(toLength: 16, withPad: " ", startingAt: 0) as NSString,
                            t.total, o, n, n - o, t.newMs / Double(t.total), t.maxMs)
        }
        let o = Double(all.oldHit) / Double(all.total) * 100
        let n = Double(all.newHit) / Double(all.total) * 100
        table += String(format: "%@ %5d %6.1f %6.1f %+6.1f %8.2f %7.1f\n",
                        "ALL".padding(toLength: 16, withPad: " ", startingAt: 0) as NSString,
                        all.total, o, n, n - o, all.newMs / Double(all.total), all.maxMs)
        table += "新解決 \(fixed.count) 筆，新退步 \(broken.count) 筆\n"
        print(table)

        let reportDir = repoRoot.appendingPathComponent("eval/reports")
        try FileManager.default.createDirectory(at: reportDir, withIntermediateDirectories: true)
        let report: [String: Any] = ["fixed": fixed, "broken": broken]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: reportDir.appendingPathComponent("key_lattice.json"))
    }

    /// 使用者回報的案例：ㄨ 按成正上方的 ㄧ、ㄗ 按成左邊的 ㄧ，且全程未打聲調。
    /// 照打的每個音節都合法（照打優先），不自動修正；修正結果另外提供
    func testMisTypedIdiomRecovers() throws {
        let decoder = KeyLatticeDecoder(lexicon: try LexiconStore.sharedDefault())
        let keys = "ㄘㄧㄛㄗㄨㄥㄈㄨㄧㄚ".map(String.init)
        let resolved = decoder.resolve(keys: keys)
        XCTAssertFalse(resolved.best.segments.contains { $0.editCount > 0 })
        XCTAssertEqual(resolved.rejectedCorrection?.text, "錯綜複雜")
    }
}
