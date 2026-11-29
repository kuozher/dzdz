import Foundation

/// 模糊拼字（容錯注音）規則與權重設定
/// 採用「查詢期展開 (Query-Time Expansion) ＋ Fuzz 降權懲罰 ＋ Beam Pruning 剪枝」架構，
/// 確保精確拼寫永遠優先，並在不膨脹 iOS 鍵盤記憶體的前提下利用長詞上下文自動消歧。
public struct FuzzyZhuyinConfig: Equatable, Sendable {
    /// 台灣常見近似音容錯（ㄓ⇄ㄗ、ㄔ⇄ㄘ、ㄕ⇄ㄙ、ㄣ⇄ㄥ、ㄢ⇄ㄤ、ㄜ⇄ㄝ、ㄋ⇄ㄌ、ㄖ→ㄌ、ㄈ⇄ㄏ）
    public var enablePhoneticFuzzy: Bool
    /// 聲調按錯容錯（例如二聲誤按為三聲時，仍以次要權重匹配正確詞彙）
    public var enableToneErrorTolerance: Bool

    /// 每個近似音替換的對數機率懲罰（Fuzz Penalty）
    public var phoneticPenalty: Double
    /// 每個聲調按錯的對數機率懲罰
    public var toneMismatchPenalty: Double

    /// 鄰鍵誤觸由 `KeyLatticeDecoder` 在按鍵層級處理（有門檻保護），這裡不做查詢期鄰鍵展開
    /// （舊版查詢期鄰鍵會讓照打的單字「加＋糖」被湊成鄰鍵雙字詞「家當」，已移除）。
    /// 近似音與聲調懲罰較早期值各加重 0.5，評測上 real_dev 59.5→64.0，其餘類別不退步。
    public init(
        enablePhoneticFuzzy: Bool = true,
        enableToneErrorTolerance: Bool = true,
        phoneticPenalty: Double = -1.65,
        toneMismatchPenalty: Double = -1.95
    ) {
        self.enablePhoneticFuzzy = enablePhoneticFuzzy
        self.enableToneErrorTolerance = enableToneErrorTolerance
        self.phoneticPenalty = phoneticPenalty
        self.toneMismatchPenalty = toneMismatchPenalty
    }

    public static let `default` = FuzzyZhuyinConfig()

    public static let disabled = FuzzyZhuyinConfig(
        enablePhoneticFuzzy: false,
        enableToneErrorTolerance: false
    )

    public var isAnyEnabled: Bool {
        enablePhoneticFuzzy || enableToneErrorTolerance
    }
}

public struct FuzzySyllableVariant: Equatable, Sendable {
    public let syllable: BopomofoSyllable
    public let penalty: Double

    public init(syllable: BopomofoSyllable, penalty: Double) {
        self.syllable = syllable
        self.penalty = penalty
    }
}

public struct FuzzySyllableSequence: Equatable, Sendable {
    public let syllables: [BopomofoSyllable]
    public let totalPenalty: Double
    public let fuzzyCount: Int
}

public enum FuzzyZhuyinExpander {
    /// 台灣常見聲母近似音對照表
    private static let phoneticConsonantMap: [String: [String]] = [
        "ㄓ": ["ㄗ"],
        "ㄗ": ["ㄓ"],
        "ㄔ": ["ㄘ"],
        "ㄘ": ["ㄔ"],
        "ㄕ": ["ㄙ"],
        "ㄙ": ["ㄕ"],
        "ㄋ": ["ㄌ"],
        "ㄌ": ["ㄋ"],
        "ㄖ": ["ㄌ"],
        "ㄈ": ["ㄏ"],
        "ㄏ": ["ㄈ"]
    ]

    /// 台灣常見韻母近似音對照表（前後鼻音 ㄣ⇄ㄥ、ㄢ⇄ㄤ、ㄜ⇄ㄝ）
    private static let phoneticVowelMap: [String: [String]] = [
        "ㄣ": ["ㄥ"],
        "ㄥ": ["ㄣ"],
        "ㄢ": ["ㄤ"],
        "ㄤ": ["ㄢ"],
        "ㄜ": ["ㄝ"],
        "ㄝ": ["ㄜ"]
    ]

