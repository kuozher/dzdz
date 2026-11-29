#if canImport(UIKit)
import UIKit
import SmoothInputCore

/// 鍵盤整體容器：頂部列 + 按鍵畫布 + 展開候選面板 + 符號面板（延遲建立）。
/// 系統鍵盤擴充功能與宿主 App 工作台共用同一套畫面與 `KeyboardSessionDriver` 行為。
public final class KeyboardContainerView: UIView {
    public enum Mode: Equatable {
        /// 一般按鍵（注音／英文）
        case keys
        /// 展開候選面板覆蓋按鍵區
        case expanded
        /// 符號面板覆蓋整個鍵盤
        case symbols
        /// 設定面板覆蓋按鍵區
        case settings
    }

    public let topBar = CandidateBarView()
    public let canvas = SmoothKeyboardCanvasView()
    public let expandedPanel = ExpandedCandidatePanelView()
    public let settingsPanel = KeyboardSettingsPanelView()
    /// 長按候選字的氣泡選單（畫在最上層、不接收觸控；手勢由候選按鈕處理）
    public let candidateMenu = CandidateMenuOverlayView()
    public let symbolHistory: SymbolHistoryStore

    /// 符號面板只在第一次開啟時建立（節省鍵盤記憶體）
    public private(set) var symbolPanelIfLoaded: SymbolPanelView?
    public var onSymbolPanelCreated: ((SymbolPanelView) -> Void)?

    public private(set) var theme: KeyboardTheme = .light

    /// 主題樣式；淺深色仍跟隨系統
    public var themeStyle: KeyboardTheme.Style = .flat {
        didSet { if themeStyle != oldValue { applyTheme() } }
    }

    public var mode: Mode = .keys {
        didSet { if mode != oldValue { applyMode() } }
    }

    /// 送出鍵的無障礙名稱（依 returnKeyType；畫面上一律顯示換行圖示）
    public var returnKeyAccessibilityLabel: String = "換行" {
        didSet {
            symbolPanelIfLoaded?.returnKeyAccessibilityLabel = returnKeyAccessibilityLabel
        }
    }

    /// 前往、搜尋、傳送等明確動作的欄位：iOS 風格送出鍵改為藍底（同原生）
    public var isReturnKeyProminent = false {
        didSet {
            canvas.isReturnKeyProminent = isReturnKeyProminent
            symbolPanelIfLoaded?.isReturnKeyProminent = isReturnKeyProminent
        }
    }

    private let resourceBundle: Bundle

    public init(symbolHistory: SymbolHistoryStore = SymbolHistoryStore(), resourceBundle: Bundle = Bundle(for: KeyboardContainerView.self)) {
        self.symbolHistory = symbolHistory
        self.resourceBundle = resourceBundle
        super.init(frame: .zero)
        setupViews()
    }

    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        for view in [topBar, expandedPanel, settingsPanel, canvas] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        expandedPanel.isHidden = true
        settingsPanel.isHidden = true
        candidateMenu.translatesAutoresizingMaskIntoConstraints = false
        addSubview(candidateMenu)

