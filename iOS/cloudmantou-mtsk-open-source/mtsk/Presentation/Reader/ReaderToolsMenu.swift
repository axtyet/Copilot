import SwiftUI
import UniformTypeIdentifiers

/// 在线阅读器「更多」面板的内置功能（定义默认顺序、图标、标题与无障碍标识）。
enum ReaderToolsMenuItem: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
    case refresh
    case search
    case autoRead
    case filter
    case fanjian
    case dialogueHighlight
    case bookDetail
    case exportTXT
    case exportEPUB
    case diagnostics
    // 默认顺序：选字工具在前，其后是重试目录与底部菜单。
    case selectionToolbar
    case retryCatalog
    case bottomMenu
    case addToBookshelf

    var id: String { rawValue }

    var title: String {
        switch self {
        case .autoRead: return String(localized: "自动阅读")
        case .refresh: return "刷新"
        case .search: return "全文搜索"
        case .filter: return "过滤"
        case .fanjian: return "繁简"
        case .dialogueHighlight: return String(localized: "对话高亮")
        case .bookDetail: return String(localized: "书籍详情")
        case .exportTXT: return "TXT"
        case .exportEPUB: return "EPUB"
        case .diagnostics: return "诊断"
        case .bottomMenu: return "底部菜单"
        case .retryCatalog: return "重试目录"
        case .selectionToolbar: return "选字工具"
        case .addToBookshelf: return String(localized: "加入书架")
        }
    }

    var systemImage: String {
        switch self {
        case .autoRead: return "play.circle"
        case .refresh: return "arrow.clockwise"
        case .search: return "text.magnifyingglass"
        case .filter: return "line.3.horizontal.decrease"
        case .fanjian: return "character.book.closed"
        case .dialogueHighlight: return "text.quote"
        case .bookDetail: return "book.closed"
        case .exportTXT: return "doc.text"
        case .exportEPUB: return "book"
        case .diagnostics: return "doc.on.clipboard"
        // 底部三分之一填充的矩形，表示「底部菜单」。
        case .bottomMenu: return "rectangle.bottomthird.inset.filled"
        case .retryCatalog: return "arrow.clockwise.circle"
        case .selectionToolbar: return "text.cursor"
        case .addToBookshelf: return "plus"
        }
    }

    var accessibilityIdentifier: String {
        switch self {
        case .autoRead: return "reader.autoRead.start"
        case .refresh: return "reader.toolsMenu.refresh"
        case .search: return "reader.toolsMenu.search"
        case .filter: return "reader.toolsMenu.filter"
        case .fanjian: return "reader.toolsMenu.fanjian"
        case .dialogueHighlight: return "reader.toolsMenu.dialogueHighlight"
        case .bookDetail: return "reader.toolsMenu.bookDetail"
        case .exportTXT: return "reader.toolsMenu.exportTXT"
        case .exportEPUB: return "reader.toolsMenu.exportEPUB"
        case .diagnostics: return "reader.toolsMenu.diagnostics"
        case .bottomMenu: return "reader.toolsMenu.bottomMenu"
        case .retryCatalog: return "reader.toolsMenu.retryCatalog"
        case .selectionToolbar: return "reader.toolsMenu.selectionToolbar"
        case .addToBookshelf: return "reader.addToBookshelf"
        }
    }

    /// 新中式版本中「底部菜单」并入「自定义菜单」两段中心，「选字工具」由「设置 → 手势」提供，不再在「更多」里重复占用工具位。
    var isUnifiedInCustomMenuHub: Bool {
        self == .bottomMenu || self == .selectionToolbar
    }

    /// 低频导出与维护项，在新中式更多面板里默认折叠收纳，减少视觉负担。
    var isLowFrequencyTool: Bool {
        switch self {
        case .exportTXT, .exportEPUB, .diagnostics, .retryCatalog:
            return true
        default:
            return false
        }
    }

    /// 导出项在列表/卡片中附带更清晰的动词前缀，与 HTML 预览版一致。
    var displayActionTitle: String {
        switch self {
        case .exportTXT: return "导出 TXT"
        case .exportEPUB: return "导出 EPUB"
        default: return title
        }
    }
}

/// 在线阅读器「更多」面板的呈现形态：经典四宫格 / 新中式右上角浮出菜单 / 新中式底部单层抽屉。
enum ReaderToolsPresentationStyle: Equatable {
    case classic
    case inkPopover
    case inkDrawer
}

/// 「更多」面板功能配置：已显示项在前、隐藏项在后，各自保留自定义顺序。
/// 立即写入 UserDefaults，并随设置一起备份与恢复。
struct ReaderToolsMenuConfiguration: Codable, Equatable, Sendable {
    static let storageKey = "reader.toolsMenu.configuration.v1"
    /// 布局版本：v1 旧默认顺序里「底部菜单」在「重试目录」之前；v2 起「重试目录」在前、「底部菜单」在后；
    /// v3 起「选字工具」在「重试目录」前；v4 起「自动阅读」移到「全文搜索」后面。
    static let currentLayoutVersion = 4

    struct Entry: Codable, Equatable, Identifiable, Sendable {
        let item: ReaderToolsMenuItem
        var isEnabled: Bool

        var id: ReaderToolsMenuItem { item }

        init(item: ReaderToolsMenuItem, isEnabled: Bool = true) {
            self.item = item
            self.isEnabled = isEnabled
        }
    }

    private(set) var entries: [Entry]
    private(set) var layoutVersion: Int

    static let `default` = ReaderToolsMenuConfiguration(
        entries: ReaderToolsMenuItem.allCases.map { Entry(item: $0, isEnabled: true) }
    )

    init(entries: [Entry]) {
        self.entries = Self.normalized(entries)
        self.layoutVersion = Self.currentLayoutVersion
    }

