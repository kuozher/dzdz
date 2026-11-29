import Foundation

/// 英文拼字建議一筆
public struct EnglishSuggestion: Equatable, Sendable {
    public enum Kind: String, Sendable {
        /// 就是打的字（詞表或學過的字）
        case exact
        /// 打的是開頭，補完
        case completion
        /// 打錯更正
        case correction
        /// 系統「文字替代」（UILexicon 的使用者縮寫）
        case shortcut
        /// 原樣（詞表沒有的字；點選即學習）
        case literal
    }

    /// 送進輸入框的字（已套用大小寫規則）
    public let text: String
    public let kind: Kind
    /// 排序分數（越高越前；不同次查詢之間不可比較）
    public let score: Double

    public init(text: String, kind: Kind, score: Double) {
        self.text = text
        self.kind = kind
        self.score = score
    }
}

/// 標準 QWERTY 字母鍵中心座標（以鍵寬為單位；第二排右移半鍵、第三排右移一鍵半），用於鄰鍵判斷
enum QwertyGeometry {
    private static let rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
    private static let rowOffsets = [0.0, 0.5, 1.5]

    /// 26×26 鄰鍵表：中心距離 ≤ 1.25 鍵寬（左右、上下排含斜角）
    static let adjacent: [Bool] = {
        var center: [UInt8: (Double, Double)] = [:]
        for (r, row) in rows.enumerated() {
            for (c, ch) in row.utf8.enumerated() { center[ch] = (Double(c) + rowOffsets[r], Double(r)) }
        }
        var table = [Bool](repeating: false, count: 26 * 26)
        for a in UInt8(97)...122 {
            for b in UInt8(97)...122 where a != b {
                let (ax, ay) = center[a]!, (bx, by) = center[b]!
                let d = ((ax - bx) * (ax - bx) + (ay - by) * (ay - by)).squareRoot()
                table[Int(a - 97) * 26 + Int(b - 97)] = d <= 1.25
            }
        }
        return table
    }()

    @inline(__always) static func isAdjacent(_ a: UInt8, _ b: UInt8) -> Bool {
        guard a >= 97, a <= 122, b >= 97, b <= 122 else { return false }
        return adjacent[Int(a - 97) * 26 + Int(b - 97)]
    }
}

/// 英文拼字建議：依游標前正在打的字，給補完與打錯更正。
///
/// - 比對一律用小寫查詢鍵（撇號統一為 '）。距離為加權編輯距離：換成鄰鍵、前後對調、連打同字母較便宜。
/// - 在排序好的詞表上逐層走訪（每個前綴是一段連續區段），每層算一列編輯距離，超過上限就剪枝。
/// - 補完：前綴（可帶少量錯字）的距離在上限內時，該區段中詞頻最高的幾個字列為補完候選。
/// - 分數 = log10 詞頻 − 編輯距離 × `editWeight` − 補完扣分 ＋ 學習加分。
public final class EnglishSuggestionEngine {

    public struct Parameters: Sendable {
        /// 每單位編輯距離扣的分（log10 詞頻單位）
        public var editWeight = 3.5
        /// 補完基本扣分
        public var completionPenalty = 1.0
        /// 補完每多一個字母再扣
        public var completionPerLetter = 0.0
        /// 換成鄰鍵的距離
        public var adjacentSubstitution = 0.55
        /// 換成非鄰鍵
        public var substitution = 1.0
        /// 少打一個字母
        public var omission = 1.0
        /// 多打一個字母
        public var insertion = 1.0
        /// 多打的是前一個字母的重複或鄰鍵（手指連帶）
        public var cheapInsertion = 0.6
        /// 前後對調
        public var transposition = 0.6
        /// 每個補完區段取幾個詞
        public var completionsPerRange = 6
        /// 詞表外字的詞頻（學過的字、聯絡人姓名的基準）
        public var unknownWordScore = -6.0
        public init() {}
    }

