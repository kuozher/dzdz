import Foundation
import XCTest
@testable import SmoothInputCore

/// 依時間順序重播實機選字（`tools/typing_log_to_pick_replay.py` 的輸出），重建學習資料並比對候選名次，
/// 查「選了很多次仍不排第 1」之類的學習問題。資料含個人打字內容，放在 repo 外；未設定 `LEARNING_REPLAY_FILE` 時略過。
///     LEARNING_REPLAY_FILE=~/SmoothInputData/pick_replay.tsv LEARNING_REPLAY_WATCH=ㄅㄧㄧ \
///         swift test -c release -Xswiftc -enable-testing --filter LearningReplayTests
/// 只重打按鍵（不含觸點），每筆單獨組字後點選紀錄中的字；`LEARNING_REPLAY_WATCH` 指定的按鍵逐筆印出名次與前 5 名。
final class LearningReplayTests: XCTestCase {
    func testLearningReplay() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["LEARNING_REPLAY_FILE"] else { throw XCTSkip("未設定 LEARNING_REPLAY_FILE") }
        let watch = env["LEARNING_REPLAY_WATCH"]
        // LEARNING_REPLAY_LOGTIME=1：學習庫時鐘用紀錄的時間（觀察時間衰減與最近使用的效果）；預設用現在時間
        let clock = ReplayClock()
        let useLogTime = env["LEARNING_REPLAY_LOGTIME"] == "1"
        let learning = UserLearningStore(
            capacity: env["LEARNING_CAPACITY"].flatMap(Int.init) ?? UserLearningStore.defaultCapacity,
            now: { useLogTime ? clock.time : Date().timeIntervalSince1970 }
        )
        let controller = try InputSessionController(lexicon: LexiconStore.sharedDefault(), learningStore: learning)
        var total = 0, sameRank = 0, pickedFirst = 0, firstMatchesComposed = 0
        var dump: [String] = []
        let text = try String(contentsOfFile: (path as NSString).expandingTildeInPath, encoding: .utf8)
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 4 else { continue }
            let (ts, raw, out, rank) = (fields[0], fields[1], fields[2], Int(fields[3]) ?? -1)
            if useLogTime, let t = Double(ts) { clock.time = t }
            controller.resetComposing()
            controller.clearAssociatedCandidates()
            type(raw, into: controller)
            let list = controller.candidates
            let index = list.firstIndex { $0.surface == out }
            total += 1
            if index == rank { sameRank += 1 }
            if index == 0 { pickedFirst += 1 }
            dump.append("\(raw)\t\(out)\t\(index.map(String.init) ?? "-")\t\(list.first?.surface ?? "")")
            if list.first?.surface == controller.composedPreviewText { firstMatchesComposed += 1 }
            if raw == watch {
                let date = Date(timeIntervalSince1970: Double(ts) ?? 0)
                print("[重播] \(date) 選 \(out)：紀錄名次 \(rank)、重播名次 \(index.map(String.init) ?? "無")；前 5 名 "
                      + list.prefix(5).map {
                          let n = learning.effectiveSelectionCount(reading: $0.reading, surface: $0.surface)
                          return n > 0 ? "\($0.surface)(學\(String(format: "%.1f", n)))" : $0.surface
                      }.joined(separator: "/"))
            }
            if let index { _ = controller.selectCandidate(list[index]) }
        }
        if let path = env["LEARNING_REPLAY_DUMP"] {
            try? dump.joined(separator: "\n").write(toFile: (path as NSString).expandingTildeInPath, atomically: true, encoding: .utf8)
        }
        print("[重播] 選字 \(total) 筆；名次與紀錄相同 \(sameRank)；選的字排第 1 \(pickedFirst)；第 1 候選與組字結果一致 \(firstMatchesComposed)")
    }
}

/// 重播用的學習庫時鐘（測試單執行緒依序設定）
private final class ReplayClock: @unchecked Sendable {
    var time: TimeInterval = 0
}
