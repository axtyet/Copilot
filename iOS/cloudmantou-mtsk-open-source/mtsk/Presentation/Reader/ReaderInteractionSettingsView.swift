import Foundation
import SwiftUI

/// 长按选字开关的统一存储键与试用版旧键一次性迁移工具。
public enum ReaderLongPressSelectionPreference {
    /// 与阅读引擎（`MTSKReadPageViewController` / `MTSKReadScrollContainer`）及备份白名单一致的唯一生效键。
    public static let storageKey = "tr_useLongPress"
    /// 试用版交互面板曾误写入的旧键，仅用于一次性迁移后清理，避免后续分叉。
    public static let legacyTrialStorageKey = "reader.interaction.longPressSelectText"
    /// 保持既有 UI 与无障碍测试兼容的开关标识符。
    public static let toggleAccessibilityIdentifier = "reader.interaction.longPressSelectText"

    public static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: storageKey) as? Bool ?? true
    }

    /// 一次性将试用版写入的 `reader.interaction.longPressSelectText` 合并回 `tr_useLongPress` 并删除试用键。
    /// - Returns: 本次调用是否检测到并清理了试用键。
    @discardableResult
    public static func migrateLegacyTrialKeyIfNeeded(defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: legacyTrialStorageKey) != nil else {
            return false
        }
        if let trialValue = defaults.object(forKey: legacyTrialStorageKey) as? Bool {
            let existingCanonical = defaults.object(forKey: storageKey) as? Bool
            if existingCanonical == nil || existingCanonical != trialValue {
                defaults.set(trialValue, forKey: storageKey)
            }
        }
        defaults.removeObject(forKey: legacyTrialStorageKey)
        return true
    }
}

/// 交互面板与交互设置页共用的右上角「？」菜单：聚合阅读手势说明与「显示阅读提示按钮」开关。
struct ReaderInteractionHelpMenu: View {
    enum ChromeStyle {
        case readerChrome
        case navigationBar
    }

    var chromeStyle: ChromeStyle = .readerChrome
    var onShowTutorial: () -> Void

    @AppStorage(ReaderPreferencesStore.readerTutorialNeverShowKey) private var hidesReaderTutorial = false

    var body: some View {
        Menu {
            Button {
                AppHaptics.light()
                onShowTutorial()
            } label: {
                Label("阅读手势说明", systemImage: "hand.tap")
            }

            Button {
                AppHaptics.light()
                hidesReaderTutorial.toggle()
            } label: {
                Label(
                    "显示阅读提示按钮",
                    systemImage: !hidesReaderTutorial ? "checkmark.circle.fill" : "circle"
                )
            }
        } label: {
            Group {
                switch chromeStyle {
                case .readerChrome:
                    if AppSkinLayout.active.readerChrome.isInk {
                        Image(systemName: "questionmark")
                            .appChromeFont(size: 12, weight: .bold)
                            .foregroundStyle(InkReader.secondary)
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(InkReader.fillStrong))
                            .frame(width: 40, height: 40)
                            .contentShape(Rectangle())
                    } else {
                        Image(systemName: "questionmark.circle")
                            .appChromeFont(size: 16, weight: .medium)
                            .foregroundStyle(ReadingChromeStyle.onChrome(0.76))
                            .frame(width: 40, height: 44)
                            .contentShape(Rectangle())
                    }
                case .navigationBar:
                    Image(systemName: "questionmark.circle")
                        .font(.system(size: 17, weight: .regular))
                }
            }
        }
        .accessibilityLabel("阅读手势说明与提示开关")
        .accessibilityIdentifier("reader.interaction.helpMenu")
    }
}

private struct ReaderInteractionPalette {
    let accent: Color
    let toggleTint: Color?
    let primary: Color
    let secondary: Color
    let tertiary: Color
    let tileFill: Color
    let tileAccentFill: Color
    let cardSurface: Color
    let hairline: Color

