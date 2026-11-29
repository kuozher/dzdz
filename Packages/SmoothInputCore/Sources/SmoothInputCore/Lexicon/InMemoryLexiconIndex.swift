import Foundation

/// 記憶體內詞庫索引（供 `LexiconStore(entries:)` 與 `LexiconStore(tsvFileURL:)` 使用，例如單元測試或小型詞庫）。
///
/// 建立規則即舊版 `LexiconStore.init(entries:)` 的實作，須與 `tools/lexicon_binary.py` 的
/// `build_indices` 保持一致；正式環境請改用 `lexicon.bin` 的 `mmap` 後端，以免載入時大量配置記憶體。
struct InMemoryLexiconIndex: Sendable {
    let exactIndex: [String: [LexiconEntry]]
    let tonelessIndex: [String: [LexiconEntry]]
    let initialsIndex: [String: [LexiconEntry]]

    init(entries: [LexiconEntry]) {
        var exact: [String: [LexiconEntry]] = [:]
        var toneless: [String: [LexiconEntry]] = [:]
        var initials: [String: [LexiconEntry]] = [:]

        for entry in entries {
            let normKey = LexiconStore.normalizeReadingKey(entry.reading)
            exact[normKey, default: []].append(entry)

            let tonelessKey = LexiconStore.stripTones(fromReadingKey: normKey)
            toneless[tonelessKey, default: []].append(entry)

            let parts = tonelessKey.split(separator: "-")
            if !parts.isEmpty {
                let initKey = parts.compactMap { $0.first.map(String.init) }.joined(separator: "-")
                if !initKey.isEmpty {
                    initials[initKey, default: []].append(entry)
                }
            }
        }

        for key in exact.keys {
            exact[key]?.sort { $0.score > $1.score }
        }
        for key in toneless.keys {
            toneless[key]?.sort { $0.score > $1.score }
        }
        for key in initials.keys {
            initials[key]?.sort { $0.score > $1.score }
            if let list = initials[key], list.count > 48 {
                initials[key] = Array(list.prefix(48))
            }
        }

        self.exactIndex = exact
        self.tonelessIndex = toneless
        self.initialsIndex = initials
    }

    func entries(in kind: LexiconIndexKind, key: String, limit: Int) -> [LexiconEntry] {
        let list: [LexiconEntry]?
        switch kind {
        case .exact: list = exactIndex[key]
        case .toneless: list = tonelessIndex[key]
        case .initials: list = initialsIndex[key]
        case .associated: list = nil
        }
        guard let list else { return [] }
        return list.count <= limit ? list : Array(list.prefix(limit))
    }
}
