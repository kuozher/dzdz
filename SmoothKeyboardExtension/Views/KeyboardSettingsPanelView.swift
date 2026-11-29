#if canImport(UIKit)
import UIKit
import SmoothInputCore

/// 鍵盤設定：免費帳號沒有 App Group，存在擴充功能自己的 UserDefaults，主 App 讀不到
public enum KeyboardSettings {
    private static let inlineCompositionKey = "inlineComposition"
    private static let themeStyleKey = "themeStyle"
    private static let keyHapticKey = "keyHaptic"
    private static let typingLogKey = "typingLog"
    private static let touchAdaptationOffKey = "touchAdaptationOff"
    private static let englishAutoCapitalizationKey = "englishAutoCapitalization"
    private static let neuralRerankOffKey = "neuralRerankOff"

    /// 語言模型選字（神經語言模型重排候選），預設開啟；存「關閉」旗標，未設定時即為開啟
    public static var isNeuralRerankEnabled: Bool {
        get { !UserDefaults.standard.bool(forKey: neuralRerankOffKey) }
        set { UserDefaults.standard.set(!newValue, forKey: neuralRerankOffKey) }
    }

    /// 英文句首自動大寫，預設關閉
    public static var isEnglishAutoCapitalizationEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: englishAutoCapitalizationKey) }
        set { UserDefaults.standard.set(newValue, forKey: englishAutoCapitalizationKey) }
    }

    /// 落點微調（觸控各機適應），預設開啟；存「關閉」旗標，未設定時即為開啟
    public static var isTouchAdaptationEnabled: Bool {
        get { !UserDefaults.standard.bool(forKey: touchAdaptationOffKey) }
        set { UserDefaults.standard.set(!newValue, forKey: touchAdaptationOffKey) }
    }

    /// 鍵盤主題（平面／iOS 風格），預設平面
    public static var themeStyle: KeyboardTheme.Style {
        get { UserDefaults.standard.string(forKey: themeStyleKey).flatMap(KeyboardTheme.Style.init(rawValue:)) ?? .flat }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: themeStyleKey) }
    }

    /// 按鍵震動（需「允許完整取用」，預設關閉）
    public static var isKeyHapticEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: keyHapticKey) }
        set { UserDefaults.standard.set(newValue, forKey: keyHapticKey) }
    }

    /// 實機打字紀錄（只供 Mac 離線分析，預設關閉）
    public static var isTypingLogEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: typingLogKey) }
        set { UserDefaults.standard.set(newValue, forKey: typingLogKey) }
    }

    /// 打字紀錄檔（擴充功能自己的容器，不進 App Group）
    public static var typingLogURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("TypingLog", isDirectory: true).appendingPathComponent("typing_log.jsonl")
    }

    /// 編譯資訊：由 tools/stamp_build_info.sh 在每次編譯時寫入 Info.plist，用來確認手機上是否為最新版
    public static var buildTimeText: String {
        "編譯時間  " + (Bundle.main.infoDictionary?["SmoothBuildTime"] as? String ?? "未知")
    }

    public static var buildCommitText: String {
        Bundle.main.infoDictionary?["SmoothBuildCommit"] as? String ?? "未知"
    }

    /// 在游標處顯示組字，預設開啟；使用者手動設定過（開或關）就照設定
    public static var isInlineCompositionEnabled: Bool {
        get { UserDefaults.standard.object(forKey: inlineCompositionKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: inlineCompositionKey) }
    }
}

/// 點頂部列 ⚙︎ 後覆蓋按鍵區的設定清單。
/// 兩種主題排版相同：每列為「標題＋動作按鈕……右側開關」，說明文字在下方占滿整行。
/// 平面主題用 Material 3 Expressive 元件（開關、相連按鈕群組、外框膠囊按鈕，按下時形狀變化）；
/// iOS 風格沿用系統原生元件（UISwitch、UISegmentedControl、純文字按鈕）。
public final class KeyboardSettingsPanelView: UIView {
    private enum Metrics {
        static let horizontalInset: CGFloat = 16.0
        static let rowVerticalInset: CGFloat = 9.0
        static let headerMinHeight: CGFloat = 40.0
        static let titleAccessorySpacing: CGFloat = 12.0
        static let accessorySpacing: CGFloat = 8.0
        static let titleFontSize: CGFloat = 17.0
        static let noteFontSize: CGFloat = 13.0
        static let noteSpacing: CGFloat = 2.0
        static let buildInfoVerticalInset: CGFloat = 12.0
        static let confirmDuration: TimeInterval = 3.0
        static let flashDuration: TimeInterval = 1.5
    }

    private enum Titles {
        static let resetTouch = "重置習慣"
        static let resetTouchConfirm = "確認重置"
        static let resetTouchDone = "已重置"
        static let copyLog = "複製紀錄"
        static let copyLogDone = "已複製"
        static let copyLogEmpty = "沒有紀錄"
        /// 沒有「允許完整取用」時無法寫入剪貼簿（與其他標題同為 4 字以內，按鈕寬度不變）
        static let copyLogNeedsFullAccess = "無法複製"
        static let clearLog = "清除紀錄"
        static let clearLogConfirm = "確認清除"
    }

