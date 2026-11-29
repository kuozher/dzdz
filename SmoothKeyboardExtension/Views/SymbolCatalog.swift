import Foundation

/// 符號面板的一個子分類
public struct SymbolCategory: Equatable, Sendable {
    /// 分類列上顯示的短標籤
    public let label: String
    /// 無障礙名稱
    public let title: String
    /// 每列格數
    public let columns: Int
    public let items: [String]
}

/// 符號面板的固定符號資料（台灣常用全形標點優先）
public enum SymbolCatalog {
    public static let symbolCategories: [SymbolCategory] = [
        SymbolCategory(
            label: "♥",
            title: "常用符號",
            columns: 8,
            items: split("，。、；：？！…—～·「」『』（）《》")
                + split("!@#$%^&*()-_=+[]{}\\|;:'\",.<>/?`~")
                + split("♥♡☆★○●◎◇◆□■△▲▽▼※✓✗♪♫☀☁☂☎✉⚠♀♂")
        ),
        SymbolCategory(
            label: "（）",
            title: "括號",
            columns: 8,
            items: split("（）「」『』【】《》〈〉〔〕［］｛｝﹁﹂﹃﹄()[]{}<>“”‘’")
        ),
        SymbolCategory(
            label: "→",
            title: "箭頭",
            columns: 8,
            items: split("→←↑↓↔↕↗↘↙↖⇒⇐⇑⇓⇔➔➜➤▶◀⤴⤵↩↪⟵⟶⟷↻↺")
        ),
        SymbolCategory(
            label: "＋－",
            title: "數學",
            columns: 8,
            items: split("＋－×÷＝≠≈≡＜＞≤≥±∓√∞∑∏∫∂∆∇∈∉⊂⊃∪∩∧∨¬∀∃∴∵∠⊥∥％‰°′″π½⅓¼¾²³")
        ),
        SymbolCategory(
            label: "一二",
            title: "中文數字",
            columns: 8,
            items: split("一二三四五六七八九十百千萬億零〇")
                + split("壹貳參肆伍陸柒捌玖拾佰仟")
                + split("廿卅甲乙丙丁戊己庚辛壬癸")
                + split("ⅠⅡⅢⅣⅤⅥⅦⅧⅨⅩ①②③④⑤⑥⑦⑧⑨⑩㈠㈡㈢㈣㈤㈥㈦㈧㈨㈩")
        ),
        SymbolCategory(
            label: "℃",
            title: "單位",
            columns: 6,
            items: split("℃℉°％‰㎜㎝㎞㎡㎥㏄㎎㎏㎖㎗㎘㎒㎓")
                + ["NT$", "$", "¥", "€", "£", "¢", "元", "公斤", "公克", "公分", "公尺", "公里", "坪", "台斤", "公升", "毫升"]
        ),
        SymbolCategory(
            label: "^_^",
            title: "顏文字",
            columns: 3,
            items: [
                "^_^", ":)", ":(", "XD", ":P", ":D", "^^", "QQ", "orz",
                "(⁎⁍̴̛ᴗ⁍̴̛⁎)", "(´▽`ʃ♡ƪ)", "¯\\_(ツ)_/¯", "(｡•́︿•̀｡)",
                "(｡◕∀◕｡)", "ヽ(✿ﾟ▽ﾟ)ノ", "╮(╯▽╰)╭", "(╯°□°）╯︵ ┻━┻",
                "(〃∀〃)", "(つд⊂)", "(ﾟ∀ﾟ)", "(ง •̀_•́)ง", "(≧▽≦)", "(・∀・)"
            ]
        )
    ]

    /// 123 頁：電話式 3×4 數字鍵盤
    public static let numericKeypad: [[String]] = [
        ["1", "2", "3"],
        ["4", "5", "6"],
        ["7", "8", "9"],
        ["*", "0", "#"]
    ]
    /// 123 頁左側運算符號
    public static let numericOperatorsLeading: [String] = ["+", "-", "×", "÷"]
    /// 123 頁右側符號（最後一格為空白）
    public static let numericOperatorsTrailing: [String] = ["=", ".", ",", " "]

    private static func split(_ text: String) -> [String] {
        text.map(String.init)
    }
}

/// Emoji 資料（`emoji.json`，由 `tools/build_emoji_json.py` 自 Unicode emoji-test.txt 產生）；只在開啟 Emoji 分頁時載入
public final class EmojiCatalog {
    public struct Group: Decodable, Equatable {
        public let id: String
        public let title: String
        public let icon: String
        public let items: [String]
        public let variants: [String: [String]]?
    }

    private struct Payload: Decodable {
        let version: String
        let groups: [Group]
    }

    public let version: String
    public let groups: [Group]

    private init(version: String, groups: [Group]) {
        self.version = version
        self.groups = groups
    }

    /// 從指定 bundle 載入；找不到或解析失敗時回傳 nil
    public static func load(from bundle: Bundle) -> EmojiCatalog? {
        guard let url = bundle.url(forResource: "emoji", withExtension: "json"),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let payload = try? JSONDecoder().decode(Payload.self, from: data) else {
            return nil
        }
        return EmojiCatalog(version: payload.version, groups: payload.groups)
    }
}

/// 最近使用的符號／Emoji（至多 40 筆），存於本程序沙盒內的小檔案；收起鍵盤時才寫入
public final class SymbolHistoryStore {
    public static let capacity = 40

    public private(set) var items: [String] = []
    private let storageURL: URL?
    private var isDirty = false
    private var isLoaded = false

    public init(storageURL: URL? = SymbolHistoryStore.defaultURL()) {
        self.storageURL = storageURL
    }

    public static func defaultURL() -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return base.appendingPathComponent("SmoothInput", isDirectory: true)
            .appendingPathComponent("symbol_history.json")
    }

    public func loadIfNeeded() {
        guard !isLoaded else { return }
        isLoaded = true
        guard let url = storageURL,
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String].self, from: data) else { return }
        items = Array(decoded.prefix(Self.capacity))
    }

    public func record(_ symbol: String) {
        loadIfNeeded()
        guard !symbol.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        items.removeAll { $0 == symbol }
        items.insert(symbol, at: 0)
        if items.count > Self.capacity { items.removeLast(items.count - Self.capacity) }
        isDirty = true
    }

    /// 清除全部最近使用（立即存檔）
    public func clear() {
        loadIfNeeded()
        items = []
        isDirty = true
        flush()
    }

    /// 將未寫入的變更存檔（鍵盤收起時呼叫）
    public func flush() {
        guard isDirty, let url = storageURL else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(items)
            try data.write(to: url, options: .atomic)
            isDirty = false
        } catch {
            // 寫入失敗時保留 dirty 狀態，下次收起再試
        }
    }
}