    private enum CodingKeys: String, CodingKey {
        case entries
        case layoutVersion
    }

    private struct RawEntry: Decodable {
        let item: String
        let isEnabled: Bool
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let storedVersion = try container.decodeIfPresent(Int.self, forKey: .layoutVersion) ?? 1
        let rawEntries = try container.decodeIfPresent([RawEntry].self, forKey: .entries) ?? []
        let parsed: [Entry] = rawEntries.compactMap { raw in
            guard let item = ReaderToolsMenuItem(rawValue: raw.item) else { return nil }
            return Entry(item: item, isEnabled: raw.isEnabled)
        }
        let normalized = Self.normalized(parsed)
        var migrated = normalized
        if storedVersion < 2 {
            migrated = Self.migratingLegacyBottomMenuOrder(migrated)
        }
        if storedVersion < 3 {
            migrated = Self.migratingSelectionToolbarOrder(migrated)
        }
        if storedVersion < 4 {
            migrated = Self.migratingAutoReadOrder(migrated)
        }
        self.entries = migrated
        self.layoutVersion = Self.currentLayoutVersion
    }

    /// v1 → v2 一次性迁移：旧版保存的顺序里「底部菜单」在「重试目录」之前，
    /// 升级后把「底部菜单」移到「重试目录」后面（仅同一分区内）。
    private static func migratingLegacyBottomMenuOrder(_ entries: [Entry]) -> [Entry] {
        guard let retryIndex = entries.firstIndex(where: { $0.item == .retryCatalog }),
              let bottomIndex = entries.firstIndex(where: { $0.item == .bottomMenu }),
              bottomIndex < retryIndex,
              entries[retryIndex].isEnabled == entries[bottomIndex].isEnabled else { return entries }
        var result = entries
        let bottom = result.remove(at: bottomIndex)
        guard let movedRetryIndex = result.firstIndex(where: { $0.item == .retryCatalog }) else { return entries }
        result.insert(bottom, at: movedRetryIndex + 1)
        return result
    }

    /// v2 → v3 一次性迁移：把「选字工具」移到「重试目录」前面（仅同一分区内）。
    /// 迁移后写入 v3，之后的用户自定义顺序不再改动。
    private static func migratingSelectionToolbarOrder(_ entries: [Entry]) -> [Entry] {
        guard let toolbarIndex = entries.firstIndex(where: { $0.item == .selectionToolbar }),
              let retryIndex = entries.firstIndex(where: { $0.item == .retryCatalog }),
              toolbarIndex > retryIndex,
              entries[retryIndex].isEnabled == entries[toolbarIndex].isEnabled else { return entries }
        var result = entries
        let toolbar = result.remove(at: toolbarIndex)
        guard let movedRetryIndex = result.firstIndex(where: { $0.item == .retryCatalog }) else { return entries }
        result.insert(toolbar, at: movedRetryIndex)
        return result
    }

    /// v3 → v4 一次性迁移：把「自动阅读」移到「全文搜索」后面（仅同一分区内）。
    /// 迁移后写入 v4，之后的用户自定义顺序不再改动。
    private static func migratingAutoReadOrder(_ entries: [Entry]) -> [Entry] {
        guard let readIndex = entries.firstIndex(where: { $0.item == .autoRead }),
              let searchIndex = entries.firstIndex(where: { $0.item == .search }),
              readIndex < searchIndex,
              entries[searchIndex].isEnabled == entries[readIndex].isEnabled else { return entries }
        var result = entries
        let read = result.remove(at: readIndex)
        guard let movedSearchIndex = result.firstIndex(where: { $0.item == .search }) else { return entries }
        result.insert(read, at: movedSearchIndex + 1)
        return result
    }

    /// 保证全部功能完整唯一、已显示项全部排在隐藏项之前；缺失的新功能默认显示在已显示区末尾。
    private static func normalized(_ raw: [Entry]) -> [Entry] {
        var seen = Set<ReaderToolsMenuItem>()
        var enabled: [Entry] = []
        var hidden: [Entry] = []
        for entry in raw where !seen.contains(entry.item) {
            seen.insert(entry.item)
            if entry.isEnabled {
                enabled.append(Entry(item: entry.item, isEnabled: true))
            } else {
                hidden.append(Entry(item: entry.item, isEnabled: false))
            }
        }
        for item in ReaderToolsMenuItem.allCases where !seen.contains(item) {
            enabled.append(Entry(item: item, isEnabled: true))
        }
        return enabled + hidden
    }

    var enabledItems: [ReaderToolsMenuItem] { entries.filter(\.isEnabled).map(\.item) }
    /// 只折叠连续排在末尾的维护操作，用户移到前面的动作保留原位。
    static func presentationGroups(_ items: [ReaderToolsMenuItem])
        -> (primary: [ReaderToolsMenuItem], maintenance: [ReaderToolsMenuItem]) {
        let split = items.lastIndex(where: { !$0.isLowFrequencyTool }).map { $0 + 1 } ?? 0
        return (Array(items.prefix(split)), Array(items.dropFirst(split)))
    }

    var hiddenItems: [ReaderToolsMenuItem] { entries.filter { !$0.isEnabled }.map(\.item) }
    var isDefault: Bool { self == .default }

    func isEnabled(_ item: ReaderToolsMenuItem) -> Bool {
        entries.first(where: { $0.item == item })?.isEnabled ?? true
    }

    /// 显示或隐藏功能：隐藏项追加到候选区末尾，重新显示的项追加到已显示区末尾。
    mutating func setEnabled(_ enabled: Bool, for item: ReaderToolsMenuItem) {
        guard let current = entries.first(where: { $0.item == item }), current.isEnabled != enabled else { return }
        appendToEnd(item, enabled: enabled)
    }