    static func resolve(_ style: ReaderSwipeGestureSettingsSection.PresentationStyle) -> Self {
        switch style {
        case .readerChrome:
            let isInk = AppSkinLayout.active.readerSettings.isInk
            let accent = isInk ? InkReader.accent : ReaderSettingsStyle.accent
            return Self(
                accent: accent,
                toggleTint: accent,
                primary: isInk ? InkReader.text : ReadingChromeStyle.onChrome(0.92),
                secondary: isInk ? InkReader.secondary : ReadingChromeStyle.onChrome(0.56),
                tertiary: isInk ? InkReader.tertiary : ReadingChromeStyle.onChrome(0.40),
                tileFill: isInk ? InkReader.fill : ReadingChromeStyle.wellFill,
                tileAccentFill: isInk ? InkReader.accentSoft.opacity(0.62) : ReaderSettingsStyle.accent.opacity(0.14),
                cardSurface: .clear,
                hairline: isInk ? InkReader.hairline : ReadingChromeStyle.hairline
            )
        case .formPage:
            let accent = AppPalette.interactiveAccent
            return Self(
                accent: accent,
                toggleTint: AppPalette.controlTint,
                primary: InkPaper.primaryText,
                secondary: InkPaper.secondaryText,
                tertiary: InkPaper.tertiaryText,
                tileFill: InkPaper.fieldFill,
                tileAccentFill: accent.opacity(0.14),
                cardSurface: InkPaper.cardSurface,
                hairline: InkPaper.separator
            )
        }
    }
}

private struct ReaderSwipeHintToggle: View {
    @Binding var isOn: Bool
    let palette: ReaderInteractionPalette

    var body: some View {
        Toggle(isOn: $isOn) {
            Text("滑动时显示提示")
                .appChromeFont(size: 15, weight: .regular)
                .foregroundStyle(palette.primary)
        }
        .toggleStyle(.switch)
        .tint(palette.toggleTint)
        .accessibilityIdentifier("reader.swipeGesture.showHint")
    }
}

/// 四向滑动手势配置区块：文本阅读器交互面板、漫画设置面板与设置页共用同一套四格直选控件与提示开关。
struct ReaderSwipeGestureSettingsSection: View {
    enum PresentationStyle {
        case readerChrome
        case formPage
    }

