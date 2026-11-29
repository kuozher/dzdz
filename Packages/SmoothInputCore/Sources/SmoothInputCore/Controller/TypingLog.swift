import Foundation
import os

/// 實機打字紀錄（預設關閉）：記錄觸點與每次送出的注音、文字，只供 Mac 離線產生評測集、擬合觸控模型。
///
/// 每次送出（選字、空白鍵、⏎、自動送出）或放棄組字寫入一行 JSON（JSON Lines），內容為自上次寫入後的按鍵觸點：
/// - `taps`：`[鍵 ID, 滑動方向, dx, dy, 與前一鍵間隔毫秒, 解碼耗時, 總耗時, 送字, 欄位檢查, 候選計算, 候選列, 其他]`；dx/dy 為觸點相對鍵中心的偏移，以鍵寬高的千分之一為單位（整數）；
///   耗時以 0.1 毫秒為單位（整數），解碼為引擎處理按鍵、總耗時另含送字與重繪；第 8 欄起為總耗時的分段（較舊的紀錄沒有）；
///   送出組字的按鍵（空白鍵等）沒有耗時欄位
/// - `build`：鍵盤的建置設定（debug／release），兩者延遲差數倍，比較時要分開看
/// - `field`：輸入欄位設定（只記類別、不記內容）：`kb` 鍵盤類型、`ret` 送出鍵類型、`ac` 自動修正設定；用來分辨某些 App 錯誤率高是引擎還是欄位設定造成（較舊的紀錄沒有）
/// - `raw`：送出前的實際按鍵注音；`used`：系統採用的讀音（含自動修正）；`out`：送出的文字（放棄組字時為空字串）
/// - `kind`：`pick`（點選候選，`rank` 為候選位置，0 起算；`rank` ≥ 1 時 `top` 為當時的第 1 候選）、`commit`（空白鍵或自動送出）、`raw`（⏎ 原樣送出）、`abandon`
/// - `alt`：此次組字是否套用過替代讀音
/// - `nn`：第 1 候選是語言模型選字換上的時候，原本引擎的第 1 候選（沒換時不寫；較舊的紀錄沒有）
/// - `mem`：寫入當下的 `[記憶體 footprint, 行程啟動以來最高 footprint, malloc 在用量]`，以 0.1 MiB 為單位（整數；系統查詢失敗時不寫；較舊的紀錄沒有；第 3 個值 11/23 起才有）。
///   footprint 遠高於 malloc 在用量時，多出的是配置器留著的已釋放分頁、圖層等非 malloc 記憶體
/// - `lm`：寫入當下「語言模型選字」是否開啟（較舊的紀錄沒有）
/// - `pre`：上一筆紀錄之後、這次組字之前直接輸入的標點與換行（例如選字後再按「。」；只留標點與換行、最後 8 個，
///   英數字與其他文字不記）。沒有時不寫；較舊的紀錄沒有（11/24 起）。組字中按標點送出時，標點本來就在 `out` 裡。
///   還原前文：依序串接每筆的 `pre`＋`out`
/// 檔案超過容量上限（預設 5MB）時從最舊的紀錄刪起（刪到上限的 80%）。
/// 寫檔與修剪在背景序列佇列執行（修剪時讀寫約 5MB，不放在主執行緒）；`exportText`、`clear` 會等前面的寫入完成。
public final class TypingLog {
    public static let defaultCapacity = 5 * 1024 * 1024

    public enum Kind: String, Sendable {
        /// undo：分段選字後按退格，剛選的詞還原成注音（`out` 為被還原的文字）
        case pick, commit, raw, abandon, undo
    }

