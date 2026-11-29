#if canImport(UIKit)
import UIKit
import SmoothInputCore

/// 單一畫布高效自繪鍵盤 View（零子 View 樹開銷，精準控制 4x10 雙標籤與上下滑手勢門檻）
/// 外觀為無鍵帽的平面按鍵；按壓氣泡與長按選單畫在獨立的浮層（可延伸到頂部列上方），畫布本身只重繪變動的按鍵區域。
public final class SmoothKeyboardCanvasView: UIView {
    public enum SlideDirection: Equatable {
        case tap
        case slideUp
        case slideDown
        /// 長按選單：目前焦點所在的列（由上而下）與欄
        case longPressMenu(row: Int, column: Int)
        case cursorScrubbing
    }

    struct KeyCellFrame {
        let spec: KeySpec
        let rowIndex: Int
        let colIndex: Int
        let frame: CGRect
    }

    /// 版面尺寸常數
    private enum Metrics {
        static let topPadding = KeyboardMetrics.keyAreaTopPadding
        static let bottomPadding = KeyboardMetrics.keyAreaBottomPadding
        static let verticalGap = KeyboardMetrics.keyRowGap
        static let horizontalGap: CGFloat = 4.0
        /// iOS 風格按鍵左右間距與邊距（量自原生注音鍵盤截圖）
        static let iosHorizontalGap: CGFloat = 6.0
        static let iosHorizontalEdgeInset: CGFloat = 6.0
        /// 送出鍵圓形與按鍵框的內縮
        static let enterCircleInset: CGFloat = 1.0
        static let functionLabelFontSize: CGFloat = 15.0
        static let enterIconPointSize: CGFloat = 17.0
        static let spaceLabelFontSize: CGFloat = 15.0
        static let firstToneFontSize: CGFloat = 24.0
        /// 英文頁字母比注音字根大，接近原生英文鍵盤
        static let qwertyLetterFontSize: CGFloat = 20.0
        /// 英文頁帶下滑小字的字母鍵（目前所有字母鍵皆是）：字母與下滑小字各比注音鍵面大 1pt，注音鍵面不受影響
        static let qwertyDualLetterFontSize: CGFloat = CGFloat(ZhuyinKeyboardLayout.primaryFontSizePt) + 1.0
        static let qwertyFooterFontSize: CGFloat = CGFloat(ZhuyinKeyboardLayout.footerFontSizePt) + 1.0
        /// 按鍵寬高比達此值（橫向）時，小字改放右下角、不與主字上下分高度（橫向按鍵約 72×27pt）
        static let sideFooterAspectRatio: CGFloat = 1.8
        /// 右下角小字：主字往左移的比例、小字區佔按鍵寬高的比例
        static let sideFooterPrimaryShift: CGFloat = 0.1
        static let sideFooterWidthRatio: CGFloat = 0.3
        static let sideFooterHeightRatio: CGFloat = 0.5
        static let backspaceIconPointSize: CGFloat = 20.0
        /// 重繪按鍵時往外多留的邊界，避免反鋸齒殘影
        static let dirtyOutset: CGFloat = 2.0
        /// 長按選單開啟延遲（秒）
        static let longPressDelay: TimeInterval = 0.25
        /// 退格長按連刪延遲與間隔（秒）
        static let backspaceRepeatDelay: TimeInterval = 0.42
        static let backspaceRepeatInterval: TimeInterval = 0.08
        /// 空白鍵滑動移游標：每移動一格游標所需距離與啟動距離
        static let scrubStep: CGFloat = 9.0
        static let scrubActivation: CGFloat = 10.0
    }

    public var layout: ZhuyinKeyboardLayout = .standard {
        didSet { setNeedsLayout(); setNeedsDisplay() }
    }

    public var currentPage: KeyboardPage = .zhuyin {
        didSet {
            guard currentPage != oldValue else { return }
            setNeedsLayout()
            setNeedsDisplay()
        }
    }

    public var theme: KeyboardTheme = .light {
        didSet {
            guard theme != oldValue else { return }
            backgroundColor = theme.keyboardBackground
            popupOverlay.theme = theme
            // 兩種主題的按鍵間距不同，要重算按鍵位置
            setNeedsLayout()
            setNeedsDisplay()
        }
    }

    public var spaceKeyLabel: String = "空白" {
        didSet { if spaceKeyLabel != oldValue { redrawKeys { $0.tapAction == .spaceOrFirstTone } } }
    }

    public var isFirstToneOnSpace: Bool = false {
        didSet { if isFirstToneOnSpace != oldValue { redrawKeys { $0.tapAction == .spaceOrFirstTone } } }
    }

    public var isShiftActive: Bool = false {
        didSet { if isShiftActive != oldValue { setNeedsDisplay() } }
    }

    /// 大寫鎖定：Shift 鍵改畫實心箭頭加底線
    public var isCapsLockActive: Bool = false {
        didSet { if isCapsLockActive != oldValue { redrawKeys { $0.tapAction == .shift } } }
    }

    /// 送出鍵是否可用（enablesReturnKeyAutomatically 且文件為空時為 false）
    public var isReturnKeyEnabled: Bool = true {
        didSet { if isReturnKeyEnabled != oldValue { redrawKeys { $0.tapAction == .enter } } }
    }

    /// 前往／搜尋／傳送等欄位：iOS 風格時送出鍵改為藍底箭頭（平面主題不受影響）
    public var isReturnKeyProminent: Bool = false {
        didSet { if isReturnKeyProminent != oldValue { redrawKeys { $0.tapAction == .enter } } }
    }

