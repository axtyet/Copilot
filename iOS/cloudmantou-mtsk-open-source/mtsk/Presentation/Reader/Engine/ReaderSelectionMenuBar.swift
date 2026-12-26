import UIKit

/// 选区与已有划线的浮窗菜单动作。
public enum ReaderSelectionMenuAction: Equatable {
    case readFromHere
    case copy
    case underline
    case share
    case writeNote
    case configureRole
    case lookupDictionary
    case filterContent
    case searchInBook
    case updateAnnotationStyle(id: String, style: BookHighlightStyle, color: BookHighlightColor)
    case deleteAnnotation(id: String)
}

/// 纯几何布局计算：根据选区包围盒与安全区计算深色悬浮菜单的最佳坐标与箭头指向。
public struct ReaderSelectionMenuLayout: Equatable {
    public let frame: CGRect
    public let arrowPointsDown: Bool
    public let arrowCenterX: CGFloat

    public static let arrowHeight: CGFloat = 7
    public static let arrowWidth: CGFloat = 14
    public static let verticalGapAbove: CGFloat = 14
    public static let verticalGapBelow: CGFloat = 16
    public static let horizontalMargin: CGFloat = 12

    public static func compute(
        selectionRect: CGRect,
        menuSize: CGSize,
        containerBounds: CGRect,
        safeAreaInsets: UIEdgeInsets
    ) -> ReaderSelectionMenuLayout {
        let clampedWidth = min(menuSize.width, max(160, containerBounds.width - horizontalMargin * 2))
        let totalHeight = menuSize.height + arrowHeight

        let minX = containerBounds.minX + horizontalMargin
        let maxX = max(minX, containerBounds.maxX - horizontalMargin - clampedWidth)
        let preferredX = selectionRect.midX - clampedWidth / 2
        let originX = min(max(preferredX, minX), maxX)

        let topLimit = containerBounds.minY + safeAreaInsets.top + 10
        let bottomLimit = containerBounds.maxY - safeAreaInsets.bottom - 10

        let aboveY = selectionRect.minY - verticalGapAbove - totalHeight
        let belowY = selectionRect.maxY + verticalGapBelow

        let originY: CGFloat
        let arrowPointsDown: Bool
        if aboveY >= topLimit {
            originY = aboveY
            arrowPointsDown = true
        } else if belowY + totalHeight <= bottomLimit {
            originY = belowY
            arrowPointsDown = false
        } else {
            // 跨整页大段选中时退回安全区顶部或中部边缘，防止菜单被裁出屏幕。
            let topSpace = selectionRect.minY - topLimit
            let bottomSpace = bottomLimit - selectionRect.maxY
            if bottomSpace >= topSpace {
                originY = min(max(topLimit, belowY), max(topLimit, bottomLimit - totalHeight))
                arrowPointsDown = false
            } else {
                originY = topLimit
                arrowPointsDown = false
            }
        }

        let arrowPadding: CGFloat = 18
        let arrowCenterX = min(
            max(selectionRect.midX - originX, arrowPadding),
            max(arrowPadding, clampedWidth - arrowPadding)
        )

        return ReaderSelectionMenuLayout(
            frame: CGRect(x: originX, y: originY, width: clampedWidth, height: totalHeight),
            arrowPointsDown: arrowPointsDown,
            arrowCenterX: arrowCenterX
        )
    }
}

/// 「划线」按钮的菜单衔接结果。
public enum ReaderUnderlineMenuPlan: Equatable {
    /// 同一位置已有划线（且无笔记）：视为取消划线，收起菜单。
    case removeExisting
    /// 保留选区，并把菜单切换为颜色 / 样式条（与点按已有划线时一致）。
    case presentStyle(ReaderTextAnnotationItem)

    public var presentedItem: ReaderTextAnnotationItem? {
        if case .presentStyle(let item) = self { return item }
        return nil
    }
}

