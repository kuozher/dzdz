import Accelerate
import Foundation
import os

/// 字級 Transformer 語言模型（只打分、不生成），供 `NeuralReranker` 判斷整段候選在前文之後的通順程度。
///
/// - 權重 `lm.bin` 由建置外掛從 `LexiconSource/lm_fp16.bin` 轉成 fp32（`tools/lm_binary.py`），以 mmap 唯讀映射：
///   乾淨分頁不計入擴充功能的 phys_footprint（2026-11-17 實機：鍵盤 footprint +0.9MB）。
/// - 線性層權重已預先轉置成 [輸入, 輸出]，sgemm 以 NoTrans 呼叫，避免 Accelerate 另外打包複製權重。
/// - 架構同 `tools/neural_lm/train.py`：pre-LN、因果注意力、GELU(erf)、輸出層與嵌入共用；4 層、寬 256、字表 6004。
/// - 前文算一次留 K/V 快取（`Context`），各候選共用；各候選第 1 個字的機率（前文最後位置的輸出層）也只算一次。
/// - GELU 的 erf 以有理函數近似、用 vDSP 整段計算（2026-11-24；與逐個 erff 的分數差 < 2e-5，Mac 候選計算 −16%）。
/// - 暫存區（`Workspace`）放在池裡重複使用，不在每次呼叫配置釋放：每次約 1～2 MiB 的配置釋放會讓配置器留下高水位。
///   每次呼叫從池裡取一份獨占，可多執行緒同時使用（評測平行執行；鍵盤為主執行緒＋背景預算前文，最多兩份）。
public final class CharLM: @unchecked Sendable {
    let vocab: Int, dim: Int, layers: Int, heads: Int, ctx: Int
    private let base: UnsafeRawPointer
    private let emb: UnsafePointer<Float>      // [V, D]：輸入查表
    private let embT: UnsafePointer<Float>     // [D, V]：輸出層
    private let pos: UnsafePointer<Float>
    private struct Layer: @unchecked Sendable {
        let ln1w, ln1b, qkv, proj, ln2w, ln2b, fc1, fc2: UnsafePointer<Float>   // 線性層皆為 [輸入, 輸出]
    }
    private let blocks: [Layer]
    private let lnw: UnsafePointer<Float>, lnb: UnsafePointer<Float>
    /// 字（單一 Unicode scalar）→ 編號
    private let index: [UInt32: Int32]
    /// 閒置的暫存區
    private let workspaces = OSAllocatedUnfairLock(initialState: [Workspace]())

    static let headerSize = 16384
    static let bosToken: Int32 = 1, unknownToken: Int32 = 2, latinToken: Int32 = 3

    private static let cachedShared: CharLM? = {
        guard let url = CoreResources.url(forResource: "lm", withExtension: "bin") else { return nil }
        return try? CharLM(fileURL: url)
    }()

    /// 隨套件打包的模型（`lm.bin`）；找不到或格式錯誤時為 nil，重排自動停用
    public static func sharedDefault() -> CharLM? {
        cachedShared
    }

