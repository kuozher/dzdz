import Foundation
import PackagePlugin

/// 建置期由 `LexiconSource/lexicon.tsv` 編譯 `lexicon.bin`（mmap 用二進位詞庫），由 `bigram.tsv` 編譯 `bigram.bin`，
/// 並由 `abbrev_phrases.tsv`（簡拼片語表）以同一個編譯器編成 `abbrev_phrases.bin`，
/// 由 `english.tsv`（英文拼字建議詞表）編成 `english.bin`，
/// 由 `nextword.tsv`（下一個詞預測表）以 bigram 編譯器編成 `nextword.bin`，
/// 由 `lm_fp16.bin`（字級神經語言模型，fp16）以 `tools/lm_binary.py` 轉成 mmap 推論用的 fp32 `lm.bin`。
///
/// - 輸出 `lexicon.bin`：外掛產生的非原始碼檔案會由 SwiftPM／Xcode 視為資源，打包進 `Bundle.module`。
/// - 輸出 `GeneratedLexiconBuildInfo.swift`：內含來源 TSV 的 SHA-256 與編譯器版本，
///   `LexiconStore.loadBundled()` 以此比對 bin 標頭，偵測過期或錯置的詞庫。
/// - 以 `/usr/bin/python3 -I -B` 執行 `tools/lexicon_binary.py`（僅用標準函式庫；`-B` 避免在
///   沙盒中寫入 `__pycache__`）。編譯失敗時 Python 以非零狀態結束，整個建置隨之失敗。
/// - 宣告 TSV 與編譯腳本為輸入，任一變更才會重新編譯。
@main
struct LexiconBinaryPlugin: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) async throws -> [Command] {
        let packageDir = context.package.directoryURL
        // <repo>/Packages/SmoothInputCore -> <repo>
        let repoRoot = packageDir.deletingLastPathComponent().deletingLastPathComponent()
        let tsv = packageDir.appending(path: "LexiconSource/lexicon.tsv")
        let toolsDir = repoRoot.appending(path: "tools")
        let compiler = toolsDir.appending(path: "lexicon_binary.py")
        let sandhi = toolsDir.appending(path: "lexicon_tone_sandhi.py")

        let outputDir = context.pluginWorkDirectoryURL
        let bin = outputDir.appending(path: "lexicon.bin")
        let info = outputDir.appending(path: "GeneratedLexiconBuildInfo.swift")
        let bigramTSV = packageDir.appending(path: "LexiconSource/bigram.tsv")
        let bigramCompiler = toolsDir.appending(path: "bigram_binary.py")
        let bigramBin = outputDir.appending(path: "bigram.bin")
        let phrasesTSV = packageDir.appending(path: "LexiconSource/abbrev_phrases.tsv")
        let phrasesBin = outputDir.appending(path: "abbrev_phrases.bin")
        let englishTSV = packageDir.appending(path: "LexiconSource/english.tsv")
        let englishCompiler = toolsDir.appending(path: "english_binary.py")
        let englishBin = outputDir.appending(path: "english.bin")
        let nextWordTSV = packageDir.appending(path: "LexiconSource/nextword.tsv")
        let nextWordBin = outputDir.appending(path: "nextword.bin")
        let languageModelSource = packageDir.appending(path: "LexiconSource/lm_fp16.bin")
        let languageModelCompiler = toolsDir.appending(path: "lm_binary.py")
        let languageModelBin = outputDir.appending(path: "lm.bin")

        return [
            .buildCommand(
                displayName: "編譯詞庫 lexicon.tsv -> lexicon.bin",
                executable: URL(fileURLWithPath: "/usr/bin/python3"),
                arguments: ["-I", "-B", compiler.path, tsv.path, bin.path, "--swift-info", info.path],
                environment: ["PYTHONDONTWRITEBYTECODE": "1"],
                inputFiles: [tsv, compiler, sandhi],
                outputFiles: [bin, info]
            ),
            .buildCommand(
                displayName: "編譯 bigram.tsv -> bigram.bin",
                executable: URL(fileURLWithPath: "/usr/bin/python3"),
                arguments: ["-I", "-B", bigramCompiler.path, bigramTSV.path, bigramBin.path],
                environment: ["PYTHONDONTWRITEBYTECODE": "1"],
                inputFiles: [bigramTSV, bigramCompiler],
                outputFiles: [bigramBin]
            ),
            .buildCommand(
                displayName: "編譯簡拼片語表 abbrev_phrases.tsv -> abbrev_phrases.bin",
                executable: URL(fileURLWithPath: "/usr/bin/python3"),
                arguments: ["-I", "-B", compiler.path, phrasesTSV.path, phrasesBin.path, "--no-sandhi-check"],
                environment: ["PYTHONDONTWRITEBYTECODE": "1"],
                inputFiles: [phrasesTSV, compiler],
                outputFiles: [phrasesBin]
            ),
            .buildCommand(
                displayName: "編譯英文詞表 english.tsv -> english.bin",
                executable: URL(fileURLWithPath: "/usr/bin/python3"),
                arguments: ["-I", "-B", englishCompiler.path, englishTSV.path, englishBin.path],
                environment: ["PYTHONDONTWRITEBYTECODE": "1"],
                inputFiles: [englishTSV, englishCompiler],
                outputFiles: [englishBin]
            ),
            .buildCommand(
                displayName: "編譯下一個詞預測表 nextword.tsv -> nextword.bin",
                executable: URL(fileURLWithPath: "/usr/bin/python3"),
                arguments: ["-I", "-B", bigramCompiler.path, nextWordTSV.path, nextWordBin.path],
                environment: ["PYTHONDONTWRITEBYTECODE": "1"],
                inputFiles: [nextWordTSV, bigramCompiler],
                outputFiles: [nextWordBin]
            ),
            .buildCommand(
                displayName: "轉換語言模型 lm_fp16.bin -> lm.bin",
                executable: URL(fileURLWithPath: "/usr/bin/python3"),
                arguments: ["-I", "-B", languageModelCompiler.path, languageModelSource.path, languageModelBin.path],
                environment: ["PYTHONDONTWRITEBYTECODE": "1"],
                inputFiles: [languageModelSource, languageModelCompiler],
                outputFiles: [languageModelBin]
            )
        ]
    }
}