        // 畫布排在頂部列之後，讓按壓氣泡可以蓋到頂部列上
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: topAnchor),
            topBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            topBar.heightAnchor.constraint(equalToConstant: KeyboardMetrics.topBarHeight),

            canvas.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            canvas.leadingAnchor.constraint(equalTo: leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: trailingAnchor),
            canvas.bottomAnchor.constraint(equalTo: bottomAnchor),

            expandedPanel.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            expandedPanel.leadingAnchor.constraint(equalTo: leadingAnchor),
            expandedPanel.trailingAnchor.constraint(equalTo: trailingAnchor),
            expandedPanel.bottomAnchor.constraint(equalTo: bottomAnchor),

            settingsPanel.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            settingsPanel.leadingAnchor.constraint(equalTo: leadingAnchor),
            settingsPanel.trailingAnchor.constraint(equalTo: trailingAnchor),
            settingsPanel.bottomAnchor.constraint(equalTo: bottomAnchor),

            candidateMenu.topAnchor.constraint(equalTo: topAnchor),
            candidateMenu.leadingAnchor.constraint(equalTo: leadingAnchor),
            candidateMenu.trailingAnchor.constraint(equalTo: trailingAnchor),
            candidateMenu.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: KeyboardContainerView, _: UITraitCollection) in
            self.applyTheme()
        }
        applyTheme()
    }

    private func applyTheme() {
        let resolved = KeyboardTheme.resolve(for: traitCollection, style: themeStyle)
        theme = resolved
        backgroundColor = resolved.keyboardBackground
        topBar.theme = resolved
        canvas.theme = resolved
        expandedPanel.theme = resolved
        settingsPanel.theme = resolved
        candidateMenu.theme = resolved
        symbolPanelIfLoaded?.theme = resolved
    }

    /// 顯示長按候選選單（`sourceRect` 為按住的候選在 `sourceView` 內的淡底色範圍；`sourceCornerRadius` 為其圓角，nil 用預設）
    public func showCandidateMenu(from sourceView: UIView, sourceRect: CGRect, sourceCornerRadius: CGFloat? = nil,
                                  reading: String, showsForget: Bool) {
        bringSubviewToFront(candidateMenu)
        candidateMenu.content = CandidateMenuOverlayView.Content(
            sourceRect: sourceView.convert(sourceRect, to: candidateMenu),
            sourceCornerRadius: sourceCornerRadius ?? CandidateMenuOverlayView.defaultSourceCornerRadius,
            reading: reading,
            showsForget: showsForget,
            isForgetFocused: false
        )
    }

    /// 取得（必要時建立）符號面板
    public func loadSymbolPanel() -> SymbolPanelView {
        if let panel = symbolPanelIfLoaded { return panel }
        let panel = SymbolPanelView(history: symbolHistory, resourceBundle: resourceBundle)
        panel.translatesAutoresizingMaskIntoConstraints = false
        panel.theme = theme
        panel.returnKeyAccessibilityLabel = returnKeyAccessibilityLabel
        panel.isReturnKeyProminent = isReturnKeyProminent
        panel.isHidden = true
        addSubview(panel)
        NSLayoutConstraint.activate([
            panel.topAnchor.constraint(equalTo: topAnchor),
            panel.leadingAnchor.constraint(equalTo: leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: trailingAnchor),
            panel.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        symbolPanelIfLoaded = panel
        onSymbolPanelCreated?(panel)
        return panel
    }

    private func applyMode() {
        canvas.isHidden = mode != .keys
        expandedPanel.isHidden = mode != .expanded
        settingsPanel.isHidden = mode != .settings
        topBar.isExpanded = mode == .expanded
        topBar.isSettingsActive = mode == .settings
        if mode == .symbols {
            let panel = loadSymbolPanel()
            panel.isHidden = false
            bringSubviewToFront(panel)
        } else {
            symbolPanelIfLoaded?.isHidden = true
        }
        candidateMenu.content = nil
    }
}

/// 長按候選字的氣泡選單：上方顯示讀音，學過的詞下方多一個「忘記學習」。
/// 讀音為空字串時（英文）不顯示讀音列，「忘記學習」上移。
/// 被按住的候選保留原字、加淡底色（範圍與圓角由候選列決定：iOS 風格同首選膠囊、平面風格內縮圓角）；選單是獨立的對話框泡泡，以小尖角指向該候選。
/// 材質：iOS 風格（鍵帽）用實色加細框與陰影；平面風格在 iOS 26 起用液態玻璃，之前用毛玻璃。
/// 按住滑到選項、放開執行，手指不在選項上放開即取消。
/// 鍵盤擴充功能不能畫到鍵盤外，候選列在最上緣，所以上方放不下時改放旁邊（靠左的放右側、靠右的放左側），都放不下才往下長。
public final class CandidateMenuOverlayView: UIView {
    public struct Content: Equatable {
        public var sourceRect: CGRect
        public var sourceCornerRadius: CGFloat
        public var reading: String
        public var showsForget: Bool
        public var isForgetFocused: Bool
    }

    public static let forgetTitle = "忘記學習"
    /// 被按住候選淡底色的預設圓角（展開候選面板的格子）
    public static let defaultSourceCornerRadius: CGFloat = 8.0

    private enum Metrics {
        static let padding: CGFloat = 6.0
        static let readingHeight: CGFloat = 26.0
        static let readingFontSize: CGFloat = 15.0
        static let optionHeight: CGFloat = 42.0
        static let optionFontSize: CGFloat = 17.0
        static let optionGap: CGFloat = 2.0
        static let horizontalTextInset: CGFloat = 14.0
        static let minWidth: CGFloat = 112.0
        /// 尖角長度（也是泡泡與候選的間距）與底邊寬度
        static let tailLength: CGFloat = 7.0
        static let tailWidth: CGFloat = 14.0
        static let cornerRadius: CGFloat = 12.0
        static let screenInset: CGFloat = 4.0
        static let sourceHighlightAlpha: CGFloat = 0.16
        /// iOS 風格：淡底色加深並加選單同色細框（原本 0.16 在淺灰候選列上不夠明顯；維護者 11/24 選定）
        static let iosSourceHighlightAlpha: CGFloat = 0.24
        /// 手指在選項外這個距離內仍算選中（手指會擋住選項，稍微放寬）
        static let focusSlack: CGFloat = 8.0
    }

    public var theme: KeyboardTheme = .light {
        didSet { if theme != oldValue { rebuildMaterial(); refresh() } }
    }

    public var content: Content? {
        didSet { if content != oldValue { refresh() } }
    }

    /// 被按住候選的淡底色
    private let sourceHighlight = UIView()
    /// 泡泡外形（實色：填色＋細框＋陰影；玻璃類：只畫細框）
    private let bubbleShape = CAShapeLayer()
    private let bubbleShapeHost = UIView()
    /// 玻璃類材質（毛玻璃以尖角外形遮罩；液態玻璃不吃遮罩，只用圓角、不畫尖角）
    private var effectView: UIVisualEffectView?
    private var usesLiquidGlass = false
    /// 文字與選取底色
    private let textView = MenuTextView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        sourceHighlight.layer.cornerCurve = .continuous
        addSubview(sourceHighlight)
        bubbleShapeHost.layer.addSublayer(bubbleShape)
        addSubview(bubbleShapeHost)
        textView.isOpaque = false
        textView.backgroundColor = .clear
        textView.contentMode = .redraw
        addSubview(textView)
        rebuildMaterial()
        refresh()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        refresh()
    }

    /// 依手指位置更新選項焦點（`point` 為本視圖座標）
    public func updateFocus(at point: CGPoint) {
        guard var current = content else { return }
        let focused = layout(for: current).option.map {
            $0.insetBy(dx: -Metrics.focusSlack, dy: -Metrics.focusSlack).contains(point)
        } ?? false
        if focused != current.isForgetFocused {
            current.isForgetFocused = focused
            content = current
        }
    }

    // MARK: - 材質

    private func rebuildMaterial() {
        effectView?.removeFromSuperview()
        effectView = nil
        usesLiquidGlass = false
        if !theme.drawsKeycaps {
            let effect: UIVisualEffect
            if #available(iOS 26.0, *) {
                effect = UIGlassEffect()
                usesLiquidGlass = true
            } else {
                effect = UIBlurEffect(style: .systemMaterial)
            }
            let view = UIVisualEffectView(effect: effect)
            view.isUserInteractionEnabled = false
            insertSubview(view, belowSubview: bubbleShapeHost)
            effectView = view
        }
    }

    // MARK: - 版面

    private enum Side { case above, below, left, right }

    private struct Layout {
        let panel: CGRect
        let side: Side
        let reading: CGRect
        let option: CGRect?
    }

    private func layout(for content: Content) -> Layout {
        let showsReading = !content.reading.isEmpty
        let readingFont = UIFont.systemFont(ofSize: Metrics.readingFontSize)
        let optionFont = UIFont.systemFont(ofSize: Metrics.optionFontSize)
        var textWidth = showsReading ? (content.reading as NSString).size(withAttributes: [.font: readingFont]).width : 0
        if content.showsForget {
            textWidth = max(textWidth, (Self.forgetTitle as NSString).size(withAttributes: [.font: optionFont]).width)
        }
        let maxWidth = bounds.width - Metrics.screenInset * 2.0
        let width = min(maxWidth, max(Metrics.minWidth, textWidth + Metrics.horizontalTextInset * 2.0))
        let readingHeight = showsReading ? Metrics.readingHeight : 0
        let optionGap = showsReading ? Metrics.optionGap : 0
        let height = Metrics.padding * 2.0 + readingHeight
            + (content.showsForget ? optionGap + Metrics.optionHeight : 0)
        let source = content.sourceRect
        let minX = bounds.minX + Metrics.screenInset
        let maxX = bounds.maxX - Metrics.screenInset
        let centeredX = max(minX, min(maxX - width, source.midX - width / 2.0))
        let panel: CGRect
        let side: Side
        let aboveY = source.minY - Metrics.tailLength - height
        if aboveY >= bounds.minY {
            // 上方放得下就往上長（展開面板）
            panel = CGRect(x: centeredX, y: aboveY, width: width, height: height)
            side = .above
        } else {
            // 候選列在鍵盤最上緣：改放候選旁邊，與候選垂直置中（不超出鍵盤）；靠左的先試右側，靠右的先試左側
            let y = max(bounds.minY, min(bounds.maxY - height, source.midY - height / 2.0))
            let rightX = source.maxX + Metrics.tailLength
            let leftX = source.minX - Metrics.tailLength - width
            let rightFits = rightX + width <= maxX
            let leftFits = leftX >= minX
            let prefersRight = source.midX <= bounds.midX
            if rightFits && (prefersRight || !leftFits) {
                panel = CGRect(x: rightX, y: y, width: width, height: height)
                side = .right
            } else if leftFits {
                panel = CGRect(x: leftX, y: y, width: width, height: height)
                side = .left
            } else {
                // 兩側都放不下才往下長
                panel = CGRect(x: centeredX, y: source.maxY + Metrics.tailLength, width: width, height: height)
                side = .below
            }
        }
        let reading = CGRect(x: panel.minX + Metrics.padding, y: panel.minY + Metrics.padding,
                             width: panel.width - Metrics.padding * 2.0, height: readingHeight)
        let option = content.showsForget
            ? CGRect(x: reading.minX, y: reading.maxY + optionGap, width: reading.width, height: Metrics.optionHeight)
            : nil
        return Layout(panel: panel, side: side, reading: reading, option: option)
    }

    /// 泡泡外形（圓角矩形＋指向候選的尖角），座標為本視圖座標
    private func bubblePath(_ layout: Layout, source: CGRect, includesTail: Bool) -> UIBezierPath {
        let panel = layout.panel
        let path = UIBezierPath(roundedRect: panel, cornerRadius: Metrics.cornerRadius)
        guard includesTail else { return path }
        let half = Metrics.tailWidth / 2.0
        let r = Metrics.cornerRadius
        let tail = UIBezierPath()
        switch layout.side {
        case .left, .right:
            let y = max(panel.minY + r + half, min(panel.maxY - r - half, source.midY))
            let baseX = layout.side == .right ? panel.minX + 1 : panel.maxX - 1
            let tipX = layout.side == .right ? panel.minX - Metrics.tailLength : panel.maxX + Metrics.tailLength
            tail.move(to: CGPoint(x: baseX, y: y - half))
            tail.addLine(to: CGPoint(x: tipX, y: y))
            tail.addLine(to: CGPoint(x: baseX, y: y + half))
        case .above, .below:
            let x = max(panel.minX + r + half, min(panel.maxX - r - half, source.midX))
            let baseY = layout.side == .below ? panel.minY + 1 : panel.maxY - 1
            let tipY = layout.side == .below ? panel.minY - Metrics.tailLength : panel.maxY + Metrics.tailLength
            tail.move(to: CGPoint(x: x - half, y: baseY))
            tail.addLine(to: CGPoint(x: x, y: tipY))
            tail.addLine(to: CGPoint(x: x + half, y: baseY))
        }
        tail.close()
        path.append(tail)
        return path
    }

    private func refresh() {
        guard let content, bounds.width > 0 else {
            isHidden = true
            return
        }
        isHidden = false
        let layout = layout(for: content)
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        sourceHighlight.frame = content.sourceRect
        sourceHighlight.layer.cornerRadius = content.sourceCornerRadius
        let outlined = theme.drawsKeycaps
        sourceHighlight.backgroundColor = theme.secondaryText.withAlphaComponent(
            outlined ? Metrics.iosSourceHighlightAlpha : Metrics.sourceHighlightAlpha)
        sourceHighlight.layer.borderColor = outlined ? theme.separator.cgColor : nil
        sourceHighlight.layer.borderWidth = outlined ? KeyboardMetrics.hairline : 0

        bubbleShapeHost.frame = bounds
        bubbleShape.frame = bounds
        let hairline = KeyboardMetrics.hairline
        if let effectView {
            // 玻璃類：材質在下，外形只畫一圈細框
            if usesLiquidGlass, #available(iOS 26.0, *) {
                effectView.mask = nil
                effectView.frame = layout.panel
                effectView.cornerConfiguration = .corners(radius: .fixed(Metrics.cornerRadius))
                bubbleShape.path = nil
            } else {
                effectView.frame = bounds
                let mask = UIView(frame: effectView.bounds)
                let maskLayer = CAShapeLayer()
                maskLayer.path = bubblePath(layout, source: content.sourceRect, includesTail: true).cgPath
                mask.layer.addSublayer(maskLayer)
                effectView.mask = mask
                bubbleShape.path = bubblePath(layout, source: content.sourceRect, includesTail: true).cgPath
            }
            bubbleShape.fillColor = UIColor.clear.cgColor
            bubbleShape.strokeColor = theme.separator.withAlphaComponent(0.6).cgColor
            bubbleShape.lineWidth = hairline
            bubbleShape.shadowOpacity = 0
        } else {
            // 實色：填色＋細框＋陰影
            let path = bubblePath(layout, source: content.sourceRect, includesTail: true).cgPath
            bubbleShape.path = path
            bubbleShape.fillColor = theme.popupFill.cgColor
            bubbleShape.strokeColor = theme.separator.cgColor
            bubbleShape.lineWidth = hairline
            bubbleShape.shadowPath = path
            bubbleShape.shadowColor = UIColor.black.cgColor
            bubbleShape.shadowOpacity = 0.22
            bubbleShape.shadowRadius = 5
            bubbleShape.shadowOffset = CGSize(width: 0, height: 2)
        }

        // 文字層只蓋住泡泡本體（讀音與選項都在泡泡內）；bounds 原點設成泡泡左上，繪製座標仍是本視圖座標。
        // 蓋滿整個鍵盤會常駐一張全鍵盤大小的點陣圖（約 3.7 MiB）
        textView.bounds = layout.panel
        textView.center = CGPoint(x: layout.panel.midX, y: layout.panel.midY)
        textView.item = MenuTextView.Item(
            reading: content.reading, readingRect: layout.reading, option: layout.option,
            isForgetFocused: content.isForgetFocused, theme: theme
        )
        CATransaction.commit()
    }

    /// 讀音與「忘記學習」文字、焦點底色
    private final class MenuTextView: UIView {
        struct Item: Equatable {
            var reading: String
            var readingRect: CGRect
            var option: CGRect?
            var isForgetFocused: Bool
            var theme: KeyboardTheme
        }

        var item: Item? {
            didSet { if item != oldValue { setNeedsDisplay() } }
        }

        override func draw(_ rect: CGRect) {
            guard let item else { return }
            if !item.reading.isEmpty {
                KeyPopupOverlayView.drawCenteredText(
                    item.reading, in: item.readingRect,
                    font: .systemFont(ofSize: Metrics.readingFontSize), color: item.theme.secondaryText
                )
            }
            if let option = item.option {
                if item.isForgetFocused {
                    item.theme.selectionFill.setFill()
                    UIBezierPath(roundedRect: option, cornerRadius: Metrics.cornerRadius - Metrics.padding).fill()
                }
                KeyPopupOverlayView.drawCenteredText(
                    CandidateMenuOverlayView.forgetTitle, in: option,
                    font: .systemFont(ofSize: Metrics.optionFontSize),
                    color: item.isForgetFocused ? item.theme.selectionText : item.theme.popupText
                )
            }
        }
    }
}
#endif