    let scope: ReaderSwipeGestureStorageScope
    var style: PresentationStyle = .readerChrome
    var title: String = "滑动"
    let availableActions: [ReaderSwipeGestureAction]
    var conflictNotice: (ReaderSwipeGestureConfiguration) -> String? = { _ in nil }
    var showsChromeDefaultExitNotice: Bool = true
    var showsHintToggle: Bool = true

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.windowMetrics) private var windowMetrics

    @AppStorage private var upActionRaw: String
    @AppStorage private var downActionRaw: String
    @AppStorage private var leftActionRaw: String
    @AppStorage private var rightActionRaw: String
    @AppStorage(ReaderSwipeGestureConfiguration.hintEnabledStorageKey) private var showSwipeHint = true

    init(
        scope: ReaderSwipeGestureStorageScope = .reader,
        style: PresentationStyle = .readerChrome,
        title: String = "滑动",
        availableActions: [ReaderSwipeGestureAction],
        conflictNotice: @escaping (ReaderSwipeGestureConfiguration) -> String? = { _ in nil },
        showsChromeDefaultExitNotice: Bool = true,
        showsHintToggle: Bool = true
    ) {
        self.scope = scope
        self.style = style
        self.title = title
        self.availableActions = availableActions
        self.conflictNotice = conflictNotice
        self.showsChromeDefaultExitNotice = showsChromeDefaultExitNotice
        self.showsHintToggle = showsHintToggle
        _upActionRaw = AppStorage(
            wrappedValue: ReaderSwipeGestureAction.none.rawValue,
            ReaderSwipeDirection.up.storageKey(for: scope)
        )
        _downActionRaw = AppStorage(
            wrappedValue: ReaderSwipeGestureAction.none.rawValue,
            ReaderSwipeDirection.down.storageKey(for: scope)
        )
        _leftActionRaw = AppStorage(
            wrappedValue: ReaderSwipeGestureAction.none.rawValue,
            ReaderSwipeDirection.left.storageKey(for: scope)
        )
        _rightActionRaw = AppStorage(
            wrappedValue: ReaderSwipeGestureAction.none.rawValue,
            ReaderSwipeDirection.right.storageKey(for: scope)
        )
    }

    private var supportedActionSet: Set<ReaderSwipeGestureAction> {
        Set(availableActions)
    }

    private var currentConfiguration: ReaderSwipeGestureConfiguration {
        ReaderSwipeGestureConfiguration(
            up: ReaderSwipeGestureConfiguration.resolvedAction(from: upActionRaw),
            down: ReaderSwipeGestureConfiguration.resolvedAction(from: downActionRaw),
            left: ReaderSwipeGestureConfiguration.resolvedAction(from: leftActionRaw),
            right: ReaderSwipeGestureConfiguration.resolvedAction(from: rightActionRaw)
        )
    }

    private var hasAnySwipeBinding: Bool {
        currentConfiguration.hasAnyAction
    }

    private var resolvedConflictNotice: String? {
        conflictNotice(currentConfiguration)
    }

    private var usesSingleColumnGrid: Bool {
        dynamicTypeSize.isAccessibilitySize || windowMetrics.width < 340
    }

    private var idPrefix: String { scope.rawValue }
    private var palette: ReaderInteractionPalette { .resolve(style) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .appChromeFont(size: 13, weight: .semibold)
                    .foregroundStyle(palette.secondary)

                Spacer(minLength: 8)

                Button {
                    guard hasAnySwipeBinding else { return }
                    AppHaptics.light()
                    upActionRaw = ReaderSwipeGestureAction.none.rawValue
                    downActionRaw = ReaderSwipeGestureAction.none.rawValue
                    leftActionRaw = ReaderSwipeGestureAction.none.rawValue
                    rightActionRaw = ReaderSwipeGestureAction.none.rawValue
                } label: {
                    Text("恢复默认")
                        .appChromeFont(size: 13, weight: .medium)
                        .foregroundStyle(hasAnySwipeBinding ? palette.accent : palette.tertiary)
                        .frame(minHeight: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!hasAnySwipeBinding)
                .accessibilityIdentifier("\(idPrefix).reset")
            }

            let columns = usesSingleColumnGrid
                ? [GridItem(.flexible(), spacing: 8)]
                : [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

            LazyVGrid(columns: columns, spacing: 8) {
                swipeDirectionTile(direction: .up, binding: $upActionRaw)
                swipeDirectionTile(direction: .down, binding: $downActionRaw)
                swipeDirectionTile(direction: .left, binding: $leftActionRaw)
                swipeDirectionTile(direction: .right, binding: $rightActionRaw)
            }

            if let resolvedConflictNotice {
                Text(resolvedConflictNotice)
                    .appChromeFont(size: 12)
                    .foregroundStyle(palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("\(idPrefix).conflictNotice")
            }

            if showsChromeDefaultExitNotice, supportedActionSet.contains(.exitReader) {
                Text("工具栏收起时生效；工具栏展开时右滑默认退出阅读。")
                    .appChromeFont(size: 12)
                    .foregroundStyle(palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("\(idPrefix).chromeDefaultExitNotice")
            }

            if showsHintToggle {
                ReaderSwipeHintToggle(isOn: $showSwipeHint, palette: palette)
                    .padding(.top, 2)
            }
        }
        .padding(.horizontal, style == .formPage ? 16 : AppSpacing.large)
        .padding(.vertical, style == .formPage ? 14 : 12)
        .background(
            Group {
                if style == .formPage {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(palette.cardSurface)
                }
            }
        )
        .onAppear {
            normalizeLegacyStoredValues()
        }
    }

    @ViewBuilder
    private func swipeDirectionTile(
        direction: ReaderSwipeDirection,
        binding: Binding<String>
    ) -> some View {
        let selected = ReaderSwipeGestureConfiguration.resolvedAction(from: binding.wrappedValue)
        let isUnsupportedInCurrentContext = selected != .none && !supportedActionSet.contains(selected)
        let isCustomActive = selected != .none && !isUnsupportedInCurrentContext
        let displayActionText = isUnsupportedInCurrentContext ? "仅在线" : selected.shortTitle

        Menu {
            ForEach(availableActions) { action in
                Toggle(isOn: .radio(isOn: !isUnsupportedInCurrentContext && selected == action) {
                    guard binding.wrappedValue != action.rawValue else { return }
                    AppHaptics.light()
                    binding.wrappedValue = action.rawValue
                }) {
                    Text(action.shortTitle)
                }
            }
        } label: {
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: direction.arrowSystemImage)
                        .font(.system(size: 12, weight: .semibold))
                    Text(direction.dragVerb)
                        .appChromeFont(size: 13.5, weight: .medium)
                        .lineLimit(1)
                }
                .foregroundStyle(isCustomActive ? palette.primary : palette.secondary)
                .fixedSize(horizontal: true, vertical: false)

                Spacer(minLength: 4)

                HStack(spacing: 3) {
                    Text(displayActionText)
                        .appChromeFont(size: 13.5, weight: isCustomActive ? .semibold : .regular)
                        .foregroundStyle(isCustomActive ? palette.accent : palette.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(isCustomActive ? palette.accent.opacity(0.8) : palette.tertiary)
                }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isCustomActive ? palette.tileAccentFill : palette.tileFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isCustomActive ? palette.accent.opacity(0.32) : Color.clear, lineWidth: 0.8)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(direction.dragVerb)，\(displayActionText)")
        .accessibilityIdentifier("\(idPrefix).\(direction.rawValue)")
    }

    private func normalizeLegacyStoredValues() {
        let bindings: [Binding<String>] = [$upActionRaw, $downActionRaw, $leftActionRaw, $rightActionRaw]
        for binding in bindings {
            let resolved = ReaderSwipeGestureConfiguration.resolvedAction(from: binding.wrappedValue).rawValue
            if binding.wrappedValue != resolved {
                binding.wrappedValue = resolved
            }
        }
    }
}