    /// 拖动排序：把 `item` 放到 `target` 之前；目标所在分区决定拖动后立即显示还是隐藏。
    mutating func move(_ item: ReaderToolsMenuItem, before target: ReaderToolsMenuItem) {
        guard item != target,
              let targetEntry = entries.first(where: { $0.item == target }),
              entries.contains(where: { $0.item == item }) else { return }
        entries.removeAll { $0.item == item }
        guard let targetIndex = entries.firstIndex(where: { $0.item == target }) else { return }
        entries.insert(Entry(item: item, isEnabled: targetEntry.isEnabled), at: targetIndex)
    }

    /// 拖动到分区空白处：把 `item` 移到已显示区或候选区末尾。
    mutating func moveToEnd(_ item: ReaderToolsMenuItem, enabled: Bool) {
        guard entries.contains(where: { $0.item == item }) else { return }
        appendToEnd(item, enabled: enabled)
    }

    mutating func resetToDefault() {
        self = .default
    }

    private mutating func appendToEnd(_ item: ReaderToolsMenuItem, enabled: Bool) {
        entries.removeAll { $0.item == item }
        let entry = Entry(item: item, isEnabled: enabled)
        if enabled {
            let index = entries.firstIndex(where: { !$0.isEnabled }) ?? entries.count
            entries.insert(entry, at: index)
        } else {
            entries.append(entry)
        }
    }

    func encodedJSONString() -> String? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decoded(from jsonString: String?) -> Self {
        guard let jsonString,
              let data = jsonString.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(Self.self, from: data) else {
            return .default
        }
        return decoded
    }

    static func current(defaults: UserDefaults = .standard) -> Self {
        decoded(from: defaults.string(forKey: storageKey))
    }

    func save(to defaults: UserDefaults = .standard) {
        if let json = encodedJSONString() {
            defaults.set(json, forKey: Self.storageKey)
        }
    }
}

