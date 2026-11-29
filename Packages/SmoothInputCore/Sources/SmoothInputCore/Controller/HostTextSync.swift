/// 游標處組字與宿主輸入框同步的判斷邏輯；不依賴 UIKit，系統鍵盤與工作台共用，可單元測試
public enum HostTextSync {
    /// 對宿主游標前文字的刪補：先退格 `deleteCount` 次，再插入 `insertion`
    public struct Edit: Equatable, Sendable {
        public let deleteCount: Int
        public let insertion: String

        public init(deleteCount: Int, insertion: String) {
            self.deleteCount = deleteCount
            self.insertion = insertion
        }
    }

    /// 把輸入框中的舊組字 `old` 換成 `new`：保留共同開頭，刪掉其後的舊字、補上新字。
    /// 需要刪字但游標前已不是 `old`（使用者動過游標或內容）時不刪，直接補上 `new`，寧可留下舊注音也不誤刪。
    /// `hostEndsWithOld` 只在需要刪字時才呼叫（讀取宿主前文有成本）。兩者相同時回傳 nil。
    public static func composingEdit(from old: String, to new: String, hostEndsWithOld: () -> Bool) -> Edit? {
        guard old != new else { return nil }
        let commonLength = zip(old, new).prefix { $0 == $1 }.count
        let deleteCount = old.count - commonLength
        if deleteCount > 0 && !hostEndsWithOld() {
            return Edit(deleteCount: 0, insertion: new)
        }
        return Edit(deleteCount: deleteCount, insertion: String(new.dropFirst(commonLength)))
    }

    /// 宿主前後文變動的來源
    public enum ContextChange: Equatable, Sendable {
        case unchanged
        /// 鍵盤自身修改的延遲回報：只更新快照，不放棄組字
        case ownEcho
        /// 外部變動（點選別處、換欄位、系統清除文字）：要重設組字
        case external
    }

    /// 判斷前後文變動是否來自鍵盤自身。游標後文字不變，且「剛修改完（回報防護時間內）」或
    /// 「游標前文字結尾正是鍵盤放入的注音」時，視為自身修改。
    public static func classifyContextChange(
        previousBefore: String?, previousAfter: String?,
        currentBefore: String?, currentAfter: String?,
        isWithinEchoWindow: Bool,
        hostComposingText: String,
        hostCaretTail: Int = 0,
        caretMovedInsideComposition: Bool = false
    ) -> ContextChange {
        guard currentBefore != previousBefore || currentAfter != previousAfter else { return .unchanged }
        if caretMovedInsideComposition && !hostComposingText.isEmpty {
            // 組字中移過游標：游標後文字會跟著自身修改改變。剛修改完，或游標正好在注音中預期的位置，都算自身修改
            let tail = min(hostCaretTail, hostComposingText.count)
            let head = String(hostComposingText.dropLast(tail))
            let caretAtExpectedSpot = (currentBefore ?? "").hasSuffix(head)
                && (currentAfter ?? "").hasPrefix(String(hostComposingText.suffix(tail)))
            return isWithinEchoWindow || caretAtExpectedSpot ? .ownEcho : .external
        }
        let endsWithOwnComposing = !hostComposingText.isEmpty && (currentBefore ?? "").hasSuffix(hostComposingText)
        if (isWithinEchoWindow || endsWithOwnComposing) && currentAfter == previousAfter {
            return .ownEcho
        }
        return .external
    }
}