/// 统一的阅读交互面板内容：在线阅读器底部面板、本地阅读器底部面板与「我的 → 阅读设置 → 阅读交互」共用同一组控件。
struct ReaderInteractionPanelView: View {
    enum PresentationStyle {
        case readerChrome
        case formPage
    }

    var style: PresentationStyle = .readerChrome
    var allowsSourceSwitch: Bool = true
    var allowsBookmark: Bool = true
    var supportedSelectionItems: Set<ReaderSelectionMenuItem> = Set(ReaderSelectionMenuItem.allCases)
    var isOriginalEPUB: Bool = false
    let onOpenTapZoneEditor: () -> Void
    let onOpenSelectionMenuEditor: () -> Void
    var onShowTutorial: (() -> Void)? = nil
    var swipeSectionTitle: String = "滑动"
    var showsSwipeHintToggle: Bool = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @AppStorage("tr_turnPageType") private var turnPageType = 0
    @AppStorage(ReaderTapZoneConfiguration.key) private var storedTapZones = ReaderTapZoneConfiguration.standard
    @AppStorage(ReaderLongPressSelectionPreference.storageKey) private var longPressSelectText = true
    @AppStorage(ReaderSelectionMenuConfiguration.storageKey) private var storedSelectionMenuJSON = ""

    private var availableActions: [ReaderSwipeGestureAction] {
        ReaderSwipeGestureAction.allCases.filter { action in
            if !allowsSourceSwitch && action == .openSourceSwitch { return false }
            if !allowsBookmark && action == .toggleBookmark { return false }
            return true
        }
    }

    private var supportedActionSet: Set<ReaderSwipeGestureAction> {
        Set(availableActions)
    }

    private var tapZoneStatusText: String {
        let normalized = ReaderTapZoneConfiguration(rawValue: storedTapZones).rawValue
        return normalized == ReaderTapZoneConfiguration.standard ? "默认" : "自定义"
    }

    private var isTapZoneCustomized: Bool {
        ReaderTapZoneConfiguration(rawValue: storedTapZones).rawValue != ReaderTapZoneConfiguration.standard
    }

    private var enabledSelectionMenuCount: Int {
        let config = ReaderSelectionMenuConfiguration.decoded(from: storedSelectionMenuJSON)
        return config.resolvedItems(for: .newSelection, supportedItems: supportedSelectionItems).count
    }

    // MARK: - Style Tokens

    private var palette: ReaderInteractionPalette {
        .resolve(style == .formPage ? .formPage : .readerChrome)
    }

    private var accentColor: Color { palette.accent }
    private var primaryText: Color { palette.primary }
    private var secondaryText: Color { palette.secondary }
    private var tertiaryText: Color { palette.tertiary }
    private var cardSurface: Color { palette.cardSurface }
    private var hairlineColor: Color { palette.hairline }

    var body: some View {
        VStack(alignment: .leading, spacing: style == .formPage ? 16 : 0) {
            if isOriginalEPUB {
                originalEPUBContent
            } else {
                tapAndLongPressSection
                if style == .readerChrome {
                    Rectangle()
                        .fill(hairlineColor)
                        .frame(height: 0.5)
                        .padding(.horizontal, AppSpacing.large)
                }
                ReaderSwipeGestureSettingsSection(
                    scope: .reader,
                    style: style == .formPage ? .formPage : .readerChrome,
                    title: swipeSectionTitle,
                    availableActions: availableActions,
                    conflictNotice: { config in
                        ReaderSwipeGesturePolicy.pagingConflictNotice(
                            configuration: config,
                            supportedActions: supportedActionSet,
                            turnPageType: turnPageType
                        )
                    },
                    showsHintToggle: showsSwipeHintToggle
                )
            }
        }
        .onAppear {
            normalizeLegacyStoredValues()
        }
    }