    public var onKeyAction: ((KeyAction) -> Void)?
    /// 按鍵送出動作前回報觸點（打字紀錄用）：鍵 ID、滑動方向（t／u／d）、觸點相對鍵中心的偏移（以鍵寬高為 1）
    public var onKeyTouch: ((_ keyID: String, _ direction: String, _ dx: Double, _ dy: Double) -> Void)?
    public var onCursorMove: ((Int) -> Void)?
    public var onHapticTap: (() -> Void)?

    /// 垂直滑動觸發距離（18pt 黃金手感門檻）
    public let verticalSlideThreshold: CGFloat = 18.0
    /// 左右安全內縮，避免與 iPhone 螢幕邊緣返回手勢衝突
    public var horizontalEdgeInset: CGFloat {
        theme.drawsKeycaps ? Metrics.iosHorizontalEdgeInset : 2.5
    }

    private var horizontalGap: CGFloat {
        theme.drawsKeycaps ? Metrics.iosHorizontalGap : Metrics.horizontalGap
    }

    /// 按壓氣泡與長按選單浮層可往上延伸的高度（頂部列高度）
    public var popupOverhang: CGFloat = KeyboardMetrics.topBarHeight {
        didSet { setNeedsLayout() }
    }

    private var keyFrames: [KeyCellFrame] = []
    private var activeCell: KeyCellFrame?
    /// 目前追蹤的手指；快打時下一指按下前一指還沒放開，需以此區分
    private var activeTouch: UITouch?
    private var touchStartPoint: CGPoint = .zero
    private var currentTouchPoint: CGPoint = .zero
    private var lastScrubX: CGFloat = 0.0
    private var activeDirection: SlideDirection = .tap

    private var longPressTimer: Timer?
    private var backspaceRepeatTimer: Timer?
    /// 退格長按連刪已啟動；放開時不可再補送一次 .backspace
    private var didStartBackspaceRepeat = false

    private let popupOverlay = KeyPopupOverlayView()