    public var onInlineCompositionChanged: ((Bool) -> Void)?
    public var onThemeStyleChanged: ((KeyboardTheme.Style) -> Void)?
    public var onKeyHapticChanged: ((Bool) -> Void)?
    public var onEnglishAutoCapitalizationChanged: ((Bool) -> Void)?
    public var onTypingLogChanged: ((Bool) -> Void)?
    public var onTouchAdaptationChanged: ((Bool) -> Void)?
    public var onResetTouchAdaptation: (() -> Void)?
    public var onNeuralRerankChanged: ((Bool) -> Void)?
    public var onCopyTypingLog: (() -> Void)?
    public var onClearTypingLog: (() -> Void)?

    public var isNeuralRerankOn: Bool {
        get { rerankSwitch.isOn }
        set { rerankSwitch.isOn = newValue }
    }

    public var isTouchAdaptationOn: Bool {
        get { touchSwitch.isOn }
        set { touchSwitch.isOn = newValue }
    }

    public var isTypingLogOn: Bool {
        get { typingLogSwitch.isOn }
        set { typingLogSwitch.isOn = newValue }
    }

    /// 打字紀錄目前大小（例如「1.2 MB / 5 MB」）
    public var typingLogUsageText: String? {
        get { typingLogUsageLabel.text }
        set { typingLogUsageLabel.text = newValue }
    }

    public var themeStyle: KeyboardTheme.Style {
        get { themeSelector.selectedIndex == 1 ? .ios : .flat }
        set { themeSelector.selectedIndex = newValue == .ios ? 1 : 0 }
    }

    public var isKeyHapticOn: Bool {
        get { hapticSwitch.isOn }
        set { hapticSwitch.isOn = newValue }
    }

    public var isEnglishAutoCapitalizationOn: Bool {
        get { autoCapSwitch.isOn }
        set { autoCapSwitch.isOn = newValue }
    }

    public var isInlineCompositionOn: Bool {
        get { inlineSwitch.isOn }
        set { inlineSwitch.isOn = newValue }
    }

    public var theme: KeyboardTheme = .light {
        didSet { if theme != oldValue { applyTheme() } }
    }

    private let themeSelector = SettingsSegmentedControl(titles: ["平面", "iOS 風格"])
    private let hapticSwitch = SettingsSwitch()
    private let autoCapSwitch = SettingsSwitch()
    private let touchSwitch = SettingsSwitch()
    private let resetTouchButton = SettingsActionButton(
        titles: [Titles.resetTouch, Titles.resetTouchConfirm, Titles.resetTouchDone], isDestructive: true,
        systemImage: "arrow.counterclockwise")
    private let rerankSwitch = SettingsSwitch()
    private let typingLogSwitch = SettingsSwitch()
    private let copyLogButton = SettingsActionButton(
        titles: [Titles.copyLog, Titles.copyLogDone, Titles.copyLogEmpty, Titles.copyLogNeedsFullAccess], isDestructive: false)
    private let clearLogButton = SettingsActionButton(
        titles: [Titles.clearLog, Titles.clearLogConfirm], isDestructive: true, systemImage: "trash")
    private let typingLogUsageLabel = UILabel()
    private let inlineSwitch = SettingsSwitch()
    private let buildTimeLabel = UILabel()
    private let buildCommitLabel = UILabel()
    private let scrollView = UIScrollView()
    private let rowsStack = UIStackView()
    private var titleLabels: [UILabel] = []
    private var noteLabels: [UILabel] = []
    private var separators: [UIView] = []
    private var resetTouchConfirmation = TwoStepConfirmation(duration: Metrics.confirmDuration)
    private var clearConfirmation = TwoStepConfirmation(duration: Metrics.confirmDuration)

