import Foundation

/// 一次按鍵的觸點：相對所按鍵中心的偏移，單位為鍵寬／鍵高（與打字紀錄的 dx/dy 相同，紀錄另乘 1000 存成整數）
public struct TouchPoint: Equatable, Hashable, Sendable {
    public var dx: Double
    public var dy: Double

    public init(dx: Double, dy: Double) {
        self.dx = dx
        self.dy = dy
    }
}

/// 觸控各機適應（第 3 步）：記住這支手機上每個注音鍵的習慣觸點，調整按鍵層級解碼「換成鄰鍵」的代價。
///
/// - 只當分數、不硬改：觸點越偏向鄰鍵，換成鄰鍵的代價越小，但仍須整句比照打明顯更合理才會採用（照打優先不變）。
/// - 每鍵累積 `minSamples` 次才採用個人偏移，偏移上限 `maxOffset`（半鍵寬）；未滿前以鍵的幾何中心計算。
/// - 只存每鍵 3 個數字（有效次數、平均偏移 x、y），存在鍵盤自己的沙盒，不上傳。
/// - 標記來源：使用者點選的候選讀音（照按鍵對齊），只採用「按到本鍵」或「按到實體鄰鍵」的位置。
public struct TouchKeyModel: Equatable, Sendable {
    public struct Config: Equatable, Sendable {
        /// 觸點散布（鍵寬／鍵高）；2026-11 實機 4.3 萬鍵：同鍵內約 0.23／0.17（落在鍵內的截斷值，實際略大）
        public var sigmaX: Double = 0.25
        public var sigmaY: Double = 0.20
        /// 觸點對數似然比換算成代價的比例
        public var weight: Double = 0.25
        /// 觸點對數似然比的基準：等於此值時代價維持 `KeyEditCosts.substitution`
        public var referenceLogRatio: Double = -4.0
        /// 觸點明顯偏向鄰鍵時的代價上限（仍為負值，只當分數）
        public var strongestCost: Double = -0.3
        /// 觸點在鍵中央時代價最多比預設再低多少
        public var weakestCostDelta: Double = -2.0
        /// 累積幾次才採用個人偏移
        public var minSamples: Double = 30
        /// 個人偏移上限（鍵寬／鍵高）
        public var maxOffset: Double = 0.5
        /// 有效次數上限：之後以指數移動平均更新，舊習慣逐漸淡出
        public var memory: Double = 300

        public init() {}
    }

    public struct KeyStat: Codable, Equatable, Sendable {
        public var count: Double
        public var meanX: Double
        public var meanY: Double
    }

    public var config: Config
    public private(set) var stats: [String: KeyStat]

    public init(config: Config = Config(), stats: [String: KeyStat] = [:]) {
        self.config = config
        self.stats = stats
    }

    /// 注音鍵中心（x 以鍵寬、y 以排為單位），由 `ZhuyinKeyboardLayout.standard` 主鍵區推得
    static let centers: [String: (x: Double, y: Double)] = {
        var result: [String: (x: Double, y: Double)] = [:]
        for (rowIndex, row) in ZhuyinKeyboardLayout.standard.mainRows.enumerated() {
            var x = 0.0
            for key in row {
                defer { x += key.widthWeight }
                guard case .decode(let symbol) = key.tapAction, BopomofoSymbol.isValid(symbol) else { continue }
                result[symbol] = ((x + key.widthWeight / 2) / 100.0, Double(rowIndex))
            }
        }
        return result
    }()

    /// 採用中的個人偏移（未滿 `minSamples` 為 0）
    func offset(of symbol: String) -> (x: Double, y: Double) {
        guard let stat = stats[symbol], stat.count >= config.minSamples else { return (0, 0) }
        let limit = config.maxOffset
        return (min(limit, max(-limit, stat.meanX)), min(limit, max(-limit, stat.meanY)))
    }

    /// 觸點在 `hit` 鍵上時，把它換成鄰鍵 `neighbor` 的代價（負值）
    public func substitutionCost(hit: String, neighbor: String, touch: TouchPoint, base: Double) -> Double {
        guard let hitCenter = Self.centers[hit], Self.centers[neighbor] != nil else { return base }
        let x = hitCenter.x + touch.dx
        let y = hitCenter.y + touch.dy
        func logLikelihood(_ symbol: String) -> Double {
            let center = Self.centers[symbol]!
            let shift = offset(of: symbol)
            let zx = (x - center.x - shift.x) / config.sigmaX
            let zy = (y - center.y - shift.y) / config.sigmaY
            return -(zx * zx + zy * zy) / 2
        }
        let ratio = logLikelihood(neighbor) - logLikelihood(hit)
        let cost = base + config.weight * (ratio - config.referenceLogRatio)
        return min(config.strongestCost, max(base + config.weakestCostDelta, cost))
    }