    public override init(frame: CGRect) {
        super.init(frame: frame)
        commonInit()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        backgroundColor = theme.keyboardBackground
        isOpaque = true
        contentMode = .redraw
        // 兩手拇指快打時按鍵會重疊；關閉多點觸控會讓第二指整個被系統丟掉而漏字
        isMultipleTouchEnabled = true
        isExclusiveTouch = true
        clipsToBounds = false
        popupOverlay.theme = theme
        addSubview(popupOverlay)
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            cancelTimers()
            activeCell = nil
            activeTouch = nil
            activeDirection = .tap
            popupOverlay.content = nil
        }
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        popupOverlay.space = CGRect(
            x: 0,
            y: -popupOverhang,
            width: bounds.width,
            height: bounds.height + popupOverhang
        )
        recalculateKeyFrames()
        setNeedsDisplay()
    }

    private func recalculateKeyFrames() {
        let rows = layout.rows(for: currentPage)
        guard !rows.isEmpty, bounds.width > 0, bounds.height > 0 else {
            keyFrames = []
            return
        }

        let usableWidth = bounds.width - horizontalEdgeInset * 2.0
        let usableHeight = bounds.height - Metrics.topPadding - Metrics.bottomPadding
        let rowCount = CGFloat(rows.count)
        let evenRowHeight = (usableHeight - Metrics.verticalGap * (rowCount - 1.0)) / rowCount
        // 排數少於注音（英文 4 排）時，最下排固定為注音排高，多出的高度分給上面幾排
        let bottomRowHeight: CGFloat
        let rowHeight: CGFloat
        if rows.count > 1, rows.count < KeyboardMetrics.referenceRowCount {
            bottomRowHeight = KeyboardMetrics.bottomRowHeight(keyAreaHeight: bounds.height)
            rowHeight = (usableHeight - bottomRowHeight - Metrics.verticalGap * (rowCount - 1.0)) / (rowCount - 1.0)
        } else {
            bottomRowHeight = evenRowHeight
            rowHeight = evenRowHeight
        }

        var computed: [KeyCellFrame] = []
        computed.reserveCapacity(46)

        for (rIdx, row) in rows.enumerated() {
            let totalWeight = row.reduce(0.0) { $0 + $1.widthWeight }
            guard totalWeight > 0 else { continue }

            let y = Metrics.topPadding + CGFloat(rIdx) * (rowHeight + Metrics.verticalGap)
            let totalGaps = horizontalGap * CGFloat(max(0, row.count - 1))
            let rowDrawableWidth = usableWidth - totalGaps

            var currentX = horizontalEdgeInset
            for (cIdx, spec) in row.enumerated() {
                let ratio = CGFloat(spec.widthWeight / totalWeight)
                let keyWidth = rowDrawableWidth * ratio
                let height = rIdx == rows.count - 1 ? bottomRowHeight : rowHeight
                let rect = CGRect(x: currentX, y: y, width: keyWidth, height: height)
                computed.append(KeyCellFrame(spec: spec, rowIndex: rIdx, colIndex: cIdx, frame: rect))
                currentX += keyWidth + horizontalGap
            }
        }

        keyFrames = computed
    }

    /// 只重繪符合條件的按鍵區域
    private func redrawKeys(where predicate: (KeySpec) -> Bool) {
        for cell in keyFrames where predicate(cell.spec) {
            setNeedsDisplay(dirtyRect(for: cell))
        }
    }

    private func dirtyRect(for cell: KeyCellFrame) -> CGRect {
        cell.frame.insetBy(dx: -Metrics.dirtyOutset, dy: -Metrics.dirtyOutset)
    }

    // MARK: - Drawing

    public override func draw(_ rect: CGRect) {
        theme.keyboardBackground.setFill()
        UIRectFill(rect)
        for cell in keyFrames where dirtyRect(for: cell).intersects(rect) {
            let isPressed = (activeCell?.spec.id == cell.spec.id)
            drawKey(cell: cell, isPressed: isPressed)
        }
    }

    private func drawKey(cell: KeyCellFrame, isPressed: Bool) {
        let spec = cell.spec
        let keyRect = cell.frame
        let keyPath = UIBezierPath(roundedRect: keyRect, cornerRadius: theme.keyCornerRadius)
        let isSpace = spec.tapAction == .spaceOrFirstTone || spec.id.hasSuffix("_space")
        let isScrubbing = isPressed && activeDirection == .cursorScrubbing

        // iOS 風格送出鍵：與其他鍵同樣的鍵帽；前往／搜尋等欄位為藍底箭頭，其餘為換行圖示
        if spec.tapAction == .enter, let keyFill = theme.keyFill {
            let alpha: CGFloat = isReturnKeyEnabled ? 1.0 : 0.4
            let fill = isPressed ? theme.pressedFill : (isReturnKeyProminent ? theme.prominentReturnFill : keyFill)
            fill.withAlphaComponent(alpha).setFill()
            keyPath.fill()
            let iconColor = isReturnKeyProminent && !isPressed ? theme.onProminentReturnText : theme.functionalKeyText
            let config = UIImage.SymbolConfiguration(pointSize: Metrics.enterIconPointSize, weight: .regular)
            if let image = UIImage(systemName: isReturnKeyProminent ? "arrow.right" : "return", withConfiguration: config)?
                .withTintColor(iconColor.withAlphaComponent(isReturnKeyEnabled ? 1.0 : 0.5), renderingMode: .alwaysOriginal) {
                let size = image.size
                image.draw(in: CGRect(
                    x: keyRect.midX - size.width / 2.0,
                    y: keyRect.midY - size.height / 2.0,
                    width: size.width,
                    height: size.height
                ))
            }
            return
        }

        // 平面送出鍵：圓形青綠按鈕 + 換行圖示（不依欄位類型顯示文字，避免網頁設定與畫面意思不符）
        if spec.tapAction == .enter {
            let diameter = min(keyRect.width, keyRect.height) - Metrics.enterCircleInset * 2.0
            let circle = CGRect(
                x: keyRect.midX - diameter / 2.0,
                y: keyRect.midY - diameter / 2.0,
                width: diameter,
                height: diameter
            )
            let alpha: CGFloat = isReturnKeyEnabled ? (isPressed ? 0.75 : 1.0) : 0.4
            theme.accentFill.withAlphaComponent(alpha).setFill()
            UIBezierPath(ovalIn: circle).fill()
            let config = UIImage.SymbolConfiguration(pointSize: Metrics.enterIconPointSize, weight: .semibold)
            let iconColor = theme.onAccentText.withAlphaComponent(isReturnKeyEnabled ? 1.0 : 0.6)
            if let image = UIImage(systemName: "return", withConfiguration: config)?
                .withTintColor(iconColor, renderingMode: .alwaysOriginal) {
                let size = image.size
                image.draw(in: CGRect(
                    x: circle.midX - size.width / 2.0,
                    y: circle.midY - size.height / 2.0,
                    width: size.width,
                    height: size.height
                ))
            }
            return
        }

        // 底色：平面按鍵不畫鍵帽，只有按壓中、空白鍵與 Shift 啟用時填色；iOS 風格每顆鍵都有鍵帽（一聲狀態只換文字、不變色）
        let isFirstToneSpace = spec.tapAction == .spaceOrFirstTone && isFirstToneOnSpace
        let isShiftOn = spec.tapAction == .shift && isShiftActive
        var textColor = theme.primaryText
        if isPressed {
            theme.pressedFill.setFill()
            keyPath.fill()
            textColor = theme.pressedText
        } else if isShiftOn {
            theme.selectionFill.setFill()
            keyPath.fill()
            textColor = theme.selectionText
        } else if isSpace {
            theme.spaceKeyFill.setFill()
            keyPath.fill()
            textColor = theme.spaceKeyText
        } else if let keyFill = theme.keyFill {
            keyFill.setFill()
            keyPath.fill()
            if spec.style == .functional && spec.footerLabel == nil {
                textColor = theme.functionalKeyText
            }
        } else if spec.style == .functional && spec.footerLabel == nil {
            textColor = theme.functionalKeyText
        }

        // 退格鍵：系統圖示
        if spec.tapAction == .backspace {
            let config = UIImage.SymbolConfiguration(pointSize: Metrics.backspaceIconPointSize, weight: .regular)
            if let image = UIImage(systemName: "delete.left.fill", withConfiguration: config)?
                .withTintColor(isPressed ? theme.pressedText : theme.functionalKeyText, renderingMode: .alwaysOriginal) {
                let size = image.size
                image.draw(in: CGRect(
                    x: keyRect.midX - size.width / 2.0,
                    y: keyRect.midY - size.height / 2.0,
                    width: size.width,
                    height: size.height
                ))
            }
            return
        }

        // 大寫鎖定：實心箭頭加底線（沿用 Shift 啟用的底色）
        if spec.tapAction == .shift && isCapsLockActive {
            let config = UIImage.SymbolConfiguration(pointSize: Metrics.backspaceIconPointSize, weight: .regular)
            if let image = UIImage(systemName: "capslock.fill", withConfiguration: config)?
                .withTintColor(textColor, renderingMode: .alwaysOriginal) {
                let size = image.size
                image.draw(in: CGRect(
                    x: keyRect.midX - size.width / 2.0,
                    y: keyRect.midY - size.height / 2.0,
                    width: size.width,
                    height: size.height
                ))
            }
            return
        }

        // 決定顯示文字
        let primaryText: String
        if isSpace && spec.tapAction == .spaceOrFirstTone {
            primaryText = isScrubbing ? "◀ 滑動移游標 ▶" : spaceKeyLabel
        } else if currentPage == .qwerty && isShiftActive && spec.primaryLabel.count == 1 {
            primaryText = spec.primaryLabel.uppercased()
        } else {
            primaryText = spec.primaryLabel
        }

        if let footer = spec.footerLabel, !footer.isEmpty,
           keyRect.width >= keyRect.height * Metrics.sideFooterAspectRatio {
            // 橫向寬鍵：主字稍偏左、垂直置中，小字放右下角（2026-11-13 維護者確認），主字不讓出高度
            let isQwertyPage = currentPage == .qwerty
            drawCenteredText(
                primaryText,
                in: keyRect.offsetBy(dx: -keyRect.width * Metrics.sideFooterPrimaryShift, dy: 0),
                font: .systemFont(ofSize: isQwertyPage ? Metrics.qwertyDualLetterFontSize : CGFloat(ZhuyinKeyboardLayout.primaryFontSizePt), weight: .regular),
                color: textColor
            )
            let footerSize = CGSize(width: keyRect.width * Metrics.sideFooterWidthRatio, height: keyRect.height * Metrics.sideFooterHeightRatio)
            drawCenteredText(
                footer,
                in: CGRect(x: keyRect.maxX - footerSize.width, y: keyRect.maxY - footerSize.height, width: footerSize.width, height: footerSize.height),
                font: .systemFont(ofSize: isQwertyPage ? Metrics.qwertyFooterFontSize : CGFloat(ZhuyinKeyboardLayout.footerFontSizePt), weight: .regular),
                color: isPressed ? theme.pressedText : theme.secondaryText
            )
        } else if let footer = spec.footerLabel, !footer.isEmpty {
            // 上方注音、下方小字依 63% : 37% 分配鍵高
            let isQwertyPage = currentPage == .qwerty
            let primaryZoneHeight = keyRect.height * CGFloat(ZhuyinKeyboardLayout.primaryHeightRatio)
            let footerZoneHeight = keyRect.height * CGFloat(ZhuyinKeyboardLayout.footerHeightRatio)
            let primaryZone = CGRect(x: keyRect.minX, y: keyRect.minY + 1.5, width: keyRect.width, height: primaryZoneHeight)
            let footerZone = CGRect(
                x: keyRect.minX,
                y: keyRect.minY + primaryZoneHeight - 1.5,
                width: keyRect.width,
                height: footerZoneHeight
            )
            drawCenteredText(
                primaryText,
                in: primaryZone,
                font: .systemFont(ofSize: isQwertyPage ? Metrics.qwertyDualLetterFontSize : CGFloat(ZhuyinKeyboardLayout.primaryFontSizePt), weight: .regular),
                color: textColor
            )
            drawCenteredText(
                footer,
                in: footerZone,
                font: .systemFont(ofSize: isQwertyPage ? Metrics.qwertyFooterFontSize : CGFloat(ZhuyinKeyboardLayout.footerFontSizePt), weight: .regular),
                color: isPressed ? theme.pressedText : theme.secondaryText
            )
        } else {
            let fontSize: CGFloat
            let weight: UIFont.Weight
            var textRect = keyRect
            if isFirstToneSpace && !isScrubbing {
                fontSize = Metrics.firstToneFontSize
                weight = .regular
                textRect = keyRect.offsetBy(dx: 0, dy: 4.5)
            } else if isSpace {
                fontSize = Metrics.spaceLabelFontSize
                weight = .regular
            } else if spec.style == .functional {
                fontSize = Metrics.functionLabelFontSize
                weight = .regular
            } else if currentPage == .qwerty {
                fontSize = Metrics.qwertyLetterFontSize
                weight = .regular
            } else {
                fontSize = CGFloat(ZhuyinKeyboardLayout.primaryFontSizePt)
                weight = .regular
            }
            drawCenteredText(primaryText, in: textRect, font: .systemFont(ofSize: fontSize, weight: weight), color: textColor)
        }
    }

    private func drawCenteredText(_ text: String, in rect: CGRect, font: UIFont, color: UIColor) {
        KeyPopupOverlayView.drawCenteredText(text, in: rect, font: font, color: color)
    }

    // MARK: - 按壓浮層

    private func updatePopup() {
        guard let cell = activeCell else {
            popupOverlay.content = nil
            return
        }
        // 浮層座標系：比畫布往上多 popupOverhang
        let keyRect = cell.frame.offsetBy(dx: 0, dy: popupOverhang)
        let spec = cell.spec

        if case .longPressMenu(let row, let column) = activeDirection {
            let rows = spec.longPressPopupRows
            guard !rows.isEmpty else { popupOverlay.content = nil; return }
            let geometry = longPressGeometry(for: cell)
            popupOverlay.content = .menu(
                keyRect: keyRect,
                gridRect: geometry.gridRect.offsetBy(dx: 0, dy: popupOverhang),
                cellSize: geometry.cellSize,
                rows: rows,
                focusedRow: row,
                focusedColumn: column
            )
            return
        }

        // 一般輕觸／上滑／下滑放大氣泡（忽略功能鍵與空白鍵）
        let showsBubble = (spec.style == .regular && spec.tapAction != .spaceOrFirstTone && !spec.id.hasSuffix("_space"))
            || spec.id == "r5_comma"
        let displaySymbol: String?
        switch activeDirection {
        case .tap:
            displaySymbol = (currentPage == .qwerty && isShiftActive) ? spec.primaryLabel.uppercased() : spec.primaryLabel
        case .slideUp:
            displaySymbol = spec.slideUpPreviewText ?? spec.primaryLabel
        case .slideDown:
            displaySymbol = spec.slideDownPreviewText ?? spec.primaryLabel
        case .longPressMenu, .cursorScrubbing:
            displaySymbol = nil
        }
        guard showsBubble, let symbol = displaySymbol else {
            popupOverlay.content = nil
            return
        }
        popupOverlay.content = .bubble(keyRect: keyRect, text: symbol)
    }

    /// 長按選單的格子大小與位置（畫布座標）：最下列緊貼按鍵上緣，水平置中於按鍵後夾在螢幕內
    private func longPressGeometry(for cell: KeyCellFrame) -> (gridRect: CGRect, cellSize: CGSize) {
        let rows = cell.spec.longPressPopupRows
        let columns = CGFloat(cell.spec.longPressPopupColumnCount)
        let padding = KeyPopupOverlayView.menuPadding
        let maxWidth = bounds.width - horizontalEdgeInset * 2.0
        let cellWidth = min(KeyPopupOverlayView.menuCellSize.width, (maxWidth - padding * 2.0) / columns)
        let cellSize = CGSize(width: cellWidth, height: KeyPopupOverlayView.menuCellSize.height)
        let width = cellWidth * columns + padding * 2.0
        let height = cellSize.height * CGFloat(rows.count) + padding * 2.0
        var x = cell.frame.midX - width / 2.0
        x = max(horizontalEdgeInset, min(bounds.width - horizontalEdgeInset - width, x))
        let y = cell.frame.minY - KeyPopupOverlayView.stemHeight - height
        return (CGRect(x: x, y: y, width: width, height: height), cellSize)
    }

    /// 手指位置對應的長按選單格子（最近的格子；手指在選單下方時視為最下列）
    private func longPressFocus(for cell: KeyCellFrame, at point: CGPoint) -> (row: Int, column: Int) {
        let rows = cell.spec.longPressPopupRows
        let geometry = longPressGeometry(for: cell)
        let padding = KeyPopupOverlayView.menuPadding
        let columnFloat = (point.x - geometry.gridRect.minX - padding) / geometry.cellSize.width
        let rowFloat = (point.y - geometry.gridRect.minY - padding) / geometry.cellSize.height
        let row = max(0, min(rows.count - 1, Int(floor(rowFloat))))
        let column = max(0, min(rows[row].count - 1, Int(floor(columnFloat))))
        return (row, column)
    }

    // MARK: - Touch Handling (Tap / Slide Up / Slide Down / Long Press)

    private func setActive(cell: KeyCellFrame?, direction: SlideDirection) {
        let previous = activeCell
        let previousDirection = activeDirection
        activeCell = cell
        activeDirection = direction
        if let previous { setNeedsDisplay(dirtyRect(for: previous)) }
        if let cell, cell.spec.id != previous?.spec.id || direction != previousDirection {
            setNeedsDisplay(dirtyRect(for: cell))
        }
        updatePopup()
    }

    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
            beginTouch(touch)
        }
    }

    private func beginTouch(_ touch: UITouch) {
        if activeTouch != nil {
            // 長按選單或空白鍵移游標進行中，不讓別的手指打斷
            switch activeDirection {
            case .longPressMenu, .cursorScrubbing: return
            default: break
            }
            // 前一指尚未放開：比照原生鍵盤先送出前一鍵，再追蹤新的手指
            finishActiveTouch()
        }
        activeTouch = touch
        let pt = touch.location(in: self)
        touchStartPoint = pt
        currentTouchPoint = pt
        didStartBackspaceRepeat = false
        cancelTimers()

        let cell = hitTestCell(at: pt)
        setActive(cell: cell, direction: .tap)
        guard let cell else { return }
        onHapticTap?()
        if !cell.spec.longPressPopupItems.isEmpty {
            // 計時器排在主執行緒的 run loop，回呼必在主執行緒
            longPressTimer = Timer.scheduledTimer(withTimeInterval: Metrics.longPressDelay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.activeDirection == .tap, let active = self.activeCell else { return }
                    self.openLongPressMenu(for: active, fingerAt: self.currentTouchPoint)
                }
            }
        } else if cell.spec.tapAction == .backspace {
            backspaceRepeatTimer = Timer.scheduledTimer(withTimeInterval: Metrics.backspaceRepeatDelay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.startBackspaceFastRepeat() }
            }
        }
    }

    /// 開啟長按選單：預設焦點為最下列中位於手指正上方的格子
    private func openLongPressMenu(for cell: KeyCellFrame, fingerAt point: CGPoint) {
        let rows = cell.spec.longPressPopupRows
        guard !rows.isEmpty else { return }
        let geometry = longPressGeometry(for: cell)
        let focusPoint = CGPoint(x: point.x, y: geometry.gridRect.maxY - 1.0)
        let focus = longPressFocus(for: cell, at: focusPoint)
        setActive(cell: cell, direction: .longPressMenu(row: rows.count - 1, column: focus.column))
        onHapticTap?()
    }

    public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch), let cell = activeCell else { return }
        let pt = touch.location(in: self)
        currentTouchPoint = pt

        if case .longPressMenu = activeDirection {
            let focus = longPressFocus(for: cell, at: pt)
            let next = SlideDirection.longPressMenu(row: focus.row, column: focus.column)
            if next != activeDirection {
                activeDirection = next
                updatePopup()
                onHapticTap?()
            }
            return
        }

        // 空白鍵左右滑動游標控制（Trackpad Scrubbing）
        if cell.spec.tapAction == .spaceOrFirstTone || cell.spec.tapAction == .commit(" ") {
            let totalDx = pt.x - touchStartPoint.x
            let totalDy = pt.y - touchStartPoint.y
            if activeDirection == .cursorScrubbing {
                let deltaX = pt.x - lastScrubX
                if abs(deltaX) >= Metrics.scrubStep {
                    let steps = Int(deltaX / Metrics.scrubStep)
                    lastScrubX += CGFloat(steps) * Metrics.scrubStep
                    onCursorMove?(steps)
                    onHapticTap?()
                }
                return
            } else if abs(totalDx) >= Metrics.scrubActivation && abs(totalDx) > abs(totalDy) {
                lastScrubX = touchStartPoint.x
                let steps = Int(totalDx / Metrics.scrubStep)
                setActive(cell: cell, direction: .cursorScrubbing)
                if steps != 0 {
                    lastScrubX += CGFloat(steps) * Metrics.scrubStep
                    onCursorMove?(steps)
                }
                onHapticTap?()
                return
            }
        }

        let dy = pt.y - touchStartPoint.y
        let newDirection: SlideDirection
        if dy <= -verticalSlideThreshold, cell.spec.slideUpAction != nil {
            newDirection = .slideUp
        } else if dy >= verticalSlideThreshold, cell.spec.slideDownAction != nil {
            newDirection = .slideDown
        } else {
            newDirection = .tap
        }

        if newDirection != activeDirection {
            longPressTimer?.invalidate()
            setActive(cell: cell, direction: newDirection)
            onHapticTap?()
        }
    }

    public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        finishActiveTouch()
    }

    /// 依目前按鍵與滑動方向送出動作，並結束追蹤
    private func finishActiveTouch() {
        activeTouch = nil
        let cell = activeCell
        let direction = activeDirection
        cancelTimers()
        setActive(cell: nil, direction: .tap)

        guard let cell else { return }
        let spec = cell.spec
        if let onKeyTouch, cell.frame.width > 0, cell.frame.height > 0 {
            let code: String?
            switch direction {
            case .tap: code = "t"
            case .slideUp: code = "u"
            case .slideDown: code = "d"
            default: code = nil
            }
            if let code {
                onKeyTouch(
                    spec.id, code,
                    Double((touchStartPoint.x - cell.frame.midX) / cell.frame.width),
                    Double((touchStartPoint.y - cell.frame.midY) / cell.frame.height)
                )
            }
        }

        switch direction {
        case .tap:
            // 連刪已啟動時，放開不再補送退格
            if spec.tapAction == .backspace && didStartBackspaceRepeat { break }
            if spec.tapAction == .enter && !isReturnKeyEnabled { break }
            onKeyAction?(spec.tapAction)
        case .slideUp:
            onKeyAction?(spec.slideUpAction ?? spec.tapAction)
        case .slideDown:
            onKeyAction?(spec.slideDownAction ?? spec.tapAction)
        case .longPressMenu(let row, let column):
            let rows = spec.longPressPopupRows
            if rows.indices.contains(row), rows[row].indices.contains(column) {
                onKeyAction?(.commit(rows[row][column]))
            }
        case .cursorScrubbing:
            break
        }
    }

    public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        activeTouch = nil
        cancelTimers()
        setActive(cell: nil, direction: .tap)
    }

    private func startBackspaceFastRepeat() {
        didStartBackspaceRepeat = true
        backspaceRepeatTimer?.invalidate()
        backspaceRepeatTimer = Timer.scheduledTimer(withTimeInterval: Metrics.backspaceRepeatInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.activeCell?.spec.tapAction == .backspace else { return }
                self.onKeyAction?(.backspace)
            }
        }
    }

    private func cancelTimers() {
        longPressTimer?.invalidate()
        longPressTimer = nil
        backspaceRepeatTimer?.invalidate()
        backspaceRepeatTimer = nil
    }

    private func hitTestCell(at point: CGPoint) -> KeyCellFrame? {
        if let exact = keyFrames.first(where: { $0.frame.insetBy(dx: -2, dy: -3).contains(point) }) {
            return exact
        }
        return keyFrames.min { a, b in
            let distA = hypot(a.frame.midX - point.x, a.frame.midY - point.y)
            let distB = hypot(b.frame.midX - point.x, b.frame.midY - point.y)
            return distA < distB
        }
    }

    #if DEBUG
    /// 僅供宿主 App 工作台截圖：模擬按住指定按鍵（可含上下滑或長按選單）
    public func debugPresentPress(keyID: String, direction: SlideDirection = .tap) {
        layoutIfNeeded()
        guard let cell = keyFrames.first(where: { $0.spec.id == keyID }) else { return }
        touchStartPoint = CGPoint(x: cell.frame.midX, y: cell.frame.midY)
        currentTouchPoint = touchStartPoint
        if case .longPressMenu = direction {
            setActive(cell: cell, direction: .tap)
            openLongPressMenu(for: cell, fingerAt: touchStartPoint)
        } else {
            setActive(cell: cell, direction: direction)
        }
    }
    #endif
}

