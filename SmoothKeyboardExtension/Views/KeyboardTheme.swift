#if canImport(UIKit)
import UIKit

/// 鍵盤外觀：
/// - 平面：淺色取自 `docs/images/light_mode.png`、深色取自 `dark_mode.png` 的實際像素值；
///   2026-11-21 起頂部列與按鍵區改用同一底色，接近 iOS 在鍵盤下方畫的系統列（地球／麥克風那一帶），
///   讓整塊融成一色（淺色取自 `docs/images/redesign_setting.png`、`IMG_0960.PNG`；深色尚無直式實機樣本，為估計值）。
///   文字／底色組合皆符合 WCAG 對比 ≥ 4.5:1（對比表見交接文件），唯送出鍵依使用者偏好採白字
///   （淺色約 2.4:1、深色約 1.85:1，低於標準）。
/// - iOS 風格：取自 iOS 27 原生注音鍵盤截圖（`docs/images/淺色／深色*.png`），每顆鍵有鍵帽、功能鍵同色，
///   送出鍵在前往／搜尋等欄位為藍底白字（白字對藍底約 4.0:1，與原生相同）。
public struct KeyboardTheme: Equatable, Sendable {
    public enum Style: String, CaseIterable, Sendable {
        case flat
        case ios
    }

    /// 平面或 iOS 風格（設定面板依此選用 Material 3 Expressive 或系統原生元件）
    public let style: Style

    /// 鍵盤主底色（按鍵區）
    public let keyboardBackground: UIColor
    /// 頂部列底色
    public let barBackground: UIColor
    /// 主要文字（注音主標籤、候選首選、選取中的頁籤）
    public let primaryText: UIColor
    /// 次要文字（下滑副標籤、讀音列、未選頁籤、功能鍵文字與圖示）
    public let secondaryText: UIColor
    /// 候選詞文字
    public let candidateText: UIColor
    /// 分隔線
    public let separator: UIColor
    /// 空白鍵底色與文字
    public let spaceKeyFill: UIColor
    public let spaceKeyText: UIColor
    /// 送出鍵（圓形青綠）底色與文字
    public let accentFill: UIColor
    public let onAccentText: UIColor
    /// 一般按壓：按鍵與放大氣泡共用的底色與文字
    public let pressedFill: UIColor
    public let pressedText: UIColor
    /// 長按選單／展開面板功能鈕等浮層底色與文字
    public let popupFill: UIColor
    public let popupText: UIColor
    /// 浮層中被選取（手指所在）格子的底色與文字
    public let selectionFill: UIColor
    public let selectionText: UIColor
    /// 選取中的頁籤（中／En、符號面板分類）底色
    public let activeTabFill: UIColor
    /// 選取中的頁籤文字
    public let activeTabText: UIColor
    /// 鍵帽底色；nil 表示平面按鍵（只有按壓、空白鍵時填色）
    public let keyFill: UIColor?
    /// 鍵帽與按壓底色的圓角
    public let keyCornerRadius: CGFloat
    /// 功能鍵（?123、Shift 等）文字與圖示
    public let functionalKeyText: UIColor
    /// 按壓放大氣泡底色（平面主題與按壓底色相同）
    public let bubbleFill: UIColor
    /// 候選列首選的膠囊底色；nil 表示首選只以字重區分
    public let primaryCandidateFill: UIColor?
    /// 前往／搜尋／傳送等欄位的送出鍵底色與圖示顏色（平面主題一律為圓形青綠）
    public let prominentReturnFill: UIColor
    public let onProminentReturnText: UIColor

    /// 是否畫鍵帽（iOS 風格）
    public var drawsKeycaps: Bool { keyFill != nil }

