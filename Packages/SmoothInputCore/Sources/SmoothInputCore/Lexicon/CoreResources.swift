import Foundation

/// 建置外掛產生的內建資源（詞庫、bigram、語言模型等 .bin，SwiftPM 資源包 `SmoothInputCore_SmoothInputCore.bundle`）。
///
/// 主 App 建置時刪掉自己那份資源包（`tools/strip_app_core_bundle.sh`，省約 50 MiB 安裝容量），
/// 改讀內嵌鍵盤擴充功能裡的那份。直接用 `Bundle.module` 時找不到資源包會 fatalError，
/// 所以先找已知位置：自己的資源目錄（鍵盤擴充功能）→ 內嵌擴充功能（主 App），都沒有才用 `Bundle.module`（SwiftPM 測試）。
enum CoreResources {
    static let bundleName = "SmoothInputCore_SmoothInputCore.bundle"

    static let bundle: Bundle = {
        let main = Bundle.main
        var directories = [main.resourceURL]
        if let plugIns = main.builtInPlugInsURL,
           let extensions = try? FileManager.default.contentsOfDirectory(at: plugIns, includingPropertiesForKeys: nil) {
            directories += extensions.filter { $0.pathExtension == "appex" }.sorted { $0.path < $1.path }.map { Optional($0) }
        }
        for case let directory? in directories {
            if let bundle = Bundle(url: directory.appendingPathComponent(bundleName)) { return bundle }
        }
        return .module
    }()

    static func url(forResource name: String, withExtension ext: String) -> URL? {
        bundle.url(forResource: name, withExtension: ext)
    }
}
