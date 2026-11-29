#if canImport(UIKit)
import UIKit
import SmoothInputCore

/// 點擊候選列右側「⌄」後展開、覆蓋按鍵區的候選面板（仿 `docs/images/候選排版.png`）：
/// 左欄為目前音節的替代讀音（一次顯示 5 格，超過可上下捲動）、中間為每列 5 格、可上下滑動的候選詞、右欄為 ▲／▼ 翻頁、⌫ 與收起鍵盤。
public final class ExpandedCandidatePanelView: UIView, UIScrollViewDelegate {
    public struct AlternativeItem: Equatable {
        public let title: String
        public let isCurrent: Bool

        public init(title: String, isCurrent: Bool) {
            self.title = title
            self.isCurrent = isCurrent
        }
    }

    private enum Metrics {
        static let columns = 5
        static let maxCandidates = 240
        static let rowHeight: CGFloat = 52.0
        static let leftColumnWidth: CGFloat = 56.0
        static let sideButtonGap: CGFloat = 4.0
        static let sideInset: CGFloat = 4.0
        static let candidateFontSize: CGFloat = 19.0
        static let alternativeFontSize: CGFloat = 15.0
        /// 左欄一次顯示的替代讀音格數（格高 = 欄高 / 此值）
        static let visibleAlternativeSlots = 5
        static let dividerHeightRatio: CGFloat = 0.4
        static let cornerRadius: CGFloat = 6.0
        static let iconPointSize: CGFloat = 17.0
        /// 每格可容納的字數：超過時改占多格
        static let charsPerSpan = 2
        /// 含英文字母的候選依實際字寬決定格數：文字寬加左右留白
        static let latinHorizontalPadding: CGFloat = 16.0
        /// 可視範圍上下各多建幾列，滑動時不會看到空白
        static let rowBuffer = 3
        /// 長按候選開啟選單的延遲（秒；與候選列相同）
        static let candidateLongPressDelay: TimeInterval = 0.35
    }

    public var onSelectAlternative: ((Int) -> Void)?
    public var onSelectCandidateIndex: ((Int) -> Void)?
    /// 長按候選：索引、按住的候選視圖與範圍、手勢
    public var onLongPressCandidate: ((Int, UIView, CGRect, UILongPressGestureRecognizer) -> Void)?
    public var onBackspace: (() -> Void)?
    /// 組字中頂部列被候選占滿，收起鍵盤改由此面板提供
    public var onDismissKeyboard: (() -> Void)?

    public var theme: KeyboardTheme = .light {
        didSet {
            guard theme != oldValue else { return }
            applyTheme()
            rebuildAlternatives()
            rebuildPage()
        }
    }

    private var alternatives: [AlternativeItem] = []
    private var candidates: [String] = []
    /// 每列（span 總和 ≤ 5）的候選索引與所占格數
    private var rows: [[(index: Int, span: Int)]] = []
    /// 已建立的列視圖；只建可視範圍附近的列，候選或寬度改變時清空
    private var builtRows: [Int: UIView] = [:]
    private var builtWidth: CGFloat = 0