    init(fileURL: URL) throws(LexiconStoreError) {
        let fd = open(fileURL.path, O_RDONLY)
        guard fd >= 0 else { throw .resourceNotFound }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size > Self.headerSize else { throw .invalidFormat }
        let size = Int(info.st_size)
        guard let mapped = mmap(nil, size, PROT_READ, MAP_PRIVATE, fd, 0), mapped != MAP_FAILED else {
            throw .invalidFormat
        }
        let raw = UnsafeRawPointer(mapped)
        func u32(_ offset: Int) -> Int {
            Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
        }
        let magicOK = Array(UnsafeRawBufferPointer(start: raw, count: 4)) == Array("CLM2".utf8)
        let V = u32(4), D = u32(8), L = u32(12), H = u32(16), T = u32(20), vocabLength = u32(24)
        let total = Int(UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 28, as: UInt64.self)))
        let floats = V * D * 2 + T * D + L * (4 * D + 12 * D * D) + 2 * D
        // V > 3：前 4 個編號是特殊符號（<pad>、<s>、<unk>、<x>）；T ≥ 26：`prepare` 保留 24 個位置給候選，前文至少要有 <s>
        guard magicOK, total == size, V > 3, D > 0, L > 0, T >= 26, H > 0, D % H == 0,
              Self.headerSize + floats * 4 + vocabLength == size else {
            munmap(mapped, size)
            throw .invalidFormat
        }
        var offset = Self.headerSize
        func take(_ n: Int) -> UnsafePointer<Float> {
            let pointer = (raw + offset).assumingMemoryBound(to: Float.self)
            offset += n * 4
            return pointer
        }
        emb = take(V * D)
        embT = take(D * V)
        pos = take(T * D)
        var blocks: [Layer] = []
        for _ in 0..<L {
            blocks.append(Layer(ln1w: take(D), ln1b: take(D), qkv: take(3 * D * D), proj: take(D * D),
                                ln2w: take(D), ln2b: take(D), fc1: take(4 * D * D), fc2: take(4 * D * D)))
        }
        self.blocks = blocks
        lnw = take(D)
        lnb = take(D)
        let vocabText = String(decoding: UnsafeRawBufferPointer(start: raw + offset, count: vocabLength), as: UTF8.self)
        let tokens = vocabText.split(separator: "\n", omittingEmptySubsequences: false)
        guard tokens.count == V else {
            munmap(mapped, size)
            throw .invalidFormat
        }
        var index: [UInt32: Int32] = [:]
        index.reserveCapacity(V)
        for (i, token) in tokens.enumerated() where token.unicodeScalars.count == 1 {
            index[token.unicodeScalars.first!.value] = Int32(i)
        }
        self.index = index
        base = raw
        vocab = V; dim = D; layers = L; heads = H; ctx = T
    }

    /// 背景算前文並順便算一個字的分數：前文計算讀進輸入層與各層權重，一個字的分數讀進輸出層（`embT`），
    /// 第一次讀權重分頁約 23ms，不落在組字按鍵上
    func prepareAndTouchOutput(_ text: String) -> Context {
        let context = prepare(text)
        _ = score(context, ["的"])
        return context
    }

    /// 字表外的字數（不含 ASCII）：這些字模型只看到 `<unk>`，分數沒有意義
    func unknownCount(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { $0 + (!$1.isASCII && index[$1.value] == nil ? 1 : 0) }
    }

    /// 與 `tools/neural_lm/rerank.py` 的 encode 相同：連續英數字併成一個 `<x>`，略過空白，字表外為 `<unk>`
    func encode(_ text: String) -> [Int32] {
        var out: [Int32] = []
        var inLatin = false
        for scalar in text.unicodeScalars {
            if scalar.isASCII, scalar.properties.isAlphabetic || (48...57).contains(scalar.value) {
                if !inLatin { out.append(Self.latinToken) }
                inLatin = true
                continue
            }
            inLatin = false
            if scalar.properties.isWhitespace { continue }
            out.append(index[scalar.value] ?? Self.unknownToken)
        }
        return out
    }

    // MARK: - 前文快取

    /// 前文的每層 K/V 與最後位置的輸出隱藏層（建立後唯讀，可在背景建立後交給主執行緒）
    final class Context: @unchecked Sendable {
        let length: Int                 // 含 <s>
        let k: [UnsafeMutablePointer<Float>], v: [UnsafeMutablePointer<Float>]   // 每層 length×D
        let last: UnsafeMutablePointer<Float>
        init(length: Int, k: [UnsafeMutablePointer<Float>], v: [UnsafeMutablePointer<Float>], last: UnsafeMutablePointer<Float>) {
            self.length = length; self.k = k; self.v = v; self.last = last
        }
        deinit {
            k.forEach { $0.deallocate() }
            v.forEach { $0.deallocate() }
            last.deallocate()
        }
    }

    /// 前文文字 → 快取。過長時保留尾端，留 24 個位置給候選
    func prepare(_ text: String) -> Context {
        let ids = [Self.bosToken] + encode(text).suffix(ctx - 25)
        let n = ids.count
        return withWorkspace { ws in
            let kv = forward(tokens: ids, positions: Array(0..<n), segmentStart: [Int](repeating: 0, count: n),
                             past: nil, keepKV: true, ws)
            let last = UnsafeMutablePointer<Float>.allocate(capacity: dim)
            last.update(from: ws.h + (n - 1) * dim, count: dim)
            return Context(length: n, k: kv.k, v: kv.v, last: last)
        }
    }

    /// 每個候選的 log P(候選 | 前文)
    func score(_ context: Context, _ candidates: [String]) -> [Float] {
        withWorkspace { score(context, candidates, $0) }
    }

    private func score(_ context: Context, _ candidates: [String], _ ws: Workspace) -> [Float] {
        let encoded = candidates.map(encode)
        let D = dim
        // 候選最後一個字只當預測目標，不必前向
        var tokens: [Int32] = [], positions: [Int] = [], segmentStart: [Int] = []
        var lengths: [Int] = []
        for ids in encoded {
            let n = min(ids.count, ctx - context.length + 1)
            lengths.append(n)
            let start = tokens.count
            for t in 0..<max(0, n - 1) {
                tokens.append(ids[t]); positions.append(context.length + t); segmentStart.append(start)
            }
        }
        if !tokens.isEmpty {
            _ = forward(tokens: tokens, positions: positions, segmentStart: segmentStart, past: context, keepKV: false, ws)
        }
        let hidden = ws.h

        // 輸出列：第 0 列為前文最後位置（各候選第 1 個字共用，只算一次），之後為各候選前 n−1 字；
        // 每列要查的（目標字, 候選序號）
        var rows: [(UnsafePointer<Float>, [(Int32, Int)])] = [(UnsafePointer(context.last), [])]
        var row = 0
        for (ci, n) in lengths.enumerated() where n > 0 {
            rows[0].1.append((encoded[ci][0], ci))
            if n > 1 {
                for t in 1..<n { rows.append((UnsafePointer(hidden + (row + t - 1) * D), [(encoded[ci][t], ci)])) }
            }
            row += n - 1
        }
        var scores = [Float](repeating: 0, count: candidates.count)
        let chunk = Workspace.chunk
        let buffer = ws.buffer, logits = ws.logits, scratch = ws.scratch
        var i = 0
        while i < rows.count {
            let m = min(chunk, rows.count - i)
            for j in 0..<m { (buffer + j * D).update(from: rows[i + j].0, count: D) }
            linear(buffer, m, D, embT, vocab, logits)
            for j in 0..<m {
                let logit = logits + j * vocab
                let normalizer = logSumExp(logit, vocab, scratch)
                for (target, ci) in rows[i + j].1 { scores[ci] += logit[Int(target)] - normalizer }
            }
            i += m
        }
        // 編碼後沒有任何字（空字串、只有空白）的候選沒有機率可言，給 −∞ 讓它不會勝出
        for (ci, n) in lengths.enumerated() where n == 0 { scores[ci] = -.infinity }
        return scores
    }

    // MARK: - 前向

    /// 第 r 列可看到前文快取全部位置，以及同段 segmentStart[r]...r 的列。
    /// 最終 LN 後隱藏層（R×D）寫在 `ws.h`（下次使用這份暫存區前有效）；回傳（keepKV 時）每層 K/V（呼叫者擁有）
    private func forward(tokens: [Int32], positions: [Int], segmentStart: [Int], past: Context?, keepKV: Bool,
                         _ ws: Workspace) -> (k: [UnsafeMutablePointer<Float>], v: [UnsafeMutablePointer<Float>]) {
        let R = tokens.count, D = dim, hd = dim / heads, pastLength = past?.length ?? 0
        ws.reserve(rows: R, keys: pastLength + R)
        let x = ws.x, h = ws.h, qkv = ws.qkv, att = ws.att, tmp = ws.tmp, ff = ws.ff, sc = ws.sc
        var ks: [UnsafeMutablePointer<Float>] = [], vs: [UnsafeMutablePointer<Float>] = []

        for r in 0..<R {
            vDSP_vadd(emb + Int(tokens[r]) * D, 1, pos + positions[r] * D, 1, x + r * D, 1, vDSP_Length(D))
        }
        var scale = 1 / sqrtf(Float(hd))
        for l in 0..<layers {
            let w = blocks[l]
            layerNorm(x, h, R, w.ln1w, w.ln1b)
            linear(h, R, D, w.qkv, 3 * D, qkv)
            for r in 0..<R {
                let s0 = segmentStart[r]
                let keyCount = pastLength + (r - s0 + 1)
                for head in 0..<heads {
                    let q = qkv + r * 3 * D + head * hd
                    for j in 0..<pastLength {
                        vDSP_dotpr(q, 1, past!.k[l] + j * D + head * hd, 1, sc + j, vDSP_Length(hd))
                    }
                    for s in s0...r {
                        vDSP_dotpr(q, 1, qkv + s * 3 * D + D + head * hd, 1, sc + pastLength + (s - s0), vDSP_Length(hd))
                    }
                    vDSP_vsmul(sc, 1, &scale, sc, 1, vDSP_Length(keyCount))
                    softmax(sc, keyCount)
                    let o = att + r * D + head * hd
                    o.update(repeating: 0, count: hd)
                    for j in 0..<pastLength {
                        vDSP_vsma(past!.v[l] + j * D + head * hd, 1, sc + j, o, 1, o, 1, vDSP_Length(hd))
                    }
                    for s in s0...r {
                        vDSP_vsma(qkv + s * 3 * D + 2 * D + head * hd, 1, sc + pastLength + (s - s0), o, 1, o, 1, vDSP_Length(hd))
                    }
                }
            }
            if keepKV {
                let k = UnsafeMutablePointer<Float>.allocate(capacity: R * D)
                let v = UnsafeMutablePointer<Float>.allocate(capacity: R * D)
                for r in 0..<R {
                    (k + r * D).update(from: qkv + r * 3 * D + D, count: D)
                    (v + r * D).update(from: qkv + r * 3 * D + 2 * D, count: D)
                }
                ks.append(k); vs.append(v)
            }
            linear(att, R, D, w.proj, D, tmp)
            vDSP_vadd(x, 1, tmp, 1, x, 1, vDSP_Length(R * D))
            layerNorm(x, h, R, w.ln2w, w.ln2b)
            linear(h, R, D, w.fc1, 4 * D, ff)
            gelu(ff, R * 4 * D, ws)
            linear(ff, R, 4 * D, w.fc2, D, tmp)
            vDSP_vadd(x, 1, tmp, 1, x, 1, vDSP_Length(R * D))
        }
        layerNorm(x, h, R, lnw, lnb)
        return (ks, vs)
    }

    // MARK: - 暫存區

    /// 一次呼叫（prepare 或 score）用到的全部暫存；依需要變大、不縮小
    final class Workspace: @unchecked Sendable {   // 同一時間只由取得它的那次呼叫使用
        static let chunk = 32
        let dim: Int
        private(set) var rows = 0, keys = 0
        private(set) var x, h, att, tmp: UnsafeMutablePointer<Float>   // R×D
        private(set) var qkv: UnsafeMutablePointer<Float>              // R×3D
        private(set) var ff: UnsafeMutablePointer<Float>               // R×4D
        private(set) var sc: UnsafeMutablePointer<Float>               // 前文＋R
        let buffer, logits, scratch: UnsafeMutablePointer<Float>       // 輸出層：chunk×D、chunk×V、V
        static let geluChunk = 4096
        let gelu0, gelu1, gelu2: UnsafeMutablePointer<Float>           // GELU 分段暫存：各 geluChunk

        init(dim: Int, vocab: Int) {
            self.dim = dim
            x = .allocate(capacity: 0); h = .allocate(capacity: 0); att = .allocate(capacity: 0)
            tmp = .allocate(capacity: 0); qkv = .allocate(capacity: 0); ff = .allocate(capacity: 0)
            sc = .allocate(capacity: 0)
            buffer = .allocate(capacity: Self.chunk * dim)
            logits = .allocate(capacity: Self.chunk * vocab)
            scratch = .allocate(capacity: vocab)
            gelu0 = .allocate(capacity: Self.geluChunk)
            gelu1 = .allocate(capacity: Self.geluChunk)
            gelu2 = .allocate(capacity: Self.geluChunk)
        }

        deinit {
            [x, h, att, tmp, qkv, ff, sc, buffer, logits, scratch, gelu0, gelu1, gelu2].forEach { $0.deallocate() }
        }

        /// 確保容量至少 `rows` 列、`keys` 個注意力位置；不足時以 64 為單位放大，減少重新配置
        func reserve(rows needRows: Int, keys needKeys: Int) {
            if needRows > rows {
                let n = (needRows + 63) / 64 * 64
                [x, h, att, tmp, qkv, ff].forEach { $0.deallocate() }
                x = .allocate(capacity: n * dim); h = .allocate(capacity: n * dim)
                att = .allocate(capacity: n * dim); tmp = .allocate(capacity: n * dim)
                qkv = .allocate(capacity: n * 3 * dim); ff = .allocate(capacity: n * 4 * dim)
                rows = n
            }
            if needKeys > keys {
                let n = (needKeys + 63) / 64 * 64
                sc.deallocate()
                sc = .allocate(capacity: n)
                keys = n
            }
        }
    }

    /// 從池裡取一份暫存區獨占使用，用完放回
    private func withWorkspace<T>(_ body: (Workspace) -> T) -> T {
        let ws = workspaces.withLock { $0.popLast() } ?? Workspace(dim: dim, vocab: vocab)
        defer { workspaces.withLock { $0.append(ws) } }
        return body(ws)
    }

    /// 釋放閒置的暫存區（記憶體警告用；使用中的那份用完後仍會放回池裡）
    func releaseWorkspaces() {
        let idle = workspaces.withLock { s -> [Workspace] in
            defer { s.removeAll() }
            return s
        }
        _ = idle   // 在鎖外釋放
    }

    // MARK: - 基本運算

    /// y[R×N] = x[R×K] · Wt[K×N]（列優先、皆不轉置：Mac 實測不額外複製權重，且比 cblas 轉置呼叫快）
    private func linear(_ x: UnsafePointer<Float>, _ R: Int, _ K: Int, _ Wt: UnsafePointer<Float>, _ N: Int,
                        _ y: UnsafeMutablePointer<Float>) {
        vDSP_mmul(x, 1, Wt, 1, y, 1, vDSP_Length(R), vDSP_Length(N), vDSP_Length(K))
    }

    private func layerNorm(_ x: UnsafePointer<Float>, _ y: UnsafeMutablePointer<Float>, _ R: Int,
                           _ w: UnsafePointer<Float>, _ b: UnsafePointer<Float>) {
        let D = dim, n = vDSP_Length(dim)
        for r in 0..<R {
            let xi = x + r * D, yi = y + r * D
            var mean: Float = 0
            vDSP_meanv(xi, 1, &mean, n)
            var negative = -mean
            vDSP_vsadd(xi, 1, &negative, yi, 1, n)
            var squares: Float = 0
            vDSP_dotpr(yi, 1, yi, 1, &squares, n)
            var inverse = 1 / sqrtf(squares / Float(D) + 1e-5)
            vDSP_vsmul(yi, 1, &inverse, yi, 1, n)
            vDSP_vma(yi, 1, w, 1, b, 1, yi, 1, n)
        }
    }

    /// GELU(erf)：erf 以有理函數近似（與 Eigen 的 float 版相同係數，|x| > 4 截斷；與 erff 最大差約 1e-6），
    /// 用 vDSP 整段計算，比逐個呼叫 erff 快約 3 倍（2026-11-24 Mac 量測）。分段處理，暫存只要 3 × `geluChunk`
    private func gelu(_ x: UnsafeMutablePointer<Float>, _ n: Int, _ ws: Workspace) {
        var start = 0
        while start < n {
            let count = min(Workspace.geluChunk, n - start)
            let v = x + start, N = vDSP_Length(count)
            let c = ws.gelu0, x2 = ws.gelu1, q = ws.gelu2
            var scale: Float = 0.70710678118654752, low: Float = -4, high: Float = 4, one: Float = 1, half: Float = 0.5
            vDSP_vsmul(v, 1, &scale, c, 1, N)
            vDSP_vclip(c, 1, &low, &high, c, 1, N)
            vDSP_vsq(c, 1, x2, 1, N)
            vDSP_vpoly(Self.erfDenominator, 1, x2, 1, q, 1, N, vDSP_Length(Self.erfDenominator.count - 1))
            vDSP_vpoly(Self.erfNumerator, 1, x2, 1, x2, 1, N, vDSP_Length(Self.erfNumerator.count - 1))
            vDSP_vmul(x2, 1, c, 1, c, 1, N)
            vDSP_vdiv(q, 1, c, 1, c, 1, N)       // c = erf(v / √2)
            vDSP_vsadd(c, 1, &one, c, 1, N)
            vDSP_vmul(c, 1, v, 1, v, 1, N)
            vDSP_vsmul(v, 1, &half, v, 1, N)
            start += count
        }
    }

    /// erf(x) ≈ x · P(x²) / Q(x²)，係數由高次到低次（vDSP_vpoly 的順序）
    static let erfNumerator: [Float] = [-2.72614225801306e-10, 2.77068142495902e-08, -2.10102402082508e-06,
                                        -5.69250639462346e-05, -7.34990630326855e-04, -2.95459980854025e-03,
                                        -1.60960333262415e-02]
    static let erfDenominator: [Float] = [-1.45660718464996e-05, -2.13374055278905e-04, -1.68282697438203e-03,
                                          -7.37332916720468e-03, -1.42647390514189e-02]

    private func softmax(_ x: UnsafeMutablePointer<Float>, _ n: Int) {
        var maximum: Float = 0
        vDSP_maxv(x, 1, &maximum, vDSP_Length(n))
        var negative = -maximum
        vDSP_vsadd(x, 1, &negative, x, 1, vDSP_Length(n))
        var count = Int32(n)
        vvexpf(x, x, &count)
        var sum: Float = 0
        vDSP_sve(x, 1, &sum, vDSP_Length(n))
        vDSP_vsdiv(x, 1, &sum, x, 1, vDSP_Length(n))
    }

    private func logSumExp(_ x: UnsafePointer<Float>, _ n: Int, _ scratch: UnsafeMutablePointer<Float>) -> Float {
        var maximum: Float = 0
        vDSP_maxv(x, 1, &maximum, vDSP_Length(n))
        var negative = -maximum
        vDSP_vsadd(x, 1, &negative, scratch, 1, vDSP_Length(n))
        var count = Int32(n)
        vvexpf(scratch, scratch, &count)
        var sum: Float = 0
        vDSP_sve(scratch, 1, &sum, vDSP_Length(n))
        return maximum + logf(sum)
    }
}