    public var fileURL: URL { writer.fileURL }
    public var capacity: Int { writer.capacity }
    public var isEnabled: Bool {
        didSet {
            if !isEnabled {
                pendingTaps.removeAll()
                pendingDirectText = ""
            }
        }
    }
    /// 檔案大小（位元組）；背景寫入完成後更新，剛寫入的一筆可能還沒算進來（要準確值先呼叫 `waitForPendingWrites`）
    public var byteCount: Int { writer.byteCount }
    private let writer: Writer
    /// 寫入每筆紀錄的建置設定標記（debug／release）
    public var buildTag: String?
    /// 寫入每筆紀錄的輸入欄位設定（`kb`／`ret`／`ac`），由鍵盤在欄位改變時更新
    public var fieldInfo: [String: String]?
    /// 寫入每筆紀錄的「語言模型選字」開關狀態，由鍵盤在設定改變時更新
    public var isLanguageModelEnabled: Bool?

    private var pendingTaps: [[Any]] = []
    private var lastTapTime: TimeInterval?
    private var compositionID = 0
    private var usedAlternative = false
    /// 上一筆紀錄之後直接輸入的標點與換行，寫入下一筆的 `pre`
    private var pendingDirectText = ""
    static let directTextLimit = 8

    public init(fileURL: URL, isEnabled: Bool, capacity: Int = TypingLog.defaultCapacity) {
        self.writer = Writer(fileURL: fileURL, capacity: capacity)
        self.isEnabled = isEnabled
    }

    /// 已用容量比例（0～1）
    public var usage: Double { min(1, Double(byteCount) / Double(capacity)) }

    /// 記錄一次按鍵觸點；`direction` 為 t（點按）、u（上滑）、d（下滑）
    public func recordTap(keyID: String, direction: String, dx: Double, dy: Double, at time: TimeInterval) {
        guard isEnabled else { return }
        let interval = lastTapTime.map { Int(((time - $0) * 1000).rounded()) } ?? -1
        lastTapTime = time
        pendingTaps.append([keyID, direction, Self.rounded(dx), Self.rounded(dy), interval])
    }

    /// 為剛記錄的按鍵補上耗時（秒）；該鍵已隨送出寫入或已有耗時則略過
    /// `phases`：總耗時的分段（送字、欄位檢查、候選計算、候選列、其他），依序附在總耗時之後
    public func noteKeyTiming(decode: TimeInterval, total: TimeInterval, phases: [TimeInterval] = []) {
        guard isEnabled, var last = pendingTaps.last, last.count == 5 else { return }
        last.append(Int((decode * 10_000).rounded()))
        last.append(Int((total * 10_000).rounded()))
        for phase in phases { last.append(Int((phase * 10_000).rounded())) }
        pendingTaps[pendingTaps.count - 1] = last
    }

    /// 丟棄尚未寫入的觸點（不在組字中的按鍵，例如直接送出的標點、退格）
    public func discardPendingTaps() {
        pendingTaps.removeAll()
    }

    /// 不在組字中時直接輸入的文字（標點鍵、符號面板）：只留標點與換行，隨下一筆紀錄寫入 `pre`
    public func noteDirectText(_ text: String) {
        guard isEnabled else { return }
        let kept = text.filter { $0.isPunctuation || $0.isNewline }
        guard !kept.isEmpty else { return }
        pendingDirectText = String((pendingDirectText + kept).suffix(Self.directTextLimit))
    }

    /// 此次組字套用過替代讀音
    public func noteAlternativeApplied() {
        usedAlternative = true
    }