    public static let light = KeyboardTheme(
        style: .flat,
        keyboardBackground: UIColor(hex: 0xDFE1E6),
        barBackground: UIColor(hex: 0xDFE1E6),
        primaryText: UIColor(hex: 0x22353E),
        // 底色變深後原 0x5C676D 只剩 4.44:1，略加深回到 ≥ 4.5:1
        secondaryText: UIColor(hex: 0x57626A),
        candidateText: UIColor(hex: 0x515D64),
        separator: UIColor(hex: 0xC1C6C9),
        spaceKeyFill: UIColor(hex: 0xD2D6D9),
        spaceKeyText: UIColor(hex: 0x4E595F),
        accentFill: UIColor(hex: 0x6AB4AC),
        onAccentText: UIColor(hex: 0xFFFFFF),
        pressedFill: UIColor(hex: 0x8EC7C0),
        pressedText: UIColor(hex: 0x22353E),
        popupFill: UIColor(hex: 0xD8DADB),
        popupText: UIColor(hex: 0x22353E),
        selectionFill: UIColor(hex: 0x8EC7C0),
        selectionText: UIColor(hex: 0x22353E),
        activeTabFill: UIColor(hex: 0xD2D6D9),
        activeTabText: UIColor(hex: 0x22353E),
        keyFill: nil,
        keyCornerRadius: 6.0,
        functionalKeyText: UIColor(hex: 0x57626A),
        bubbleFill: UIColor(hex: 0x8EC7C0),
        primaryCandidateFill: nil,
        prominentReturnFill: UIColor(hex: 0x6AB4AC),
        onProminentReturnText: UIColor(hex: 0xFFFFFF)
    )

    public static let dark = KeyboardTheme(
        style: .flat,
        keyboardBackground: UIColor(hex: 0x1F2023),
        barBackground: UIColor(hex: 0x1F2023),
        primaryText: UIColor(hex: 0xDBDCDD),
        secondaryText: UIColor(hex: 0xAAAEB0),
        candidateText: UIColor(hex: 0xDBDCDD),
        separator: UIColor(hex: 0x3D474C),
        spaceKeyFill: UIColor(hex: 0x394347),
        spaceKeyText: UIColor(hex: 0xAAAEB0),
        accentFill: UIColor(hex: 0x91C9C4),
        onAccentText: UIColor(hex: 0xFFFFFF),
        pressedFill: UIColor(hex: 0x6B7579),
        pressedText: UIColor(hex: 0xFFFFFF),
        popupFill: UIColor(hex: 0x394347),
        popupText: UIColor(hex: 0xDBDCDD),
        selectionFill: UIColor(hex: 0x91C9C4),
        selectionText: UIColor(hex: 0x283237),
        activeTabFill: UIColor(hex: 0x394347),
        activeTabText: UIColor(hex: 0xFFFFFF),
        keyFill: nil,
        keyCornerRadius: 6.0,
        functionalKeyText: UIColor(hex: 0xAAAEB0),
        bubbleFill: UIColor(hex: 0x6B7579),
        primaryCandidateFill: nil,
        prominentReturnFill: UIColor(hex: 0x91C9C4),
        onProminentReturnText: UIColor(hex: 0xFFFFFF)
    )

    public static let iosLight = KeyboardTheme(
        style: .ios,
        keyboardBackground: UIColor(hex: 0xDEDEE0),
        barBackground: UIColor(hex: 0xDEDEE0),
        primaryText: UIColor(hex: 0x000000),
        secondaryText: UIColor(hex: 0x6E6E73),
        candidateText: UIColor(hex: 0x000000),
        separator: UIColor(hex: 0xC2C2C4),
        spaceKeyFill: UIColor(hex: 0xFFFFFF),
        spaceKeyText: UIColor(hex: 0x6E6E73),
        accentFill: UIColor(hex: 0x007AFF),
        onAccentText: UIColor(hex: 0xFFFFFF),
        pressedFill: UIColor(hex: 0xD1D1D6),
        pressedText: UIColor(hex: 0x000000),
        popupFill: UIColor(hex: 0xFFFFFF),
        popupText: UIColor(hex: 0x000000),
        selectionFill: UIColor(hex: 0x007AFF),
        selectionText: UIColor(hex: 0xFFFFFF),
        activeTabFill: UIColor(hex: 0xF7F8F9),
        activeTabText: UIColor(hex: 0x000000),
        keyFill: UIColor(hex: 0xFFFFFF),
        keyCornerRadius: 8.0,
        functionalKeyText: UIColor(hex: 0x000000),
        bubbleFill: UIColor(hex: 0xFFFFFF),
        primaryCandidateFill: UIColor(hex: 0xF7F8F9),
        prominentReturnFill: UIColor(hex: 0x007AFF),
        onProminentReturnText: UIColor(hex: 0xFFFFFF)
    )

