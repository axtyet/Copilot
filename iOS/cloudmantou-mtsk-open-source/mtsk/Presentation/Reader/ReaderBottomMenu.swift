import SwiftUI
import UniformTypeIdentifiers

/// 在线阅读器底部菜单的内置条目（定义默认顺序、标题、双皮肤图标与管理面板图标）。
enum ReaderBottomMenuItem: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
    case catalog
    case cache
    case settings
    case sourceSwitch
    case pageTurn
    case more
    case refresh
    case autoRead
    case search

    var id: String { rawValue }

    var title: String {
        switch self {
        case .catalog: return "目录"
        case .cache: return "缓存"
        case .settings: return "设置"
        case .sourceSwitch: return "换源"
        case .pageTurn: return "翻页"
        case .more: return "更多"
        case .refresh: return "刷新"
        case .autoRead: return String(localized: "自动阅读")
        case .search: return "全文搜索"
        }
    }

    /// 经典皮肤底栏位图资源名（选中态为同名前缀加 `_hl`）；没有位图资源的新候选功能返回空串并改走 `systemImage`。
    var assetName: String {
        switch self {
        case .catalog: return "target_mulu"
        case .cache: return "target_yudu"
        case .settings: return "target_zihao"
        case .sourceSwitch: return "target_shuaxin"
        case .pageTurn: return "target_fanye"
        case .more: return "target_more"
        case .refresh, .autoRead, .search: return ""
        }
    }

    var selectedAssetName: String { assetName + "_hl" }

    /// 没有经典位图资源的新候选功能使用的 SF Symbol（经典与纸墨皮肤共用）。
    var systemImage: String? {
        switch self {
        case .refresh: return "arrow.clockwise"
        case .autoRead: return "play.circle"
        case .search: return "text.magnifyingglass"
        case .catalog, .cache, .settings, .sourceSwitch, .pageTurn, .more: return nil
        }
    }

    /// 纸墨皮肤可用文字代替图标（仅「设置」用 “A”），其余由 `InkReader.symbol(forAsset:)` 按资源名映射。
    var inkText: String? { self == .settings ? "A" : nil }

    /// 默认显示在底部菜单中的条目；其余条目作为候选功能在「底部菜单」管理中按需添加。
    var isDefaultEnabled: Bool {
        switch self {
        case .catalog, .cache, .settings, .sourceSwitch: return true
        case .pageTurn, .more, .refresh, .autoRead, .search: return false
        }
    }

    /// 底部菜单管理面板里的图标（SF Symbols）。
    var managementSystemImage: String {
        switch self {
        case .catalog: return "list.bullet"
        case .cache: return "arrow.down.circle"
        case .settings: return "textformat.size"
        case .sourceSwitch: return "arrow.triangle.2.circlepath"
        case .pageTurn: return "book.pages"
        case .more: return "ellipsis"
        case .refresh: return "arrow.clockwise"
        case .autoRead: return "play.circle"
        case .search: return "text.magnifyingglass"
        }
    }
}

/// 在线阅读器底部菜单配置：已显示的条目在前、隐藏的候选功能在后，各自保留顺序。
/// 立即写入 UserDefaults，并随设置一起备份与恢复。
struct ReaderBottomMenuConfiguration: Codable, Equatable, Sendable {
    static let storageKey = "reader.bottomMenu.configuration.v1"

    struct Entry: Codable, Equatable, Identifiable, Sendable {
        let item: ReaderBottomMenuItem
        var isEnabled: Bool

        var id: ReaderBottomMenuItem { item }

        init(item: ReaderBottomMenuItem, isEnabled: Bool? = nil) {
            self.item = item
            self.isEnabled = isEnabled ?? item.isDefaultEnabled
        }
    }

    private(set) var entries: [Entry]

    static let `default` = ReaderBottomMenuConfiguration(
        entries: ReaderBottomMenuItem.allCases.map { Entry(item: $0) }
    )

    init(entries: [Entry]) {
        self.entries = Self.normalized(entries)
    }