    public let lexicon: EnglishLexicon
    public var parameters: Parameters
    public let learning: EnglishLearningStore?
    /// 聯絡人姓名等補充詞（UILexicon）：小寫鍵 → 寫法
    private var supplementary: [String: String] = [:]
    /// 系統文字替代：小寫縮寫 → 展開文字
    private var shortcuts: [String: String] = [:]

    public init(lexicon: EnglishLexicon, learning: EnglishLearningStore? = nil, parameters: Parameters = Parameters()) {
        self.lexicon = lexicon
        self.learning = learning
        self.parameters = parameters
    }

    /// 設定 UILexicon 內容：`words` 為姓名等補充詞，`shortcuts` 為（縮寫, 展開文字）
    public func setSystemLexicon(words: [String], shortcuts: [(String, String)]) {
        var supplementary: [String: String] = [:]
        for word in words {
            let key = EnglishLexicon.normalizeKey(word)
            guard EnglishLexicon.isValidKey(key), lexicon.indices(ofKey: key).isEmpty else { continue }
            supplementary[key] = word
        }
        var map: [String: String] = [:]
        for (short, full) in shortcuts {
            let key = EnglishLexicon.normalizeKey(short)
            guard !key.isEmpty, !full.isEmpty, key != EnglishLexicon.normalizeKey(full) else { continue }
            map[key] = full
        }
        self.supplementary = supplementary
        self.shortcuts = map
    }

    /// 是否為已知的字（詞表、學過的字或補充詞），大小寫不拘
    public func isKnownWord(_ word: String) -> Bool {
        let key = EnglishLexicon.normalizeKey(word)
        return !lexicon.indices(ofKey: key).isEmpty
            || supplementary[key] != nil
            || learning?.isActive(key: key) == true
    }

    // MARK: - 查詢

    /// 依打到一半的字 `typed`（只含英文字母與撇號）給建議，最多 `limit` 筆，依分數排序。
    /// 詞表外的字會附上原樣候選（排第二；沒有其他建議時排第一）。
    public func suggestions(for typed: String, limit: Int = 12) -> [EnglishSuggestion] {
        let normalized = typed.replacingOccurrences(of: "\u{2019}", with: "'")
        let key = normalized.lowercased()
        guard EnglishLexicon.isValidKey(key), key.contains(where: { $0 != "'" }) else { return [] }
        let t = Array(key.utf8)
        var best: [String: (score: Double, kind: EnglishSuggestion.Kind, surface: String)] = [:]

        func offer(_ surface: String, _ score: Double, _ kind: EnglishSuggestion.Kind) {
            let lowered = surface.lowercased()
            if let old = best[lowered], old.score >= score { return }
            best[lowered] = (score, kind, surface)
        }

        // 詞表
        searchLexicon(t) { index, cost, isCompletion in
            let surface = lexicon.surface(index)
            var score = lexicon.score(index) - cost * parameters.editWeight
            if isCompletion {
                score -= parameters.completionPenalty + Double(lexicon.keyLength(index) - t.count) * parameters.completionPerLetter
            }
            score += learning?.boost(key: lexicon.key(index)) ?? 0
            offer(surface, score, isCompletion ? .completion : (cost == 0 ? .exact : .correction))
        }

        // 學過的詞表外字、補充詞：逐一算距離（筆數有上限）
        var extras: [(key: String, surface: String, base: Double)] = supplementary.map { ($0.key, $0.value, parameters.unknownWordScore) }
        if let learning {
            for entry in learning.activeOutOfVocabulary() where supplementary[entry.key] == nil {
                extras.append((entry.key, entry.surface, parameters.unknownWordScore))
            }
        }
        let maxCost = Self.maxCost(forLength: t.count)
        for extra in extras {
            let (full, prefix) = distances(typed: t, word: Array(extra.key.utf8))
            let boost = learning?.boost(key: extra.key) ?? 0
            if full <= maxCost {
                offer(extra.surface, extra.base - full * parameters.editWeight + boost, full == 0 ? .exact : .correction)
            }
            if prefix <= maxCost, extra.key.utf8.count > t.count {
                let penalty = parameters.completionPenalty + Double(extra.key.utf8.count - t.count) * parameters.completionPerLetter
                offer(extra.surface, extra.base - prefix * parameters.editWeight - penalty + boost, .completion)
            }
        }

        var results = best.values
            .map { EnglishSuggestion(text: Self.applyCase(of: normalized, to: $0.surface), kind: $0.kind, score: $0.score) }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.text < $1.text }

