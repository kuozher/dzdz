// swift-tools-version: 6.0
import PackageDescription

// 離線工具：匯出引擎挑選池候選的特徵（語言模型選字的整合層訓練、一致性資料用）。不隨 App 發佈。
// 建置：cd tools/neural_lm/DumpRerank && swift build -c release；用法見 Sources/DumpRerank/main.swift 開頭。
// 輸出含個人打字內容時，一律放 repo 外（例如 ~/SmoothInputData）。
let package = Package(
    name: "DumpRerank",
    platforms: [.macOS("26.0")],
    dependencies: [
        .package(path: "../../../Packages/SmoothInputCore"),
    ],
    targets: [
        .executableTarget(
            name: "DumpRerank",
            dependencies: [.product(name: "SmoothInputCore", package: "SmoothInputCore")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
