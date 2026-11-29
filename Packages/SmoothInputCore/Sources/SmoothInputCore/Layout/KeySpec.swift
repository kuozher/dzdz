import Foundation

public enum KeyAction: Equatable, Sendable {
    case decode(String)
    case commit(String)
    case spaceOrFirstTone
    case backspace
    case enter
    case shift
    case switchKeyboard(KeyboardPage)
}

public enum KeyboardPage: String, Equatable, Sendable {
    case zhuyin
    case qwerty
    case symbols
}

public enum KeyStyle: String, Equatable, Sendable {
    case regular
    case functional
    case primaryAction
}

public struct KeySpec: Equatable, Sendable, Identifiable {
    public let id: String
    public let primaryLabel: String
    public let footerLabel: String?
    public let widthWeight: Double
    public let style: KeyStyle
    public let tapAction: KeyAction
    public let slideUpAction: KeyAction?
    public let slideDownAction: KeyAction?
    /// 長按選單項目（由上而下、由左而右逐列排列；最下列最靠近手指）
    public let longPressPopupItems: [String]
    /// 長按選單每列欄數；`longPressPopupItems` 依此切成多列
    public let longPressPopupColumnCount: Int

    public init(
        id: String,
        primaryLabel: String,
        footerLabel: String? = nil,
        widthWeight: Double = 100.0,
        style: KeyStyle = .regular,
        tapAction: KeyAction,
        slideUpAction: KeyAction? = nil,
        slideDownAction: KeyAction? = nil,
        longPressPopupItems: [String] = [],
        longPressPopupColumnCount: Int? = nil
    ) {
        self.id = id
        self.primaryLabel = primaryLabel
        self.footerLabel = footerLabel
        self.widthWeight = widthWeight
        self.style = style
        self.tapAction = tapAction
        self.slideUpAction = slideUpAction
        self.slideDownAction = slideDownAction
        self.longPressPopupItems = longPressPopupItems
        self.longPressPopupColumnCount = max(1, longPressPopupColumnCount ?? longPressPopupItems.count)
    }

    /// 長按選單切列後的結果（由上而下）
    public var longPressPopupRows: [[String]] {
        guard !longPressPopupItems.isEmpty else { return [] }
        return stride(from: 0, to: longPressPopupItems.count, by: longPressPopupColumnCount).map {
            Array(longPressPopupItems[$0..<min($0 + longPressPopupColumnCount, longPressPopupItems.count)])
        }
    }

    public var slideUpPreviewText: String? {
        switch slideUpAction {
        case .commit(let text), .decode(let text):
            return text
        default:
            return nil
        }
    }

    public var slideDownPreviewText: String? {
        switch slideDownAction {
        case .commit(let text), .decode(let text):
            return text
        default:
            return nil
        }
    }
}