    // MARK: - Section 2: 点击与长按

    private var tapAndLongPressSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("点击与长按")
                .appChromeFont(size: 13, weight: .semibold)
                .foregroundStyle(secondaryText)
                .padding(.bottom, 6)

            Button {
                AppHaptics.light()
                onOpenTapZoneEditor()
            } label: {
                HStack(spacing: 10) {
                    Text("点击区域")
                        .appChromeFont(size: 15, weight: .regular)
                        .foregroundStyle(primaryText)
                    Spacer(minLength: 8)
                    Text(tapZoneStatusText)
                        .appChromeFont(size: 13.5, weight: isTapZoneCustomized ? .medium : .regular)
                        .foregroundStyle(isTapZoneCustomized ? accentColor : secondaryText)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tertiaryText)
                }
                .frame(minHeight: 46)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("reader.tapZones.settings")

            Rectangle()
                .fill(hairlineColor)
                .frame(height: 0.5)

            Toggle(isOn: Binding(
                get: { longPressSelectText },
                set: { newValue in
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                        longPressSelectText = newValue
                    }
                }
            )) {
                Text("长按选字")
                    .appChromeFont(size: 15, weight: .regular)
                    .foregroundStyle(primaryText)
            }
            .toggleStyle(.switch)
            .tint(palette.toggleTint)
            .frame(minHeight: 46)
            .accessibilityIdentifier(ReaderLongPressSelectionPreference.toggleAccessibilityIdentifier)

            if longPressSelectText {
                Rectangle()
                    .fill(hairlineColor)
                    .frame(height: 0.5)

                Button {
                    AppHaptics.light()
                    onOpenSelectionMenuEditor()
                } label: {
                    HStack(spacing: 10) {
                        Text("选字工具")
                            .appChromeFont(size: 15, weight: .regular)
                            .foregroundStyle(primaryText)
                        Spacer(minLength: 8)
                        Text("已启用 \(enabledSelectionMenuCount) 项")
                            .appChromeFont(size: 13.5)
                            .foregroundStyle(secondaryText)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(tertiaryText)
                    }
                    .frame(minHeight: 46)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("reader.interaction.selectionMenu")
            }
        }
        .padding(.horizontal, style == .formPage ? 16 : AppSpacing.large)
        .padding(.vertical, style == .formPage ? 14 : 12)
        .background(
            Group {
                if style == .formPage {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(cardSurface)
                }
            }
        )
    }

    // MARK: - Original EPUB fallback

    private var originalEPUBContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let onShowTutorial {
                Button {
                    AppHaptics.light()
                    onShowTutorial()
                } label: {
                    HStack {
                        Text("阅读手势说明")
                            .appChromeFont(size: 15, weight: .regular)
                            .foregroundStyle(primaryText)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(tertiaryText)
                    }
                    .frame(minHeight: 46)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("reader.interaction.tutorial")
            }

            Text("原版 EPUB 保留原书手势与排版，不提供自定义滑动与选字工具。")
                .appChromeFont(size: 12.5)
                .foregroundStyle(secondaryText)
        }
        .padding(.horizontal, style == .formPage ? 16 : AppSpacing.large)
        .padding(.vertical, 12)
    }

    private func normalizeLegacyStoredValues() {
        if ReaderLongPressSelectionPreference.migrateLegacyTrialKeyIfNeeded() {
            let migrated = ReaderLongPressSelectionPreference.isEnabled()
            if longPressSelectText != migrated {
                longPressSelectText = migrated
            }
        }
    }
}

/// 「设置 → 阅读交互」独立设置页：统一归组管理文本阅读交互（点击、长按、四向滑动）与漫画阅读四向滑动。
struct ReaderInteractionSettingsPage: View {
    @State private var showsTapZoneEditor = false
    @State private var showsSelectionMenuEditor = false
    @State private var showsTutorialSheet = false
    @State private var tutorialStep = 0

    @AppStorage(ReaderPreferencesStore.readerTutorialNeverShowKey) private var hidesReaderTutorial = false
    @AppStorage(ComicReaderSettings.Key.pageTurn) private var storedComicPageTurn = ComicPageTurnMode.scroll.rawValue
    @AppStorage(ReaderSwipeGestureConfiguration.hintEnabledStorageKey) private var showSwipeHint = true

