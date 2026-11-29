import Foundation
import SmoothInputCore

// 匯出引擎的整段候選（含分數）與前文，供 Mac 離線評估神經語言模型重排。
// 用法：
//   DumpRerank replay <touch_replay.tsv> <輸出.jsonl>   依時間重打實機組字（觸點模型＋學習，與 TouchReplayTests 相同）
//   DumpRerank eval <評測.tsv> <輸出.jsonl> [類別,...]   評測檔格式同 EvaluationTests（第 6 欄前文）
let args = CommandLine.arguments
guard args.count >= 4 else {
    FileHandle.standardError.write("用法：DumpRerank replay|eval <輸入> <輸出.jsonl> [類別]\n".data(using: .utf8)!)
    exit(1)
}
let mode = args[1]
let input = try String(contentsOfFile: (args[2] as NSString).expandingTildeInPath, encoding: .utf8)
let outputPath = (args[3] as NSString).expandingTildeInPath
let lexicon = try LexiconStore.sharedDefault()

/// 每候選特徵（判別式整合層用）。src：main＝正式路徑前 10、raw＝關閉按鍵修正（照打）路徑補上的
struct Cand: Encodable {
    let s: String; let score: Double; let full: Bool
    let origin: String      // 候選來源：sentence（整句組字結果）、learned（學過的整段詞）、other
    let reading: String; let rank: Int; let src: String
    let chars: Int; let syl: Int
    let typedMatch: Bool    // 讀音與實際按鍵相容（照打）
    let corrMatch: Bool     // 讀音與修正後音節相容
    let abbrev: Int         // 按鍵比讀音少符號的音節數（簡拼）
    let learn: Double       // 學習有效選字次數
    let bigram: Double      // 前文詞→候選開頭詞 bigram 強度（無則 0）
    let bigramHit: Bool
}
struct Row: Encodable {
    let id: String
    let category: String
    let keys: String
    let expected: String
    let context: String
    let top: String
    let typed: String       // 實際按鍵音節（空白分隔）
    let corrected: String   // 修正後音節
    let prevWord: String    // 引擎前文詞（bigram 用）
    let rawTop: String      // 照打路徑第 1 候選
    let cands: [Cand]
}

let toneMarks: Set<Character> = ["ˉ", "ˊ", "ˇ", "ˋ", "˙"]
/// 按鍵音節與讀音音節相容：去聲調後按鍵符號依序出現在讀音中；按了聲調則需相同（ˉ＝無標記一聲）
func compatible(typed: String, reading: String) -> (ok: Bool, abbrev: Bool) {
    let tTone = typed.last.flatMap { toneMarks.contains($0) ? $0 : nil }
    let rToneRaw = reading.last.flatMap { toneMarks.contains($0) ? $0 : nil }
    let rTone: Character = rToneRaw ?? "ˉ"
    let t = Array(typed.filter { !toneMarks.contains($0) })
    let r = Array(reading.filter { !toneMarks.contains($0) })
    if let tTone, tTone != rTone { return (false, false) }
    var i = 0
    for ch in r where i < t.count && t[i] == ch { i += 1 }
    return (i == t.count && !t.isEmpty, t.count < r.count)
}

func match(_ units: [String], _ reading: String) -> (ok: Bool, abbrev: Int) {
    let parts = reading.split(separator: "-").map(String.init)
    guard parts.count == units.count else { return (false, 0) }
    var abbrev = 0
    for (u, p) in zip(units, parts) {
        let m = compatible(typed: u, reading: p)
        if !m.ok { return (false, 0) }
        if m.abbrev { abbrev += 1 }
    }
    return (true, abbrev)
}

let bigramModel = BigramModel.sharedDefault()

func features(_ c: Candidate, rank: Int, src: String, typed: [String], corrected: [String],
              prevWord: String?, learning: UserLearningStore) -> Cand {
    let tm = match(typed, c.reading)
    let cm = match(corrected, c.reading)
    var big = 0.0, hit = false
    if let prevWord, let succ = bigramModel?.successors(of: prevWord) {
        let chars = Array(c.surface)
        for len in stride(from: min(chars.count, 6), through: 1, by: -1) {
            if let v = succ.strength(of: String(chars[0..<len])) { big = v; hit = true; break }
        }
    }
    let origin = c.origin == .composedSentence ? "sentence" : c.origin == .learnedWhole ? "learned" : "other"
    return Cand(s: c.surface, score: c.score, full: c.isFullSentencePrediction, origin: origin, reading: c.reading, rank: rank,
                src: src, chars: c.surface.count, syl: c.reading.split(separator: "-").count,
                typedMatch: tm.ok, corrMatch: cm.ok, abbrev: tm.ok ? tm.abbrev : cm.abbrev,
                learn: learning.effectiveSelectionCount(reading: c.reading, surface: c.surface),
                bigram: big, bigramHit: hit)
}

func fullSpan(_ controller: InputSessionController) -> [Candidate] {
    let total = controller.compositionUnits.count
    var seen = Set<String>()
    return Array(controller.candidates
        .filter { $0.startIndex == 0 && $0.spanLength == total }
        .filter { seen.insert($0.surface).inserted }
        .prefix(10))
}

/// 照打路徑：同一學習庫、同前文、關閉按鍵修正再解一次
func rawCandidates(keys: [String], learning: UserLearningStore, history: String) -> (top: String, list: [Candidate]) {
    let raw = InputSessionController(lexicon: lexicon, learningStore: learning)
    raw.isKeyLevelCorrectionEnabled = false
    raw.isNeuralRerankEnabled = false
    if !history.isEmpty { raw.replaceCommittedHistory(with: history) }
    for key in keys { press(raw, key) }
    return (raw.composedPreviewText, fullSpan(raw))
}

