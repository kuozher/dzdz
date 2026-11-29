import Foundation

/// 由 `ZhuyinKeyboardLayout` 4x10 主鍵區幾何位置推導的注音鍵實體相鄰關係（含上下相鄰，例如 ㄓ 正下方為 ㄔ）
///
/// 每排依 `widthWeight` 累加求出各鍵的水平範圍：
/// - 同排左右緊鄰的鍵為水平相鄰。
/// - 上下相鄰兩排中，水平範圍重疊超過較窄鍵寬一半的鍵為垂直相鄰。
/// 斜角不視為相鄰（與 `tools/build_eval_set.py` 的上下左右定義一致）。
public enum ZhuyinKeyAdjacency {
    /// 注音符號 -> 實體相鄰的注音符號（依「左、右、上、下」排序，不分類別）
    public static let neighbors: [String: [String]] = buildNeighbors(from: .standard)

    /// 與該符號同類別（聲母／介音／韻母／聲調）的實體相鄰鍵
    public static func sameCategoryNeighbors(of symbol: String) -> [String] {
        sameCategoryNeighborMap[symbol] ?? []
    }

    private static let sameCategoryNeighborMap: [String: [String]] = neighbors.reduce(into: [:]) { result, item in
        let category = BopomofoSymbol.category(of: item.key)
        result[item.key] = item.value.filter { BopomofoSymbol.category(of: $0) == category }
    }

    private struct KeyFrame {
        let symbol: String
        let row: Int
        let minX: Double
        let maxX: Double
    }

    private static func keyFrames(from layout: ZhuyinKeyboardLayout) -> [[KeyFrame]] {
        var rows: [[KeyFrame]] = []
        for (rowIndex, row) in layout.mainRows.enumerated() {
            var x = 0.0
            var frames: [KeyFrame] = []
            for key in row {
                defer { x += key.widthWeight }
                guard case .decode(let symbol) = key.tapAction, BopomofoSymbol.isValid(symbol) else { continue }
                frames.append(KeyFrame(symbol: symbol, row: rowIndex, minX: x, maxX: x + key.widthWeight))
            }
            rows.append(frames)
        }
        return rows
    }

    static func buildNeighbors(from layout: ZhuyinKeyboardLayout) -> [String: [String]] {
        let rows = keyFrames(from: layout)

        func overlapsVertically(_ a: KeyFrame, _ b: KeyFrame) -> Bool {
            let overlap = min(a.maxX, b.maxX) - max(a.minX, b.minX)
            let narrower = min(a.maxX - a.minX, b.maxX - b.minX)
            return overlap > narrower * 0.5
        }

        var result: [String: [String]] = [:]
        for (rowIndex, frames) in rows.enumerated() {
            for (col, frame) in frames.enumerated() {
                var list: [String] = []
                // 同排左右緊鄰（以水平邊界相接判定，排除中間夾有非注音鍵的情形）
                if col > 0, abs(frames[col - 1].maxX - frame.minX) < 0.001 {
                    list.append(frames[col - 1].symbol)
                }
                if col + 1 < frames.count, abs(frames[col + 1].minX - frame.maxX) < 0.001 {
                    list.append(frames[col + 1].symbol)
                }
                for adjacentRow in [rowIndex - 1, rowIndex + 1] where rows.indices.contains(adjacentRow) {
                    for other in rows[adjacentRow] where overlapsVertically(frame, other) {
                        list.append(other.symbol)
                    }
                }
                result[frame.symbol] = list
            }
        }
        return result
    }
}