    private enum CodingKeys: String, CodingKey {
        case entries
    }

    private struct RawEntry: Decodable {
        let item: String
        let isEnabled: Bool
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawEntries = try container.decodeIfPresent([RawEntry].self, forKey: .entries) ?? []
        let parsed: [Entry] = rawEntries.compactMap { raw in
            guard let item = ReaderBottomMenuItem(rawValue: raw.item) else { return nil }
            return Entry(item: item, isEnabled: raw.isEnabled)
        }
        self.entries = Self.normalized(parsed)
    }

    /// 保证全部条目完整唯一、已显示项全部排在候选功能之前；缺失的新条目按默认可见性追加到对应分区末尾。
    private static func normalized(_ raw: [Entry]) -> [Entry] {
        var seen = Set<ReaderBottomMenuItem>()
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
        for item in ReaderBottomMenuItem.allCases where !seen.contains(item) {
            if item.isDefaultEnabled {
                enabled.append(Entry(item: item, isEnabled: true))
            } else {
                hidden.append(Entry(item: item, isEnabled: false))
            }
        }
        return enabled + hidden
    }

    var enabledItems: [ReaderBottomMenuItem] { entries.filter(\.isEnabled).map(\.item) }
    var hiddenItems: [ReaderBottomMenuItem] { entries.filter { !$0.isEnabled }.map(\.item) }
    var isDefault: Bool { self == .default }

    func isEnabled(_ item: ReaderBottomMenuItem) -> Bool {
        entries.first(where: { $0.item == item })?.isEnabled ?? item.isDefaultEnabled
    }

    /// 是否允许隐藏指定项（底部菜单至少保留 1 项）。
    func canDisable(_ item: ReaderBottomMenuItem) -> Bool {
        guard isEnabled(item) else { return true }
        return enabledItems.count > 1
    }

    /// 显示或隐藏底部菜单项：隐藏项追加到候选区末尾，重新加入的项追加到菜单末尾。
    @discardableResult
    mutating func setEnabled(_ enabled: Bool, for item: ReaderBottomMenuItem) -> Bool {
        guard let current = entries.first(where: { $0.item == item }), current.isEnabled != enabled else { return false }
        if !enabled && !canDisable(item) { return false }
        appendToEnd(item, enabled: enabled)
        return true
    }

    /// 拖动排序：把 `item` 放到 `target` 之前；目标所在分区决定拖动后显示在底部菜单还是进入候选功能。
    /// 底部菜单至少保留 1 项：把最后一个已显示项拖入候选区时不做变化。
    @discardableResult
    mutating func move(_ item: ReaderBottomMenuItem, before target: ReaderBottomMenuItem) -> Bool {
        guard item != target,
              let targetEntry = entries.first(where: { $0.item == target }),
              entries.contains(where: { $0.item == item }) else { return false }
        if !targetEntry.isEnabled && isEnabled(item) && !canDisable(item) { return false }
        let before = self
        entries.removeAll { $0.item == item }
        guard let targetIndex = entries.firstIndex(where: { $0.item == target }) else { return false }
        entries.insert(Entry(item: item, isEnabled: targetEntry.isEnabled), at: targetIndex)
        return self != before
    }

    /// 拖动到分区空白处：把 `item` 移到已显示区或候选区末尾；最后一个已显示项不允许拖入候选区。
    @discardableResult
    mutating func moveToEnd(_ item: ReaderBottomMenuItem, enabled: Bool) -> Bool {
        guard entries.contains(where: { $0.item == item }) else { return false }
        if !enabled && isEnabled(item) && !canDisable(item) { return false }
        let before = self
        appendToEnd(item, enabled: enabled)
        return self != before
    }

    mutating func resetToDefault() {
        self = .default
    }