    private let alternativeScroll = UIScrollView()
    private let alternativeStack = UIStackView()
    private var alternativeStackHeight: NSLayoutConstraint?
    private let gridContainer = UIScrollView()
    private let upButton = UIButton(type: .custom)
    private let downButton = UIButton(type: .custom)
    private let backspaceButton = UIButton(type: .custom)
    private let dismissButton = UIButton(type: .custom)
    private var gridLeadingToAlternatives: NSLayoutConstraint?
    private var gridLeadingToEdge: NSLayoutConstraint?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupViews()
    }

    private func setupViews() {
        alternativeStack.translatesAutoresizingMaskIntoConstraints = false
        alternativeStack.axis = .vertical
        alternativeStack.distribution = .fillEqually
        alternativeStack.alignment = .fill

        alternativeScroll.translatesAutoresizingMaskIntoConstraints = false
        alternativeScroll.showsVerticalScrollIndicator = false
        alternativeScroll.addSubview(alternativeStack)
        if #available(iOS 26.0, *) {
            alternativeScroll.topEdgeEffect.isHidden = true
            alternativeScroll.bottomEdgeEffect.isHidden = true
        }

        gridContainer.translatesAutoresizingMaskIntoConstraints = false
        gridContainer.showsVerticalScrollIndicator = false
        gridContainer.alwaysBounceVertical = true
        gridContainer.delegate = self
        if #available(iOS 26.0, *) {
            // 關閉 iOS 26 起的捲動邊緣模糊，避免最上下兩列候選被糊掉
            gridContainer.topEdgeEffect.isHidden = true
            gridContainer.bottomEdgeEffect.isHidden = true
        }

        let sideStack = UIStackView(arrangedSubviews: [upButton, downButton, backspaceButton, dismissButton])
        sideStack.translatesAutoresizingMaskIntoConstraints = false
        sideStack.axis = .vertical
        sideStack.distribution = .fillEqually
        sideStack.spacing = Metrics.sideButtonGap

        let iconConfig = UIImage.SymbolConfiguration(pointSize: Metrics.iconPointSize, weight: .semibold)
        upButton.setImage(UIImage(systemName: "arrowtriangle.up.fill", withConfiguration: iconConfig), for: .normal)
        upButton.accessibilityLabel = "上一頁"
        downButton.setImage(UIImage(systemName: "arrowtriangle.down.fill", withConfiguration: iconConfig), for: .normal)
        downButton.accessibilityLabel = "下一頁"
        backspaceButton.setImage(UIImage(systemName: "delete.left.fill", withConfiguration: iconConfig), for: .normal)
        backspaceButton.accessibilityLabel = "刪除"
        dismissButton.setImage(
            UIImage(systemName: "keyboard.chevron.compact.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: Metrics.iconPointSize, weight: .regular)),
            for: .normal
        )
        dismissButton.accessibilityLabel = "收起鍵盤"
        for button in [upButton, downButton, backspaceButton, dismissButton] {
            button.layer.cornerRadius = Metrics.cornerRadius
        }

        upButton.addAction(UIAction { [weak self] _ in self?.turnPage(by: -1) }, for: .touchUpInside)
        downButton.addAction(UIAction { [weak self] _ in self?.turnPage(by: 1) }, for: .touchUpInside)
        backspaceButton.addAction(UIAction { [weak self] _ in self?.onBackspace?() }, for: .touchUpInside)
        dismissButton.addAction(UIAction { [weak self] _ in self?.onDismissKeyboard?() }, for: .touchUpInside)

        addSubview(alternativeScroll)
        addSubview(gridContainer)
        addSubview(sideStack)

        let toAlternatives = gridContainer.leadingAnchor.constraint(equalTo: alternativeScroll.trailingAnchor)
        let toEdge = gridContainer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.sideInset)
        gridLeadingToAlternatives = toAlternatives
        gridLeadingToEdge = toEdge

        NSLayoutConstraint.activate([
            alternativeScroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.sideInset),
            alternativeScroll.topAnchor.constraint(equalTo: topAnchor, constant: Metrics.sideInset),
            alternativeScroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Metrics.sideInset),
            alternativeScroll.widthAnchor.constraint(equalToConstant: Metrics.leftColumnWidth),
            alternativeStack.leadingAnchor.constraint(equalTo: alternativeScroll.contentLayoutGuide.leadingAnchor),
            alternativeStack.trailingAnchor.constraint(equalTo: alternativeScroll.contentLayoutGuide.trailingAnchor),
            alternativeStack.topAnchor.constraint(equalTo: alternativeScroll.contentLayoutGuide.topAnchor),
            alternativeStack.bottomAnchor.constraint(equalTo: alternativeScroll.contentLayoutGuide.bottomAnchor),
            alternativeStack.widthAnchor.constraint(equalTo: alternativeScroll.frameLayoutGuide.widthAnchor),

            toAlternatives,
            gridContainer.topAnchor.constraint(equalTo: topAnchor),
            gridContainer.bottomAnchor.constraint(equalTo: bottomAnchor),
            gridContainer.trailingAnchor.constraint(equalTo: sideStack.leadingAnchor, constant: -Metrics.sideInset),

            sideStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.sideInset),
            sideStack.topAnchor.constraint(equalTo: topAnchor, constant: Metrics.sideInset),
            sideStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Metrics.sideInset),
            // 右欄按鈕為正方形：高度由面板高度均分，寬度跟著高度
            upButton.widthAnchor.constraint(equalTo: upButton.heightAnchor)
        ])

        applyTheme()
    }

    private func applyTheme() {
        backgroundColor = theme.keyboardBackground
        for button in [upButton, downButton, backspaceButton, dismissButton] {
            button.backgroundColor = theme.popupFill
            button.tintColor = theme.popupText
        }
        updatePagingButtons()
    }

    /// 更新面板內容（只在面板顯示時呼叫）；內容不變時不重建
    public func update(alternatives newAlternatives: [AlternativeItem], candidates newCandidates: [String]) {
        if newAlternatives != alternatives {
            // 只是切換採用的讀音（清單相同）時保留捲動位置
            let sameList = newAlternatives.map(\.title) == alternatives.map(\.title)
            alternatives = newAlternatives
            rebuildAlternatives(keepingOffset: sameList)
        }
        let trimmed = Array(newCandidates.prefix(Metrics.maxCandidates))
        if trimmed != candidates {
            candidates = trimmed
            rows = Self.makeRows(for: trimmed, cellWidth: cellWidth)
            resetGrid()
            gridContainer.setContentOffset(.zero, animated: false)
            setNeedsLayout()
        }
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let width = gridContainer.bounds.width
        if width != builtWidth {
            resetGrid()
            builtWidth = width
            // 格寬改變：英文候選的格數依字寬，要重新分列
            rows = Self.makeRows(for: candidates, cellWidth: cellWidth)
        }
        gridContainer.contentSize = CGSize(width: width, height: CGFloat(rows.count) * Metrics.rowHeight)
        buildVisibleRows()
    }

    public func scrollViewDidScroll(_ scrollView: UIScrollView) {
        buildVisibleRows()
    }

    /// 目前每格寬度；面板尚未排版時以 375pt 寬螢幕估計
    private var cellWidth: CGFloat {
        let width = gridContainer.bounds.width
        return (width > 0 ? width : 375) / CGFloat(Metrics.columns)
    }

    /// 候選占幾格：中文每 `charsPerSpan` 字一格；含英文字母時依實際字寬（英文字母比中文窄，照字數算會一個字占一整列）
    private static func span(of text: String, cellWidth: CGFloat) -> Int {
        let byCount = (text.count + Metrics.charsPerSpan - 1) / Metrics.charsPerSpan
        guard text.contains(where: { $0.isASCII && $0.isLetter }), cellWidth > 0 else {
            return min(Metrics.columns, max(1, byCount))
        }
        let font = UIFont.systemFont(ofSize: Metrics.candidateFontSize)
        let width = (text as NSString).size(withAttributes: [.font: font]).width + Metrics.latinHorizontalPadding
        return min(Metrics.columns, max(1, Int((width / cellWidth).rounded(.up))))
    }

    private static func makeRows(for candidates: [String], cellWidth: CGFloat) -> [[(index: Int, span: Int)]] {
        var result: [[(index: Int, span: Int)]] = []
        var current: [(index: Int, span: Int)] = []
        var used = 0
        for (index, text) in candidates.enumerated() {
            let span = span(of: text, cellWidth: cellWidth)
            if used + span > Metrics.columns {
                result.append(current)
                current = []
                used = 0
            }
            current.append((index, span))
            used += span
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// 一頁可完整顯示的列數
    private var rowsPerPage: Int {
        max(1, Int(gridContainer.bounds.height / Metrics.rowHeight))
    }

    private var maxOffsetY: CGFloat {
        max(0, gridContainer.contentSize.height - gridContainer.bounds.height)
    }

    /// ▲／▼ 以整頁跳動，落點對齊列邊界
    private func turnPage(by delta: Int) {
        let firstRow = Int((gridContainer.contentOffset.y / Metrics.rowHeight).rounded())
        let targetRow = max(0, firstRow + delta * rowsPerPage)
        let y = min(maxOffsetY, CGFloat(targetRow) * Metrics.rowHeight)
        gridContainer.setContentOffset(CGPoint(x: 0, y: y), animated: true)
    }

    private func updatePagingButtons() {
        let y = gridContainer.contentOffset.y
        upButton.isEnabled = y > 1
        downButton.isEnabled = y < maxOffsetY - 1
        upButton.alpha = upButton.isEnabled ? 1.0 : 0.4
        downButton.alpha = downButton.isEnabled ? 1.0 : 0.4
    }

    private func rebuildAlternatives(keepingOffset: Bool = false) {
        alternativeStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let hasAlternatives = !alternatives.isEmpty
        alternativeScroll.isHidden = !hasAlternatives
        gridLeadingToAlternatives?.isActive = hasAlternatives
        gridLeadingToEdge?.isActive = !hasAlternatives
        for (index, item) in alternatives.enumerated() {
            let button = UIButton(type: .custom)
            button.setTitle(item.title, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: Metrics.alternativeFontSize, weight: item.isCurrent ? .semibold : .regular)
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.6
            button.layer.cornerRadius = Metrics.cornerRadius
            button.backgroundColor = item.isCurrent ? theme.selectionFill : .clear
            button.setTitleColor(item.isCurrent ? theme.selectionText : theme.secondaryText, for: .normal)
            button.accessibilityLabel = "改用讀音 \(item.title)"
            if item.isCurrent { button.accessibilityTraits = [.button, .selected] }
            button.addAction(UIAction { [weak self] _ in self?.onSelectAlternative?(index) }, for: .touchUpInside)
            alternativeStack.addArrangedSubview(button)
        }
        // 不足 5 筆時以空白補齊，讓每格高度固定；超過 5 筆時欄位加高、可捲動
        let slots = max(alternatives.count, Metrics.visibleAlternativeSlots)
        if hasAlternatives {
            for _ in alternatives.count..<slots {
                alternativeStack.addArrangedSubview(UIView())
            }
        }
        alternativeStackHeight?.isActive = false
        alternativeStackHeight = alternativeStack.heightAnchor.constraint(
            equalTo: alternativeScroll.frameLayoutGuide.heightAnchor,
            multiplier: CGFloat(slots) / CGFloat(Metrics.visibleAlternativeSlots)
        )
        alternativeStackHeight?.isActive = true
        alternativeScroll.alwaysBounceVertical = slots > Metrics.visibleAlternativeSlots
        if !keepingOffset {
            alternativeScroll.setContentOffset(.zero, animated: false)
        }
    }

    private func resetGrid() {
        builtRows.values.forEach { $0.removeFromSuperview() }
        builtRows.removeAll()
    }

    private func rebuildPage() {
        resetGrid()
        buildVisibleRows()
    }

    /// 建立可視範圍（含上下緩衝）內的列，並移除離開範圍的列
    private func buildVisibleRows() {
        updatePagingButtons()
        let width = gridContainer.bounds.width
        guard width > 0, !rows.isEmpty else { return }
        let top = Int(gridContainer.contentOffset.y / Metrics.rowHeight) - Metrics.rowBuffer
        let bottom = Int((gridContainer.contentOffset.y + gridContainer.bounds.height) / Metrics.rowHeight) + Metrics.rowBuffer
        let visible = max(0, top)...max(0, min(rows.count - 1, bottom))
        for (rowIndex, view) in builtRows where !visible.contains(rowIndex) {
            view.removeFromSuperview()
            builtRows[rowIndex] = nil
        }
        for rowIndex in visible where builtRows[rowIndex] == nil {
            let rowView = makeRowView(rows[rowIndex], width: width)
            rowView.frame.origin.y = CGFloat(rowIndex) * Metrics.rowHeight
            gridContainer.addSubview(rowView)
            builtRows[rowIndex] = rowView
        }
    }

    @objc private func handleCandidateLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard let button = gesture.view else { return }
        onLongPressCandidate?(button.tag, button, button.bounds, gesture)
    }

    private func makeRowView(_ row: [(index: Int, span: Int)], width: CGFloat) -> UIView {
        let rowView = UIView(frame: CGRect(x: 0, y: 0, width: width, height: Metrics.rowHeight))
        let cellWidth = width / CGFloat(Metrics.columns)
        var x: CGFloat = 0
        for (position, item) in row.enumerated() {
            let cellFrame = CGRect(x: x, y: 0, width: cellWidth * CGFloat(item.span), height: Metrics.rowHeight)
            if position > 0 {
                let divider = UIView(frame: CGRect(
                    x: x,
                    y: Metrics.rowHeight * (1 - Metrics.dividerHeightRatio) / 2,
                    width: KeyboardMetrics.hairline,
                    height: Metrics.rowHeight * Metrics.dividerHeightRatio
                ))
                divider.backgroundColor = theme.separator
                rowView.addSubview(divider)
            }
            let button = UIButton(type: .custom)
            button.frame = cellFrame
            button.setTitle(candidates[item.index], for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: Metrics.candidateFontSize, weight: item.index == 0 ? .medium : .regular)
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.6
            button.setTitleColor(item.index == 0 ? theme.primaryText : theme.candidateText, for: .normal)
            button.setTitleColor(theme.selectionText, for: .highlighted)
            let index = item.index
            button.addAction(UIAction { [weak self] _ in self?.onSelectCandidateIndex?(index) }, for: .touchUpInside)
            let press = UILongPressGestureRecognizer(target: self, action: #selector(handleCandidateLongPress(_:)))
            press.minimumPressDuration = Metrics.candidateLongPressDelay
            button.addGestureRecognizer(press)
            button.tag = index
            rowView.addSubview(button)
            x += cellFrame.width
        }
        return rowView
    }
}
#endif
