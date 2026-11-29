/// 英文句首自動大寫的 Shift 狀態機：句首自動開 Shift，離開句首收回自己開的 Shift；使用者自己按的 Shift 不動。
/// 不依賴 UIKit，以單元測試驗證（2026-11-24 自 `KeyboardSessionDriver.applyAutomaticCapitalization` 原樣搬出）
public struct AutomaticShift: Equatable, Sendable {
    /// 目前的 Shift 是自動開的
    public private(set) var isAutomatic = false

    public init() {}

    /// 使用者自己按了 Shift，或其他原因不再視為自動開的 Shift
    public mutating func forget() {
        isAutomatic = false
    }

    /// 依目前狀態決定自動 Shift；回傳要設定的值（nil＝不變）。
    /// `allowed`：設定開啟、欄位允許、英文頁、沒有組字、沒鎖定大寫；`atSentenceStart` 只在 `allowed` 時才呼叫（讀宿主前文有成本）
    public mutating func update(allowed: Bool, isShiftActive: Bool, atSentenceStart: () -> Bool) -> Bool? {
        guard allowed else {
            guard isAutomatic else { return nil }
            isAutomatic = false
            return false
        }
        let atStart = atSentenceStart()
        if atStart && !isShiftActive {
            isAutomatic = true
            return true
        }
        if !atStart && isAutomatic {
            isAutomatic = false
            return false
        }
        if !isShiftActive { isAutomatic = false }
        return nil
    }
}