    /// 寫入一筆送出或放棄；`compositionEnded` 為 true 時，下一筆屬於新的組字
    public func recordCommit(kind: Kind, raw: String, used: String, output: String, rank: Int? = nil, top: String? = nil,
                             rerankReplacedTop: String? = nil, compositionEnded: Bool) {
        defer {
            pendingTaps.removeAll()
            if compositionEnded {
                compositionID += 1
                usedAlternative = false
            }
        }
        guard isEnabled, !(pendingTaps.isEmpty && raw.isEmpty) else { return }
        defer { pendingDirectText = "" }
        var record: [String: Any] = [
            "ts": Int(Date().timeIntervalSince1970),
            "cid": compositionID,
            "kind": kind.rawValue,
            "taps": pendingTaps,
            "raw": raw,
            "used": used,
            "out": output,
            "alt": usedAlternative
        ]
        if let rank { record["rank"] = rank }
        if let buildTag { record["build"] = buildTag }
        if let fieldInfo { record["field"] = fieldInfo }
        if let top, let rank, rank > 0 { record["top"] = top }
        if let rerankReplacedTop { record["nn"] = rerankReplacedTop }
        if let isLanguageModelEnabled { record["lm"] = isLanguageModelEnabled }
        if !pendingDirectText.isEmpty { record["pre"] = pendingDirectText }
        if let memory = Self.memoryFootprint() {
            record["mem"] = [memory.current, memory.peak, memory.mallocInUse].map { Int(($0 * 10).rounded()) }
        }
        guard JSONSerialization.isValidJSONObject(record),
              var line = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]) else { return }
        line.append(0x0A)
        writer.append(line)
    }

    /// 匯出全部紀錄（JSON Lines 文字；先等背景寫入完成）
    public func exportText() -> String {
        writer.read()
    }

    public func clear() {
        writer.clear()
        pendingTaps.removeAll()
        pendingDirectText = ""
        lastTapTime = nil
    }

    /// 等背景寫入與修剪完成（測試、需要準確 `byteCount` 時用）
    public func waitForPendingWrites() {
        writer.wait()
    }

    /// 檔案寫入：背景序列佇列依序執行，大小以鎖保護（主執行緒讀取不必等寫入）
    private final class Writer: @unchecked Sendable {   // 檔案只在 `queue` 上存取；`size` 以鎖保護
        let fileURL: URL
        let capacity: Int
        private let queue = DispatchQueue(label: "TypingLog.writer", qos: .utility)
        private let size: OSAllocatedUnfairLock<Int>

        init(fileURL: URL, capacity: Int) {
            self.fileURL = fileURL
            self.capacity = capacity
            let existing = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int) ?? nil
            size = OSAllocatedUnfairLock(initialState: existing ?? 0)
        }

        var byteCount: Int { size.withLock { $0 } }

        func append(_ line: Data) {
            queue.async { self.appendNow(line) }
        }

        func read() -> String {
            queue.sync { (try? String(contentsOf: fileURL, encoding: .utf8)) ?? "" }
        }

        func clear() {
            queue.sync {
                try? FileManager.default.removeItem(at: fileURL)
                size.withLock { $0 = 0 }
            }
        }

        func wait() {
            queue.sync {}
        }

        private func appendNow(_ line: Data) {
            let manager = FileManager.default
            if !manager.fileExists(atPath: fileURL.path) {
                try? manager.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                manager.createFile(atPath: fileURL.path, contents: nil)
            }
            guard let handle = try? FileHandle(forWritingTo: fileURL) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
            let total = size.withLock { $0 += line.count; return $0 }
            if total > capacity { trimOldest() }
        }

        /// 從最舊的紀錄刪起，直到容量的 80%（以整行為單位）
        private func trimOldest() {
            guard let data = try? Data(contentsOf: fileURL) else { return }
            let target = capacity * 4 / 5
            var start = data.startIndex
            while data.endIndex - start > target, let newline = data[start...].firstIndex(of: 0x0A) {
                start = data.index(after: newline)
            }
            let kept = data[start...]
            try? Data(kept).write(to: fileURL, options: .atomic)
            size.withLock { $0 = kept.count }
        }
    }

    /// 目前行程的記憶體 footprint、啟動以來最高值與 malloc 在用量（MiB）；系統記憶體上限以 footprint 計算
    static func memoryFootprint() -> (current: Double, peak: Double, mallocInUse: Double)? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let mib = 1_048_576.0
        let current = Double(info.phys_footprint) / mib
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return (current, max(current, Double(info.ledger_phys_footprint_peak) / mib), Double(stats.size_in_use) / mib)
    }

    /// 存成千分之一的整數：JSONSerialization 會把 0.149 這類小數輸出成 0.14899999999999999，浪費容量
    private static func rounded(_ value: Double) -> Int {
        Int((value * 1000).rounded())
    }
}
