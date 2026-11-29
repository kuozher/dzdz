#if canImport(UIKit)
import UIKit
import SmoothInputCore

/// 符號面板（仿 `docs/images/symble_layout.png`），覆蓋整個鍵盤：
/// 第一列為目前主分類的子分類與 ⌫，中間為內容格，最下列為 `返回 | 123 | 🕘 | @?# | 😊 | ↵`。
public final class SymbolPanelView: UIView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    public enum Tab: Equatable {
        case numeric
        case history
        case symbols
        case emoji
    }

    private enum Metrics {
        /// 初始值；實際高度依鍵盤高度換算，與注音鍵盤最下排相同
        static let bottomRowHeight: CGFloat = 50.0
        static let backspaceWidth: CGFloat = 56.0
        static let categoryMinWidth: CGFloat = 52.0
        static let categoryInset: CGFloat = 12.0
        static let categoryFontSize: CGFloat = 17.0
        static let tabFontSize: CGFloat = 16.0
        static let tabIconPointSize: CGFloat = 20.0
        static let symbolFontSize: CGFloat = 22.0
        static let longSymbolFontSize: CGFloat = 15.0
        static let emojiFontSize: CGFloat = 28.0
        /// iOS 風格 Emoji 頁：比照系統 Emoji 鍵盤不畫鍵帽、字放大（暫定值，待原生截圖校正）
        static let iosEmojiFontSize: CGFloat = 32.0
        static let emojiColumns = 8
        static let historyColumns = 8
        static let symbolRowHeight: CGFloat = 46.0
        static let emojiRowHeight: CGFloat = 44.0
        static let contentInset: CGFloat = 4.0
        static let enterDiameter: CGFloat = 40.0
        static let numericFontSize: CGFloat = 24.0
        static let numericGap: CGFloat = 5.0
        static let cornerRadius: CGFloat = 6.0
        static let indicatorHeight: CGFloat = 2.0
        static let variantCellSize = CGSize(width: 44.0, height: 48.0)
        static let variantColumnsMax = 6
        /// 多人組合（最多 26 種膚色組合）時縮小格子，確保整個選單放得進鍵盤高度
        static let compactVariantCellSize = CGSize(width: 44.0, height: 40.0)
        static let variantLongPressDuration: TimeInterval = 0.35
        /// ⌫ 按住連續刪除：延遲與間隔同主鍵盤
        static let backspaceRepeatDelay: TimeInterval = 0.42
        static let backspaceRepeatInterval: TimeInterval = 0.08
        /// 清除最近使用的確認時限（同設定面板）
        static let clearConfirmDuration: TimeInterval = 3.0
    }

    public var onInsert: ((String) -> Void)?
    /// 按下數字鍵、符號或 Emoji 格子時（依「按鍵震動」設定播放觸覺回饋）
    public var onKeyHaptic: (() -> Void)?
    public var onBackspace: (() -> Void)?
    public var onEnter: (() -> Void)?
    /// 返回上一個注音／英文頁
    public var onReturn: (() -> Void)?

    public var theme: KeyboardTheme = .light {
        didSet {
            guard theme != oldValue else { return }
            applyTheme()
        }
    }

    /// 送出鍵的無障礙名稱（畫面上一律顯示換行圖示）
    public var returnKeyAccessibilityLabel: String = "換行" {
        didSet { enterButton.accessibilityLabel = returnKeyAccessibilityLabel }
    }

    /// iOS 風格：一般欄位送出鍵用鍵帽色，明確動作欄位用藍底（同原生）
    public var isReturnKeyProminent = false {
        didSet {
            guard isReturnKeyProminent != oldValue else { return }
            applyTheme()
        }
    }

    public private(set) var activeTab: Tab = .symbols
    private var symbolCategoryIndex = 0
    private var emojiGroupIndex = 0

    private let history: SymbolHistoryStore
    private let resourceBundle: Bundle
    private var emojiCatalog: EmojiCatalog?

    /// 目前內容格顯示的項目與欄數
    private var gridItems: [String] = []
    private var gridColumns = 8
    private var gridRowHeight = Metrics.symbolRowHeight
    private var gridIsEmoji = false

    private let categoryScroll = UIScrollView()
    private let categoryStack = UIStackView()
    private let categoryDivider = UIView()
    private let topBackspaceButton = TimestampedButton(type: .custom)
    /// 「最近使用」頁的清除鈕（按兩次才清除，同設定面板）
    private let clearHistoryButton = SettingsActionButton(titles: ["清除", "確認清除"], isDestructive: true, isCompact: true)
    private var clearHistoryConfirmation = TwoStepConfirmation(duration: Metrics.clearConfirmDuration)
    private var backspaceRepeatTimer: Timer?
    private var didStartBackspaceRepeat = false
    private let topRow = UIView()
    private let collectionView: UICollectionView
    private let emptyLabel = UILabel()
    private let numericView = UIView()
    private let bottomRow = UIStackView()
    /// 最下排高度與送出鍵直徑隨鍵盤高度調整（與注音鍵盤最下排同高同位置）
    private var bottomRowHeightConstraint: NSLayoutConstraint?
    private var enterSizeConstraints: [NSLayoutConstraint] = []
    private let returnButton = TopBarTabButton(type: .custom)
    private let numericTabButton = TopBarTabButton(type: .custom)
    private let historyTabButton = TopBarTabButton(type: .custom)
    private let symbolsTabButton = TopBarTabButton(type: .custom)
    private let emojiTabButton = TopBarTabButton(type: .custom)
    private let enterButton = UIButton(type: .custom)
    private let bottomDivider = UIView()
    private let variantPopup = EmojiVariantPopupView()

    public init(history: SymbolHistoryStore, resourceBundle: Bundle) {
        self.history = history
        self.resourceBundle = resourceBundle
        let flow = UICollectionViewFlowLayout()
        flow.minimumLineSpacing = 0
        flow.minimumInteritemSpacing = 0
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: flow)
        super.init(frame: .zero)
        setupViews()
    }

    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - 版面

    private func setupViews() {
        topRow.translatesAutoresizingMaskIntoConstraints = false
        categoryScroll.translatesAutoresizingMaskIntoConstraints = false
        categoryScroll.showsHorizontalScrollIndicator = false
        if #available(iOS 26.0, *) {
            // 關閉 iOS 26 起的捲動邊緣模糊，避免分類列被糊掉
            categoryScroll.leftEdgeEffect.isHidden = true
            categoryScroll.rightEdgeEffect.isHidden = true
            categoryScroll.topEdgeEffect.isHidden = true
            categoryScroll.bottomEdgeEffect.isHidden = true
        }
        categoryStack.translatesAutoresizingMaskIntoConstraints = false
        categoryStack.axis = .horizontal
        categoryStack.alignment = .fill
        categoryDivider.translatesAutoresizingMaskIntoConstraints = false

        let iconConfig = UIImage.SymbolConfiguration(pointSize: Metrics.tabIconPointSize, weight: .regular)
        topBackspaceButton.translatesAutoresizingMaskIntoConstraints = false
        topBackspaceButton.setImage(UIImage(systemName: "delete.left.fill", withConfiguration: iconConfig), for: .normal)
        topBackspaceButton.accessibilityLabel = "刪除"
        // 同主鍵盤：輕點放開時刪一次；按住 0.42 秒後連續刪除，放開或手指移開即停止
        topBackspaceButton.addAction(UIAction { [weak self] _ in self?.beginBackspace() }, for: .touchDown)
        topBackspaceButton.addAction(UIAction { [weak self] _ in self?.endBackspace(deletesIfTapped: true) }, for: .touchUpInside)
        topBackspaceButton.addAction(UIAction { [weak self] _ in self?.endBackspace(deletesIfTapped: false) },
                                     for: [.touchUpOutside, .touchCancel, .touchDragExit])

        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.register(SymbolGridCell.self, forCellWithReuseIdentifier: SymbolGridCell.reuseID)
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.alwaysBounceVertical = true
        // 預設會先等約 0.15 秒判斷是否捲動才把按下傳給格子，輕點時按下樣式來不及出現；
        // 改為立即傳遞，開始捲動時系統仍會取消該格的按下狀態
        collectionView.delaysContentTouches = false
        collectionView.showsVerticalScrollIndicator = false
        if #available(iOS 26.0, *) {
            // 同上，避免最上下兩列符號被糊掉
            collectionView.topEdgeEffect.isHidden = true
            collectionView.bottomEdgeEffect.isHidden = true
        }
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleVariantLongPress(_:)))
        longPress.minimumPressDuration = Metrics.variantLongPressDuration
        collectionView.addGestureRecognizer(longPress)

        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.text = "尚無最近使用的符號"
        emptyLabel.font = .systemFont(ofSize: 15.0)
        emptyLabel.textAlignment = .center
        emptyLabel.isHidden = true

        numericView.translatesAutoresizingMaskIntoConstraints = false
        numericView.isHidden = true
        buildNumericKeypad()

        bottomRow.translatesAutoresizingMaskIntoConstraints = false
        bottomRow.axis = .horizontal
        bottomRow.distribution = .fillEqually
        bottomRow.alignment = .fill
        bottomDivider.translatesAutoresizingMaskIntoConstraints = false

        returnButton.setTitle("返回", for: .normal)
        returnButton.titleLabel?.font = .systemFont(ofSize: Metrics.tabFontSize)
        returnButton.accessibilityLabel = "返回鍵盤"
        returnButton.addAction(UIAction { [weak self] _ in self?.onReturn?() }, for: .touchUpInside)

        numericTabButton.setTitle("123", for: .normal)
        numericTabButton.titleLabel?.font = .systemFont(ofSize: Metrics.tabFontSize)
        numericTabButton.accessibilityLabel = "數字"
        historyTabButton.setImage(UIImage(systemName: "clock", withConfiguration: iconConfig), for: .normal)
        historyTabButton.accessibilityLabel = "最近使用"
        symbolsTabButton.setTitle("@?#", for: .normal)
        symbolsTabButton.titleLabel?.font = .systemFont(ofSize: Metrics.tabFontSize)
        symbolsTabButton.accessibilityLabel = "符號"
        emojiTabButton.setImage(UIImage(systemName: "face.smiling", withConfiguration: iconConfig), for: .normal)
        emojiTabButton.accessibilityLabel = "Emoji"
        for (button, tab) in [(numericTabButton, Tab.numeric), (historyTabButton, .history), (symbolsTabButton, .symbols), (emojiTabButton, .emoji)] {
            button.addAction(UIAction { [weak self] _ in self?.select(tab: tab) }, for: .touchUpInside)
        }

        enterButton.setImage(
            UIImage(systemName: "return", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17.0, weight: .semibold)),
            for: .normal
        )
        enterButton.accessibilityLabel = returnKeyAccessibilityLabel
        enterButton.layer.cornerRadius = Metrics.enterDiameter / 2.0
        enterButton.translatesAutoresizingMaskIntoConstraints = false
        enterButton.addAction(UIAction { [weak self] _ in self?.onEnter?() }, for: .touchUpInside)
        let enterHolder = UIView()
        enterHolder.addSubview(enterButton)
        enterSizeConstraints = [
            enterButton.widthAnchor.constraint(equalToConstant: Metrics.enterDiameter),
            enterButton.heightAnchor.constraint(equalToConstant: Metrics.enterDiameter)
        ]
        NSLayoutConstraint.activate([
            enterButton.centerXAnchor.constraint(equalTo: enterHolder.centerXAnchor),
            enterButton.centerYAnchor.constraint(equalTo: enterHolder.centerYAnchor)
        ] + enterSizeConstraints)

        for view in [returnButton, numericTabButton, historyTabButton, symbolsTabButton, emojiTabButton, enterHolder] {
            bottomRow.addArrangedSubview(view)
        }

        addSubview(topRow)
        topRow.addSubview(categoryScroll)
        categoryScroll.addSubview(categoryStack)
        topRow.addSubview(categoryDivider)
        topRow.addSubview(topBackspaceButton)
        clearHistoryButton.translatesAutoresizingMaskIntoConstraints = false
        clearHistoryButton.isHidden = true
        clearHistoryButton.addAction(UIAction { [weak self] _ in self?.handleClearHistoryTap() }, for: .touchUpInside)
        topRow.addSubview(clearHistoryButton)
        addSubview(collectionView)
        addSubview(emptyLabel)
        addSubview(numericView)
        addSubview(bottomDivider)
        addSubview(bottomRow)
        addSubview(variantPopup)
        variantPopup.isHidden = true

        NSLayoutConstraint.activate([
            topRow.topAnchor.constraint(equalTo: topAnchor),
            topRow.leadingAnchor.constraint(equalTo: leadingAnchor),
            topRow.trailingAnchor.constraint(equalTo: trailingAnchor),
            topRow.heightAnchor.constraint(equalToConstant: KeyboardMetrics.topBarHeight),

            categoryScroll.leadingAnchor.constraint(equalTo: topRow.leadingAnchor),
            categoryScroll.topAnchor.constraint(equalTo: topRow.topAnchor),
            categoryScroll.bottomAnchor.constraint(equalTo: topRow.bottomAnchor),
            categoryScroll.trailingAnchor.constraint(equalTo: categoryDivider.leadingAnchor),

            categoryStack.leadingAnchor.constraint(equalTo: categoryScroll.contentLayoutGuide.leadingAnchor),
            categoryStack.trailingAnchor.constraint(equalTo: categoryScroll.contentLayoutGuide.trailingAnchor),
            categoryStack.topAnchor.constraint(equalTo: categoryScroll.contentLayoutGuide.topAnchor),
            categoryStack.bottomAnchor.constraint(equalTo: categoryScroll.contentLayoutGuide.bottomAnchor),
            categoryStack.heightAnchor.constraint(equalTo: categoryScroll.frameLayoutGuide.heightAnchor),
            categoryStack.widthAnchor.constraint(greaterThanOrEqualTo: categoryScroll.frameLayoutGuide.widthAnchor),

            categoryDivider.trailingAnchor.constraint(equalTo: topBackspaceButton.leadingAnchor),
            categoryDivider.centerYAnchor.constraint(equalTo: topRow.centerYAnchor),
            categoryDivider.widthAnchor.constraint(equalToConstant: KeyboardMetrics.hairline),
            categoryDivider.heightAnchor.constraint(equalToConstant: KeyboardMetrics.candidateDividerHeight * 1.4),

            clearHistoryButton.leadingAnchor.constraint(equalTo: topRow.leadingAnchor, constant: Metrics.categoryInset),
            clearHistoryButton.centerYAnchor.constraint(equalTo: topRow.centerYAnchor),

            topBackspaceButton.trailingAnchor.constraint(equalTo: topRow.trailingAnchor),
            topBackspaceButton.topAnchor.constraint(equalTo: topRow.topAnchor),
            topBackspaceButton.bottomAnchor.constraint(equalTo: topRow.bottomAnchor),
            topBackspaceButton.widthAnchor.constraint(equalToConstant: Metrics.backspaceWidth),

            collectionView.topAnchor.constraint(equalTo: topRow.bottomAnchor, constant: Metrics.contentInset),
            collectionView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.contentInset),
            collectionView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.contentInset),
            collectionView.bottomAnchor.constraint(equalTo: bottomDivider.topAnchor),

            emptyLabel.centerXAnchor.constraint(equalTo: collectionView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: collectionView.centerYAnchor),

            numericView.topAnchor.constraint(equalTo: topRow.bottomAnchor, constant: Metrics.contentInset),
            numericView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.contentInset),
            numericView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.contentInset),
            numericView.bottomAnchor.constraint(equalTo: bottomDivider.topAnchor, constant: -Metrics.contentInset),

            bottomDivider.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottomDivider.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomDivider.bottomAnchor.constraint(equalTo: bottomRow.topAnchor),
            bottomDivider.heightAnchor.constraint(equalToConstant: Metrics.indicatorHeight),

            bottomRow.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottomRow.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomRow.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -KeyboardMetrics.keyAreaBottomPadding)
        ])
        let heightConstraint = bottomRow.heightAnchor.constraint(equalToConstant: Metrics.bottomRowHeight)
        heightConstraint.isActive = true
        bottomRowHeightConstraint = heightConstraint

        applyTheme()
        reloadContent()
    }

    public override func layoutSubviews() {
        updateBottomRowMetrics()
        super.layoutSubviews()
    }

    /// 最下排與注音鍵盤最下排同高；送出鍵直徑同注音（排高減 2pt，最大 40pt）
    private func updateBottomRowMetrics() {
        guard bounds.height > KeyboardMetrics.topBarHeight else { return }
        let height = KeyboardMetrics.bottomRowHeight(keyAreaHeight: bounds.height - KeyboardMetrics.topBarHeight)
        guard let constraint = bottomRowHeightConstraint, abs(constraint.constant - height) > 0.01 else { return }
        constraint.constant = height
        let diameter = min(Metrics.enterDiameter, height - 2.0)
        enterSizeConstraints.forEach { $0.constant = diameter }
        enterButton.layer.cornerRadius = diameter / 2.0
    }

    private func buildNumericKeypad() {
        let leading = SymbolCatalog.numericOperatorsLeading
        let trailing = SymbolCatalog.numericOperatorsTrailing
        let rows = SymbolCatalog.numericKeypad
        let grid = UIStackView()
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.axis = .vertical
        grid.distribution = .fillEqually
        grid.spacing = Metrics.numericGap
        for (rowIndex, row) in rows.enumerated() {
            let line = UIStackView()
            line.axis = .horizontal
            line.spacing = Metrics.numericGap
            line.distribution = .fill
            let leadingKey = makeNumericKey(leading[rowIndex], isOperator: true)
            let trailingKey = makeNumericKey(trailing[rowIndex], isOperator: true)
            line.addArrangedSubview(leadingKey)
            var digitKeys: [UIButton] = []
            for item in row {
                let key = makeNumericKey(item, isOperator: false)
                digitKeys.append(key)
                line.addArrangedSubview(key)
            }
            line.addArrangedSubview(trailingKey)
            // 數字鍵寬度為運算符號鍵的 1.6 倍
            for key in digitKeys {
                key.widthAnchor.constraint(equalTo: leadingKey.widthAnchor, multiplier: 1.6).isActive = true
            }
            trailingKey.widthAnchor.constraint(equalTo: leadingKey.widthAnchor).isActive = true
            grid.addArrangedSubview(line)
        }
        numericView.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: numericView.topAnchor),
            grid.bottomAnchor.constraint(equalTo: numericView.bottomAnchor),
            grid.leadingAnchor.constraint(equalTo: numericView.leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: numericView.trailingAnchor)
        ])
    }

    private func makeNumericKey(_ text: String, isOperator: Bool) -> UIButton {
        let button = NumericKeyButton(type: .custom)
        let isSpace = text == " "
        button.setTitle(isSpace ? "空白" : text, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: isSpace ? Metrics.tabFontSize : Metrics.numericFontSize, weight: .regular)
        button.layer.cornerRadius = Metrics.cornerRadius
        button.tag = isOperator ? 1 : 0
        button.accessibilityLabel = isSpace ? "空白" : text
        button.addAction(UIAction { [weak self] _ in self?.onKeyHaptic?() }, for: .touchDown)
        button.addAction(UIAction { [weak self] _ in self?.insert(text, recordsHistory: !isSpace) }, for: .touchUpInside)
        return button
    }

    private func applyTheme() {
        backgroundColor = theme.keyboardBackground
        topRow.backgroundColor = theme.barBackground
        categoryDivider.backgroundColor = theme.separator
        bottomDivider.backgroundColor = theme.separator
        topBackspaceButton.tintColor = theme.secondaryText
        collectionView.backgroundColor = theme.keyboardBackground
        emptyLabel.textColor = theme.secondaryText
        returnButton.setTitleColor(theme.secondaryText, for: .normal)
        // 返回與 ⌫ 按住時顯示按壓底色（平面為圓角指示塊，iOS 風格填滿整格）
        for button in [returnButton, topBackspaceButton] {
            button.indicatorStyle = theme.style == .flat ? .rounded : .fill
            button.pressedIndicatorColor = theme.pressedFill
        }
        if let keyFill = theme.keyFill, !isReturnKeyProminent {
            enterButton.backgroundColor = keyFill
            enterButton.tintColor = theme.functionalKeyText
        } else {
            enterButton.backgroundColor = theme.drawsKeycaps ? theme.prominentReturnFill : theme.accentFill
            enterButton.tintColor = theme.drawsKeycaps ? theme.onProminentReturnText : theme.onAccentText
        }
        variantPopup.theme = theme
        clearHistoryButton.apply(theme)
        for case let line as UIStackView in (numericView.subviews.first as? UIStackView)?.arrangedSubviews ?? [] {
            for case let key as NumericKeyButton in line.arrangedSubviews {
                key.normalFill = key.tag == 1 ? theme.popupFill : theme.spaceKeyFill
                key.pressedFill = theme.pressedFill
                key.setTitleColor(theme.primaryText, for: .normal)
                key.setTitleColor(theme.pressedText, for: .highlighted)
            }
        }
        updateTabAppearance()
        rebuildCategoryRow()
        collectionView.reloadData()
    }

    // MARK: - 分頁切換

    /// 開啟面板時指定分頁（數字輸入欄位預設 123）
    public func open(tab: Tab) {
        select(tab: tab)
    }

    public func select(tab: Tab) {
        activeTab = tab
        if tab == .emoji && emojiCatalog == nil {
            emojiCatalog = EmojiCatalog.load(from: resourceBundle)
            logMemoryFootprint("載入 Emoji 資料後")
        }
        if tab == .history {
            history.loadIfNeeded()
        }
        updateTabAppearance()
        rebuildCategoryRow()
        reloadContent()
    }

    /// 面板關閉時釋放 Emoji 資料以節省記憶體
    public func releaseHeavyData() {
        emojiCatalog = nil
        if activeTab == .emoji {
            gridItems = []
            collectionView.reloadData()
        }
    }

    private func updateTabAppearance() {
        let pairs: [(TopBarTabButton, Tab)] = [(numericTabButton, .numeric), (historyTabButton, .history), (symbolsTabButton, .symbols), (emojiTabButton, .emoji)]
        for (button, tab) in pairs {
            let isActive = tab == activeTab
            // 平面：圓角指示塊（同頂部列）；iOS 風格：維持填滿整格
            button.indicatorStyle = theme.style == .flat ? .rounded : .fill
            button.indicatorColor = isActive ? theme.activeTabFill : nil
            button.setTitleColor(isActive ? theme.activeTabText : theme.secondaryText, for: .normal)
            button.tintColor = isActive ? theme.activeTabText : theme.secondaryText
            button.accessibilityTraits = isActive ? [.button, .selected] : .button
        }
    }

    private func rebuildCategoryRow() {
        categoryStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let labels: [(label: String, title: String)]
        let selected: Int
        switch activeTab {
        case .symbols:
            labels = SymbolCatalog.symbolCategories.map { ($0.label, $0.title) }
            selected = symbolCategoryIndex
        case .emoji:
            labels = (emojiCatalog?.groups ?? []).map { ($0.icon, $0.title) }
            selected = emojiGroupIndex
        case .numeric, .history:
            // 單一分類不顯示標題（底部頁籤已標出目前頁面）；最近使用頁改放清除鈕
            labels = []
            selected = 0
        }
        updateClearHistoryButton()
        for (index, item) in labels.enumerated() {
            let isActive = index == selected
            var config = UIButton.Configuration.plain()
            var title = AttributedString(item.label)
            title.font = .systemFont(ofSize: Metrics.categoryFontSize)
            config.attributedTitle = title
            config.baseForegroundColor = isActive ? theme.primaryText : theme.secondaryText
            config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: Metrics.categoryInset, bottom: 0, trailing: Metrics.categoryInset)
            config.background.backgroundColor = isActive && labels.count > 1 ? theme.activeTabFill : .clear
            if theme.style == .flat {
                // 平面：圓角指示塊，內縮 2pt（同頂部列）
                let inset = TopBarTabButton.Metrics.roundedInset
                config.background.backgroundInsets = NSDirectionalEdgeInsets(top: inset, leading: inset, bottom: inset, trailing: inset)
                config.background.cornerRadius = TopBarTabButton.Metrics.roundedCornerRadius
            } else {
                config.background.cornerRadius = 0
            }
            let button = UIButton(configuration: config)
            button.accessibilityLabel = item.title
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: Metrics.categoryMinWidth).isActive = true
            if isActive { button.accessibilityTraits = [.button, .selected] }
            button.addAction(UIAction { [weak self] _ in self?.selectCategory(index) }, for: .touchUpInside)
            categoryStack.addArrangedSubview(button)
        }
        // 只有一個標籤時靠左，其餘空間留白
        categoryStack.distribution = labels.count > 1 ? .fillEqually : .fill
        if labels.count <= 1 { categoryStack.addArrangedSubview(UIView()) }
    }

    private func selectCategory(_ index: Int) {
        switch activeTab {
        case .symbols: symbolCategoryIndex = index
        case .emoji: emojiGroupIndex = index
        case .numeric, .history: return
        }
        rebuildCategoryRow()
        reloadContent()
    }

    private func reloadContent() {
        numericView.isHidden = activeTab != .numeric
        collectionView.isHidden = activeTab == .numeric
        emptyLabel.isHidden = true
        switch activeTab {
        case .numeric:
            gridItems = []
        case .history:
            gridItems = history.items
            gridColumns = Metrics.historyColumns
            gridRowHeight = Metrics.symbolRowHeight
            gridIsEmoji = false
            emptyLabel.isHidden = !gridItems.isEmpty
        case .symbols:
            let category = SymbolCatalog.symbolCategories[min(symbolCategoryIndex, SymbolCatalog.symbolCategories.count - 1)]
            gridItems = category.items
            gridColumns = category.columns
            gridRowHeight = Metrics.symbolRowHeight
            gridIsEmoji = false
        case .emoji:
            let groups = emojiCatalog?.groups ?? []
            gridItems = groups.isEmpty ? [] : groups[min(emojiGroupIndex, groups.count - 1)].items
            gridColumns = Metrics.emojiColumns
            gridRowHeight = Metrics.emojiRowHeight
            gridIsEmoji = true
        }
        collectionView.reloadData()
        collectionView.setContentOffset(.zero, animated: false)
    }

    private func updateClearHistoryButton() {
        clearHistoryButton.isHidden = activeTab != .history || history.items.isEmpty
        if clearHistoryButton.isHidden { resetClearHistoryConfirm() }
    }

    /// 清除需按兩次：第一次改為紅底「確認清除」，3 秒內再按才清除
    private func handleClearHistoryTap() {
        if clearHistoryConfirmation.tap() {
            resetClearHistoryConfirm()
            history.clear()
            reloadContent()
            updateClearHistoryButton()
            return
        }
        clearHistoryButton.isConfirming = true
        clearHistoryButton.title = "確認清除"
        DispatchQueue.main.asyncAfter(deadline: .now() + Metrics.clearConfirmDuration) { [weak self] in
            guard let self, self.clearHistoryConfirmation.expire() else { return }
            self.resetClearHistoryConfirm()
        }
    }

    private func resetClearHistoryConfirm() {
        clearHistoryConfirmation.cancel()
        clearHistoryButton.isConfirming = false
        clearHistoryButton.title = "清除"
    }

    /// 長按退格連刪中離開畫面（鍵盤收起）或面板被隱藏（切回鍵盤頁）時停止連刪：
    /// 否則按鈕收不到放開事件，計時器會一直刪下去
    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { endBackspace(deletesIfTapped: false) }
    }

    public override var isHidden: Bool {
        didSet { if isHidden && !oldValue { endBackspace(deletesIfTapped: false) } }
    }

    private func beginBackspace() {
        backspaceRepeatTimer?.invalidate()
        didStartBackspaceRepeat = false
        onKeyHaptic?()
        // 從手指實際按下的時刻起算：螢幕邊緣的觸控常被系統延後送達，若從收到時才起算，連刪會比主鍵盤晚開始
        let deliveryLag = max(0, ProcessInfo.processInfo.systemUptime - topBackspaceButton.touchDownTimestamp)
        let delay = max(0, Metrics.backspaceRepeatDelay - min(deliveryLag, Metrics.backspaceRepeatDelay))
        backspaceRepeatTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.didStartBackspaceRepeat = true
                self.onBackspace?()
                self.backspaceRepeatTimer = Timer.scheduledTimer(withTimeInterval: Metrics.backspaceRepeatInterval, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.onBackspace?() }
                }
            }
        }
    }

    private func endBackspace(deletesIfTapped: Bool) {
        backspaceRepeatTimer?.invalidate()
        backspaceRepeatTimer = nil
        if deletesIfTapped && !didStartBackspaceRepeat {
            onBackspace?()
        }
        didStartBackspaceRepeat = false
    }

    private func insert(_ text: String, recordsHistory: Bool = true) {
        if recordsHistory {
            history.record(text)
        }
        onInsert?(text)
    }

    // MARK: - UICollectionView

    public func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        gridItems.count
    }

    public func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: SymbolGridCell.reuseID, for: indexPath) as! SymbolGridCell
        let item = gridItems[indexPath.item]
        let fontSize: CGFloat
        // iOS 風格只有 Emoji 頁比照系統拿掉鍵帽；最近使用與符號頁仍視為按鍵
        let isBareEmoji = gridIsEmoji && theme.drawsKeycaps
        if isBareEmoji {
            fontSize = Metrics.iosEmojiFontSize
        } else if gridIsEmoji || (activeTab == .history && item.unicodeScalars.first?.properties.isEmojiPresentation == true) {
            fontSize = Metrics.emojiFontSize
        } else {
            fontSize = item.count > 1 ? Metrics.longSymbolFontSize : Metrics.symbolFontSize
        }
        cell.configure(text: item, fontSize: fontSize, theme: theme, showsKeycap: theme.drawsKeycaps && !isBareEmoji)
        return cell
    }

    public func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let width = floor(collectionView.bounds.width / CGFloat(max(1, gridColumns)))
        // 列高平均分配，讓可見範圍剛好放滿整數列（不在底部切半列）
        let visibleRows = max(1, (collectionView.bounds.height / gridRowHeight).rounded())
        return CGSize(width: width, height: floor(collectionView.bounds.height / visibleRows))
    }

    public func collectionView(_ collectionView: UICollectionView, didHighlightItemAt indexPath: IndexPath) {
        onKeyHaptic?()
    }

    public func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        guard gridItems.indices.contains(indexPath.item) else { return }
        insert(gridItems[indexPath.item])
    }

    // MARK: - Emoji 膚色長按選單

    private func variants(for emoji: String) -> [String] {
        guard gridIsEmoji, let groups = emojiCatalog?.groups, !groups.isEmpty else { return [] }
        let group = groups[min(emojiGroupIndex, groups.count - 1)]
        return group.variants?[emoji] ?? []
    }

    @objc private func handleVariantLongPress(_ gesture: UILongPressGestureRecognizer) {
        let point = gesture.location(in: self)
        switch gesture.state {
        case .began:
            let pointInGrid = gesture.location(in: collectionView)
            guard let indexPath = collectionView.indexPathForItem(at: pointInGrid),
                  let cell = collectionView.cellForItem(at: indexPath),
                  gridItems.indices.contains(indexPath.item) else { return }
            let base = gridItems[indexPath.item]
            let options = [base] + variants(for: base)
            guard options.count > 1 else { return }
            let anchor = cell.convert(cell.bounds, to: self)
            variantPopup.present(options: options, anchor: anchor, in: bounds, cellSize: options.count > Metrics.variantColumnsMax ? Metrics.compactVariantCellSize : Metrics.variantCellSize, maxColumns: Metrics.variantColumnsMax)
            variantPopup.track(point: convert(point, to: variantPopup))
        case .changed:
            guard !variantPopup.isHidden else { return }
            variantPopup.track(point: convert(point, to: variantPopup))
        case .ended:
            guard !variantPopup.isHidden else { return }
            if let choice = variantPopup.selectedOption {
                insert(choice)
            }
            variantPopup.dismiss()
        default:
            variantPopup.dismiss()
        }
    }

    #if DEBUG
    /// 僅供宿主 App 工作台截圖：顯示第一個可選膚色的 Emoji 長按選單
    public func debugPresentFirstVariantPopup() {
        layoutIfNeeded()
        guard gridIsEmoji, let index = gridItems.firstIndex(where: { !variants(for: $0).isEmpty }) else { return }
        let indexPath = IndexPath(item: index, section: 0)
        collectionView.scrollToItem(at: indexPath, at: .centeredVertically, animated: false)
        collectionView.layoutIfNeeded()
        guard let cell = collectionView.cellForItem(at: indexPath) else { return }
        let options = [gridItems[index]] + variants(for: gridItems[index])
        let anchor = cell.convert(cell.bounds, to: self)
        variantPopup.present(options: options, anchor: anchor, in: bounds, cellSize: options.count > Metrics.variantColumnsMax ? Metrics.compactVariantCellSize : Metrics.variantCellSize, maxColumns: Metrics.variantColumnsMax)
    }

    /// 僅供截圖：選取 Emoji 分頁中的指定群組
    public func debugSelectCategory(_ index: Int) {
        selectCategory(index)
    }
    #endif
}