/// 在线阅读器「更多」面板：按配置的显示项与顺序渲染；
/// 新中式主题支持右上角就近浮出菜单（`.inkPopover`）与底部就近单层抽屉（`.inkDrawer`），
/// 并统一收口至三段式「自定义菜单」中心；经典皮肤保留原有四宫格。
struct ReaderToolsToolbarPanel: View {
    let canStartAutoRead: Bool
    let onAutoRead: () -> Void
    let onRefresh: () -> Void
    let onSearch: () -> Void
    let onFilter: () -> Void
    let onFanjian: () -> Void
    var onDialogueHighlight: (() -> Void)? = nil
    var onOpenBookDetail: (() -> Void)? = nil
    let onExportTXT: () -> Void
    let onExportEPUB: () -> Void
    let onDiagnostics: () -> Void
    let onRetryCatalog: () -> Void
    let onAddToBookshelf: () -> Void
    let isPersistedBookshelfEntry: Bool
    let isAddingToBookshelf: Bool
    let isSwitchingSource: Bool
    var fanjianSummary: String? = nil
    var dialogueHighlightStatus: ReaderDialogueHighlightSettings? = nil
    var allowsDialogueHighlight: Bool = true
    var presentationStyle: ReaderToolsPresentationStyle = .classic
    var onDismiss: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ReaderToolsMenuConfiguration.storageKey) private var storedConfiguration = ""
    @State private var activeManager: ManagerSheet?
    @State private var showsLowFrequencyTools = false

    /// 「更多」面板可弹出的管理页：统一自定义菜单中心（新中式）及经典兼容入口。
    private enum ManagerSheet: String, Identifiable {
        case customMenuHub
        case tools
        case bottomMenu
        case selectionToolbar

        var id: String { rawValue }
    }

    private var configuration: ReaderToolsMenuConfiguration {
        ReaderToolsMenuConfiguration.decoded(from: storedConfiguration)
    }

    private var visibleInkItems: [ReaderToolsMenuItem] {
        configuration.enabledItems.filter { item in
            if item.isUnifiedInCustomMenuHub { return false }
            if item == .dialogueHighlight && onDialogueHighlight == nil { return false }
            if item == .bookDetail && onOpenBookDetail == nil { return false }
            if item == .addToBookshelf && isPersistedBookshelfEntry && onOpenBookDetail != nil { return false }
            return true
        }
    }

    private let classicColumns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 4)
    private let inkDrawerColumns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)

    var body: some View {
        Group {
            switch presentationStyle {
            case .classic:
                classicBody
            case .inkPopover:
                inkPopoverBody
            case .inkDrawer:
                inkDrawerBody
            }
        }
        .sheet(item: $activeManager) { manager in
            Group {
                switch manager {
                case .customMenuHub:
                    ReaderCustomMenuHubSheet(initialTab: .tools)
                case .tools:
                    ReaderToolsMenuManagementSheet()
                case .bottomMenu:
                    ReaderBottomMenuManagementSheet()
                case .selectionToolbar:
                    CompatibleNavigationRoot {
                        ReaderSelectionMenuEditorView(showsDoneButton: true)
                    }
                }
            }
            .preferredColorScheme(colorScheme)
        }
    }

    // MARK: - 新中式右上角浮出菜单（顶部 3 格高频 + 列表 + 折叠导出与维护 + 自定义菜单）

    private var inkPopoverBody: some View {
        let (primary, lowFreq) = ReaderToolsMenuConfiguration.presentationGroups(visibleInkItems)
        let heroItems = Array(primary.prefix(3))
        let listItems = Array(primary.dropFirst(3))

        return Group {
            if #available(iOS 16.0, *) {
                ViewThatFits(in: .vertical) {
                    popoverRows(heroItems: heroItems, listItems: listItems, lowFreq: lowFreq)
                        .fixedSize(horizontal: false, vertical: true)
                    ScrollView {
                        popoverRows(heroItems: heroItems, listItems: listItems, lowFreq: lowFreq)
                    }
                }
            } else {
                ScrollView {
                    popoverRows(heroItems: heroItems, listItems: listItems, lowFreq: lowFreq)
                }
                .frame(maxHeight: 460)
            }
        }
        .frame(width: 248)
        .background(ReaderChromeAppearanceKind.active.usesInkLayout ? InkChrome.paperBar : ReaderSettingsStyle.panelBackground)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(InkReader.hairline, lineWidth: 0.6)
                .allowsHitTesting(false)
        )
        .shadow(color: Color.black.opacity(0.16), radius: 12, x: 0, y: 5)
    }
    private func popoverRows(heroItems: [ReaderToolsMenuItem], listItems: [ReaderToolsMenuItem],
                             lowFreq: [ReaderToolsMenuItem]) -> some View {
        VStack(spacing: 0) {
            if visibleInkItems.isEmpty {
                Text("已隐藏全部功能，可在自定义菜单中重新添加。")
                    .appChromeFont(size: 12)
                    .foregroundStyle(InkReader.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 16)
            } else {
                if !heroItems.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(heroItems) { item in
                            Button {
                                trigger(item)
                            } label: {
                                VStack(spacing: 5) {
                                    Image(systemName: resolvedSystemImage(for: item))
                                        .appChromeFont(size: 17, weight: .medium)
                                    Text(resolvedTitle(for: item))
                                        .appChromeFont(size: 12.5, weight: .medium)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.82)
                                }
                                .foregroundStyle(InkReader.text)
                                .frame(maxWidth: .infinity)
                                .frame(height: 58)
                                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(InkReader.fill))
                                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(InkReaderPressStyle())
                            .disabled(isDisabled(item))
                            .opacity(isDisabled(item) ? 0.38 : 1)
                            .accessibilityIdentifier(item.accessibilityIdentifier)
                        }
                    }
                    .padding(10)
                }

                if !listItems.isEmpty {
                    if !heroItems.isEmpty { popoverDivider }
                    ForEach(Array(listItems.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { popoverDivider }
                        inkListRow(for: item)
                    }
                }

                if !lowFreq.isEmpty {
                    popoverDivider
                    lowFrequencyDisclosureRow(count: lowFreq.count)
                    if showsLowFrequencyTools {
                        ForEach(lowFreq) { item in
                            popoverDivider
                            inkListRow(for: item)
                        }
                    }
                }
            }

            popoverDivider
            Button {
                AppHaptics.light()
                activeManager = .customMenuHub
            } label: {
                HStack(spacing: 8) {
                    Text("自定义菜单")
                        .appChromeFont(size: 14.5, weight: .medium)
                        .foregroundStyle(InkReader.accent)
                    Spacer(minLength: 8)
                    Image(systemName: "slider.horizontal.3")
                        .appChromeFont(size: 14.5, weight: .medium)
                        .foregroundStyle(InkReader.accent)
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 46)
                .contentShape(Rectangle())
            }
            .buttonStyle(InkReaderPressStyle())
            .accessibilityIdentifier("reader.toolsMenu.manage")
        }
    }

    // MARK: - 新中式底部就近抽屉（3 列高频卡 + 折叠导出与维护 + 自定义菜单）

    private var inkDrawerBody: some View {
        let (primary, lowFreq) = ReaderToolsMenuConfiguration.presentationGroups(visibleInkItems)

        return VStack(spacing: 12) {
            if visibleInkItems.isEmpty {
                Text("已隐藏全部功能，可在自定义菜单中重新添加。")
                    .appChromeFont(size: 13)
                    .foregroundStyle(InkReader.secondary)
                    .frame(maxWidth: .infinity, minHeight: 66)
            } else {
                if !primary.isEmpty {
                    LazyVGrid(columns: inkDrawerColumns, spacing: 8) {
                        ForEach(primary) { item in
                            Button {
                                trigger(item)
                            } label: {
                                VStack(spacing: 6) {
                                    Image(systemName: resolvedSystemImage(for: item))
                                        .appChromeFont(size: 19, weight: .medium)
                                        .foregroundStyle(InkReader.text)
                                    Text(resolvedTitle(for: item))
                                        .appChromeFont(size: 13, weight: .medium)
                                        .foregroundStyle(InkReader.text)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.84)
                                }
                                .frame(maxWidth: .infinity)
                                .frame(height: 64)
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(InkReader.fill))
                                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .buttonStyle(InkReaderPressStyle())
                            .disabled(isDisabled(item))
                            .opacity(isDisabled(item) ? 0.38 : 1)
                            .accessibilityIdentifier(item.accessibilityIdentifier)
                        }
                    }
                }

                if !lowFreq.isEmpty {
                    VStack(spacing: 0) {
                        lowFrequencyDisclosureRow(count: lowFreq.count)
                        if showsLowFrequencyTools {
                            ForEach(lowFreq) { item in
                                popoverDivider
                                inkListRow(for: item)
                            }
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(InkReader.fill))
                }
            }

            Button {
                AppHaptics.light()
                activeManager = .customMenuHub
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "slider.horizontal.3")
                        .appChromeFont(size: 14.5, weight: .medium)
                    Text("自定义菜单")
                        .appChromeFont(size: 14.5, weight: .medium)
                }
                .foregroundStyle(InkReader.accent)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 42)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(InkReader.accentSoft))
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(InkReaderPressStyle())
            .accessibilityIdentifier("reader.toolsMenu.manage")
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
    }

    private func inkListRow(for item: ReaderToolsMenuItem) -> some View {
        let subtitle = resolvedSubtitle(for: item)
        return Button {
            trigger(item)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: resolvedSystemImage(for: item))
                    .appChromeFont(size: 15.5, weight: .medium)
                    .foregroundStyle(InkReader.secondary)
                    .frame(width: 22)
                Text(resolvedTitle(for: item))
                    .appChromeFont(size: 14.5, weight: .regular)
                    .foregroundStyle(InkReader.text)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if item == .dialogueHighlight, let dialogueHighlightStatus {
                    ReaderDialogueHighlightStatusBadge(
                        settings: dialogueHighlightStatus,
                        isLocked: !allowsDialogueHighlight
                    )
                } else if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .appChromeFont(size: 12.5, weight: .regular)
                        .foregroundStyle(InkReader.tertiary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(InkReaderPressStyle())
        .disabled(isDisabled(item))
        .opacity(isDisabled(item) ? 0.38 : 1)
        .accessibilityIdentifier(item.accessibilityIdentifier)
    }

    private func resolvedSubtitle(for item: ReaderToolsMenuItem) -> String? {
        switch item {
        case .bookDetail: return String(localized: "查看简介")
        case .fanjian: return fanjianSummary
        default: return nil
        }
    }

    private func lowFrequencyDisclosureRow(count: Int) -> some View {
        Button {
            AppHaptics.light()
            withAnimation(reduceMotion ? nil : AppMotion.fast) {
                showsLowFrequencyTools.toggle()
            }
        } label: {
            HStack(spacing: 6) {
                Text("导出与维护（\(count)）")
                    .appChromeFont(size: 13.5, weight: .medium)
                    .foregroundStyle(InkReader.secondary)
                Spacer(minLength: 8)
                Image(systemName: "chevron.down")
                    .appChromeFont(size: 11.5, weight: .semibold)
                    .foregroundStyle(InkReader.tertiary)
                    .rotationEffect(.degrees(showsLowFrequencyTools ? 180 : 0))
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 42)
            .contentShape(Rectangle())
        }
        .buttonStyle(InkReaderPressStyle())
    }

    private var popoverDivider: some View {
        Rectangle()
            .fill(InkReader.hairline)
            .frame(height: 0.5)
            .padding(.horizontal, 12)
    }

    // MARK: - 经典皮肤四宫格

    private var classicBody: some View {
        // Outer overlay owns the only scroller; this content lays out flat.
        VStack(spacing: 0) {
            let enabledItems = configuration.enabledItems
            if enabledItems.isEmpty {
                Text("已隐藏全部功能，点「管理」可重新显示")
                    .appChromeFont(size: 13)
                    .foregroundStyle(ReadingChromeStyle.onChrome(0.56))
                    .frame(maxWidth: .infinity, minHeight: 66)
            } else {
                LazyVGrid(columns: classicColumns, spacing: 0) {
                    ForEach(enabledItems) { item in
                        actionButton(for: item)
                    }
                }
                .padding(.vertical, AppSpacing.small)
            }

            ReaderToolbarTextButton(title: "管理", isSelected: false) {
                AppHaptics.light()
                activeManager = .tools
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .accessibilityIdentifier("reader.toolsMenu.manage")
        }
        .frame(maxWidth: .infinity)
        .background(ReaderSettingsStyle.panelBackground)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(ReadingChromeStyle.wellFill)
                .frame(height: 1)
        }
    }

    private func trigger(_ item: ReaderToolsMenuItem, usesClassicManagers: Bool = false) {
        if !usesClassicManagers {
            AppHaptics.light()
        }
        switch item {
        case .autoRead:
            onDismiss?()
            onAutoRead()
        case .refresh:
            onDismiss?()
            onRefresh()
        case .search:
            onDismiss?()
            onSearch()
        case .filter:
            onDismiss?()
            onFilter()
        case .fanjian:
            onDismiss?()
            onFanjian()
        case .dialogueHighlight:
            onDialogueHighlight?()
        case .bookDetail:
            onDismiss?()
            onOpenBookDetail?()
        case .exportTXT:
            onDismiss?()
            onExportTXT()
        case .exportEPUB:
            onDismiss?()
            onExportEPUB()
        case .diagnostics:
            onDismiss?()
            onDiagnostics()
        case .bottomMenu:
            if usesClassicManagers { AppHaptics.light() }
            activeManager = usesClassicManagers ? .bottomMenu : .customMenuHub
        case .retryCatalog:
            onDismiss?()
            onRetryCatalog()
        case .selectionToolbar:
            if usesClassicManagers { AppHaptics.light() }
            activeManager = .selectionToolbar
        case .addToBookshelf:
            onDismiss?()
            onAddToBookshelf()
        }
    }

    private func isDisabled(_ item: ReaderToolsMenuItem) -> Bool {
        (item == .autoRead && !canStartAutoRead)
            || (item == .dialogueHighlight && onDialogueHighlight == nil)
            || (item == .bookDetail && onOpenBookDetail == nil)
            || (item == .addToBookshelf && (isPersistedBookshelfEntry || isAddingToBookshelf || isSwitchingSource))
    }

    private func resolvedTitle(for item: ReaderToolsMenuItem) -> String {
        if item == .addToBookshelf { return bookshelfActionTitle }
        return presentationStyle == .classic ? item.title : item.displayActionTitle
    }

    private func resolvedSystemImage(for item: ReaderToolsMenuItem) -> String {
        if item == .addToBookshelf { return bookshelfActionSystemImage }
        return item.systemImage
    }

    private func actionButton(for item: ReaderToolsMenuItem) -> some View {
        ReaderToolbarActionButton(
            title: resolvedTitle(for: item),
            systemImage: resolvedSystemImage(for: item),
            action: { trigger(item, usesClassicManagers: true) }
        )
        .accessibilityIdentifier(item.accessibilityIdentifier)
        .disabled(isDisabled(item))
    }

    private var bookshelfActionTitle: String {
        if isPersistedBookshelfEntry { return String(localized: "已加入书架") }
        if isAddingToBookshelf { return String(localized: "正在加入…") }
        return String(localized: "加入书架")
    }

    private var bookshelfActionSystemImage: String {
        isPersistedBookshelfEntry ? "checkmark" : "plus"
    }
}