    /// 雙向近似音對照（表格中任一方向出現即視為互為近似音，例如 ㄖ→ㄌ 亦提供 ㄌ→ㄖ）
    private static func bidirectionalAlternatives(of symbol: String, in map: [String: [String]]) -> [String] {
        var result = map[symbol] ?? []
        for (key, values) in map.sorted(by: { $0.key < $1.key })
        where values.contains(symbol) && !result.contains(key) {
            result.append(key)
        }
        return result
    }

    /// 候選面板「音節替代讀音」用：列出單一音節的近似音與實體鄰鍵替代（不含原音節、未查詞庫、未去重），
    /// 順序為近似音（聲母、韻母）再鄰鍵（聲母、韻母、介音），聲調維持原輸入。
    /// 鄰鍵依 `ZhuyinKeyboardLayout` 幾何位置推導（含上下相鄰），可換成不同類別的鍵（例如 ㄅㄛ 的 ㄛ 換成左鄰 ㄧ 成為 ㄅㄧ），
    /// 換完須仍為合法音節；僅聲母的簡拼音節只會換聲母。
    public static func syllableAlternatives(
        for syllable: BopomofoSyllable
    ) -> [(syllable: BopomofoSyllable, kind: SyllableAlternative.Kind)] {
        var result: [(syllable: BopomofoSyllable, kind: SyllableAlternative.Kind)] = []

        func replaced(consonant: String? = nil, medial: String? = nil, vowel: String? = nil) -> BopomofoSyllable {
            BopomofoSyllable(
                consonant: consonant ?? syllable.consonant,
                medial: medial ?? syllable.medial,
                vowel: vowel ?? syllable.vowel,
                tone: syllable.tone
            )
        }

        if let c = syllable.consonant {
            for alt in bidirectionalAlternatives(of: c, in: phoneticConsonantMap) {
                result.append((replaced(consonant: alt), .phonetic))
            }
        }
        if let v = syllable.vowel {
            for alt in bidirectionalAlternatives(of: v, in: phoneticVowelMap) {
                result.append((replaced(vowel: alt), .phonetic))
            }
        }
        let isAbbreviation = syllable.medial == nil && syllable.vowel == nil
        let parts = [syllable.consonant, syllable.medial, syllable.vowel]
        // 依聲母、韻母、介音的順序逐一換成鄰鍵
        for position in [0, 2, 1] {
            guard let symbol = parts[position] else { continue }
            let neighbors = isAbbreviation
                ? ZhuyinKeyAdjacency.sameCategoryNeighbors(of: symbol)
                : (ZhuyinKeyAdjacency.neighbors[symbol] ?? []).filter { !BopomofoSymbol.tones.contains($0) }
            for neighbor in neighbors {
                var symbols = parts
                symbols[position] = neighbor
                if let alt = sequentialSyllable(symbols.compactMap { $0 }, tone: syllable.tone) {
                    result.append((alt, .spatial))
                }
            }
        }
        return result
    }

    /// 依序組成音節（聲母→介音→韻母），不合拼合規則時回傳 nil
    private static func sequentialSyllable(_ symbols: [String], tone: String?) -> BopomofoSyllable? {
        var built = BopomofoSyllable()
        for symbol in symbols {
            guard built.canAcceptInSequentialStream(symbol) else { return nil }
            built.append(symbol)
        }
        guard built.hasPhoneme else { return nil }
        return BopomofoSyllable(consonant: built.consonant, medial: built.medial, vowel: built.vowel, tone: tone)
    }