/// 纯函数：根据当前选区与引擎内已渲染的划线，决定划线后的菜单行为。
public enum ReaderUnderlineMenuPlanner {
    public static func plan(
        selectedRange: NSRange,
        chapterID: String,
        chapterIndex: Int,
        annotations: [ReaderTextAnnotationItem]
    ) -> ReaderUnderlineMenuPlan {
        let existing = annotations.first { $0.range == selectedRange }
        if let existing, !existing.hasNote {
            return .removeExisting
        }
        return .presentStyle(ReaderTextAnnotationItem(
            id: existing?.id ?? UUID().uuidString,
            chapterID: chapterID,
            chapterIndex: chapterIndex,
            range: selectedRange,
            style: existing?.style ?? .wave,
            color: existing?.color ?? .terracotta,
            hasNote: existing?.hasNote ?? false
        ))
    }
}

/// 支持从按钮上直接起手横向滑动的工具栏滚动容器。
private final class SelectionMenuScrollView: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool {
        true
    }
}

/// 固定图标槽高度与居中对齐的操作按钮，避免不同 SF Symbol 高度差异导致文字基线高低不一。
private final class SelectionMenuActionButton: UIButton {
    let iconSlotView = UIView()
    let iconImageView = UIImageView()
    let captionLabel = UILabel()
    private let contentStack = UIStackView()

    init(title: String, systemImage: String, tintColor: UIColor) {
        super.init(frame: .zero)
        configure(title: title, systemImage: systemImage, tintColor: tintColor)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure(title: "", systemImage: "circle", tintColor: .white)
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric)
    }

    override var isHighlighted: Bool {
        didSet {
            contentStack.alpha = isHighlighted ? 0.55 : 1.0
        }
    }

    private func configure(title: String, systemImage: String, tintColor: UIColor) {
        contentStack.axis = .vertical
        contentStack.alignment = .center
        contentStack.distribution = .fill
        contentStack.spacing = ReaderSelectionMenuMetrics.iconTitleSpacing
        contentStack.isUserInteractionEnabled = false
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        iconSlotView.isUserInteractionEnabled = false
        iconSlotView.translatesAutoresizingMaskIntoConstraints = false

        let symbolConfig = UIImage.SymbolConfiguration(
            pointSize: ReaderSelectionMenuMetrics.iconPointSize,
            weight: .medium
        )
        iconImageView.image = UIImage(systemName: systemImage, withConfiguration: symbolConfig)
        iconImageView.contentMode = .center
        iconImageView.tintColor = tintColor
        iconImageView.translatesAutoresizingMaskIntoConstraints = false
        iconImageView.setContentHuggingPriority(.required, for: .horizontal)
        iconImageView.setContentCompressionResistancePriority(.required, for: .horizontal)

        captionLabel.text = title
        captionLabel.font = .systemFont(ofSize: ReaderSelectionMenuMetrics.titlePointSize, weight: .medium)
        captionLabel.textColor = tintColor
        captionLabel.textAlignment = .center
        captionLabel.numberOfLines = 1
        captionLabel.translatesAutoresizingMaskIntoConstraints = false
        captionLabel.setContentHuggingPriority(.required, for: .horizontal)
        captionLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        captionLabel.setContentHuggingPriority(.required, for: .vertical)
        captionLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        iconSlotView.addSubview(iconImageView)
        contentStack.addArrangedSubview(iconSlotView)
        contentStack.addArrangedSubview(captionLabel)
        addSubview(contentStack)

        let preferredSlotWidth = iconSlotView.widthAnchor.constraint(
            equalToConstant: ReaderSelectionMenuMetrics.iconSlotMinWidth
        )
        preferredSlotWidth.priority = .defaultHigh

        NSLayoutConstraint.activate([
            iconSlotView.heightAnchor.constraint(equalToConstant: ReaderSelectionMenuMetrics.iconSlotHeight),
            iconSlotView.widthAnchor.constraint(greaterThanOrEqualToConstant: ReaderSelectionMenuMetrics.iconSlotMinWidth),
            iconSlotView.widthAnchor.constraint(greaterThanOrEqualTo: iconImageView.widthAnchor),
            preferredSlotWidth,
            iconImageView.centerXAnchor.constraint(equalTo: iconSlotView.centerXAnchor),
            iconImageView.centerYAnchor.constraint(equalTo: iconSlotView.centerYAnchor),
            captionLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: ReaderSelectionMenuMetrics.titleMinHeight),

            contentStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ReaderSelectionMenuMetrics.buttonHorizontalPadding),
            contentStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -ReaderSelectionMenuMetrics.buttonHorizontalPadding),
            contentStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            contentStack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: ReaderSelectionMenuMetrics.buttonVerticalPadding),
            contentStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -ReaderSelectionMenuMetrics.buttonVerticalPadding),
            heightAnchor.constraint(greaterThanOrEqualToConstant: ReaderSelectionMenuMetrics.buttonMinHeight)
        ])
    }
}