/// 記錄手指實際按下時刻（`UITouch.timestamp`，與 `systemUptime` 同一時鐘）的按鈕
final class TimestampedButton: TopBarTabButton {
    private(set) var touchDownTimestamp: TimeInterval = 0

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        touchDownTimestamp = touch.timestamp
        return super.beginTracking(touch, with: event)
    }
}

/// 數字九宮格按鍵：按下立即換成按壓底色（同主鍵盤），放開後淡出恢復。
/// 螢幕左右邊緣的按鍵，系統常把按下與放開延後到同一刻才送來，按壓樣式來不及畫出；
/// 因此按壓樣式至少維持一小段時間，連續快點時每一下都看得到
final class NumericKeyButton: UIButton {
    var normalFill: UIColor = .clear {
        didSet { if !press.isShown { backgroundColor = normalFill } }
    }
    var pressedFill: UIColor = .clear {
        didSet { if press.isShown { backgroundColor = pressedFill } }
    }

    private var press = PressFeedback()

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            if isHighlighted {
                showPressed()
            } else {
                scheduleRelease()
            }
        }
    }

    private func showPressed() {
        press.press()
        layer.removeAllAnimations()
        backgroundColor = pressedFill
        titleLabel?.alpha = 1.0
    }

    private func scheduleRelease() {
        let release = press.release()
        DispatchQueue.main.asyncAfter(deadline: .now() + release.delay) { [weak self] in
            guard let self, !self.isHighlighted, self.press.end(release.generation) else { return }
            UIView.animate(withDuration: PressFeedback.fadeDuration, delay: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]) {
                self.backgroundColor = self.normalFill
            }
        }
    }
}