func makeRow(id: String, category: String, keys: [String], expected: String, context: String,
             controller: InputSessionController, learning: UserLearningStore, top: String) -> Row {
    let typed = controller.composingReadingDisplay.split(separator: " ").map(String.init)
    let corrected = controller.compositionUnits.map(\.displayString)
    let prev = controller.engine.leadingContext
    // 上線版挑選池（2026-11-21 起含整句解碼其他路徑的句子，src nbest）
    let pool = controller.neuralRerankPool(controller.candidates)
    var cands = pool.pool.enumerated().map { features($1, rank: $0, src: $0 < pool.main ? "main" : "nbest", typed: typed,
                                                       corrected: corrected, prevWord: prev, learning: learning) }
    var rawTop = top
    if typed != corrected {
        let raw = rawCandidates(keys: keys, learning: learning, history: controller.committedHistory)
        rawTop = raw.top
        var seen = Set(cands.map(\.s))
        for (i, c) in raw.list.enumerated() where seen.insert(c.surface).inserted {
            cands.append(features(c, rank: i, src: "raw", typed: typed, corrected: corrected, prevWord: prev,
                                  learning: learning))
        }
    }
    return Row(id: id, category: category, keys: keys.joined(), expected: expected, context: context, top: top,
               typed: typed.joined(separator: " "), corrected: corrected.joined(separator: " "),
               prevWord: prev ?? "", rawTop: rawTop, cands: cands)
}

func press(_ controller: InputSessionController, _ key: String, touch: TouchPoint? = nil) {
    if key == "ˉ" { _ = controller.handle(.spaceOrFirstTone) } else { _ = controller.handle(.decode(key), touch: touch) }
}

/// 以送出文字模擬使用者選字（同 TouchReplayTests.simulateSelection）
func simulateSelection(_ controller: InputSessionController, expected: String) {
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
}

var rows: [Row] = []
if mode == "replay" {
    let learning = UserLearningStore()
    let controller = InputSessionController(lexicon: lexicon, learningStore: learning)
    controller.touchModel = TouchKeyModel()
    controller.isNeuralRerankEnabled = false   // 匯出引擎原始順序（重排整合進 SmoothInputCore 後）
    var history: [(ts: Int, text: String)] = []
    for (index, line) in input.split(separator: "\n").dropFirst().enumerated() {
        let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard f.count >= 4, let ts = Int(f[0]) else { continue }
        let keys = f[1].split(separator: " ").map(String.init)
        let touches: [TouchPoint?] = f[2].split(separator: " ").map { item in
            let p = item.split(separator: ",").compactMap { Double($0) }
            return p.count == 2 ? TouchPoint(dx: p[0], dy: p[1]) : nil
        }
        guard keys.count == touches.count else { continue }
        // 語言模型用的前文：同一段打字（間隔 ≤ 120 秒）先前送出的組字，取最後 40 字
        history.removeAll { ts - $0.ts > 120 || $0.ts > ts }
        let context = String(history.map(\.text).joined().suffix(40))
        controller.resetComposing()
        for (key, touch) in zip(keys, touches) { press(controller, key, touch: touch) }
        rows.append(makeRow(id: "replay-\(index)-\(ts)", category: "replay", keys: keys, expected: f[3],
                            context: context, controller: controller, learning: learning,
                            top: controller.candidates.first?.surface ?? ""))
        simulateSelection(controller, expected: f[3])
        history.append((ts, f[3]))
    }
} else {
    let wanted = args.count > 4 ? Set(args[4].split(separator: ",").map(String.init)) : nil
    for (index, line) in input.split(separator: "\n").enumerated() where index > 0 {
        let c = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard c.count >= 4, wanted == nil || wanted!.contains(c[1]) else { continue }
        if c[2].unicodeScalars.contains(where: { $0.isASCII }) { continue }
        let context = c.count > 5 ? c[5] : ""
        let learning = UserLearningStore()
        let controller = InputSessionController(lexicon: lexicon, learningStore: learning,
                                                bigram: BigramModel.sharedDefault())
        controller.isNeuralRerankEnabled = false
        if !context.isEmpty { controller.replaceCommittedHistory(with: context) }
        var committed = ""
        for ch in c[2] {
            let key = String(ch)
            let effect: InputEffect = key == "ˉ" ? controller.handle(.spaceOrFirstTone) : controller.handle(.decode(key))
            if case .insertText(let text) = effect { committed += text }
        }
        // 長句自動送出前段時略過（重排只處理單段組字）
        guard committed.isEmpty else { continue }
        rows.append(makeRow(id: c[0], category: c[1], keys: c[2].map(String.init), expected: c[3],
                            context: String(context.suffix(40)), controller: controller, learning: learning,
                            top: controller.composedPreviewText))
    }
}

let encoder = JSONEncoder()
var out = ""
for row in rows { out += String(data: try encoder.encode(row), encoding: .utf8)! + "\n" }
try out.write(toFile: outputPath, atomically: true, encoding: .utf8)
let top1 = rows.filter { $0.top == $0.expected }.count
let inList = rows.filter { r in r.cands.contains { $0.s == r.expected && $0.src == "main" } }.count
let inAll = rows.filter { r in r.cands.contains { $0.s == r.expected } }.count
print("\(mode)：\(rows.count) 題；第 1 候選對 \(top1)（\(String(format: "%.2f", Double(top1) * 100 / Double(max(rows.count, 1))))%）；答案在前 10 整段候選 \(inList)；加照打路徑 \(inAll)")