/// 统一「自定义菜单」两段式中心：整合更多菜单与底部菜单；选字工具由「设置 → 手势」维护，避免重复入口。
struct ReaderCustomMenuHubSheet: View {
    enum Tab: String, CaseIterable, Identifiable {
        case tools
        case bottom

        var id: String { rawValue }

        var title: String {
            switch self {
            case .tools: return "更多菜单"
            case .bottom: return "底部菜单"
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @AppStorage(ReaderToolsMenuConfiguration.storageKey) private var storedToolsJSON = ""
    @AppStorage(ReaderBottomMenuConfiguration.storageKey) private var storedBottomJSON = ""
    @State private var activeTab: Tab

    init(initialTab: Tab = .tools) {
        _activeTab = State(initialValue: initialTab)
    }

    var body: some View {
        CompatibleNavigationRoot {
            VStack(spacing: 0) {
                AppChromeBar(title: "自定义菜单", leading: {
                    Button("完成") { dismiss() }
                        .buttonStyle(AppPressableButtonStyle())
                        .appChromeFont(size: 16, weight: .semibold)
                        .foregroundStyle(AppPalette.interactiveAccent)
                        .frame(minWidth: 44, minHeight: AppControlMetrics.minimumTouchTarget)
                        .accessibilityIdentifier("reader.toolsMenu.manager.close")
                }, trailing: {
                    Button("恢复默认") {
                        AppHaptics.light()
                        resetActiveTab()
                    }
                    .buttonStyle(AppPressableButtonStyle())
                    .appChromeFont(size: 15, weight: .regular)
                    .foregroundStyle(canResetActiveTab ? AppPalette.interactiveAccent : Color.secondary)
                    .disabled(!canResetActiveTab)
                    .frame(minWidth: 44, minHeight: AppControlMetrics.minimumTouchTarget)
                    .accessibilityIdentifier("reader.toolsMenu.manager.reset")
                })

                InkSegmentedControl(
                    options: Tab.allCases.map { ($0, $0.title) },
                    selection: $activeTab,
                    accessibilityIdentifier: "reader.customMenuHub.tab"
                )
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(InkPaper.groupedCanvas)

                switch activeTab {
                case .tools:
                    ReaderToolsMenuOrganizerContent(hidesUnifiedMenuItems: true)
                case .bottom:
                    ReaderBottomMenuOrganizerContent()
                }
            }
            .appCanvasBackgroundCompat(InkPaper.groupedCanvas)
            .hidesNavigationBarCompat(isNavigationRoot: true)
        }
        .readerNativeSheetPresentation(.half)
    }

    private var canResetActiveTab: Bool {
        switch activeTab {
        case .tools:
            return !ReaderToolsMenuConfiguration.decoded(from: storedToolsJSON).isDefault
        case .bottom:
            return !ReaderBottomMenuConfiguration.decoded(from: storedBottomJSON).isDefault
        }
    }

    private func resetActiveTab() {
        switch activeTab {
        case .tools:
            storedToolsJSON = ReaderToolsMenuConfiguration.default.encodedJSONString() ?? ""
        case .bottom:
            storedBottomJSON = ReaderBottomMenuConfiguration.default.encodedJSONString() ?? ""
        }
    }
}

/// 更多菜单与底部菜单共用的拖拽分组整理器，消除两份重复的四列网格与拖拽落点视图代码。
struct ReaderMenuOrganizerGrid<Item: Identifiable & Hashable>: View where Item.ID == String {
    let enabledTitle: String
    let enabledHint: String
    let enabledItems: [Item]
    let hiddenTitle: String
    let hiddenHint: String
    let hiddenItems: [Item]
    let spacePrefix: String
    let itemIdentifierPrefix: String
    let emptyEnabledText: String
    let emptyHiddenText: (_ isDragging: Bool) -> String
    let title: (Item) -> String
    let systemImage: (Item) -> String
    let isLocked: (Item, Bool) -> Bool
    let accessibilityValue: (Bool) -> String
    let accessibilityHint: (Bool, Bool) -> String
    let onToggle: (Item, Bool) -> Void
    let onMoveBefore: (Item, Item) -> Bool
    let onMoveToEnd: (Item, Bool) -> Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var draggingItem: Item?
    @State private var dropTargetItem: Item?
    @State private var sectionDropTarget: Bool?
    @State private var enabledTileFrames: [String: CGRect] = [:]
    @State private var hiddenTileFrames: [String: CGRect] = [:]

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)

    private func sectionSpaceName(_ isEnabled: Bool) -> String {
        "\(spacePrefix).\(isEnabled ? "enabled" : "hidden")"
    }

    private func tileFrames(for isEnabled: Bool, items: [Item]) -> [Item: CGRect] {
        let raw = isEnabled ? enabledTileFrames : hiddenTileFrames
        var frames: [Item: CGRect] = [:]
        for item in items {
            if let rect = raw[item.id] { frames[item] = rect }
        }
        return frames
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                toolSection(title: enabledTitle, hint: enabledHint, isEnabled: true, items: enabledItems)
                toolSection(title: hiddenTitle, hint: hiddenHint, isEnabled: false, items: hiddenItems)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
        .appCanvasBackgroundCompat(InkPaper.groupedCanvas)
        .onDisappear {
            draggingItem = nil
            dropTargetItem = nil
            sectionDropTarget = nil
        }
    }

    private func toolSection(title: String, hint: String, isEnabled: Bool, items: [Item]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                Spacer(minLength: 8)
                Text("\(items.count) 项").font(.caption).foregroundStyle(.secondary)
            }
            Text(hint)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if items.isEmpty {
                emptyDropZone(isEnabled: isEnabled)
            } else {
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(items) { item in
                        tile(item, isEnabled: isEnabled)
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(InkPaper.cardSurface))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(sectionDropTarget == isEnabled && draggingItem != nil ? AppPalette.interactiveAccent : Color.clear, lineWidth: 1.5)
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .coordinateSpace(name: sectionSpaceName(isEnabled))
        .onPreferenceChange(ReaderMenuTileFramesKey.self) { frames in
            if isEnabled { enabledTileFrames = frames } else { hiddenTileFrames = frames }
        }
        .onDrop(of: [.plainText], delegate: ReaderMenuSectionDropDelegate(
            isEnabled: isEnabled,
            tileFrames: tileFrames(for: isEnabled, items: items),
            draggingItem: $draggingItem,
            dropTargetItem: $dropTargetItem,
            sectionDropTarget: $sectionDropTarget,
            moveBefore: { dragged, target in
                var moved = false
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    moved = onMoveBefore(dragged, target)
                }
                if moved { AppHaptics.light() }
                return moved
            },
            moveToEnd: { dragged, enabled in
                var moved = false
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    moved = onMoveToEnd(dragged, enabled)
                }
                if moved { AppHaptics.light() }
                return moved
            }
        ))
    }