/// 符號／Emoji 格子
final class SymbolGridCell: UICollectionViewCell {
    static let reuseID = "SymbolGridCell"
    private let label = UILabel()
    /// iOS 風格的鍵帽底；平面主題時透明
    private let capView = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        capView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(capView)
        NSLayoutConstraint.activate([
            capView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 3),
            capView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -3),
            capView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 3),
            capView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -3)
        ])
        label.translatesAutoresizingMaskIntoConstraints = false
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.5
        contentView.addSubview(label)
        contentView.layer.cornerRadius = 6.0
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var theme: KeyboardTheme = .light
    private var showsKeycap = false

    func configure(text: String, fontSize: CGFloat, theme: KeyboardTheme, showsKeycap: Bool) {
        self.theme = theme
        self.showsKeycap = showsKeycap
        label.text = text
        label.font = .systemFont(ofSize: fontSize)
        label.textColor = theme.primaryText
        accessibilityLabel = text
        isAccessibilityElement = true
        updateHighlight()
    }

    /// 按下樣式至少維持的時間，之後淡出（同數字九宮格）
    private var press = PressFeedback()

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            if isHighlighted {
                press.press()
                contentView.layer.removeAllAnimations()
                capView.layer.removeAllAnimations()
                updateHighlight()
            } else {
                let release = press.release()
                DispatchQueue.main.asyncAfter(deadline: .now() + release.delay) { [weak self] in
                    guard let self, !self.isHighlighted, self.press.end(release.generation) else { return }
                    UIView.animate(withDuration: PressFeedback.fadeDuration, delay: 0,
                                   options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]) {
                        self.updateHighlight()
                    }
                }
            }
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        press.cancel()
    }

    private func updateHighlight() {
        let pressed = press.isShown
        if showsKeycap {
            contentView.backgroundColor = .clear
            capView.layer.cornerRadius = theme.keyCornerRadius
            capView.backgroundColor = pressed ? theme.selectionFill : theme.keyFill
        } else if theme.drawsKeycaps {
            // iOS 風格 Emoji 頁：無鍵帽，按下時淡灰圓角底（同系統 Emoji 鍵盤），Emoji 不變色
            capView.layer.cornerRadius = theme.keyCornerRadius
            capView.backgroundColor = pressed ? theme.pressedFill : .clear
            contentView.backgroundColor = .clear
            label.textColor = theme.primaryText
            return
        } else {
            capView.backgroundColor = .clear
            contentView.backgroundColor = pressed ? theme.selectionFill : .clear
        }
        label.textColor = pressed ? theme.selectionText : theme.primaryText
    }
}

