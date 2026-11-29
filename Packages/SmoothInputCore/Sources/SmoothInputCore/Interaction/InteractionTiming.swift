import Foundation

/// 按下樣式的最短顯示時間：螢幕邊緣的按鍵，系統常把按下與放開延後到同一刻才送來，按下樣式來不及畫出；
/// 因此放開後至少顯示到 `minimumDuration` 才淡出。期間又按下時，舊的放開作廢（世代編號），連續快點每一下都看得到。
/// 候選列頁籤、數字九宮格、符號格子共用（2026-11-24 起；原本各自一份同樣的寫法）。不依賴 UIKit，可單元測試
public struct PressFeedback: Sendable {
    public static let minimumDuration: TimeInterval = 0.08
    public static let fadeDuration: TimeInterval = 0.15

    /// 目前應顯示按下樣式
    public private(set) var isShown = false
    private var start: TimeInterval = -.infinity
    private var generation = 0

    public init() {}

    public mutating func press(at now: TimeInterval = Date.timeIntervalSinceReferenceDate) {
        generation += 1
        start = now
        isShown = true
    }

    /// 放開：回傳要延後多久結束按下樣式，以及結束時要交回的編號
    public func release(at now: TimeInterval = Date.timeIntervalSinceReferenceDate) -> (delay: TimeInterval, generation: Int) {
        (max(0, Self.minimumDuration - (now - start)), generation)
    }

    /// 延後時間到：編號仍是最新的才結束按下樣式；回傳是否結束（呼叫端此時開始淡出）
    public mutating func end(_ generation: Int) -> Bool {
        guard generation == self.generation else { return false }
        isShown = false
        return true
    }

    /// 立即清除（重複使用的格子）：已排定的結束作廢
    public mutating func cancel() {
        generation += 1
        isShown = false
    }
}

/// 二次確認：第一次點進入確認狀態，`duration` 內再點才執行；逾時自動還原。
/// 清除打字紀錄、重設觸控學習、清除最近使用符號共用（2026-11-24 起）
public struct TwoStepConfirmation: Sendable {
    public let duration: TimeInterval
    private var deadline: TimeInterval?

    /// 正在等第二次點擊
    public var isPending: Bool { deadline != nil }

    public init(duration: TimeInterval) {
        self.duration = duration
    }

    /// 點一下：期限內的第二次點擊回傳 true（應執行，確認狀態已清除）；
    /// 否則進入確認狀態、回傳 false，呼叫端 `duration` 後呼叫 `expire`
    public mutating func tap(at now: TimeInterval = Date.timeIntervalSinceReferenceDate) -> Bool {
        if let deadline, now < deadline {
            self.deadline = nil
            return true
        }
        deadline = now + duration
        return false
    }

    /// 期限到：仍在等待且已過期才還原；回傳是否還原（期間又點過一次而延長、或已確認時不還原）
    public mutating func expire(at now: TimeInterval = Date.timeIntervalSinceReferenceDate) -> Bool {
        guard let deadline, now >= deadline else { return false }
        self.deadline = nil
        return true
    }

    public mutating func cancel() {
        deadline = nil
    }
}