    private func tile(_ item: Item, isEnabled: Bool) -> some View {
        let locked = isLocked(item, isEnabled)
        let isDragging = draggingItem == item
        let isDropTarget = dropTargetItem == item
        return Button {
            AppHaptics.light()
            onToggle(item, isEnabled)
        } label: {
            VStack(spacing: 6) {
                Image(systemName: systemImage(item))
                    .appChromeFont(size: 20, weight: .regular)
                    .frame(width: 30, height: 30)
                Text(title(item))
                    .appChromeFont(size: 12, weight: .regular)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(isEnabled ? Color.primary : Color.secondary)
            .frame(maxWidth: .infinity, minHeight: 72)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isEnabled ? XiangseStyle.accent.opacity(0.12) : Color(.tertiarySystemFill))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isDropTarget ? XiangseStyle.accent : (isEnabled ? XiangseStyle.accent.opacity(0.3) : Color.clear),
                        lineWidth: isDropTarget ? 2 : 1
                    )
            )
            .overlay(alignment: .topTrailing) {
                Image(systemName: isEnabled ? "minus.circle.fill" : "plus.circle.fill")
                    .appChromeFont(size: 15, weight: .semibold)
                    .foregroundStyle(isEnabled ? XiangseStyle.accent : Color.secondary.opacity(0.8))
                    .padding(5)
            }
            .opacity(isDragging ? 0.3 : (locked ? 0.55 : 1))
            .overlay {
                if isDragging {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(XiangseStyle.accent, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(locked)
        .accessibilityLabel(title(item))
        .accessibilityValue(accessibilityValue(isEnabled))
        .accessibilityHint(accessibilityHint(isEnabled, locked))
        .accessibilityIdentifier("\(itemIdentifierPrefix).\(item.id)")
        .onDrag {
            draggingItem = item
            return NSItemProvider(object: item.id as NSString)
        }
        .background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: ReaderMenuTileFramesKey.self,
                    value: [item.id: proxy.frame(in: .named(sectionSpaceName(isEnabled)))]
                )
            }
        )
    }

    private func emptyDropZone(isEnabled: Bool) -> some View {
        let isTargeted = sectionDropTarget == isEnabled && draggingItem != nil
        return RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(
                isTargeted ? AppPalette.interactiveAccent : Color.secondary.opacity(0.35),
                style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])
            )
            .frame(height: 88)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(InkPaper.cardSurface))
            .overlay(
                Text(isEnabled ? emptyEnabledText : emptyHiddenText(draggingItem != nil))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// 「更多」功能管理内容区（供独立半屏与统一「自定义菜单」中心复用）。
struct ReaderToolsMenuOrganizerContent: View {
    var hidesUnifiedMenuItems: Bool = false

    @AppStorage(ReaderToolsMenuConfiguration.storageKey) private var storedConfiguration = ""
    @State private var configuration: ReaderToolsMenuConfiguration = .default

    private var visibleEnabledItems: [ReaderToolsMenuItem] {
        hidesUnifiedMenuItems
            ? configuration.enabledItems.filter { !$0.isUnifiedInCustomMenuHub }
            : configuration.enabledItems
    }

    private var visibleHiddenItems: [ReaderToolsMenuItem] {
        hidesUnifiedMenuItems
            ? configuration.hiddenItems.filter { !$0.isUnifiedInCustomMenuHub }
            : configuration.hiddenItems
    }

    var body: some View {
        ReaderMenuOrganizerGrid(
            enabledTitle: "更多菜单",
            enabledHint: hidesUnifiedMenuItems
                ? "轻点隐藏，长按排序。前 3 项优先显示，末尾的导出与维护操作会折叠。"
                : "轻点隐藏；长按拖动可调整顺序，拖到下方候选区可隐藏。",
            enabledItems: visibleEnabledItems,
            hiddenTitle: "候选区（已隐藏）",
            hiddenHint: "轻点重新显示；长按拖动可拖回上方。",
            hiddenItems: visibleHiddenItems,
            spacePrefix: "reader.toolsMenu.section",
            itemIdentifierPrefix: "reader.toolsMenu.manager.item",
            emptyEnabledText: "把功能拖到这里显示",
            emptyHiddenText: { _ in "把功能拖到这里隐藏" },
            title: \.title,
            systemImage: \.systemImage,
            isLocked: { _, _ in false },
            accessibilityValue: { $0 ? "已显示" : "已隐藏" },
            accessibilityHint: { isEnabled, _ in isEnabled ? "轻点隐藏，长按拖动排序" : "轻点重新显示，长按拖动排序" },
            onToggle: { item, _ in
                var next = configuration
                next.setEnabled(!next.isEnabled(item), for: item)
                apply(next)
            },
            onMoveBefore: { dragged, target in
                var next = configuration
                next.move(dragged, before: target)
                guard next != configuration else { return false }
                apply(next)
                return true
            },
            onMoveToEnd: { dragged, enabled in
                var next = configuration
                next.moveToEnd(dragged, enabled: enabled)
                guard next != configuration else { return false }
                apply(next)
                return true
            }
        )
        .onAppear {
            configuration = ReaderToolsMenuConfiguration.decoded(from: storedConfiguration)
        }
        .onChangeCompat(of: storedConfiguration) { newValue in
            let decoded = ReaderToolsMenuConfiguration.decoded(from: newValue)
            if decoded != configuration { configuration = decoded }
        }
    }

    private func apply(_ next: ReaderToolsMenuConfiguration) {
        guard next != configuration else { return }
        configuration = next
        storedConfiguration = next.encodedJSONString() ?? ""
    }
}

/// 「更多」功能独立管理半屏（经典皮肤兼容入口，复用 `ReaderToolsMenuOrganizerContent`）。
struct ReaderToolsMenuManagementSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(ReaderToolsMenuConfiguration.storageKey) private var storedConfiguration = ""

    private var isDefault: Bool {
        ReaderToolsMenuConfiguration.decoded(from: storedConfiguration).isDefault
    }

    var body: some View {
        CompatibleNavigationRoot {
            VStack(spacing: 0) {
                AppChromeBar(title: "管理更多功能", leading: {
                    Button("关闭") { dismiss() }
                        .buttonStyle(AppPressableButtonStyle())
                        .appChromeFont(size: 16, weight: .regular)
                        .foregroundStyle(AppPalette.interactiveAccent)
                        .frame(minWidth: 44, minHeight: AppControlMetrics.minimumTouchTarget)
                        .accessibilityIdentifier("reader.toolsMenu.manager.close")
                }, trailing: {
                    Button("恢复默认") {
                        AppHaptics.light()
                        storedConfiguration = ReaderToolsMenuConfiguration.default.encodedJSONString() ?? ""
                    }
                    .buttonStyle(AppPressableButtonStyle())
                    .appChromeFont(size: 15, weight: .regular)
                    .foregroundStyle(isDefault ? Color.secondary : AppPalette.interactiveAccent)
                    .disabled(isDefault)
                    .frame(minWidth: 44, minHeight: AppControlMetrics.minimumTouchTarget)
                    .accessibilityIdentifier("reader.toolsMenu.manager.reset")
                })
                ReaderToolsMenuOrganizerContent(hidesUnifiedMenuItems: false)
            }
            .appCanvasBackgroundCompat(InkPaper.groupedCanvas)
            .hidesNavigationBarCompat(isNavigationRoot: true)
        }
        .readerNativeSheetPresentation(.half)
    }
}

