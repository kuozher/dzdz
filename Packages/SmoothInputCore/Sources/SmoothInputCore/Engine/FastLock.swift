import Foundation
#if canImport(os)
import os

/// 查詢快取用的鎖：Apple 平台用 `os_unfair_lock`（比 `NSLock` 省去 Objective-C 訊息傳遞，逐鍵解碼每次查快取都要加鎖）
typealias FastLock = OSAllocatedUnfairLock<Void>
#else
typealias FastLock = NSLock
#endif