/// 按壓放大氣泡與長按選單的浮層：與按鍵以同色「莖」相連，畫在畫布之上並可延伸到頂部列。
/// 內容座標以 `space`（畫布往上延伸 popupOverhang 的整塊區域）左上為原點；視圖本身只蓋住目前內容的範圍
/// （`bounds.origin` 設成該範圍的左上，繪製座標不變），沒有內容時隱藏——不必常駐一張全鍵盤大小的點陣圖（約 3.7 MiB）
final class KeyPopupOverlayView: UIView {
    enum Content: Equatable {
        case bubble(keyRect: CGRect, text: String)
        case menu(keyRect: CGRect, gridRect: CGRect, cellSize: CGSize, rows: [[String]], focusedRow: Int, focusedColumn: Int)
    }

    /// 放大氣泡尺寸
    static let bubbleHeight: CGFloat = 52.0
    static let bubbleMinWidth: CGFloat = 46.0
    static let bubbleWidthScale: CGFloat = 1.4
    static let bubbleFontSize: CGFloat = 26.0
    static let cornerRadius: CGFloat = 8.0
    /// 氣泡／選單與按鍵之間的連接莖高度（等於按鍵列間距）
    static let stemHeight: CGFloat = 6.0
    /// 長按選單格子尺寸與內距
    static let menuCellSize = CGSize(width: 44.0, height: 40.0)
    static let menuPadding: CGFloat = 4.0
    static let menuFontSize: CGFloat = 17.0
    static let menuSmallFontSize: CGFloat = 14.0
    /// 長按選單焦點的放大氣泡：浮在選單上緣之外、對齊焦點欄，避免手指遮住看不清選了什麼
    static let menuPreviewGap: CGFloat = 4.0
    static let menuPreviewSmallFontSize: CGFloat = 20.0
    static let menuPreviewTextPadding: CGFloat = 20.0