        // 系統文字替代排最前
        if let expansion = shortcuts[key] {
            results.removeAll { $0.text == expansion }
            results.insert(EnglishSuggestion(text: expansion, kind: .shortcut, score: .infinity), at: 0)
        }
        // 去掉大小寫套用後重複的字
        var seen = Set<String>()
        results = results.filter { seen.insert($0.text).inserted }

        if !isKnownWord(normalized), !seen.contains(normalized) {
            let literal = EnglishSuggestion(text: normalized, kind: .literal, score: -.infinity)
            results.insert(literal, at: min(1, results.count))
        }
        return Array(results.prefix(limit))
    }

    /// 允許的最大編輯距離（依打的長度）
    static func maxCost(forLength n: Int) -> Double {
        switch n {
        case ...1: return 0
        case 2: return 0.6
        case 3...4: return 1.0
        case 5...7: return 2.0
        default: return 2.5
        }
    }

    /// 在詞表上走訪，對每個候選回報（詞條索引, 編輯距離, 是否為補完）
    private func searchLexicon(_ t: [UInt8], _ visit: (Int, Double, Bool) -> Void) {
        let n = t.count
        let maxCost = Self.maxCost(forLength: n)
        let p = parameters
        // rows[d] 為前綴長 d 時對打字前 j 個字母的距離；prefixBytes[d-1] 為該層字母
        // insertion[j]：t[j] 是多打的字母的成本（與前後字母相同或相鄰較便宜）
        let insertion: [Double] = (0..<n).map { j in
            if j > 0 && (t[j] == t[j - 1] || QwertyGeometry.isAdjacent(t[j], t[j - 1])) { return p.cheapInsertion }
            if j + 1 < n && QwertyGeometry.isAdjacent(t[j], t[j + 1]) { return p.cheapInsertion }
            return p.insertion
        }
        var rows = [[Double]](repeating: [Double](repeating: 0, count: n + 1), count: n + Int(maxCost.rounded(.up)) + 2)
        var prefix = [UInt8](repeating: 0, count: rows.count)
        for j in 1...n {
            rows[0][j] = rows[0][j - 1] + insertion[j - 1]
        }

        func walk(_ lo: Int, _ hi: Int, _ depth: Int) {
            let row = rows[depth]
            // 這個前綴本身就是完整的字
            var childStart = lo
            while childStart < hi && lexicon.keyLength(childStart) == depth { childStart += 1 }
            if depth > 0 && row[n] <= maxCost {
                for i in lo..<childStart { visit(i, row[n], false) }
            }
            // 補完：前綴至少和打的一樣長，且距離在上限內
            if depth >= n && depth > 0 && row[n] <= maxCost && childStart < hi {
                topCompletions(childStart, hi).forEach { visit($0, row[n], true) }
            }
            guard depth + 1 < rows.count, childStart < hi else { return }
            var i = childStart
            while i < hi {
                let c = lexicon.keyByte(i, depth)
                let end = lexicon.upperBound(i, hi, depth: depth, byte: c)
                prefix[depth] = c
                let d = depth + 1
                var minValue = Double.infinity
                rows[d][0] = rows[depth][0] + p.omission
                minValue = rows[d][0]
                for j in 1...n {
                    let typedByte = t[j - 1]
                    let sub = typedByte == c ? 0 : (QwertyGeometry.isAdjacent(typedByte, c) ? p.adjacentSubstitution : p.substitution)
                    var v = min(rows[depth][j - 1] + sub, rows[depth][j] + p.omission, rows[d][j - 1] + insertion[j - 1])
                    if d > 1 && j > 1 && c == t[j - 2] && prefix[depth - 1] == typedByte && c != typedByte {
                        v = min(v, rows[d - 2][j - 2] + p.transposition)
                    }
                    rows[d][j] = v
                    minValue = min(minValue, v)
                }
                if minValue <= maxCost { walk(i, end, d) }
                i = end
            }
        }

        walk(0, lexicon.count, 0)
    }

    /// 區段中詞頻最高的幾個詞
    private func topCompletions(_ lo: Int, _ hi: Int) -> [Int] {
        let k = parameters.completionsPerRange
        var top: [(Int, Double)] = []
        for i in lo..<hi {
            let s = lexicon.score(i)
            if top.count < k {
                top.append((i, s))
                if top.count == k { top.sort { $0.1 > $1.1 } }
            } else if s > top[k - 1].1 {
                top[k - 1] = (i, s)
                var j = k - 1
                while j > 0 && top[j].1 > top[j - 1].1 { top.swapAt(j, j - 1); j -= 1 }
            }
        }
        return top.map(\.0)
    }

    /// 打的字與一個詞的（全字距離, 最佳前綴距離）；成本規則同詞表走訪
    func distances(typed t: [UInt8], word w: [UInt8]) -> (full: Double, prefix: Double) {
        let n = t.count, m = w.count
        let p = parameters
        func insertionCost(_ j: Int) -> Double {
            if j > 0 && (t[j] == t[j - 1] || QwertyGeometry.isAdjacent(t[j], t[j - 1])) { return p.cheapInsertion }
            if j + 1 < n && QwertyGeometry.isAdjacent(t[j], t[j + 1]) { return p.cheapInsertion }
            return p.insertion
        }
        var table = [[Double]](repeating: [Double](repeating: 0, count: n + 1), count: m + 1)
        for j in 1...max(1, n) where n > 0 { table[0][j] = table[0][j - 1] + insertionCost(j - 1) }
        var bestPrefix = Double.infinity
        for i in 1...max(1, m) where m > 0 {
            table[i][0] = table[i - 1][0] + p.omission
            for j in 1...max(1, n) where n > 0 {
                let sub = t[j - 1] == w[i - 1] ? 0 : (QwertyGeometry.isAdjacent(t[j - 1], w[i - 1]) ? p.adjacentSubstitution : p.substitution)
                var v = min(table[i - 1][j - 1] + sub, table[i - 1][j] + p.omission, table[i][j - 1] + insertionCost(j - 1))
                if i > 1 && j > 1 && w[i - 1] == t[j - 2] && w[i - 2] == t[j - 1] && w[i - 1] != t[j - 1] {
                    v = min(v, table[i - 2][j - 2] + p.transposition)
                }
                table[i][j] = v
            }
            if i >= n { bestPrefix = min(bestPrefix, table[i][n]) }
        }
        return (table[m][n], bestPrefix)
    }

    // MARK: - 大小寫

    /// 依打的字套用大小寫：全大寫（兩個字母以上）→ 全大寫；首字大寫 → 首字大寫（詞本身有內部大寫如 iPhone 則照詞）；
    /// 其餘照詞表寫法（google → Google、iphone → iPhone）
    public static func applyCase(of typed: String, to surface: String) -> String {
        let letters = typed.filter(\.isLetter)
        if letters.count >= 2 && letters.allSatisfy(\.isUppercase) {
            return surface.uppercased()
        }
        if let first = letters.first, first.isUppercase {
            let hasInnerCapital = surface.dropFirst().contains(where: \.isUppercase)
            if hasInnerCapital { return surface }
            return surface.prefix(1).uppercased() + surface.dropFirst()
        }
        return surface
    }
}
