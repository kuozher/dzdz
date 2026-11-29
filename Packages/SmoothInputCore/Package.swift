// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SmoothInputCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(name: "SmoothInputCore", targets: ["SmoothInputCore"])
    ],
    targets: [
        .target(
            name: "SmoothInputCore",
            // lexicon.bin 不提交：由建置外掛從 LexiconSource/lexicon.tsv 編譯後作為資源打包（Bundle.module）
            plugins: [.plugin(name: "LexiconBinaryPlugin")]
        ),
        .plugin(
            name: "LexiconBinaryPlugin",
            capability: .buildTool()
        ),
        .testTarget(
            name: "SmoothInputCoreTests",
            dependencies: ["SmoothInputCore"]
        )
    ]
)