    public override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
    }

    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        themeSelector.accessibilityLabel = "鍵盤主題"
        themeSelector.onChange = { [weak self] _ in
            guard let self else { return }
            self.onThemeStyleChanged?(self.themeStyle)
        }
        hapticSwitch.onChange = { [weak self] in self?.onKeyHapticChanged?($0) }
        autoCapSwitch.onChange = { [weak self] in self?.onEnglishAutoCapitalizationChanged?($0) }
        touchSwitch.onChange = { [weak self] in self?.onTouchAdaptationChanged?($0) }
        rerankSwitch.onChange = { [weak self] in self?.onNeuralRerankChanged?($0) }
        typingLogSwitch.onChange = { [weak self] in self?.onTypingLogChanged?($0) }
        inlineSwitch.onChange = { [weak self] in self?.onInlineCompositionChanged?($0) }
        resetTouchButton.addAction(UIAction { [weak self] _ in self?.handleResetTouchTap() }, for: .touchUpInside)
        copyLogButton.addAction(UIAction { [weak self] _ in self?.onCopyTypingLog?() }, for: .touchUpInside)
        clearLogButton.addAction(UIAction { [weak self] _ in self?.handleClearTap() }, for: .touchUpInside)

        // 項目超過面板高度時可上下捲動
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        if #available(iOS 26.0, *) {
            // 關閉 iOS 26 起的捲動邊緣模糊（同候選列、符號面板），避免第一列被糊到
            scrollView.topEdgeEffect.isHidden = true
            scrollView.bottomEdgeEffect.isHidden = true
        }
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        rowsStack.axis = .vertical
        addSubview(scrollView)
        scrollView.addSubview(rowsStack)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            rowsStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            rowsStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            rowsStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            rowsStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            rowsStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor)
        ])

        addRow(title: "主題", control: themeSelector)
        addRow(title: "按鍵震動", control: hapticSwitch)
        addRow(title: "英文句首自動大寫", control: autoCapSwitch)
        addRow(title: "落點微調", accessories: [resetTouchButton], control: touchSwitch,
               note: makeNoteLabel("記住你按下鍵盤按鍵的微小飄移習慣，只存在本機"))
        addRow(title: "語言模型選字", control: rerankSwitch,
               note: makeNoteLabel("依前文用神經語言模型重排候選，只在本機運算"))
        addRow(title: "打字紀錄", accessories: [copyLogButton, clearLogButton], control: typingLogSwitch,
               note: configureNoteLabel(typingLogUsageLabel))
        addRow(title: "在游標處顯示組字", control: inlineSwitch,
               note: makeNoteLabel("未選字的注音直接放進輸入框，收起鍵盤時原樣留下。若某個 App 輸入異常，可關閉改為在候選列上方顯示注音"))
        addBuildInfoRow()
        applyTheme()
    }

    /// 一列設定：標題列（標題、動作按鈕、右側控制項）＋選用的整行說明＋底部分隔線
    private func addRow(title: String, accessories: [UIView] = [], control: UIView, note: UILabel? = nil) {
        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.font = .systemFont(ofSize: Metrics.titleFontSize, weight: .regular)
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLabels.append(titleLabel)
        control.accessibilityLabel = control.accessibilityLabel ?? title
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        control.setContentHuggingPriority(.required, for: .horizontal)

        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let header = UIStackView(arrangedSubviews: [titleLabel] + accessories + [spacer, control])
        header.axis = .horizontal
        header.alignment = .center
        header.spacing = Metrics.accessorySpacing
        header.setCustomSpacing(Metrics.titleAccessorySpacing, after: titleLabel)
        if let last = accessories.last { header.setCustomSpacing(Metrics.titleAccessorySpacing, after: last) }
        for accessory in accessories {
            accessory.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            accessory.setContentHuggingPriority(.required, for: .horizontal)
        }

        let row = UIView()
        let separator = UIView()
        separators.append(separator)
        for view in [header, separator] as [UIView] + (note.map { [$0] } ?? []) {
            view.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(view)
        }
        var constraints = [
            header.topAnchor.constraint(equalTo: row.topAnchor, constant: Metrics.rowVerticalInset),
            header.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: Metrics.horizontalInset),
            header.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -Metrics.horizontalInset),
            header.heightAnchor.constraint(greaterThanOrEqualToConstant: Metrics.headerMinHeight),
            separator.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: Metrics.horizontalInset),
            separator.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: KeyboardMetrics.hairline)
        ]
        let contentBottom: NSLayoutYAxisAnchor
        if let note {
            constraints += [
                note.topAnchor.constraint(equalTo: header.bottomAnchor, constant: Metrics.noteSpacing),
                note.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: Metrics.horizontalInset),
                note.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -Metrics.horizontalInset)
            ]
            contentBottom = note.bottomAnchor
        } else {
            contentBottom = header.bottomAnchor
        }
        constraints.append(separator.topAnchor.constraint(equalTo: contentBottom, constant: Metrics.rowVerticalInset))
        NSLayoutConstraint.activate(constraints)
        rowsStack.addArrangedSubview(row)
    }

    /// 編譯資訊：時間靠左、commit 靠右，同一行
    private func addBuildInfoRow() {
        buildTimeLabel.text = KeyboardSettings.buildTimeText
        buildCommitLabel.text = KeyboardSettings.buildCommitText
        for label in [buildTimeLabel, buildCommitLabel] {
            label.font = .systemFont(ofSize: Metrics.noteFontSize, weight: .regular)
        }
        buildTimeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        buildCommitLabel.lineBreakMode = .byTruncatingMiddle
        buildCommitLabel.textAlignment = .right
        buildCommitLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let line = UIStackView(arrangedSubviews: [buildTimeLabel, buildCommitLabel])
        line.axis = .horizontal
        line.spacing = Metrics.titleAccessorySpacing
        line.translatesAutoresizingMaskIntoConstraints = false
        let row = UIView()
        row.addSubview(line)
        NSLayoutConstraint.activate([
            line.topAnchor.constraint(equalTo: row.topAnchor, constant: Metrics.buildInfoVerticalInset),
            line.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -Metrics.buildInfoVerticalInset),
            line.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: Metrics.horizontalInset),
            line.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -Metrics.horizontalInset)
        ])
        rowsStack.addArrangedSubview(row)
    }

    private func makeNoteLabel(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        return configureNoteLabel(label)
    }

    private func configureNoteLabel(_ label: UILabel) -> UILabel {
        label.font = .systemFont(ofSize: Metrics.noteFontSize, weight: .regular)
        label.numberOfLines = 0
        noteLabels.append(label)
        return label
    }

    /// 清除需按兩次：第一次改為紅底「確認清除」，3 秒內再按才清除
    private func handleClearTap() {
        if clearConfirmation.tap() {
            clearLogButton.isConfirming = false
            clearLogButton.title = Titles.clearLog
            onClearTypingLog?()
            return
        }
        clearLogButton.isConfirming = true
        clearLogButton.title = Titles.clearLogConfirm
        DispatchQueue.main.asyncAfter(deadline: .now() + Metrics.confirmDuration) { [weak self] in
            guard let self, self.clearConfirmation.expire() else { return }
            self.clearLogButton.isConfirming = false
            self.clearLogButton.title = Titles.clearLog
        }
    }

    /// 重置落點習慣需按兩次：第一次改為紅底「確認重置」，3 秒內再按才重置
    private func handleResetTouchTap() {
        if resetTouchConfirmation.tap() {
            resetTouchButton.isConfirming = false
            onResetTouchAdaptation?()
            resetTouchButton.flash(Titles.resetTouchDone, duration: Metrics.flashDuration, restoring: Titles.resetTouch)
            return
        }
        resetTouchButton.isConfirming = true
        resetTouchButton.title = Titles.resetTouchConfirm
        DispatchQueue.main.asyncAfter(deadline: .now() + Metrics.confirmDuration) { [weak self] in
            guard let self, self.resetTouchConfirmation.expire() else { return }
            self.resetTouchButton.isConfirming = false
            self.resetTouchButton.title = Titles.resetTouch
        }
    }

    /// 複製後短暫顯示結果（例如「已複製」），期間按鈕不接受點擊
    public func flashCopyNeedsFullAccess() {
        flashCopyResult(Titles.copyLogNeedsFullAccess)
    }

    public func flashCopyResult(_ text: String) {
        copyLogButton.flash(text, duration: Metrics.flashDuration, restoring: Titles.copyLog)
    }

    private func applyTheme() {
        backgroundColor = theme.keyboardBackground
        for label in titleLabels { label.textColor = theme.primaryText }
        for label in noteLabels { label.textColor = theme.secondaryText }
        for separator in separators { separator.backgroundColor = theme.separator }
        buildTimeLabel.textColor = theme.secondaryText
        buildCommitLabel.textColor = theme.secondaryText
        themeSelector.apply(theme)
        for toggle in [hapticSwitch, autoCapSwitch, touchSwitch, rerankSwitch, typingLogSwitch, inlineSwitch] {
            toggle.apply(theme)
        }
        for button in [resetTouchButton, copyLogButton, clearLogButton] {
            button.apply(theme)
        }
    }
}