/// 送字後在背景先算好前文（`CharLM.Context`），組字第 1 鍵直接取用；還沒算完或前文不同時，呼叫端照常當場計算。
/// 同時只跑一個背景計算：跑的期間又送字，就在跑完後改算最新的前文，中間的不算
final class LanguageModelContextPrefetcher: @unchecked Sendable {
    private struct State {
        var wanted: String?                                   // 等著算的前文（只留最新的）
        var running: String?                                  // 正在算的前文
        var ready: (text: String, context: CharLM.Context)?   // 算好、還沒被取用
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let model: CharLM

    init(model: CharLM) {
        self.model = model
    }

    func request(_ text: String) {
        let start = state.withLock { s -> Bool in
            guard s.ready?.text != text, s.running != text else {
                s.wanted = nil
                return false
            }
            s.wanted = text
            return s.running == nil
        }
        if start {
            DispatchQueue.global(qos: .utility).async { self.run() }
        }
    }

    /// 取走與 `text` 相同前文的計算結果（不同或還沒算完時為 nil）
    func take(_ text: String) -> CharLM.Context? {
        state.withLock { s -> CharLM.Context? in
            guard let ready = s.ready, ready.text == text else { return nil }
            s.ready = nil
            return ready.context
        }
    }

    /// 丟掉算好還沒取用的前文（記憶體警告用）
    func discard() {
        state.withLock { $0.ready = nil }
    }

    /// 是否已算好 `text` 的前文（測試用）
    func isReady(_ text: String) -> Bool {
        state.withLock { $0.ready?.text == text }
    }

    private func run() {
        var finished: (text: String, context: CharLM.Context)?
        while true {
            let done = finished
            let next = state.withLock { s -> String? in
                if let done { s.ready = done }
                s.running = s.wanted
                s.wanted = nil
                return s.running
            }
            guard let text = next else { return }
            finished = (text, model.prepareAndTouchOutput(text))
        }
    }
}