/// 仿番茄/起点/微信读书样式的深色悬浮操作条（图标在上 + 文案在下 + 带箭头胶囊背景）。
/// 按钮排布为单行自适应宽度，超出屏幕宽度时支持横向连续滑动，无需箭头翻页。
public final class ReaderSelectionMenuBar: UIView {
    public enum Mode: Equatable {
        case newSelection
        case existingAnnotation(ReaderTextAnnotationItem)
    }

    public var onAction: ((ReaderSelectionMenuAction) -> Void)?

    private var mode: Mode = .newSelection
    private var configuration: ReaderSelectionMenuConfiguration = .default
    private var supportedItems: Set<ReaderSelectionMenuItem> = Set(ReaderSelectionMenuItem.allCases)
    private var currentStyle: BookHighlightStyle = .wave
    private var currentColor: BookHighlightColor = .terracotta
    private var lastAnchorRect: CGRect = .zero

    private let bubbleLayer = CAShapeLayer()
    private let actionsScrollView = SelectionMenuScrollView()
    private let actionsRow = UIStackView()
    private let styleScrollView = SelectionMenuScrollView()
    private let styleRow = UIStackView()
    /// 工具栏拖动隔离手势：落在工具栏内的拖动先由它认领，外层翻页 / 卷页 / 边界拖动 / 返回手势
    /// 都要等它失败后才能识别，避免在工具栏上滑动（包括横向滚动按钮行）时误触发翻页。
    private let pageTurnShieldGesture = UIPanGestureRecognizer()
    /// 已挂上失败依赖的祖先滚动容器 pan（如 UIPageViewController 内部翻页 ScrollView）。
    private var shieldedAncestorPans: [UIPanGestureRecognizer] = []

    /// 供单元测试核验当前渲染按钮标识与滚动能力。
    public var renderedActionIdentifiers: [String] {
        actionsRow.arrangedSubviews.compactMap(\.accessibilityIdentifier)
    }

    public var isActionRowScrollable: Bool {
        actionsScrollView.isScrollEnabled
    }

    public var isStyleRowHidden: Bool {
        styleScrollView.isHidden
    }

    var renderedActionIconFramesInBar: [CGRect] {
        actionsRow.arrangedSubviews.compactMap { view in
            guard let button = view as? SelectionMenuActionButton else { return nil }
            return convert(button.iconSlotView.bounds, from: button.iconSlotView)
        }
    }