// MARK: - Material 3 Expressive 元件（平面主題）

/// 平面主題的 Material 3 色彩角色，由現有青綠主色延伸
private struct MaterialPalette {
    /// 主色（開關開啟軌道、選取中的按鈕）與其上的文字／圓點
    let primary: UIColor
    let onPrimary: UIColor
    /// 未選取按鈕的色調容器（secondary container）與其上的文字
    let tonal: UIColor
    let onTonal: UIColor
    /// 外框（開關關閉軌道框線與圓點）
    let outline: UIColor
    /// 外框按鈕的框線（Material 3 Expressive 外框按鈕改用較淡的 outline variant）
    let outlineVariant: UIColor
    /// 開關關閉時的軌道底色
    let trackOff: UIColor
    /// 一般按鈕文字
    let onSurface: UIColor
    /// 破壞性動作（重置、清除）二次確認時的實心底與文字
    let error: UIColor
    let onError: UIColor

    static let light = MaterialPalette(
        primary: UIColor(hex: 0x6AB4AC),
        // 依設計稿用白字（對比約 2.4:1，與送出鍵同為使用者偏好）
        onPrimary: UIColor(hex: 0xFFFFFF),
        tonal: UIColor(hex: 0xCDE3DF),
        onTonal: UIColor(hex: 0x22353E),
        outline: UIColor(hex: 0x6F797E),
        outlineVariant: UIColor(hex: 0xA5AEB2),
        trackOff: UIColor(hex: 0xD2D6D9),
        onSurface: UIColor(hex: 0x22353E),
        error: UIColor(hex: 0xBA1A1A),
        onError: UIColor(hex: 0xFFFFFF)
    )

    static let dark = MaterialPalette(
        primary: UIColor(hex: 0x91C9C4),
        onPrimary: UIColor(hex: 0x283237),
        tonal: UIColor(hex: 0x334B48),
        onTonal: UIColor(hex: 0xDBDCDD),
        outline: UIColor(hex: 0x8C9599),
        outlineVariant: UIColor(hex: 0x5A6367),
        trackOff: UIColor(hex: 0x394347),
        onSurface: UIColor(hex: 0xDBDCDD),
        error: UIColor(hex: 0xFFB4AB),
        onError: UIColor(hex: 0x690005)
    )

    static func resolve(_ theme: KeyboardTheme) -> MaterialPalette {
        theme == .dark ? .dark : .light
    }
}

/// Material 3 Expressive 動態：形狀變化用彈簧（fast spatial：阻尼比 0.9、剛性 1400）
private enum MaterialMotion {
    static let springStiffness: CGFloat = 1400.0
    static let springDamping: CGFloat = 67.0
    static let viewSpringDuration: TimeInterval = 0.35
    static let viewSpringBounce: CGFloat = 0.15