/// Emoji 膚色變體長按選單：手指移動時焦點跟隨，放開送出
final class EmojiVariantPopupView: UIView {
    var theme: KeyboardTheme = .light {
        didSet { applyTheme() }
    }

    private(set) var selectedOption: String?
    private var options: [String] = []
    private var labels: [UILabel] = []
    private var cellSize: CGSize = .zero
    private var columns = 1
    private static let padding: CGFloat = 4.0

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 8.0
        layer.shadowOpacity = 0.18
        layer.shadowRadius = 4.0
        layer.shadowOffset = CGSize(width: 0, height: 1)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func present(options: [String], anchor: CGRect, in container: CGRect, cellSize: CGSize, maxColumns: Int) {
        labels.forEach { $0.removeFromSuperview() }
        self.options = options
        self.cellSize = cellSize
        columns = min(maxColumns, options.count)
        let rows = Int(ceil(Double(options.count) / Double(columns)))
        let size = CGSize(
            width: CGFloat(columns) * cellSize.width + Self.padding * 2,
            height: CGFloat(rows) * cellSize.height + Self.padding * 2
        )
        var x = anchor.midX - size.width / 2
        x = max(container.minX + 2, min(container.maxX - size.width - 2, x))
        var y = anchor.minY - size.height - 2
        if y < container.minY { y = min(container.maxY - size.height, anchor.maxY + 2) }
        frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
        labels = options.enumerated().map { index, option in
            let label = UILabel(frame: CGRect(
                x: Self.padding + CGFloat(index % columns) * cellSize.width,
                y: Self.padding + CGFloat(index / columns) * cellSize.height,
                width: cellSize.width,
                height: cellSize.height
            ))
            label.text = option
            label.textAlignment = .center
            label.font = .systemFont(ofSize: 28.0)
            label.layer.cornerRadius = 6.0
            label.layer.masksToBounds = true
            addSubview(label)
            return label
        }
        select(index: 0)
        applyTheme()
        isHidden = false
    }

    func track(point: CGPoint) {
        guard !options.isEmpty else { return }
        let column = max(0, min(columns - 1, Int((point.x - Self.padding) / cellSize.width)))
        let rowCount = (options.count + columns - 1) / columns
        let row = max(0, min(rowCount - 1, Int(floor((point.y - Self.padding) / cellSize.height))))
        let index = min(options.count - 1, row * columns + column)
        select(index: index)
    }

    func dismiss() {
        isHidden = true
        selectedOption = nil
    }

    private func select(index: Int) {
        selectedOption = options[index]
        for (i, label) in labels.enumerated() {
            label.backgroundColor = i == index ? theme.selectionFill : .clear
        }
    }

    private func applyTheme() {
        backgroundColor = theme.popupFill
        if let selected = selectedOption, let index = options.firstIndex(of: selected) {
            select(index: index)
        }
    }
}
#endif