    var renderedActionLabelFramesInBar: [CGRect] {
        actionsRow.arrangedSubviews.compactMap { view in
            guard let button = view as? SelectionMenuActionButton else { return nil }
            return convert(button.captionLabel.bounds, from: button.captionLabel)
        }
    }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        setupView()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupView()
    }

    private func setupView() {
        backgroundColor = .clear
        isOpaque = false

        bubbleLayer.fillColor = UIColor(white: 0.16, alpha: 0.96).cgColor
        bubbleLayer.shadowColor = UIColor.black.cgColor
        bubbleLayer.shadowOpacity = 0.26
        bubbleLayer.shadowRadius = 12
        bubbleLayer.shadowOffset = CGSize(width: 0, height: 4)
        layer.insertSublayer(bubbleLayer, at: 0)

        configureScrollView(actionsScrollView)
        addSubview(actionsScrollView)

        actionsRow.axis = .horizontal
        actionsRow.spacing = 2
        actionsRow.alignment = .center
        actionsRow.distribution = .fill
        actionsScrollView.addSubview(actionsRow)

        configureScrollView(styleScrollView)
        styleScrollView.isHidden = true
        addSubview(styleScrollView)

        styleRow.axis = .horizontal
        styleRow.spacing = 6
        styleRow.alignment = .center
        styleRow.distribution = .fill
        styleScrollView.addSubview(styleRow)

        pageTurnShieldGesture.delegate = self
        // 拖动被隔离手势认领后取消按钮的触摸追踪，避免拖完松手误点按钮；轻点不受影响。
        pageTurnShieldGesture.cancelsTouchesInView = true
        addGestureRecognizer(pageTurnShieldGesture)
    }

    private func configureScrollView(_ scrollView: UIScrollView) {
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = false
        scrollView.alwaysBounceVertical = false
        scrollView.bounces = true
        scrollView.delaysContentTouches = false
        scrollView.canCancelContentTouches = true
        scrollView.clipsToBounds = true
        scrollView.backgroundColor = .clear
    }

    public func present(
        mode: Mode,
        around selectionRect: CGRect,
        in containerView: UIView,
        safeAreaInsets: UIEdgeInsets,
        configuration: ReaderSelectionMenuConfiguration? = nil,
        supportedItems: Set<ReaderSelectionMenuItem> = Set(ReaderSelectionMenuItem.allCases)
    ) {
        self.mode = mode
        self.configuration = configuration ?? ReaderSelectionMenuConfiguration.current()
        self.supportedItems = supportedItems
        self.lastAnchorRect = selectionRect
        if case .existingAnnotation(let item) = mode {
            self.currentStyle = item.style
            self.currentColor = item.color
        }
        rebuildButtons()
        guard !actionsRow.arrangedSubviews.isEmpty || !styleScrollView.isHidden else {
            dismiss()
            return
        }
        if superview !== containerView {
            removeFromSuperview()
            containerView.addSubview(self)
        }
        shieldAncestorScrollViews()
        isHidden = false
        actionsScrollView.setContentOffset(.zero, animated: false)
        styleScrollView.setContentOffset(.zero, animated: false)
        relayout(around: selectionRect, in: containerView, safeAreaInsets: safeAreaInsets)
    }

    public func dismiss() {
        isHidden = true
        removeFromSuperview()
    }

    /// 让工具栏所在视图链上的滚动容器（分页阅读时是 UIPageViewController 内部的翻页 ScrollView）
    /// 拖动前等待隔离手势失败：手指落在工具栏内时，翻页滚动永远拿不到这次拖动。
    private func shieldAncestorScrollViews() {
        var ancestor = superview
        while let current = ancestor {
            if let scrollView = current as? UIScrollView {
                let pan = scrollView.panGestureRecognizer
                if !shieldedAncestorPans.contains(where: { $0 === pan }) {
                    pan.require(toFail: pageTurnShieldGesture)
                    shieldedAncestorPans.append(pan)
                }
            }
            ancestor = current.superview
        }
    }

    private func relayout(
        around selectionRect: CGRect,
        in containerView: UIView,
        safeAreaInsets: UIEdgeInsets
    ) {
        let maxWidth = max(200, containerView.bounds.width - ReaderSelectionMenuLayout.horizontalMargin * 2)
        let horizontalPad: CGFloat = 10
        let verticalPad: CGFloat = 8
        let rowSpacing: CGFloat = 6

        let actionsFitting = actionsRow.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let actionsWidth = ceil(actionsFitting.width)
        let actionsHeight = max(44, ceil(actionsFitting.height))

        let showsStyleRow = !styleScrollView.isHidden
        let styleFitting = showsStyleRow ? styleRow.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize) : .zero
        let styleWidth = showsStyleRow ? ceil(styleFitting.width) : 0
        let styleHeight = showsStyleRow ? max(24, ceil(styleFitting.height)) : 0

        let naturalContentWidth = max(actionsWidth, styleWidth)
        let bubbleWidth = min(maxWidth, max(64, naturalContentWidth + horizontalPad * 2))
        let innerWidth = max(0, bubbleWidth - horizontalPad * 2)
        let contentHeight = actionsHeight + (showsStyleRow ? (rowSpacing + styleHeight) : 0)
        let bubbleSize = CGSize(
            width: bubbleWidth,
            height: contentHeight + verticalPad * 2
        )

        let layout = ReaderSelectionMenuLayout.compute(
            selectionRect: selectionRect,
            menuSize: bubbleSize,
            containerBounds: containerView.bounds,
            safeAreaInsets: safeAreaInsets
        )
        frame = layout.frame
        let topOffset = layout.arrowPointsDown ? verticalPad : (ReaderSelectionMenuLayout.arrowHeight + verticalPad)

        let actionsCanScroll = actionsWidth > innerWidth + 0.5
        actionsScrollView.frame = CGRect(x: horizontalPad, y: topOffset, width: innerWidth, height: actionsHeight)
        let actionsOriginX = actionsCanScroll ? 0 : max(0, floor((innerWidth - actionsWidth) / 2))
        actionsRow.frame = CGRect(x: actionsOriginX, y: 0, width: actionsWidth, height: actionsHeight)
        actionsRow.layoutIfNeeded()
        actionsScrollView.contentSize = CGSize(width: max(innerWidth, actionsWidth), height: actionsHeight)
        actionsScrollView.isScrollEnabled = actionsCanScroll
        actionsScrollView.alwaysBounceHorizontal = actionsCanScroll

        if showsStyleRow {
            let styleY = topOffset + actionsHeight + rowSpacing
            let styleCanScroll = styleWidth > innerWidth + 0.5
            styleScrollView.frame = CGRect(x: horizontalPad, y: styleY, width: innerWidth, height: styleHeight)
            let styleOriginX = styleCanScroll ? 0 : max(0, floor((innerWidth - styleWidth) / 2))
            styleRow.frame = CGRect(x: styleOriginX, y: 0, width: styleWidth, height: styleHeight)
            styleRow.layoutIfNeeded()
            styleScrollView.contentSize = CGSize(width: max(innerWidth, styleWidth), height: styleHeight)
            styleScrollView.isScrollEnabled = styleCanScroll
            styleScrollView.alwaysBounceHorizontal = styleCanScroll
        }

        updateBubblePath(layout: layout)
    }

    private func updateBubblePath(layout: ReaderSelectionMenuLayout) {
        let rect = bounds
        let arrowH = ReaderSelectionMenuLayout.arrowHeight
        let arrowHalfW = ReaderSelectionMenuLayout.arrowWidth / 2
        let radius: CGFloat = 12

        let bodyRect = layout.arrowPointsDown
            ? CGRect(x: 0, y: 0, width: rect.width, height: max(0, rect.height - arrowH))
            : CGRect(x: 0, y: arrowH, width: rect.width, height: max(0, rect.height - arrowH))

        let path = UIBezierPath()
        let left = bodyRect.minX
        let right = bodyRect.maxX
        let top = bodyRect.minY
        let bottom = bodyRect.maxY
        let cx = min(max(layout.arrowCenterX, left + radius + arrowHalfW), right - radius - arrowHalfW)

        path.move(to: CGPoint(x: left + radius, y: top))
        if !layout.arrowPointsDown {
            path.addLine(to: CGPoint(x: cx - arrowHalfW, y: top))
            path.addLine(to: CGPoint(x: cx, y: 0))
            path.addLine(to: CGPoint(x: cx + arrowHalfW, y: top))
        }
        path.addLine(to: CGPoint(x: right - radius, y: top))
        path.addArc(withCenter: CGPoint(x: right - radius, y: top + radius), radius: radius,
                    startAngle: -.pi / 2, endAngle: 0, clockwise: true)
        path.addLine(to: CGPoint(x: right, y: bottom - radius))
        path.addArc(withCenter: CGPoint(x: right - radius, y: bottom - radius), radius: radius,
                    startAngle: 0, endAngle: .pi / 2, clockwise: true)
        if layout.arrowPointsDown {
            path.addLine(to: CGPoint(x: cx + arrowHalfW, y: bottom))
            path.addLine(to: CGPoint(x: cx, y: rect.height))
            path.addLine(to: CGPoint(x: cx - arrowHalfW, y: bottom))
        }
        path.addLine(to: CGPoint(x: left + radius, y: bottom))
        path.addArc(withCenter: CGPoint(x: left + radius, y: bottom - radius), radius: radius,
                    startAngle: .pi / 2, endAngle: .pi, clockwise: true)
        path.addLine(to: CGPoint(x: left, y: top + radius))
        path.addArc(withCenter: CGPoint(x: left + radius, y: top + radius), radius: radius,
                    startAngle: .pi, endAngle: -.pi / 2, clockwise: true)
        path.close()
        bubbleLayer.path = path.cgPath
        bubbleLayer.frame = bounds
    }

    private func rebuildButtons() {
        actionsRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
        styleRow.arrangedSubviews.forEach { $0.removeFromSuperview() }

        let configuredItems = configuration.resolvedItems(for: mode, supportedItems: supportedItems)
        for menuItem in configuredItems {
            actionsRow.addArrangedSubview(makeActionButton(
                title: menuItem.title(for: mode),
                systemImage: menuItem.systemImage,
                identifier: menuItem.accessibilityIdentifier
            ) { [weak self] in
                self?.onAction?(menuItem.menuAction)
            })
        }

        switch mode {
        case .newSelection:
            styleScrollView.isHidden = true

        case .existingAnnotation(let item):
            styleScrollView.isHidden = false
            actionsRow.addArrangedSubview(makeActionButton(
                title: "删划线",
                systemImage: "trash",
                tintColor: UIColor(red: 1.0, green: 0.48, blue: 0.44, alpha: 1.0),
                identifier: "reader.selection.delete"
            ) { [weak self] in
                self?.onAction?(.deleteAnnotation(id: item.id))
            })

            rebuildStyleRow(itemID: item.id)
        }
    }

    private func rebuildStyleRow(itemID: String) {
        let swatchContainer = UIStackView()
        swatchContainer.axis = .horizontal
        swatchContainer.spacing = 7
        swatchContainer.alignment = .center
        for color in BookHighlightColor.allCases {
            let swatch = UIButton(type: .custom)
            swatch.frame = CGRect(x: 0, y: 0, width: 20, height: 20)
            swatch.widthAnchor.constraint(equalToConstant: 20).isActive = true
            swatch.heightAnchor.constraint(equalToConstant: 20).isActive = true
            swatch.layer.cornerRadius = 10
            swatch.backgroundColor = color.strokeUIColor
            swatch.layer.borderWidth = (color == currentColor) ? 2.2 : 1.0
            swatch.layer.borderColor = (color == currentColor ? UIColor.white : UIColor.white.withAlphaComponent(0.3)).cgColor
            swatch.accessibilityLabel = color.title
            swatch.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.currentColor = color
                if case .existingAnnotation(let item) = self.mode {
                    self.mode = .existingAnnotation(ReaderTextAnnotationItem(
                        id: item.id, chapterID: item.chapterID, chapterIndex: item.chapterIndex,
                        range: item.range, style: self.currentStyle, color: color, hasNote: item.hasNote
                    ))
                    self.rebuildButtons()
                    self.actionsRow.layoutIfNeeded()
                    self.styleRow.layoutIfNeeded()
                }
                self.onAction?(.updateAnnotationStyle(id: itemID, style: self.currentStyle, color: color))
            }, for: .touchUpInside)
            swatchContainer.addArrangedSubview(swatch)
        }
        styleRow.addArrangedSubview(swatchContainer)

        let divider = UIView()
        divider.backgroundColor = UIColor.white.withAlphaComponent(0.22)
        divider.widthAnchor.constraint(equalToConstant: 0.5).isActive = true
        divider.heightAnchor.constraint(equalToConstant: 16).isActive = true
        styleRow.addArrangedSubview(divider)

        let styleContainer = UIStackView()
        styleContainer.axis = .horizontal
        styleContainer.spacing = 4
        styleContainer.alignment = .center
        for style in BookHighlightStyle.allCases {
            var config = UIButton.Configuration.plain()
            config.title = style.title
            config.baseForegroundColor = (style == currentStyle) ? .white : UIColor.white.withAlphaComponent(0.68)
            config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6)
            var titleAttr = AttributedString(style.title)
            titleAttr.font = .systemFont(ofSize: 11, weight: style == currentStyle ? .semibold : .regular)
            config.attributedTitle = titleAttr
            let button = UIButton(configuration: config)
            button.backgroundColor = (style == currentStyle) ? UIColor.white.withAlphaComponent(0.18) : .clear
            button.layer.cornerRadius = 6
            button.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.currentStyle = style
                if case .existingAnnotation(let item) = self.mode {
                    self.mode = .existingAnnotation(ReaderTextAnnotationItem(
                        id: item.id, chapterID: item.chapterID, chapterIndex: item.chapterIndex,
                        range: item.range, style: style, color: self.currentColor, hasNote: item.hasNote
                    ))
                    self.rebuildButtons()
                    self.actionsRow.layoutIfNeeded()
                    self.styleRow.layoutIfNeeded()
                }
                self.onAction?(.updateAnnotationStyle(id: itemID, style: style, color: self.currentColor))
            }, for: .touchUpInside)
            styleContainer.addArrangedSubview(button)
        }
        styleRow.addArrangedSubview(styleContainer)
    }

    private func makeActionButton(
        title: String,
        systemImage: String,
        tintColor: UIColor = .white,
        identifier: String,
        action: @escaping () -> Void
    ) -> UIButton {
        let button = SelectionMenuActionButton(
            title: title,
            systemImage: systemImage,
            tintColor: tintColor
        )
        button.accessibilityIdentifier = identifier
        button.accessibilityLabel = title
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return button
    }
}

extension ReaderSelectionMenuBar: UIGestureRecognizerDelegate {
    /// 隔离手势只和工具栏内部的横向滚动同时识别，工具栏自己的滑动不受影响。
    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard gestureRecognizer === pageTurnShieldGesture else { return false }
        return otherGestureRecognizer.view?.isDescendant(of: self) ?? false
    }

    /// 工具栏之外的拖动类手势（翻页 ScrollView、仿真卷页、边界翻页、四向自定义滑动、系统边缘返回）
    /// 都必须先等隔离手势失败；落在工具栏内的滑动由隔离手势认领，不再触发翻页。
    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard gestureRecognizer === pageTurnShieldGesture,
              otherGestureRecognizer !== gestureRecognizer,
              otherGestureRecognizer is UIPanGestureRecognizer else { return false }
        guard let otherView = otherGestureRecognizer.view else { return true }
        return !otherView.isDescendant(of: self)
    }
}