    /// 四角各自圓角的路徑；每角都用 addArc，讓不同圓角的路徑元素數一致、可以補間
    static func roundedPath(in rect: CGRect, topLeft: CGFloat, topRight: CGFloat,
                            bottomRight: CGFloat, bottomLeft: CGFloat) -> CGPath {
        let limit = min(rect.width, rect.height) / 2.0
        func clamp(_ radius: CGFloat) -> CGFloat { max(0.01, min(radius, limit)) }
        let (tl, tr, br, bl) = (clamp(topLeft), clamp(topRight), clamp(bottomRight), clamp(bottomLeft))
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX + tl, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY))
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY),
                    tangent2End: CGPoint(x: rect.maxX, y: rect.minY + tr), radius: tr)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - br))
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY),
                    tangent2End: CGPoint(x: rect.maxX - br, y: rect.maxY), radius: br)
        path.addLine(to: CGPoint(x: rect.minX + bl, y: rect.maxY))
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY),
                    tangent2End: CGPoint(x: rect.minX, y: rect.maxY - bl), radius: bl)
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + tl))
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY),
                    tangent2End: CGPoint(x: rect.minX + tl, y: rect.minY), radius: tl)
        path.closeSubpath()
        return path
    }

    static func setPath(_ path: CGPath, on layer: CAShapeLayer, animated: Bool) {
        if animated, let current = layer.presentation()?.path ?? layer.path {
            let spring = CASpringAnimation(keyPath: "path")
            spring.fromValue = current
            spring.toValue = path
            spring.stiffness = springStiffness
            spring.damping = springDamping
            spring.duration = spring.settlingDuration
            layer.add(spring, forKey: "shapeMorph")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.path = path
        CATransaction.commit()
    }
}

/// Material 3 開關：軌道 52×32；關閉為外框軌道＋16pt 圓點，開啟為主色軌道＋24pt 圓點，按住時圓點放大到 28pt
private final class MaterialSwitch: UIControl {
    private enum Metrics {
        static let size = CGSize(width: 52.0, height: 32.0)
        static let outlineWidth: CGFloat = 2.0
        static let thumbOff: CGFloat = 16.0
        static let thumbOn: CGFloat = 24.0
        static let thumbPressed: CGFloat = 28.0
        /// 觸控範圍上下各延伸到 48pt
        static let touchOutset: CGFloat = 8.0
    }

    private let track = UIView()
    private let thumb = UIView()
    private(set) var isOn = false

    var palette: MaterialPalette = .light {
        didSet { updateAppearance(animated: false) }
    }

    override var intrinsicContentSize: CGSize { Metrics.size }

    override var isHighlighted: Bool {
        didSet { if isHighlighted != oldValue { updateAppearance(animated: true) } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        for view in [track, thumb] {
            view.isUserInteractionEnabled = false
            addSubview(view)
        }
        track.layer.cornerCurve = .continuous
        isAccessibilityElement = true
        accessibilityTraits = .toggleButton
        addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.setOn(!self.isOn, animated: true)
            self.sendActions(for: .valueChanged)
        }, for: .touchUpInside)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setOn(_ on: Bool, animated: Bool) {
        guard on != isOn else { return }
        isOn = on
        accessibilityValue = on ? "開啟" : "關閉"
        updateAppearance(animated: animated)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -Metrics.touchOutset / 2.0, dy: -Metrics.touchOutset).contains(point)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        UIView.performWithoutAnimation { updateAppearance(animated: false) }
    }

    private func updateAppearance(animated: Bool) {
        accessibilityValue = isOn ? "開啟" : "關閉"
        track.frame = bounds
        track.layer.cornerRadius = bounds.height / 2.0
        track.layer.borderWidth = isOn ? 0 : Metrics.outlineWidth
        track.layer.borderColor = palette.outline.cgColor
        let diameter = isHighlighted ? Metrics.thumbPressed : (isOn ? Metrics.thumbOn : Metrics.thumbOff)
        // 圓點中心固定在軌道左右兩端的圓心，大小變化時不偏移
        let centerX = isOn ? bounds.width - bounds.height / 2.0 : bounds.height / 2.0
        let changes = {
            self.track.backgroundColor = self.isOn ? self.palette.primary : self.palette.trackOff
            self.thumb.backgroundColor = self.isOn ? self.palette.onPrimary : self.palette.outline
            self.thumb.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
            self.thumb.center = CGPoint(x: centerX, y: self.bounds.midY)
            self.thumb.layer.cornerRadius = diameter / 2.0
        }
        if animated {
            UIView.animate(springDuration: MaterialMotion.viewSpringDuration, bounce: MaterialMotion.viewSpringBounce,
                           options: [.beginFromCurrentState, .allowUserInteraction], animations: changes)
        } else {
            changes()
        }
    }
}

/// Material 3 Expressive 相連按鈕群組（取代分段按鈕）：
/// 各段間隔 2pt，外側圓角全圓、內側 8pt；選取的一段變成全圓膠囊，按住時內側圓角收窄
private final class MaterialButtonGroup: UIControl {
    private enum Metrics {
        static let height: CGFloat = 40.0
        static let gap: CGFloat = 2.0
        static let innerRadius: CGFloat = 8.0
        static let pressedInnerRadius: CGFloat = 4.0
        static let pressedSelectedRadius: CGFloat = 12.0
        static let horizontalPadding: CGFloat = 16.0
        static let fontSize: CGFloat = 15.0
    }