    public static let iosDark = KeyboardTheme(
        style: .ios,
        keyboardBackground: UIColor(hex: 0x1F1F1F),
        barBackground: UIColor(hex: 0x1F1F1F),
        primaryText: UIColor(hex: 0xFFFFFF),
        secondaryText: UIColor(hex: 0xB4B4B9),
        candidateText: UIColor(hex: 0xFFFFFF),
        separator: UIColor(hex: 0x333333),
        spaceKeyFill: UIColor(hex: 0x434343),
        spaceKeyText: UIColor(hex: 0xB4B4B9),
        accentFill: UIColor(hex: 0x007AFF),
        onAccentText: UIColor(hex: 0xFFFFFF),
        pressedFill: UIColor(hex: 0x676767),
        pressedText: UIColor(hex: 0xFFFFFF),
        popupFill: UIColor(hex: 0x434343),
        popupText: UIColor(hex: 0xFFFFFF),
        selectionFill: UIColor(hex: 0x007AFF),
        selectionText: UIColor(hex: 0xFFFFFF),
        activeTabFill: UIColor(hex: 0x3B3B3E),
        activeTabText: UIColor(hex: 0xFFFFFF),
        keyFill: UIColor(hex: 0x434343),
        keyCornerRadius: 8.0,
        functionalKeyText: UIColor(hex: 0xFFFFFF),
        bubbleFill: UIColor(hex: 0x505050),
        primaryCandidateFill: UIColor(hex: 0x3B3B3E),
        prominentReturnFill: UIColor(hex: 0x007AFF),
        onProminentReturnText: UIColor(hex: 0xFFFFFF)
    )

    public static func resolve(for traits: UITraitCollection, style: Style = .flat) -> KeyboardTheme {
        let isDark = traits.userInterfaceStyle == .dark
        switch style {
        case .flat: return isDark ? .dark : .light
        case .ios: return isDark ? .iosDark : .iosLight
        }
    }
}

/// 鍵盤共用版面尺寸（點）
public enum KeyboardMetrics {
    /// 頂部列高度（組字時含讀音小字列）；中／En／⚙︎／收起各占 44×44
    public static let topBarHeight: CGFloat = 44.0
    /// 直向鍵盤總高度（頂部列 + 按鍵區）
    public static let portraitTotalHeight: CGFloat = 270.0
    /// 橫向鍵盤總高度：比照 iOS 原生注音鍵盤橫向（2026-11-12 iPhone 截圖量得約 207pt）
    public static let landscapeTotalHeight: CGFloat = 207.0
    /// 組字讀音小字列字級與高度
    public static let readingFontSize: CGFloat = 11.0
    public static let readingLineHeight: CGFloat = 15.0
    /// 候選詞字級
    public static let candidateFontSize: CGFloat = 18.0
    /// 候選列右側展開鈕寬度
    public static let expandButtonWidth: CGFloat = 44.0
    /// 分隔線粗細與高度
    public static let hairline: CGFloat = 0.8
    public static let candidateDividerHeight: CGFloat = 18.0

    /// 按鍵區上下留白與排距（注音、英文鍵盤與符號面板共用）
    public static let keyAreaTopPadding: CGFloat = 4.0
    public static let keyAreaBottomPadding: CGFloat = 4.0
    public static let keyRowGap: CGFloat = 6.0
    /// 最下排（?123／空白／送出、返回／頁籤／送出）高度一律以注音 5 排平分的排高為準，
    /// 切換注音、英文、符號面板時最下排位置與大小不變
    public static let referenceRowCount = 5

    /// 按鍵區高度（不含頂部列）為 keyAreaHeight 時的最下排高度
    public static func bottomRowHeight(keyAreaHeight: CGFloat) -> CGFloat {
        let rows = CGFloat(referenceRowCount)
        let usable = keyAreaHeight - keyAreaTopPadding - keyAreaBottomPadding - keyRowGap * (rows - 1.0)
        return max(0, usable / rows)
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: 1.0
        )
    }
}
#endif
