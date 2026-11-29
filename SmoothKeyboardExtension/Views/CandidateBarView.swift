#if canImport(UIKit)
import UIKit
import SmoothInputCore

/// 頂部三態共用列：
/// 1. 閒置：`中 | En | ⚙︎ | （空白） | 收起鍵盤圖示`
/// 2. 組字中：上方小字讀音列，下方以細直線分隔的候選詞，右側 `⌄` 展開
/// 3. 選字後：聯想詞列（仿 iOS 原生），右側 `⌄` 展開
public final class CandidateBarView: UIView {
    public enum Content: Equatable {
        case idle(page: KeyboardPage)
        case composing(reading: String, candidates: [String])
        case associated(phrases: [String])
        /// 英文頁正在打的字的拼字建議（點選以索引回報，同組字候選）
        case english(suggestions: [String])
    }

    /// 版面常數
    private enum Metrics {
        static let maxVisibleCandidates = 12
        static let candidateHorizontalInset: CGFloat = 12.0
        static let leadingInset: CGFloat = 4.0
        static let readingLeadingInset: CGFloat = 12.0
        static let readingTopInset: CGFloat = 3.0
        /// 中／En／⚙︎／收起：各 56×44（加寬好點按，高度同頂部列）
        static let pageTabWidth: CGFloat = 56.0
        static let pageTabFontSize: CGFloat = 20.0
        static let dismissIconPointSize: CGFloat = 17.0
        static let dismissButtonWidth: CGFloat = 56.0
        static let settingsIconPointSize: CGFloat = 18.0
        static let primaryPillCornerRadius: CGFloat = 12.0
        /// 首選膠囊上下留白，讓底色比字高一圈（同原生）
        static let primaryPillVerticalInset: CGFloat = 7.0
        static let chevronPointSize: CGFloat = 15.0
        static let typingLogFontSize: CGFloat = 9.0
        static let typingLogInset: CGFloat = 2.0
        /// 長按候選開啟選單的延遲（秒；比按鍵長按略長，避免輕點選字被誤判）
        static let candidateLongPressDelay: TimeInterval = 0.35
        /// 英文等寬格內左右留白（長字縮成中間省略）
        static let englishSlotInset: CGFloat = 4.0
        /// 平面風格長按候選淡底色：整欄上下、左右內縮（不貼滿候選列）
        static let flatHighlightVerticalInset: CGFloat = 5.0
        static let flatHighlightHorizontalInset: CGFloat = 2.0
    }

    /// 英文建議的格數（等寬排列、依分數由左到右；同原生只給前幾名）
    public static let englishSlotCount = 3

    public var onSelectCandidateIndex: ((Int) -> Void)?
    public var onSelectAssociatedPhrase: ((String) -> Void)?
    public var onToggleExpand: (() -> Void)?
    public var onSwitchPage: ((KeyboardPage) -> Void)?
    public var onDismissKeyboard: (() -> Void)?
    public var onToggleSettings: (() -> Void)?
    /// 長按組字中的候選：索引、按住的候選視圖與範圍、手勢（聯想詞不觸發）
    public var onLongPressCandidate: ((Int, UIView, CGRect, UILongPressGestureRecognizer) -> Void)?

    /// 設定面板開啟中：⚙︎ 亮起、中／En 都不亮
    public var isSettingsActive: Bool = false {
        didSet { if isSettingsActive != oldValue { rebuildContent() } }
    }

    /// 是否在候選上方顯示注音小字列；組字改顯示在游標處時關閉，候選改占滿整列
    public var showsReadingLine: Bool = true {
        didSet { if showsReadingLine != oldValue { rebuildContent() } }
    }

    public var theme: KeyboardTheme = .light {
        didSet {
            guard theme != oldValue else { return }
            applyTheme()
            rebuildContent()
        }
    }

    public var isExpanded: Bool = false {
        didSet { if isExpanded != oldValue { updateExpandButtonAppearance() } }
    }

    /// 打字紀錄已用容量（例如「12%」）；nil 表示未記錄。顯示在右上角，有出現即代表記錄中
    public var typingLogUsageText: String? {
        didSet {
            guard typingLogUsageText != oldValue else { return }
            typingLogLabel.text = typingLogUsageText
            typingLogLabel.isHidden = typingLogUsageText == nil
        }
    }

    public private(set) var content: Content = .idle(page: .zhuyin)

    private let readingLabel = UILabel()
    private let scrollView = UIScrollView()
    private let stackView = CandidateStripView()
    private let rightDivider = UIView()
    private let expandButton = UIButton(type: .system)
    private let bottomSeparator = UIView()
    private let typingLogLabel = UILabel()