    var theme: KeyboardTheme = .light {
        didSet { if theme != oldValue, content != nil { setNeedsDisplay() } }
    }

    var content: Content? {
        didSet {
            guard content != oldValue else { return }
            relayout()
        }
    }

    /// 內容座標空間在父視圖（畫布）中的位置
    var space: CGRect = .zero {
        didSet { if space != oldValue { relayout() } }
    }

    /// 內容座標空間（原點在左上）；氣泡夾在畫面內等計算都以此為界
    private var spaceBounds: CGRect { CGRect(origin: .zero, size: space.size) }

    /// 視圖只蓋住目前內容的範圍（超出內容空間的部分本來就畫不出來）
    private func relayout() {
        guard let content else {
            isHidden = true
            return
        }
        let region = Self.bounds(of: content, in: spaceBounds).intersection(spaceBounds).integral
        guard !region.isNull, !region.isEmpty else {
            isHidden = true
            return
        }
        isHidden = false
        bounds = region
        center = CGPoint(x: space.minX + region.midX, y: space.minY + region.midY)
        setNeedsDisplay()
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
        isHidden = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func bubbleRect(for keyRect: CGRect, in bounds: CGRect) -> CGRect {
        let width = max(keyRect.width * bubbleWidthScale, bubbleMinWidth)
        var x = keyRect.midX - width / 2.0
        x = max(bounds.minX + 2.0, min(bounds.maxX - width - 2.0, x))
        // 第一排按鍵的氣泡會頂到鍵盤上緣：此時往下壓，與按鍵重疊但不被裁切
        let y = max(bounds.minY, keyRect.minY - stemHeight - bubbleHeight)
        return CGRect(x: x, y: y, width: width, height: bubbleHeight)
    }

    private static func bounds(of content: Content, in bounds: CGRect) -> CGRect {
        switch content {
        case .bubble(let keyRect, _):
            return bubbleRect(for: keyRect, in: bounds).union(keyRect).insetBy(dx: -6, dy: -6)
        case .menu(let keyRect, let gridRect, let cellSize, let rows, let focusedRow, let focusedColumn):
            var area = gridRect.union(keyRect)
            if let preview = menuPreviewRect(gridRect: gridRect, cellSize: cellSize, rows: rows, focusedRow: focusedRow, focusedColumn: focusedColumn, in: bounds) {
                area = area.union(preview)
            }
            return area.insetBy(dx: -6, dy: -6)
        }
    }

    private static func menuPreviewFont(for text: String) -> UIFont {
        .systemFont(ofSize: text.count > 1 ? menuPreviewSmallFontSize : bubbleFontSize, weight: .regular)
    }

    /// 長按選單焦點的放大氣泡位置：水平對齊焦點格（夾在畫面內），垂直在選單上緣之上；空間不足時壓在選單上緣
    private static func menuPreviewRect(gridRect: CGRect, cellSize: CGSize, rows: [[String]], focusedRow: Int, focusedColumn: Int, in bounds: CGRect) -> CGRect? {
        guard rows.indices.contains(focusedRow), rows[focusedRow].indices.contains(focusedColumn) else { return nil }
        let text = rows[focusedRow][focusedColumn]
        let textWidth = (text as NSString).size(withAttributes: [.font: menuPreviewFont(for: text)]).width
        let width = max(cellSize.width * bubbleWidthScale, bubbleMinWidth, ceil(textWidth) + menuPreviewTextPadding)
        let cellMidX = gridRect.minX + menuPadding + (CGFloat(focusedColumn) + 0.5) * cellSize.width
        var x = cellMidX - width / 2.0
        x = max(bounds.minX + 2.0, min(bounds.maxX - width - 2.0, x))
        let y = max(bounds.minY, gridRect.minY - menuPreviewGap - bubbleHeight)
        return CGRect(x: x, y: y, width: width, height: bubbleHeight)
    }

    override func draw(_ rect: CGRect) {
        guard let content else { return }
        switch content {
        case .bubble(let keyRect, let text):
            let bubble = Self.bubbleRect(for: keyRect, in: spaceBounds)
            let shape = UIBezierPath(roundedRect: bubble, cornerRadius: Self.cornerRadius)
            if theme.drawsKeycaps {
                // iOS 風格：氣泡獨立浮在按鍵上方，按鍵本身由畫布畫成按壓色（同原生）
            } else if bubble.maxY < keyRect.minY {
                // 連接莖：寬度同按鍵，讓氣泡與按壓中的按鍵視覺上相連
                let stem = CGRect(x: keyRect.minX, y: bubble.maxY - Self.cornerRadius, width: keyRect.width, height: keyRect.minY - bubble.maxY + Self.cornerRadius * 2.0)
                shape.append(UIBezierPath(rect: stem))
            }
            if !theme.drawsKeycaps {
                shape.append(UIBezierPath(roundedRect: keyRect, cornerRadius: Self.cornerRadius))
            }
            theme.bubbleFill.setFill()
            if theme.drawsKeycaps, let context = UIGraphicsGetCurrentContext() {
                // iOS 風格氣泡與鍵帽同色，加淡陰影才看得出浮起
                context.saveGState()
                context.setShadow(offset: CGSize(width: 0, height: 1), blur: 4, color: UIColor.black.withAlphaComponent(0.25).cgColor)
                shape.fill()
                context.restoreGState()
            } else {
                shape.fill()
            }
            Self.drawCenteredText(
                text,
                in: bubble,
                font: .systemFont(ofSize: Self.bubbleFontSize, weight: .regular),
                color: theme.pressedText
            )

        case .menu(let keyRect, let gridRect, let cellSize, let rows, let focusedRow, let focusedColumn):
            let panel = UIBezierPath(roundedRect: gridRect, cornerRadius: Self.cornerRadius)
            // 莖：從選單底部連到按住的按鍵
            let stem = CGRect(x: keyRect.minX, y: gridRect.maxY - Self.cornerRadius, width: keyRect.width, height: keyRect.minY - gridRect.maxY + Self.cornerRadius * 2.0)
            panel.append(UIBezierPath(rect: stem))
            panel.append(UIBezierPath(roundedRect: keyRect, cornerRadius: Self.cornerRadius))
            theme.popupFill.setFill()
            if theme.drawsKeycaps, let context = UIGraphicsGetCurrentContext() {
                // 選單與鍵帽同色，加淡陰影區隔
                context.saveGState()
                context.setShadow(offset: CGSize(width: 0, height: 1), blur: 4, color: UIColor.black.withAlphaComponent(0.25).cgColor)
                panel.fill()
                context.restoreGState()
            } else {
                panel.fill()
            }

            for (rowIndex, row) in rows.enumerated() {
                for (columnIndex, item) in row.enumerated() {
                    let cell = CGRect(
                        x: gridRect.minX + Self.menuPadding + CGFloat(columnIndex) * cellSize.width,
                        y: gridRect.minY + Self.menuPadding + CGFloat(rowIndex) * cellSize.height,
                        width: cellSize.width,
                        height: cellSize.height
                    )
                    let isFocused = rowIndex == focusedRow && columnIndex == focusedColumn
                    if isFocused {
                        theme.selectionFill.setFill()
                        UIBezierPath(roundedRect: cell.insetBy(dx: 1, dy: 1), cornerRadius: Self.cornerRadius - 2).fill()
                    }
                    let fontSize = item.count > 1 ? Self.menuSmallFontSize : Self.menuFontSize
                    Self.drawCenteredText(
                        item,
                        in: cell,
                        font: .systemFont(ofSize: fontSize, weight: .regular),
                        color: isFocused ? theme.selectionText : theme.popupText
                    )
                }
            }

            if let previewRect = Self.menuPreviewRect(gridRect: gridRect, cellSize: cellSize, rows: rows, focusedRow: focusedRow, focusedColumn: focusedColumn, in: spaceBounds) {
                let text = rows[focusedRow][focusedColumn]
                let preview = UIBezierPath(roundedRect: previewRect, cornerRadius: Self.cornerRadius)
                theme.bubbleFill.setFill()
                if let context = UIGraphicsGetCurrentContext() {
                    // 與選單分開浮起：加淡陰影區隔（選單與氣泡在部分主題同色）
                    context.saveGState()
                    context.setShadow(offset: CGSize(width: 0, height: 1), blur: 4, color: UIColor.black.withAlphaComponent(0.25).cgColor)
                    preview.fill()
                    context.restoreGState()
                } else {
                    preview.fill()
                }
                Self.drawCenteredText(text, in: previewRect, font: Self.menuPreviewFont(for: text), color: theme.pressedText)
            }
        }
    }

    static func drawCenteredText(_ text: String, in rect: CGRect, font: UIFont, color: UIColor) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byClipping
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let textRect = CGRect(x: rect.minX, y: rect.midY - size.height / 2.0, width: rect.width, height: size.height)
        (text as NSString).draw(in: textRect, withAttributes: attrs)
    }
}
#endif