    private final class Segment: UIControl {
        let label = UILabel()
        let shape = CAShapeLayer()
        var isFirst = false
        var isLast = false
        var isSelectedSegment = false
        var palette: MaterialPalette = .light
        private var lastBounds: CGRect = .zero

        override var isHighlighted: Bool {
            didSet { if isHighlighted != oldValue { updateShape(animated: true) } }
        }

        override var intrinsicContentSize: CGSize {
            CGSize(width: ceil(label.intrinsicContentSize.width) + Metrics.horizontalPadding * 2.0, height: Metrics.height)
        }

        override init(frame: CGRect) {
            super.init(frame: frame)
            layer.addSublayer(shape)
            label.font = .systemFont(ofSize: Metrics.fontSize, weight: .medium)
            label.textAlignment = .center
            label.translatesAutoresizingMaskIntoConstraints = false
            label.isUserInteractionEnabled = false
            addSubview(label)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: centerXAnchor),
                label.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])
            isAccessibilityElement = true
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds != lastBounds else { return }
            lastBounds = bounds
            shape.frame = bounds
            updateShape(animated: false)
        }

        func updateShape(animated: Bool) {
            let full = bounds.height / 2.0
            let inner: CGFloat
            if isSelectedSegment {
                inner = isHighlighted ? Metrics.pressedSelectedRadius : full
            } else {
                inner = isHighlighted ? Metrics.pressedInnerRadius : Metrics.innerRadius
            }
            let outer = isSelectedSegment && isHighlighted ? Metrics.pressedSelectedRadius : full
            let left = isFirst ? outer : inner
            let right = isLast ? outer : inner
            let path = MaterialMotion.roundedPath(in: bounds, topLeft: left, topRight: right,
                                                  bottomRight: right, bottomLeft: left)
            MaterialMotion.setPath(path, on: shape, animated: animated)
            if !animated { CATransaction.begin(); CATransaction.setDisableActions(true) }
            shape.fillColor = (isSelectedSegment ? palette.primary : palette.tonal).cgColor
            if !animated { CATransaction.commit() }
            label.textColor = isSelectedSegment ? palette.onPrimary : palette.onTonal
            accessibilityTraits = isSelectedSegment ? [.button, .selected] : .button
        }
    }

    private let stack = UIStackView()
    private var segments: [Segment] = []

    var selectedIndex = 0 {
        didSet { if selectedIndex != oldValue { refresh(animated: true) } }
    }

    var palette: MaterialPalette = .light {
        didSet { refresh(animated: false) }
    }

    init(titles: [String]) {
        super.init(frame: .zero)
        stack.axis = .horizontal
        stack.spacing = Metrics.gap
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        for (index, title) in titles.enumerated() {
            let segment = Segment()
            segment.label.text = title
            segment.accessibilityLabel = title
            segment.isFirst = index == 0
            segment.isLast = index == titles.count - 1
            segment.addAction(UIAction { [weak self] _ in
                guard let self, self.selectedIndex != index else { return }
                self.selectedIndex = index
                self.sendActions(for: .valueChanged)
            }, for: .touchUpInside)
            segments.append(segment)
            stack.addArrangedSubview(segment)
        }
        refresh(animated: false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func refresh(animated: Bool) {
        for (index, segment) in segments.enumerated() {
            segment.isSelectedSegment = index == selectedIndex
            segment.palette = palette
            segment.updateShape(animated: animated)
        }
    }
}

// MARK: - 依主題切換的設定元件

/// 設定開關：平面用 Material 3 開關，iOS 風格用 UISwitch；兩者狀態同步
private final class SettingsSwitch: UIView {
    var onChange: ((Bool) -> Void)?

    private let systemSwitch = UISwitch()
    private let materialSwitch = MaterialSwitch()
    private let stack = UIStackView()

    var isOn: Bool {
        get { systemSwitch.isOn }
        set {
            systemSwitch.isOn = newValue
            materialSwitch.setOn(newValue, animated: false)
        }
    }

    override var accessibilityLabel: String? {
        didSet {
            systemSwitch.accessibilityLabel = accessibilityLabel
            materialSwitch.accessibilityLabel = accessibilityLabel
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.alignment = .center
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        stack.addArrangedSubview(systemSwitch)
        stack.addArrangedSubview(materialSwitch)
        systemSwitch.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.materialSwitch.setOn(self.systemSwitch.isOn, animated: false)
            self.onChange?(self.systemSwitch.isOn)
        }, for: .valueChanged)
        materialSwitch.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.systemSwitch.isOn = self.materialSwitch.isOn
            self.onChange?(self.materialSwitch.isOn)
        }, for: .valueChanged)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func apply(_ theme: KeyboardTheme) {
        let isMaterial = theme.style == .flat
        materialSwitch.isHidden = !isMaterial
        systemSwitch.isHidden = isMaterial
        materialSwitch.palette = MaterialPalette.resolve(theme)
        systemSwitch.onTintColor = theme.accentFill
    }
}