/// 管理半屏分区共用的拖拽落点委托（整个分区作为落点，按手指位置实时让位）：
/// 悬停在方块上立即把被拖条目插到该方块之前；悬停在标题/空白处立即移到该分区末尾。
/// 目标所在分区决定显示/隐藏，由调用方传入的 `moveBefore` / `moveToEnd` 完成状态变更与动画。
struct ReaderMenuSectionDropDelegate<Item: Hashable>: DropDelegate {
    let isEnabled: Bool
    let tileFrames: [Item: CGRect]
    @Binding var draggingItem: Item?
    @Binding var dropTargetItem: Item?
    @Binding var sectionDropTarget: Bool?
    let moveBefore: (_ dragged: Item, _ target: Item) -> Bool
    let moveToEnd: (_ dragged: Item, _ enabled: Bool) -> Bool

    func validateDrop(info: DropInfo) -> Bool {
        draggingItem != nil
    }

    func dropEntered(info: DropInfo) {
        updateHover(at: info.location)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard draggingItem != nil else { return nil }
        updateHover(at: info.location)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if sectionDropTarget == isEnabled { sectionDropTarget = nil }
        dropTargetItem = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingItem = nil
        dropTargetItem = nil
        sectionDropTarget = nil
        return true
    }

    /// 手指坐标落在方块上 → 插到该方块前；落在标题/间距/空白区 → 移到分区末尾。
    /// 被拖条目自身占位处不重复移动，保持当前顺序。
    private func updateHover(at location: CGPoint) {
        guard let draggingItem else { return }
        if let hovered = tileFrames.first(where: { $0.value.contains(location) })?.key {
            if hovered == draggingItem {
                dropTargetItem = nil
                sectionDropTarget = isEnabled
                return
            }
            sectionDropTarget = nil
            if dropTargetItem != hovered {
                dropTargetItem = hovered
                _ = moveBefore(draggingItem, hovered)
            }
        } else {
            dropTargetItem = nil
            sectionDropTarget = isEnabled
            _ = moveToEnd(draggingItem, isEnabled)
        }
    }
}

/// 管理半屏方块坐标采集：以方块 rawValue 为键，向所在分区的 onPreferenceChange 提供命中的落点区域。
struct ReaderMenuTileFramesKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}