    /// 針對單一音節展開模糊變體（含原音節 penalty = 0.0）
    public static func expandSyllable(
        _ syllable: BopomofoSyllable,
        config: FuzzyZhuyinConfig
    ) -> [FuzzySyllableVariant] {
        var variants: [FuzzySyllableVariant] = [
            FuzzySyllableVariant(syllable: syllable, penalty: 0.0)
        ]
        var seenToneless: Set<String> = [syllable.tonelessReading]

        // 1. 台灣常見近似音展開（聲母、韻母、或聲韻同時模糊）
        if config.enablePhoneticFuzzy {
            let altConsonants = syllable.consonant.flatMap { phoneticConsonantMap[$0] } ?? []
            let altVowels = syllable.vowel.flatMap { phoneticVowelMap[$0] } ?? []

            for altC in altConsonants {
                let candidate = BopomofoSyllable(
                    consonant: altC,
                    medial: syllable.medial,
                    vowel: syllable.vowel,
                    tone: syllable.tone
                )
                if seenToneless.insert(candidate.tonelessReading).inserted {
                    variants.append(
                        FuzzySyllableVariant(
                            syllable: candidate,
                            penalty: config.phoneticPenalty
                        )
                    )
                }
            }

            for altV in altVowels {
                let candidate = BopomofoSyllable(
                    consonant: syllable.consonant,
                    medial: syllable.medial,
                    vowel: altV,
                    tone: syllable.tone
                )
                if seenToneless.insert(candidate.tonelessReading).inserted {
                    variants.append(
                        FuzzySyllableVariant(
                            syllable: candidate,
                            penalty: config.phoneticPenalty
                        )
                    )
                }
            }

            // 同音節聲母＋韻母同時近似（例如 ㄓㄣ ⇄ ㄗㄥ）
            for altC in altConsonants {
                for altV in altVowels {
                    let candidate = BopomofoSyllable(
                        consonant: altC,
                        medial: syllable.medial,
                        vowel: altV,
                        tone: syllable.tone
                    )
                    if seenToneless.insert(candidate.tonelessReading).inserted {
                        variants.append(
                            FuzzySyllableVariant(
                                syllable: candidate,
                                penalty: config.phoneticPenalty * 1.65
                            )
                        )
                    }
                }
            }
        }

        return variants
    }

    /// 針對多音節片段進行 Beam Search 剪枝展開（僅回傳 fuzzyCount > 0 的模糊組合）
    public static func expandSyllableSequence(
        _ syllables: [BopomofoSyllable],
        config: FuzzyZhuyinConfig,
        beamWidth: Int = 18,
        maxFuzzyPositions: Int = 2
    ) -> [FuzzySyllableSequence] {
        guard !syllables.isEmpty, config.isAnyEnabled else { return [] }

        struct PartialBeam {
            var syllables: [BopomofoSyllable]
            var totalPenalty: Double
            var fuzzyCount: Int
        }

        var beams: [PartialBeam] = [
            PartialBeam(syllables: [], totalPenalty: 0.0, fuzzyCount: 0)
        ]

        for syl in syllables {
            let variants = expandSyllable(syl, config: config)
            var nextBeams: [PartialBeam] = []
            nextBeams.reserveCapacity(beams.count * min(variants.count, 5))

            for beam in beams {
                for variant in variants {
                    let isFuzzy = variant.penalty < 0.0
                    let newFuzzyCount = beam.fuzzyCount + (isFuzzy ? 1 : 0)

                    if newFuzzyCount > maxFuzzyPositions { continue }

                    nextBeams.append(
                        PartialBeam(
                            syllables: beam.syllables + [variant.syllable],
                            totalPenalty: beam.totalPenalty + variant.penalty,
                            fuzzyCount: newFuzzyCount
                        )
                    )
                }
            }

            nextBeams.sort { $0.totalPenalty > $1.totalPenalty }
            if nextBeams.count > beamWidth {
                beams = Array(nextBeams.prefix(beamWidth))
            } else {
                beams = nextBeams
            }
        }

        return beams
            .filter { $0.fuzzyCount > 0 }
            .map {
                FuzzySyllableSequence(
                    syllables: $0.syllables,
                    totalPenalty: $0.totalPenalty,
                    fuzzyCount: $0.fuzzyCount
                )
            }
    }
}
