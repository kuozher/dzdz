import SwiftUI

@main
struct SmoothInputApp: App {
    var body: some Scene {
        WindowGroup {
            // 一般啟動顯示安裝說明；帶 `-demo <狀態>` 啟動時進開發用工作台（量測、截圖）
            if ProcessInfo.processInfo.arguments.contains("-demo") {
                ContentView()
            } else {
                SetupGuideView()
            }
        }
    }
}