    private mutating func appendToEnd(_ item: ReaderBottomMenuItem, enabled: Bool) {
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

extension ReaderBottomBar.Item {
    /// 在线阅读器底栏条目：把「底部菜单」配置映射到共享底栏条目模型。
    static func onlineReader(
        _ item: ReaderBottomMenuItem,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> ReaderBottomBar.Item {
        ReaderBottomBar.Item(
            id: item.rawValue,
            title: item.title,
            text: item.inkText,
            assetName: item.assetName,
            selectedAssetName: item.selectedAssetName,
            systemImage: item.systemImage,
            isSelected: isSelected,
            action: action
        )
    }
}

/// 底部菜单管理半屏：上方为当前显示的底部菜单项，下方为可按需加入的候选功能。
/// 轻点方块切换显示/隐藏（至少保留 1 项），改动立即保存。
struct ReaderBottomMenuManagementSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ReaderBottomMenuConfiguration.storageKey) private var storedConfiguration = ""
    @State private var configuration: ReaderBottomMenuConfiguration = .default
    @State private var draggingItem: ReaderBottomMenuItem?
    @State private var dropTargetItem: ReaderBottomMenuItem?
    @State private var sectionDropTarget: Bool?
    @State private var enabledTileFrames: [String: CGRect] = [:]
    @State private var hiddenTileFrames: [String: CGRect] = [:]

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)

    private func sectionSpaceName(_ isEnabled: Bool) -> String {
        isEnabled ? "reader.bottomMenu.section.enabled" : "reader.bottomMenu.section.hidden"
    }

    private func tileFrames(for isEnabled: Bool, items: [ReaderBottomMenuItem]) -> [ReaderBottomMenuItem: CGRect] {
        let raw = isEnabled ? enabledTileFrames : hiddenTileFrames
        var frames: [ReaderBottomMenuItem: CGRect] = [:]
        for item in items {
            if let rect = raw[item.rawValue] { frames[item] = rect }
        }
        return frames
    }