    /// 每個按鍵換成各實體鄰鍵的代價；沒有觸點的按鍵為 nil（沿用預設代價）
    public func substitutionCosts(keys: [String], touches: [TouchPoint?], base: Double) -> [[String: Double]?] {
        keys.indices.map { index -> [String: Double]? in
            guard index < touches.count, let touch = touches[index] else { return nil }
            let neighbors = ZhuyinKeyAdjacency.neighbors[keys[index]] ?? []
            guard !neighbors.isEmpty else { return nil }
            var costs: [String: Double] = [:]
            for neighbor in neighbors {
                costs[neighbor] = substitutionCost(hit: keys[index], neighbor: neighbor, touch: touch, base: base)
            }
            return costs
        }
    }

    /// 記錄一次按鍵：按到 `hit`、本意是 `intended`（須為同一鍵或實體鄰鍵）
    public mutating func learn(hit: String, intended: String, touch: TouchPoint) {
        guard hit == intended || (ZhuyinKeyAdjacency.neighbors[hit] ?? []).contains(intended),
              let hitCenter = Self.centers[hit], let target = Self.centers[intended] else { return }
        let offsetX = hitCenter.x + touch.dx - target.x
        let offsetY = hitCenter.y + touch.dy - target.y
        guard abs(offsetX) < 1.5, abs(offsetY) < 1.5 else { return }
        var stat = stats[intended] ?? KeyStat(count: 0, meanX: 0, meanY: 0)
        let count = min(stat.count + 1, config.memory)
        stat.meanX += (offsetX - stat.meanX) / count
        stat.meanY += (offsetY - stat.meanY) / count
        stat.count = count
        stats[intended] = stat
    }

    /// 依使用者點選的讀音學習：`keys` 與 `touches` 為實際按鍵（退格後的結果），`intendedReading` 為選定候選的讀音
    public mutating func learn(keys: [String], touches: [TouchPoint?], intendedReading: String) {
        let intended = intendedReading.map(String.init).filter { BopomofoSymbol.isValid($0) }
        let aligned = Self.align(typed: keys, intended: intended)
        for (index, want) in aligned.enumerated() {
            guard let want, index < touches.count, let touch = touches[index] else { continue }
            learn(hit: keys[index], intended: want, touch: touch)
        }
    }

    public mutating func reset() {
        stats.removeAll()
    }

    /// 編輯距離對齊：回傳每個實際按鍵對應的本意符號（多按的位置為 nil）；鄰鍵或聲調互換的替換代價較低
    static func align(typed: [String], intended: [String]) -> [String?] {
        let n = typed.count, m = intended.count
        guard n > 0 else { return [] }
        func substitution(_ a: String, _ b: String) -> Double {
            if a == b { return 0 }
            let bothTones = BopomofoSymbol.tones.contains(a) && BopomofoSymbol.tones.contains(b)
            return bothTones || (ZhuyinKeyAdjacency.neighbors[a] ?? []).contains(b) ? 0.8 : 1
        }
        var table = Array(repeating: Array(repeating: 0.0, count: m + 1), count: n + 1)
        for i in 0...n { table[i][0] = Double(i) }
        for j in 0...m { table[0][j] = Double(j) }
        if n > 0 && m > 0 {
            for i in 1...n {
                for j in 1...m {
                    table[i][j] = min(
                        table[i - 1][j] + 1,
                        table[i][j - 1] + 1,
                        table[i - 1][j - 1] + substitution(typed[i - 1], intended[j - 1])
                    )
                }
            }
        }
        var result = [String?](repeating: nil, count: n)
        var i = n, j = m
        while i > 0 && j > 0 {
            if abs(table[i][j] - (table[i - 1][j - 1] + substitution(typed[i - 1], intended[j - 1]))) < 1e-9 {
                result[i - 1] = intended[j - 1]
                i -= 1
                j -= 1
            } else if abs(table[i][j] - (table[i - 1][j] + 1)) < 1e-9 {
                i -= 1
            } else {
                j -= 1
            }
        }
        return result
    }

    // MARK: - 存檔

    private struct Stored: Codable {
        var version: Int
        var stats: [String: KeyStat]
    }

    public func encoded() -> Data? {
        try? JSONEncoder().encode(Stored(version: 1, stats: stats))
    }

    public static func load(from url: URL, config: Config = Config()) -> TouchKeyModel {
        guard let data = try? Data(contentsOf: url),
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              stored.version == 1 else { return TouchKeyModel(config: config) }
        return TouchKeyModel(config: config, stats: stored.stats)
    }

    /// 預設存放位置：鍵盤擴充功能自己的沙盒 `Documents/touch_model_v1.json`
    public static func defaultSandboxURL() -> URL {
        (FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory()))
            .appendingPathComponent("touch_model_v1.json")
    }
}