    private static let tutorialSteps: [(title: String, message: String)] = [
        ("轻点左右翻页，中间呼出菜单", "默认轻点屏幕左侧翻上一页、右侧翻下一页，点击中间区域可展开或收起工具栏；工具栏展开时右滑默认退出阅读。"),
        ("四向滑动可自定义动作", "可在文本阅读与漫画阅读各自的「四向滑动」四格中点选绑定退出阅读、切换书签、打开目录等动作，立即生效。"),
        ("长按正文选字与划线", "开启「长按选字」后，长按正文可划线、写笔记、净化或搜索，工具栏项支持自定义开关与排序。")
    ]

    private var isComicScrollMode: Bool {
        ComicPageTurnPreference(storedMode: storedComicPageTurn, storedReversed: nil).mode.isScroll
    }

    private var formPalette: ReaderInteractionPalette {
        .resolve(.formPage)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    sectionGroupHeader(title: "文本阅读", systemImage: "book")
                    ReaderInteractionPanelView(
                        style: .formPage,
                        allowsSourceSwitch: true,
                        allowsBookmark: true,
                        onOpenTapZoneEditor: { showsTapZoneEditor = true },
                        onOpenSelectionMenuEditor: { showsSelectionMenuEditor = true },
                        onShowTutorial: {
                            tutorialStep = 0
                            showsTutorialSheet = true
                        },
                        swipeSectionTitle: "四向滑动",
                        showsSwipeHintToggle: false
                    )
                }

                VStack(alignment: .leading, spacing: 8) {
                    sectionGroupHeader(title: "漫画阅读", systemImage: "rectangle.split.2x1")
                    ReaderSwipeGestureSettingsSection(
                        scope: .comic,
                        style: .formPage,
                        title: "四向滑动",
                        availableActions: ComicReaderSettings.onlineSwipeActions,
                        conflictNotice: { config in
                            ReaderSwipeGesturePolicy.comicPagingConflictNotice(
                                configuration: config,
                                supportedActions: ReaderSwipeGestureConfiguration.comicOnlineSupportedActions,
                                isScrollMode: isComicScrollMode
                            )
                        },
                        showsHintToggle: false
                    )
                }

                VStack(alignment: .leading, spacing: 8) {
                    sectionGroupHeader(title: "通用", systemImage: nil)
                    sharedSwipeHintCard
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 28)
        }
        .appSettingsSurface()
        .navigationTitle("阅读交互")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                ReaderInteractionHelpMenu(chromeStyle: .navigationBar) {
                    tutorialStep = 0
                    showsTutorialSheet = true
                }
            }
        }
        .sheet(isPresented: $showsTapZoneEditor) {
            ReaderTapZoneEditor()
        }
        .sheet(isPresented: $showsSelectionMenuEditor) {
            CompatibleNavigationRoot {
                ReaderSelectionMenuEditorView(showsDoneButton: true)
            }
        }
        .sheet(isPresented: $showsTutorialSheet) {
            CompatibleNavigationRoot {
                ScrollView {
                    ReaderTutorialCard(
                        step: tutorialStep,
                        totalSteps: Self.tutorialSteps.count,
                        title: Self.tutorialSteps[tutorialStep].title,
                        message: Self.tutorialSteps[tutorialStep].message,
                        illustrationKinds: [.tapZones, .swipeGestures, .longPressSelection],
                        onPrevious: tutorialStep > 0 ? { tutorialStep -= 1 } : nil,
                        onNext: tutorialStep + 1 < Self.tutorialSteps.count ? { tutorialStep += 1 } : nil,
                        onDismiss: { showsTutorialSheet = false },
                        onNeverShowAgain: {
                            hidesReaderTutorial = true
                            showsTutorialSheet = false
                        }
                    )
                    .padding(16)
                }
                .appSettingsSurface()
                .navigationTitle("阅读手势说明")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { showsTutorialSheet = false }
                    }
                }
            }
        }
    }

    private func sectionGroupHeader(title: String, systemImage: String?) -> some View {
        HStack(spacing: 6) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(formPalette.secondary)
                    .accessibilityHidden(true)
            }
            Text(title)
                .appChromeFont(size: 13.5, weight: .semibold)
                .foregroundStyle(formPalette.secondary)
        }
        .padding(.horizontal, 6)
        .accessibilityAddTraits(.isHeader)
    }

    private var sharedSwipeHintCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            ReaderSwipeHintToggle(isOn: $showSwipeHint, palette: formPalette)

            Text("文本阅读与漫画阅读触发自定义四向滑动时共用此提示开关。")
                .appChromeFont(size: 12)
                .foregroundStyle(formPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(formPalette.cardSurface)
        )
    }
}