/// 主題選擇：平面用 Material 3 Expressive 相連按鈕群組，iOS 風格用 UISegmentedControl
private final class SettingsSegmentedControl: UIView {
    var onChange: ((Int) -> Void)?

    private let systemControl: UISegmentedControl
    private let materialControl: MaterialButtonGroup
    private let stack = UIStackView()

    var selectedIndex: Int {
        get { systemControl.selectedSegmentIndex }
        set {
            systemControl.selectedSegmentIndex = newValue
            materialControl.selectedIndex = newValue
        }
    }

    override var accessibilityLabel: String? {
        didSet { systemControl.accessibilityLabel = accessibilityLabel }
    }

    init(titles: [String]) {
        systemControl = UISegmentedControl(items: titles)
        materialControl = MaterialButtonGroup(titles: titles)
        super.init(frame: .zero)
        systemControl.selectedSegmentIndex = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.alignment = .center
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        stack.addArrangedSubview(systemControl)
        stack.addArrangedSubview(materialControl)
        systemControl.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.materialControl.selectedIndex = self.systemControl.selectedSegmentIndex
            self.onChange?(self.systemControl.selectedSegmentIndex)
        }, for: .valueChanged)
        materialControl.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.systemControl.selectedSegmentIndex = self.materialControl.selectedIndex
            self.onChange?(self.materialControl.selectedIndex)
        }, for: .valueChanged)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func apply(_ theme: KeyboardTheme) {
        let isMaterial = theme.style == .flat
        materialControl.isHidden = !isMaterial
        systemControl.isHidden = isMaterial
        materialControl.palette = MaterialPalette.resolve(theme)
    }
}

/// 設定列（與符號面板「最近使用」清除鈕）的動作按鈕：
/// - 平面：Material 3 Expressive 按鈕（高 40pt、全圓膠囊，按住時圓角收成 8pt 並加深狀態層）。
///   一律為外框按鈕（淡框線），設定面板的重置／清除另加前置圖示；
///   精簡尺寸的破壞性動作（最近使用「清除」）為紅字
/// - iOS 風格：系統常見的灰底膠囊按鈕（高 34pt，按住時底色加深）
/// - 精簡尺寸（放在 44pt 高的頂部列）：兩種風格皆高 32pt
/// 寬度固定為所有可能文字中最寬者，切換「已複製」等文字時外框不伸縮；
/// 需二次確認時（`isConfirming`）改為紅底實心，提示危險動作。
final class SettingsActionButton: UIControl {
    private enum Metrics {
        static let materialHeight: CGFloat = 40.0
        static let plainHeight: CGFloat = 34.0
        static let compactHeight: CGFloat = 32.0
        static let materialPadding: CGFloat = 16.0
        static let plainPadding: CGFloat = 12.0
        static let pressedRadius: CGFloat = 8.0
        static let outlineWidth: CGFloat = 1.0
        static let fontSize: CGFloat = 15.0
        /// 前置圖示與文字的間距（圖示大小同字級）
        static let iconSpacing: CGFloat = 6.0
        /// 按住時的狀態層（文字色疊在底上）
        static let stateLayerAlpha: CGFloat = 0.16
        /// 輕點也至少維持這麼久的按下樣式，避免一閃即逝
        static let minimumPressDuration: TimeInterval = 0.15
    }

    private let label = UILabel()
    /// 前置圖示（僅平面主題顯示）
    private let iconView = UIImageView()
    private let content = UIStackView()
    private let shape = CAShapeLayer()
    private let isDestructive: Bool
    /// 計算固定寬度用：這顆按鈕可能出現的所有文字
    private let possibleTitles: [String]
    private let isCompact: Bool
    private var isMaterial = true
    private var theme: KeyboardTheme = .light
    private var lastBounds: CGRect = .zero
    private var pressStart: Date?
    /// 顯示中的樣式是否為按下（輕點時會比實際觸控多維持一下）
    private var showsPressed = false
    private var flashGeneration = 0

    var title: String {
        get { label.text ?? "" }
        set {
            label.text = newValue
            accessibilityLabel = newValue
        }
    }

    /// 等待第二次點擊確認中：紅底實心
    var isConfirming = false {
        didSet { if isConfirming != oldValue { refresh(animated: true) } }
    }