    var body: some View {
        CompatibleNavigationRoot {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    toolSection(
                        title: "底部菜单",
                        hint: configuration.enabledItems.count <= 1
                            ? "至少保留 1 项底部菜单；轻点可隐藏，长按拖动可调整顺序。"
                            : "轻点隐藏；长按拖动可调整顺序，拖到下方候选功能可隐藏。",
                        isEnabled: true,
                        items: configuration.enabledItems
                    )
                    toolSection(
                        title: "候选功能",
                        hint: "轻点加入；长按拖动可拖回上方或调整顺序。",
                        isEnabled: false,
                        items: configuration.hiddenItems
                    )
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("底部菜单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.backward")
                                .font(.system(size: 17, weight: .semibold))
                            Text("返回")
                                .font(.system(size: 17))
                        }
                        .foregroundStyle(XiangseStyle.accent)
                    }
                    .accessibilityIdentifier("reader.bottomMenu.manager.back")
                }
            }
            .simultaneousGesture(backSwipeGesture)
        }
        .tint(XiangseStyle.accent)
        .modifier(ReaderToolsMenuSheetDetents())
        .onAppear {
            configuration = ReaderBottomMenuConfiguration.decoded(from: storedConfiguration)
        }
        .onChangeCompat(of: storedConfiguration) { newValue in
            let decoded = ReaderBottomMenuConfiguration.decoded(from: newValue)
            if decoded != configuration { configuration = decoded }
        }
        .onDisappear {
            draggingItem = nil
            dropTargetItem = nil
            sectionDropTarget = nil
        }
    }

    /// 左缘右滑返回：与原生导航栈的交互式返回手势一致，松手时触发返回。
    private var backSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 24)
            .onEnded { value in
                guard value.startLocation.x < 32,
                      value.translation.width > 70,
                      value.translation.width > abs(value.translation.height) else { return }
                dismiss()
            }
    }

    private func toolSection(title: String, hint: String, isEnabled: Bool, items: [ReaderBottomMenuItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.headline)
                Spacer(minLength: 8)
                Text("\(items.count) 项")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color(.secondarySystemGroupedBackground))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(
                            sectionDropTarget == isEnabled && draggingItem != nil
                                ? XiangseStyle.accent
                                : Color.clear,
                            lineWidth: 1.5
                        )
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .coordinateSpace(name: sectionSpaceName(isEnabled))
        .onPreferenceChange(ReaderMenuTileFramesKey.self) { frames in
            if isEnabled {
                enabledTileFrames = frames
            } else {
                hiddenTileFrames = frames
            }
        }
        .onDrop(of: [.plainText], delegate: ReaderMenuSectionDropDelegate(
            isEnabled: isEnabled,
            tileFrames: tileFrames(for: isEnabled, items: items),
            draggingItem: $draggingItem,
            dropTargetItem: $dropTargetItem,
            sectionDropTarget: $sectionDropTarget,
            moveBefore: moveByDrag,
            moveToEnd: moveToEndByDrag
        ))
    }

    private func tile(_ item: ReaderBottomMenuItem, isEnabled: Bool) -> some View {
        let isLocked = isEnabled && !configuration.canDisable(item)
        let isDragging = draggingItem == item
        let isDropTarget = dropTargetItem == item
        return Button {
            AppHaptics.light()
            var next = configuration
            guard next.setEnabled(!isEnabled, for: item) else { return }
            apply(next)
        } label: {
            VStack(spacing: 6) {
                Image(systemName: item.managementSystemImage)
                    .font(.system(size: 20, weight: .regular))
                    .frame(width: 30, height: 30)
                Text(item.title)
                    .font(.system(size: 12, weight: .regular))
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
                        isDropTarget
                            ? XiangseStyle.accent
                            : (isEnabled ? XiangseStyle.accent.opacity(0.3) : Color.clear),
                        lineWidth: isDropTarget ? 2 : 1
                    )
            )
            .overlay(alignment: .topTrailing) {
                Image(systemName: isEnabled ? "minus.circle.fill" : "plus.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(isEnabled ? XiangseStyle.accent : Color.secondary.opacity(0.8))
                    .padding(5)
            }
            .opacity(isDragging ? 0.3 : (isLocked ? 0.55 : 1))
            .overlay {
                if isDragging {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            XiangseStyle.accent,
                            style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])
                        )
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isLocked)
        .accessibilityLabel(item.title)
        .accessibilityValue(isEnabled ? "已显示" : "未显示")
        .accessibilityHint(isEnabled ? (isLocked ? "至少保留 1 项底部菜单" : "轻点隐藏，长按拖动排序") : "轻点加入底部菜单，长按拖动排序")
        .accessibilityIdentifier("reader.bottomMenu.manager.item.\(item.rawValue)")
        .onDrag {
            draggingItem = item
            return NSItemProvider(object: item.rawValue as NSString)
        }
        .background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: ReaderMenuTileFramesKey.self,
                    value: [item.rawValue: proxy.frame(in: .named(sectionSpaceName(isEnabled)))]
                )
            }
        )
    }

    private func emptyDropZone(isEnabled: Bool) -> some View {
        let isTargeted = sectionDropTarget == isEnabled && draggingItem != nil
        let title: String
        if isEnabled {
            title = "把功能拖到这里显示"
        } else {
            title = draggingItem != nil ? "把功能拖到这里隐藏" : "暂无可加入的候选功能"
        }
        return RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(
                isTargeted ? XiangseStyle.accent : Color.secondary.opacity(0.35),
                style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])
            )
            .frame(height: 84)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))
            )
            .overlay(
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func moveByDrag(_ dragged: ReaderBottomMenuItem, before target: ReaderBottomMenuItem) -> Bool {
        var next = configuration
        guard next.move(dragged, before: target) else { return false }
        AppHaptics.light()
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            apply(next)
        }
        return true
    }

    private func moveToEndByDrag(_ dragged: ReaderBottomMenuItem, enabled: Bool) -> Bool {
        var next = configuration
        guard next.moveToEnd(dragged, enabled: enabled) else { return false }
        AppHaptics.light()
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            apply(next)
        }
        return true
    }

    private func apply(_ next: ReaderBottomMenuConfiguration) {
        guard next != configuration else { return }
        configuration = next
        storedConfiguration = next.encodedJSONString() ?? ""
    }
}