    private let idleContainer = UIStackView()
    private let zhuyinTab = TopBarTabButton(type: .custom)
    private let englishTab = TopBarTabButton(type: .custom)
    private let dismissButton = UIButton(type: .custom)
    private let settingsTab = TopBarTabButton(type: .custom)

    /// 候選按鈕與分隔線重複使用，避免每次按鍵都重建數十個按鈕（實機每鍵約 30ms）
    private var candidateButtons: [CandidateItemButton] = []
    private var candidateDividers: [UIView] = []
    private var candidateTitles: [String] = []
    private var candidateTapHandler: ((Int, String) -> Void)?

    /// 英文建議：整列等寬幾格，固定位置，不捲動、不展開
    private let englishStack = UIStackView()
    private var englishButtons: [UIButton] = []
    private var englishDividers: [UIView] = []

    private var scrollTopToReading: NSLayoutConstraint?
    private var scrollTopToBar: NSLayoutConstraint?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupViews()
    }

    private func setupViews() {
        readingLabel.translatesAutoresizingMaskIntoConstraints = false
        readingLabel.font = .systemFont(ofSize: KeyboardMetrics.readingFontSize, weight: .regular)
        readingLabel.lineBreakMode = .byTruncatingHead

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = true
        if #available(iOS 26.0, *) {
            // iOS 26 起捲動視圖邊緣預設有模糊效果，候選列很矮會整列被糊掉
            scrollView.topEdgeEffect.isHidden = true
            scrollView.bottomEdgeEffect.isHidden = true
            scrollView.leftEdgeEffect.isHidden = true
            scrollView.rightEdgeEffect.isHidden = true
        }

        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.minimumItemWidth = Self.minimumCandidateWidth

        rightDivider.translatesAutoresizingMaskIntoConstraints = false

        expandButton.translatesAutoresizingMaskIntoConstraints = false
        expandButton.accessibilityLabel = "展開候選字"
        expandButton.addAction(UIAction { [weak self] _ in
            self?.onToggleExpand?()
        }, for: .touchUpInside)
        updateExpandButtonAppearance()

        bottomSeparator.translatesAutoresizingMaskIntoConstraints = false

        // 閒置狀態：中／En 頁籤與收起鍵盤
        idleContainer.translatesAutoresizingMaskIntoConstraints = false
        idleContainer.axis = .horizontal
        idleContainer.alignment = .fill
        idleContainer.spacing = 0
        for (tab, title, page) in [(zhuyinTab, "中", KeyboardPage.zhuyin), (englishTab, "En", KeyboardPage.qwerty)] {
            tab.setTitle(title, for: .normal)
            tab.titleLabel?.font = .systemFont(ofSize: Metrics.pageTabFontSize, weight: .regular)
            tab.accessibilityLabel = page == .zhuyin ? "注音鍵盤" : "英文鍵盤"
            tab.widthAnchor.constraint(equalToConstant: Metrics.pageTabWidth).isActive = true
            tab.addAction(UIAction { [weak self] _ in
                self?.onSwitchPage?(page)
            }, for: .touchUpInside)
            idleContainer.addArrangedSubview(tab)
        }
        settingsTab.setImage(
            UIImage(
                systemName: "gearshape",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: Metrics.settingsIconPointSize, weight: .regular)
            ),
            for: .normal
        )
        settingsTab.accessibilityLabel = "鍵盤設定"
        settingsTab.widthAnchor.constraint(equalToConstant: Metrics.pageTabWidth).isActive = true
        settingsTab.addAction(UIAction { [weak self] _ in
            self?.onToggleSettings?()
        }, for: .touchUpInside)
        idleContainer.addArrangedSubview(settingsTab)
        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        idleContainer.addArrangedSubview(spacer)
        dismissButton.setImage(
            UIImage(
                systemName: "keyboard.chevron.compact.down",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: Metrics.dismissIconPointSize, weight: .regular)
            ),
            for: .normal
        )
        dismissButton.accessibilityLabel = "收起鍵盤"
        dismissButton.widthAnchor.constraint(equalToConstant: Metrics.dismissButtonWidth).isActive = true
        dismissButton.addAction(UIAction { [weak self] _ in
            self?.onDismissKeyboard?()
        }, for: .touchUpInside)
        idleContainer.addArrangedSubview(dismissButton)

        addSubview(readingLabel)
        addSubview(scrollView)
        scrollView.addSubview(stackView)
        addSubview(rightDivider)
        addSubview(expandButton)
        addSubview(idleContainer)
        setupEnglishSlots()
        addSubview(bottomSeparator)
        typingLogLabel.translatesAutoresizingMaskIntoConstraints = false
        typingLogLabel.font = .monospacedDigitSystemFont(ofSize: Metrics.typingLogFontSize, weight: .regular)
        typingLogLabel.isHidden = true
        typingLogLabel.isUserInteractionEnabled = false
        typingLogLabel.accessibilityLabel = "打字紀錄中"
        addSubview(typingLogLabel)

        let toReading = scrollView.topAnchor.constraint(equalTo: readingLabel.bottomAnchor)
        let toBar = scrollView.topAnchor.constraint(equalTo: topAnchor)
        scrollTopToReading = toReading
        scrollTopToBar = toBar

        NSLayoutConstraint.activate([
            readingLabel.topAnchor.constraint(equalTo: topAnchor, constant: Metrics.readingTopInset),
            readingLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.readingLeadingInset),
            readingLabel.trailingAnchor.constraint(equalTo: rightDivider.leadingAnchor, constant: -Metrics.leadingInset),
            readingLabel.heightAnchor.constraint(equalToConstant: KeyboardMetrics.readingLineHeight),

            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.leadingInset),
            scrollView.trailingAnchor.constraint(equalTo: rightDivider.leadingAnchor),
            toBar,
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            stackView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            stackView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),

            rightDivider.trailingAnchor.constraint(equalTo: expandButton.leadingAnchor),
            // 展開箭頭與分隔線只對齊候選那一行（讀音小字下方），不占整列高度
            rightDivider.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            rightDivider.widthAnchor.constraint(equalToConstant: KeyboardMetrics.hairline),
            rightDivider.heightAnchor.constraint(equalToConstant: KeyboardMetrics.candidateDividerHeight * 1.4),

            expandButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            expandButton.topAnchor.constraint(equalTo: scrollView.topAnchor),
            expandButton.bottomAnchor.constraint(equalTo: bottomAnchor),
            expandButton.widthAnchor.constraint(equalToConstant: KeyboardMetrics.expandButtonWidth),

            idleContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            idleContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            idleContainer.topAnchor.constraint(equalTo: topAnchor),
            idleContainer.bottomAnchor.constraint(equalTo: bottomSeparator.topAnchor),

            bottomSeparator.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottomSeparator.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomSeparator.bottomAnchor.constraint(equalTo: bottomAnchor),
            bottomSeparator.heightAnchor.constraint(equalToConstant: 0.5),

            typingLogLabel.topAnchor.constraint(equalTo: topAnchor, constant: Metrics.typingLogInset),
            typingLogLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.typingLogInset)
        ])

        applyTheme()
        rebuildContent()
    }

    private func applyTheme() {
        backgroundColor = theme.barBackground
        readingLabel.textColor = theme.secondaryText
        rightDivider.backgroundColor = theme.separator
        bottomSeparator.backgroundColor = theme.separator
        expandButton.tintColor = theme.secondaryText
        dismissButton.tintColor = theme.secondaryText
        typingLogLabel.textColor = theme.secondaryText
    }

    private func updateExpandButtonAppearance() {
        let symbolName = isExpanded ? "chevron.up" : "chevron.down"
        let config = UIImage.SymbolConfiguration(pointSize: Metrics.chevronPointSize, weight: .semibold)
        expandButton.setImage(UIImage(systemName: symbolName, withConfiguration: config), for: .normal)
        expandButton.accessibilityLabel = isExpanded ? "收合候選字" : "展開候選字"
    }

    /// 更新頂部列內容；內容未變時不重建按鈕
    public func update(content newContent: Content) {
        guard newContent != content else { return }
        let needsRebuild: Bool
        switch (content, newContent) {
        case (.composing(_, let oldList), .composing(let reading, let newList)) where oldList == newList:
            // 只有讀音改變（例如補上聲調後候選相同）時，只更新讀音列
            setReading(reading)
            needsRebuild = false
        default:
            needsRebuild = true
        }
        content = newContent
        if needsRebuild { rebuildContent() }
    }

    /// 讀音列中代表組字游標的字元（注音與英數段不會出現）
    public static let readingCaret: Character = "\u{2502}"

    /// 設定讀音列；有游標時以強調色畫出，且改為截斷尾端，避免游標在前段時被截掉
    private func setReading(_ reading: String) {
        guard reading.contains(Self.readingCaret) else {
            readingLabel.lineBreakMode = .byTruncatingHead
            readingLabel.text = reading
            return
        }
        let text = NSMutableAttributedString(string: reading, attributes: [
            .font: readingLabel.font as Any,
            .foregroundColor: theme.secondaryText,
        ])
        let caret = (reading as NSString).range(of: String(Self.readingCaret))
        text.addAttributes([.foregroundColor: theme.accentFill], range: caret)
        let caretPosition = reading.distance(from: reading.startIndex, to: reading.firstIndex(of: Self.readingCaret)!)
        readingLabel.lineBreakMode = caretPosition * 2 < reading.count ? .byTruncatingTail : .byTruncatingHead
        readingLabel.attributedText = text
    }

    private func rebuildContent() {
        // 組字、聯想詞互換時不做任何過場動畫；換完字整列只排版一次
        // （不可逐顆按鈕 layoutIfNeeded：隱藏中的按鈕寬度為 0，強制排字每顆約 4ms，實機首鍵因此卡約 100ms）
        UIView.performWithoutAnimation {
            applyContent()
            layoutIfNeeded()
        }
    }

    private func applyContent() {
        switch content {
        case .idle(let page):
            showCandidateButtons([], action: nil)
            setChromeVisible(idle: true, showsReading: false)
            styleTab(zhuyinTab, isActive: !isSettingsActive && page != .qwerty)
            styleTab(englishTab, isActive: !isSettingsActive && page == .qwerty)
            styleTab(settingsTab, isActive: isSettingsActive)

        case .composing(let reading, let candidates):
            setChromeVisible(idle: false, showsReading: showsReadingLine)
            setReading(reading)
            showCandidateButtons(Array(candidates.prefix(Metrics.maxVisibleCandidates))) { [weak self] index, _ in
                self?.onSelectCandidateIndex?(index)
            }

        case .associated(let phrases):
            setChromeVisible(idle: false, showsReading: false)
            showCandidateButtons(Array(phrases.prefix(Metrics.maxVisibleCandidates))) { [weak self] _, phrase in
                self?.onSelectAssociatedPhrase?(phrase)
            }

        case .english(let suggestions):
            // 不保留讀音列高度，建議占滿整列；空白鍵不會自動選字，所以首選不加膠囊底色
            setChromeVisible(idle: false, showsReading: false, reservesReading: false, english: true)
            showCandidateButtons([], action: nil)
            showEnglishSlots(Array(suggestions.prefix(Self.englishSlotCount)))
        }
        scrollView.setContentOffset(.zero, animated: false)
    }

    private func setChromeVisible(idle: Bool, showsReading: Bool, reservesReading reservesOverride: Bool? = nil, english: Bool = false) {
        idleContainer.isHidden = !idle
        englishStack.isHidden = !english
        for divider in englishDividers where !english { divider.isHidden = true }
        scrollView.isHidden = idle || english
        rightDivider.isHidden = idle || english
        expandButton.isHidden = idle || english
        readingLabel.isHidden = !showsReading
        // 聯想詞也保留讀音列的高度，候選位置與組字時一致，切換時不會上下跳；不顯示讀音列時候選占滿整列
        let reservesReading = reservesOverride ?? (!idle && showsReadingLine)
        // 先停用再啟用，避免兩條頂端約束同時生效而衝突
        if reservesReading {
            scrollTopToBar?.isActive = false
            scrollTopToReading?.isActive = true
        } else {
            scrollTopToReading?.isActive = false
            scrollTopToBar?.isActive = true
        }
    }

    private func styleTab(_ tab: TopBarTabButton, isActive: Bool) {
        // 平面：Material 3 導覽列的 56×32 膠囊指示；iOS 風格：維持填滿整格
        tab.indicatorStyle = theme.style == .flat ? .capsule : .fill
        tab.indicatorColor = isActive ? theme.activeTabFill : nil
        tab.setTitleColor(isActive ? theme.activeTabText : theme.secondaryText, for: .normal)
        tab.tintColor = isActive ? theme.activeTabText : theme.secondaryText
        tab.accessibilityTraits = isActive ? [.button, .selected] : .button
    }

    /// 依序顯示候選；不足的按鈕補建，多餘的隱藏（隱藏的排列子視圖不參與版面）
    private func showCandidateButtons(_ titles: [String], action: ((Int, String) -> Void)?) {
        candidateTitles = titles
        candidateTapHandler = action
        while candidateButtons.count < titles.count {
            let index = candidateButtons.count
            if index > 0 {
                let divider = UIView()
                divider.backgroundColor = theme.separator
                candidateDividers.append(divider)
                stackView.addItem(divider)
            }
            let button = makeCandidateItemButton()
            button.addAction(UIAction { [weak self] _ in
                guard let self, self.candidateTitles.indices.contains(index) else { return }
                self.candidateTapHandler?(index, self.candidateTitles[index])
            }, for: .touchUpInside)
            let press = UILongPressGestureRecognizer(target: self, action: #selector(handleCandidateLongPress(_:)))
            press.minimumPressDuration = Metrics.candidateLongPressDelay
            button.addGestureRecognizer(press)
            button.tag = index
            candidateButtons.append(button)
            stackView.addItem(button)
        }
        for (index, button) in candidateButtons.enumerated() {
            let visible = index < titles.count
            // 先顯示再換字，排字留到 rebuildContent 結尾那次排版，按鈕已有正確寬度
            if button.isHidden == visible { button.isHidden = !visible }
            if visible {
                configureCandidate(button, title: titles[index], isPrimary: index == 0)
            }
        }
        for (offset, divider) in candidateDividers.enumerated() {
            // 第 n 條分隔線位於第 n 與 n+1 個按鈕之間
            // iOS 風格候選之間不畫分隔線（同原生）
            let visible = offset + 1 < titles.count && !theme.drawsKeycaps
            divider.backgroundColor = theme.separator
            if divider.isHidden == visible { divider.isHidden = !visible }
        }
        stackView.itemsDidChange()
    }

    private func makeCandidateItemButton() -> CandidateItemButton {
        // 最小寬度（一個中文字候選）由 CandidateStripView 排版時套用：標點（？！）、單一英數字等窄字形不會擠成窄按鈕，文字置中
        CandidateItemButton(horizontalInset: Metrics.candidateHorizontalInset)
    }

    /// 組字候選與聯想詞：換字、字重、顏色與首選膠囊（iOS 風格組字中）
    private func configureCandidate(_ button: CandidateItemButton, title: String, isPrimary: Bool) {
        var composing = false
        if case .composing = content { composing = true }
        let pill = isPrimary && composing ? theme.primaryCandidateFill : nil
        button.update(
            title: title,
            font: isPrimary ? Self.primaryCandidateFont : Self.candidateFont,
            color: isPrimary ? theme.primaryText : theme.candidateText,
            pill: pill,
            pillCornerRadius: Metrics.primaryPillCornerRadius,
            pillVerticalInset: Metrics.primaryPillVerticalInset
        )
    }

    private static let candidateFont = UIFont.systemFont(ofSize: KeyboardMetrics.candidateFontSize, weight: .regular)
    private static let primaryCandidateFont = UIFont.systemFont(ofSize: KeyboardMetrics.candidateFontSize, weight: .medium)

    /// 單一中文字候選（以首選的 medium 字重量）加左右內距的寬度
    private static let minimumCandidateWidth: CGFloat = {
        let font = UIFont.systemFont(ofSize: KeyboardMetrics.candidateFontSize, weight: .medium)
        let glyph = ("中" as NSString).size(withAttributes: [.font: font]).width
        return ceil(glyph) + Metrics.candidateHorizontalInset * 2
    }()

    private func configure(_ button: UIButton, title: String, isPrimary: Bool) {
        guard var config = button.configuration else { return }
        // iOS 風格：組字中的首選以膠囊底色標示（同原生）；聯想詞不標示
        var composing = false
        if case .composing = content { composing = true }
        if isPrimary && composing, let pill = theme.primaryCandidateFill {
            config.background.backgroundColor = pill
            config.background.cornerRadius = Metrics.primaryPillCornerRadius
            config.contentInsets.top = Metrics.primaryPillVerticalInset
            config.contentInsets.bottom = Metrics.primaryPillVerticalInset
        } else {
            config.background.backgroundColor = .clear
            config.contentInsets.top = 0
            config.contentInsets.bottom = 0
        }
        var attrTitle = AttributedString(title)
        attrTitle.font = UIFont.systemFont(ofSize: KeyboardMetrics.candidateFontSize, weight: isPrimary ? .medium : .regular)
        config.attributedTitle = attrTitle
        config.baseForegroundColor = isPrimary ? theme.primaryText : theme.candidateText
        // 重複使用的按鈕換字時，UIButton.Configuration 預設會淡入淡出；候選要即時換字
        // （排版統一在 rebuildContent 結尾、同樣包在 performWithoutAnimation 內進行）
        UIView.performWithoutAnimation {
            button.configuration = config
        }
        button.accessibilityLabel = title
    }

    @objc private func handleCandidateLongPress(_ gesture: UILongPressGestureRecognizer) {
        let allowsMenu: Bool
        switch content {
        case .composing, .english: allowsMenu = true
        default: allowsMenu = false
        }
        guard allowsMenu, let button = gesture.view, candidateTitles.indices.contains(button.tag) else { return }
        // 英文格在另一個排列視圖內
        let host = button.superview ?? stackView
        onLongPressCandidate?(button.tag, host, candidateHighlightRect(for: button, in: host), gesture)
    }

    /// 長按候選淡底色的圓角：iOS 風格同首選膠囊、平面風格同按鍵
    public var candidateHighlightCornerRadius: CGFloat {
        theme.drawsKeycaps ? Metrics.primaryPillCornerRadius : theme.keyCornerRadius
    }

    /// 長按候選的淡底色範圍（也是選單尖角指向的範圍）。可點範圍維持整欄，底色只貼著候選字、沿用該風格的形狀：
    /// iOS 風格同首選膠囊大小（按住首選就是首選膠囊本身，等於加深）；平面風格整欄上下左右內縮，不貼滿候選列
    private func candidateHighlightRect(for button: UIView, in host: UIView) -> CGRect {
        let column = CGRect(x: button.frame.minX, y: 0, width: button.frame.width, height: host.bounds.height)
        guard theme.drawsKeycaps else {
            return column.insetBy(dx: Metrics.flatHighlightHorizontalInset, dy: Metrics.flatHighlightVerticalInset)
        }
        if let item = button as? CandidateItemButton, item.hasPill { return item.frame }
        let scale = max(1, traitCollection.displayScale)
        let textHeight = (Self.primaryCandidateFont.lineHeight * scale).rounded(.up) / scale
        let height = min(column.height, textHeight + Metrics.primaryPillVerticalInset * 2)
        let y = ((column.midY - height / 2) * scale).rounded() / scale
        return CGRect(x: column.minX, y: y, width: column.width, height: height)
    }

    /// 候選按鈕：一個標籤＋首選膠囊底色的輕量控制項（每鍵最多換 12 個；UIButton.Configuration 每次換字都重建內部視圖，
    /// 組字首鍵的候選列更新因此最慢）。外觀比照原本的 `UIButton.Configuration.plain()`：左右內距、單行、文字置中，
    /// 按下時字變淡。只有字高（排列置中）；點在同一欄的上下空白處也算點到，避免點了沒反應
    final class CandidateItemButton: UIControl {
        private let titleLabel = UILabel()
        private let horizontalInset: CGFloat
        private var verticalInset: CGFloat = 0
        private var titleColor: UIColor = .label

        init(horizontalInset: CGFloat) {
            self.horizontalInset = horizontalInset
            super.init(frame: .zero)
            titleLabel.numberOfLines = 1
            titleLabel.lineBreakMode = .byTruncatingTail
            titleLabel.isUserInteractionEnabled = false
            addSubview(titleLabel)
            isAccessibilityElement = true
            accessibilityTraits = .button
            // 同 UIButton.Configuration 背景的圓角曲線
            layer.cornerCurve = .continuous
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        var title: String? { titleLabel.text }
        /// 有首選膠囊底色
        var hasPill: Bool { backgroundColor != nil }

        func update(title: String, font: UIFont, color: UIColor, pill: UIColor?, pillCornerRadius: CGFloat, pillVerticalInset: CGFloat) {
            let inset = pill == nil ? 0 : pillVerticalInset
            let sizeChanged = titleLabel.text != title || titleLabel.font != font || inset != verticalInset
            titleLabel.text = title
            titleLabel.font = font
            titleColor = color
            titleLabel.textColor = isHighlighted ? color.withAlphaComponent(Self.highlightedAlpha) : color
            verticalInset = inset
            backgroundColor = pill
            layer.cornerRadius = pill == nil ? 0 : pillCornerRadius
            accessibilityLabel = title
            if sizeChanged {
                invalidateIntrinsicContentSize()
                setNeedsLayout()
            }
        }

        /// 按下時字的不透明度（同 UIButton.Configuration.plain 按下變淡；模擬器截圖量得 0.75）
        static let highlightedAlpha: CGFloat = 0.75

        override var isHighlighted: Bool {
            didSet {
                guard isHighlighted != oldValue else { return }
                titleLabel.textColor = isHighlighted ? titleColor.withAlphaComponent(Self.highlightedAlpha) : titleColor
            }
        }

        override var intrinsicContentSize: CGSize {
            let size = titleSize
            return CGSize(width: size.width + horizontalInset * 2, height: size.height + verticalInset * 2)
        }

        /// 字的寬高進位到像素（同 UIButton 的排版，不是進位到整點）
        private var titleSize: CGSize {
            let size = titleLabel.intrinsicContentSize
            return CGSize(width: pixelUp(size.width), height: pixelUp(size.height))
        }

        private func pixelUp(_ value: CGFloat) -> CGFloat {
            let scale = max(1, traitCollection.displayScale)
            return (value * scale).rounded(.up) / scale
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            // 同 UIButton：標籤只有字的大小，置於內距內的正中（比最小寬度窄的字），原點對齊像素
            let content = bounds.inset(by: UIEdgeInsets(top: verticalInset, left: horizontalInset, bottom: verticalInset, right: horizontalInset))
            let size = titleSize
            let scale = max(1, traitCollection.displayScale)
            func pixel(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
            let width = min(size.width, content.width)
            titleLabel.frame = CGRect(x: pixel(content.midX - width / 2), y: pixel(content.midY - size.height / 2), width: width, height: size.height)
        }

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            guard let superview else { return super.point(inside: point, with: event) }
            let column = CGRect(x: bounds.minX, y: superview.bounds.minY - frame.minY, width: bounds.width, height: superview.bounds.height)
            return column.contains(point)
        }
    }

    /// 候選排列：取代 UIStackView 手動排版（每鍵最多 12 個候選＋11 條分隔線，排列視圖要解數十條約束）。
    /// 由左到右緊接、垂直置中（同原本 axis horizontal、spacing 0、alignment center），隱藏的項目不占位；
    /// 邊界對齊像素（同 Auto Layout）。寬度以 intrinsicContentSize 交給外層捲動視圖的內容寬度
    final class CandidateStripView: UIView {
        var minimumItemWidth: CGFloat = 0
        private var items: [UIView] = []

        func addItem(_ view: UIView) {
            items.append(view)
            addSubview(view)
        }

        /// 項目顯示／隱藏或換字後呼叫
        func itemsDidChange() {
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }

        private func size(of item: UIView) -> CGSize {
            if let button = item as? CandidateItemButton {
                let size = button.intrinsicContentSize
                return CGSize(width: max(minimumItemWidth, size.width), height: size.height)
            }
            return CGSize(width: KeyboardMetrics.hairline, height: KeyboardMetrics.candidateDividerHeight)
        }

        override var intrinsicContentSize: CGSize {
            var width: CGFloat = 0
            for item in items where !item.isHidden { width += size(of: item).width }
            return CGSize(width: width, height: UIView.noIntrinsicMetric)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let scale = max(1, traitCollection.displayScale)
            func pixel(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
            var x: CGFloat = 0
            for item in items where !item.isHidden {
                let size = size(of: item)
                let minX = pixel(x), maxX = pixel(x + size.width)
                let minY = pixel((bounds.height - size.height) / 2)
                let maxY = pixel((bounds.height + size.height) / 2)
                item.frame = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
                x += size.width
            }
        }
    }

    private func setupEnglishSlots() {
        englishStack.translatesAutoresizingMaskIntoConstraints = false
        englishStack.axis = .horizontal
        englishStack.distribution = .fillEqually
        englishStack.alignment = .fill
        englishStack.spacing = 0
        englishStack.isHidden = true
        for index in 0..<Self.englishSlotCount {
            var config = UIButton.Configuration.plain()
            config.contentInsets = NSDirectionalEdgeInsets(
                top: 0, leading: Metrics.englishSlotInset, bottom: 0, trailing: Metrics.englishSlotInset
            )
            config.titleLineBreakMode = .byTruncatingMiddle
            let button = UIButton(configuration: config)
            button.tag = index
            button.addAction(UIAction { [weak self] _ in
                guard let self, self.candidateTitles.indices.contains(index) else { return }
                self.candidateTapHandler?(index, self.candidateTitles[index])
            }, for: .touchUpInside)
            let press = UILongPressGestureRecognizer(target: self, action: #selector(handleCandidateLongPress(_:)))
            press.minimumPressDuration = Metrics.candidateLongPressDelay
            button.addGestureRecognizer(press)
            englishButtons.append(button)
            englishStack.addArrangedSubview(button)
        }
        addSubview(englishStack)
        NSLayoutConstraint.activate([
            englishStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            englishStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            englishStack.topAnchor.constraint(equalTo: topAnchor),
            englishStack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        // 格與格之間的分隔線（第 n 條在第 n 與 n+1 格之間）
        for index in 1..<Self.englishSlotCount {
            let divider = makeVerticalDivider()
            divider.isHidden = true
            addSubview(divider)
            NSLayoutConstraint.activate([
                divider.centerXAnchor.constraint(equalTo: englishButtons[index].leadingAnchor),
                divider.centerYAnchor.constraint(equalTo: englishStack.centerYAnchor),
            ])
            englishDividers.append(divider)
        }
    }

    /// 英文建議放進固定格；不足的格留空（位置不變，不會左右跳）
    private func showEnglishSlots(_ titles: [String]) {
        candidateTitles = titles
        candidateTapHandler = { [weak self] index, _ in self?.onSelectCandidateIndex?(index) }
        for (index, button) in englishButtons.enumerated() {
            if index < titles.count {
                configure(button, title: titles[index], isPrimary: index == 0)
                button.isEnabled = true
                button.isAccessibilityElement = true
            } else {
                var config = button.configuration
                config?.attributedTitle = nil
                UIView.performWithoutAnimation { button.configuration = config }
                button.isEnabled = false
                button.isAccessibilityElement = false
            }
        }
        for (offset, divider) in englishDividers.enumerated() {
            // iOS 風格候選之間不畫分隔線（同原生）
            let visible = offset + 1 < titles.count && !theme.drawsKeycaps
            divider.backgroundColor = theme.separator
            if divider.isHidden == visible { divider.isHidden = !visible }
        }
    }

    private func makeVerticalDivider() -> UIView {
        let divider = UIView()
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.backgroundColor = theme.separator
        // 寬度優先度 999：iOS 風格分隔線一律隱藏，必要約束會與排列視圖的「隱藏寬＝0」衝突（見候選按鈕最小寬度）
        let width = divider.widthAnchor.constraint(equalToConstant: KeyboardMetrics.hairline)
        width.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            width,
            divider.heightAnchor.constraint(equalToConstant: KeyboardMetrics.candidateDividerHeight)
        ])
        return divider
    }
}
/// 頁籤按鈕（頂部列、符號面板底部列共用）：選取中以指示塊標示
class TopBarTabButton: UIButton {
    enum IndicatorStyle {
        /// 填滿整格（iOS 風格）
        case fill
        /// 內縮 2pt、圓角 12pt（平面／Material 3）
        case rounded
        /// 垂直置中、高 32pt、左右各內縮 2pt 的全圓膠囊（平面頂部列，同 Material 3 導覽列指示）
        case capsule
    }

    enum Metrics {
        static let roundedInset: CGFloat = 2.0
        static let roundedCornerRadius: CGFloat = 12.0
        static let capsuleHeight: CGFloat = 32.0
    }

    private let indicatorLayer = CALayer()
    /// 按下樣式至少維持的時間（輕點或觸控延遲送達時也看得到），之後淡出
    private var press = PressFeedback()

    var indicatorStyle: IndicatorStyle = .fill {
        didSet { if indicatorStyle != oldValue { setNeedsLayout() } }
    }

    var indicatorColor: UIColor? {
        didSet { updateIndicator(animated: false) }
    }

    /// 按住時的指示塊顏色；nil 表示沒有按下樣式
    var pressedIndicatorColor: UIColor? {
        didSet { updateIndicator(animated: false) }
    }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue, pressedIndicatorColor != nil else { return }
            if isHighlighted {
                press.press()
                updateIndicator(animated: false)
            } else {
                let release = press.release()
                DispatchQueue.main.asyncAfter(deadline: .now() + release.delay) { [weak self] in
                    guard let self, !self.isHighlighted, self.press.end(release.generation) else { return }
                    self.updateIndicator(animated: true)
                }
            }
        }
    }

    private func updateIndicator(animated: Bool) {
        let color = press.isShown ? (pressedIndicatorColor ?? indicatorColor) : indicatorColor
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(PressFeedback.fadeDuration)
        // 隱藏改用透明底，淡出才有動畫
        indicatorLayer.backgroundColor = (color ?? .clear).cgColor
        CATransaction.commit()
        indicatorLayer.isHidden = color == nil && !animated
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        indicatorLayer.isHidden = true
        layer.insertSublayer(indicatorLayer, at: 0)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // UIButton 會在之後才建立圖示視圖並插在最底層，每次版面更新都把指示塊放回最底下
        if layer.sublayers?.first !== indicatorLayer {
            layer.insertSublayer(indicatorLayer, at: 0)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        switch indicatorStyle {
        case .fill:
            indicatorLayer.frame = bounds
            indicatorLayer.cornerRadius = 0
        case .rounded:
            indicatorLayer.frame = bounds.insetBy(dx: Metrics.roundedInset, dy: Metrics.roundedInset)
            indicatorLayer.cornerRadius = Metrics.roundedCornerRadius
            indicatorLayer.cornerCurve = .continuous
        case .capsule:
            let height = min(Metrics.capsuleHeight, bounds.height)
            indicatorLayer.frame = CGRect(x: Metrics.roundedInset, y: (bounds.height - height) / 2.0,
                                          width: bounds.width - Metrics.roundedInset * 2.0, height: height)
            indicatorLayer.cornerRadius = height / 2.0
            indicatorLayer.cornerCurve = .circular
        }
        CATransaction.commit()
    }
}
#endif

#if DEBUG
extension CandidateBarView {
    /// 截圖用：第 index 個候選的淡底色範圍（與長按時傳給選單的範圍相同）
    func debugCandidateColumn(at index: Int) -> (host: UIView, rect: CGRect)? {
        guard candidateButtons.indices.contains(index) else { return nil }
        let button = candidateButtons[index]
        let host = button.superview ?? stackView
        return (host, candidateHighlightRect(for: button, in: host))
    }
}
#endif