    override var intrinsicContentSize: CGSize {
        let font = label.font ?? .systemFont(ofSize: Metrics.fontSize)
        let widest = possibleTitles.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let padding = isMaterial ? Metrics.materialPadding : Metrics.plainPadding
        let height = isCompact ? Metrics.compactHeight : (isMaterial ? Metrics.materialHeight : Metrics.plainHeight)
        let iconWidth = iconView.isHidden ? 0 : ceil(iconView.intrinsicContentSize.width) + Metrics.iconSpacing
        return CGSize(width: ceil(widest) + iconWidth + padding * 2.0, height: height)
    }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            if isHighlighted {
                pressStart = Date()
                setShowsPressed(true)
            } else {
                let elapsed = pressStart.map { Date().timeIntervalSince($0) } ?? Metrics.minimumPressDuration
                let remaining = max(0, Metrics.minimumPressDuration - elapsed)
                DispatchQueue.main.asyncAfter(deadline: .now() + remaining) { [weak self] in
                    guard let self, !self.isHighlighted else { return }
                    self.setShowsPressed(false)
                }
            }
        }
    }

    init(titles: [String], isDestructive: Bool, isCompact: Bool = false, systemImage: String? = nil) {
        self.isDestructive = isDestructive
        self.possibleTitles = titles
        self.isCompact = isCompact
        super.init(frame: .zero)
        layer.addSublayer(shape)
        label.font = .systemFont(ofSize: Metrics.fontSize, weight: .medium)
        if let systemImage {
            iconView.image = UIImage(systemName: systemImage,
                                     withConfiguration: UIImage.SymbolConfiguration(pointSize: Metrics.fontSize, weight: .medium))
        }
        iconView.contentMode = .center
        iconView.isHidden = true
        content.axis = .horizontal
        content.alignment = .center
        content.spacing = Metrics.iconSpacing
        content.isUserInteractionEnabled = false
        content.translatesAutoresizingMaskIntoConstraints = false
        content.addArrangedSubview(iconView)
        content.addArrangedSubview(label)
        addSubview(content)
        NSLayoutConstraint.activate([
            content.centerXAnchor.constraint(equalTo: centerXAnchor),
            content.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
        title = titles.first ?? ""
        // 底色是系統動態色、轉成 CGColor 後不會自動跟著深淺色／增強對比變，要重算
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (self: SettingsActionButton, _: UITraitCollection) in
            self.refresh(animated: false)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 短暫顯示結果文字（例如「已複製」），期間不接受點擊，時間到恢復原文字
    func flash(_ text: String, duration: TimeInterval, restoring original: String) {
        flashGeneration += 1
        let generation = flashGeneration
        title = text
        isUserInteractionEnabled = false
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            guard let self, self.flashGeneration == generation else { return }
            self.title = original
            self.isUserInteractionEnabled = true
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds != lastBounds else { return }
        lastBounds = bounds
        // 尺寸變動不做隱式動畫（否則外框會慢半拍伸縮）
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.frame = bounds
        CATransaction.commit()
        refresh(animated: false)
    }

    func apply(_ theme: KeyboardTheme) {
        self.theme = theme
        isMaterial = theme.style == .flat
        // 前置圖示只在平面（Material 3）顯示；iOS 風格維持純文字
        iconView.isHidden = !(isMaterial && iconView.image != nil)
        invalidateIntrinsicContentSize()
        refresh(animated: false)
    }

    private func setShowsPressed(_ pressed: Bool) {
        guard pressed != showsPressed else { return }
        showsPressed = pressed
        refresh(animated: true)
    }

    private func refresh(animated: Bool) {
        let palette = MaterialPalette.resolve(theme)
        let textColor: UIColor
        let fill: UIColor
        var stroke: UIColor?
        let rect: CGRect
        let radius: CGFloat
        if isMaterial {
            // 線寬一半內縮，外框不被裁切
            rect = bounds.insetBy(dx: Metrics.outlineWidth / 2.0, dy: Metrics.outlineWidth / 2.0)
            radius = showsPressed ? Metrics.pressedRadius : rect.height / 2.0
            if isConfirming {
                textColor = palette.onError
                fill = showsPressed ? palette.error.blended(with: palette.onError, fraction: Metrics.stateLayerAlpha) : palette.error
            } else {
                // 淡框線；只有精簡尺寸的破壞性動作（最近使用「清除」）用紅字
                textColor = isDestructive && isCompact ? palette.error : palette.onSurface
                fill = showsPressed ? textColor.withAlphaComponent(Metrics.stateLayerAlpha) : .clear
                stroke = palette.outlineVariant
            }
        } else {
            rect = bounds
            radius = rect.height / 2.0
            if isConfirming {
                textColor = .white
                fill = UIColor.systemRed.withAlphaComponent(showsPressed ? 0.75 : 1.0)
            } else {
                textColor = isDestructive ? .systemRed : theme.accentFill
                fill = showsPressed ? UIColor.systemFill : UIColor.secondarySystemFill
            }
        }
        label.textColor = textColor
        iconView.tintColor = textColor
        let path = MaterialMotion.roundedPath(in: rect, topLeft: radius, topRight: radius,
                                              bottomRight: radius, bottomLeft: radius)
        MaterialMotion.setPath(path, on: shape, animated: animated && isMaterial)
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        shape.fillColor = fill.resolvedColor(with: traitCollection).cgColor
        shape.strokeColor = stroke?.cgColor
        shape.lineWidth = stroke == nil ? 0 : Metrics.outlineWidth
        CATransaction.commit()
    }
}

private extension UIColor {
    /// 依比例混入另一色（狀態層疊色用）
    func blended(with other: UIColor, fraction: CGFloat) -> UIColor {
        var (r1, g1, b1, a1): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        var (r2, g2, b2, a2): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        other.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        let t = max(0, min(1, fraction))
        return UIColor(red: r1 + (r2 - r1) * t, green: g1 + (g2 - g1) * t,
                       blue: b1 + (b2 - b1) * t, alpha: a1 + (a2 - a1) * t)
    }
}
#endif

#if DEBUG
extension KeyboardSettingsPanelView {
    /// 截圖用：捲到最底部
    func debugScrollToBottom() {
        layoutIfNeeded()
        let bottom = max(0, scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom)
        scrollView.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
    }
}
#endif
