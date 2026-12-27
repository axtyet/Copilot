import SwiftUI

/// 发现页「切换书源」：顶部是当前书源卡片，下面按类型分组的圆角卡片列表。
/// 视觉跟阅读器一致（香色强调红、圆角首字图标），当前书源卡片走 appGlass（iOS 26+ 为玻璃）。
struct DiscoverSourcePickerView: View {
    private struct Section: Identifiable {
        let id: String
        let title: String
        let symbol: String
        let sources: [SourceSummary]

        init?(_ kind: DiscoverSourceCatalog.Kind, in listing: DiscoverSourceCatalog.Listing) {
            guard let rows = listing.groups[kind], !rows.isEmpty else { return nil }
            id = kind.rawValue
            sources = rows
            switch kind {
            case .pinned: (title, symbol) = (String(localized: "已置顶"), "pin.fill")
            case .text: (title, symbol) = (String(localized: "小说"), "book.closed")
            case .comic: (title, symbol) = (String(localized: "漫画"), "photo.on.rectangle")
            case .audio: (title, symbol) = (String(localized: "音频"), "headphones")
            case .video: (title, symbol) = (String(localized: "视频"), "play.rectangle")
            }
        }
    }

    // 每次打开选择器读取一次与书源管理共用的置顶偏好，根页面刷新不重建搜索结果。
    private final class PickerState: ObservableObject {
        static let pinnedKey = "site_manager_pinned_top_ids"
        @Published var listing: DiscoverSourceCatalog.Listing

        init(catalog: DiscoverSourceCatalog) {
            let pinned = Set(UserDefaults.standard.stringArray(forKey: Self.pinnedKey) ?? [])
            listing = .init(catalog: catalog, pinned: pinned)
        }

        func update(catalog: DiscoverSourceCatalog, query: String) {
            listing = .init(catalog: catalog, pinned: listing.pinned, query: query)
        }
    }

    let catalog: DiscoverSourceCatalog
    let current: SourceSummary?
    let selectedAlias: String?
    let compactSheet: Bool
    let onOpenSourceSettings: ((String) -> Void)?
    let onSelect: (SourceSummary) -> Void

    @StateObject private var state: PickerState
    private var isSearching: Bool { !state.listing.query.isEmpty }

    init(catalog: DiscoverSourceCatalog, current: SourceSummary?, selectedAlias: String?,
         compactSheet: Bool, onOpenSourceSettings: ((String) -> Void)?,
         onSelect: @escaping (SourceSummary) -> Void) {
        self.catalog = catalog
        self.current = current
        self.selectedAlias = selectedAlias
        self.compactSheet = compactSheet
        self.onOpenSourceSettings = onOpenSourceSettings
        self.onSelect = onSelect
        _state = StateObject(wrappedValue: PickerState(catalog: catalog))
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var collapsed = Set(UserDefaults.standard.stringArray(forKey: "discover.collapsedSourceGroups") ?? [])
    @State private var hasInitialScrolled = false
    @State private var scrollTask: Task<Void, Never>?

    private var accent: Color {
        DiscoverAppearanceKind.active.sourcePickerAccent
    }

    var body: some View {
        ScrollViewReader { proxy in
            let groups = DiscoverSourceCatalog.Kind.allCases.compactMap { Section($0, in: state.listing) }
            let target = hasInitialScrolled ? nil : selectedAlias ?? current?.alias
            List {
                if let current, !isSearching {
                    SwiftUI.Section {
                        currentCard(current, groups: groups, proxy: proxy)
                            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                            .listRowBackground(Color.clear)
                    }
                    .id(Self.topAnchor)
                }
                if groups.isEmpty {
                    SwiftUI.Section {
                        AppPageStateView(
                            kind: .empty,
                            title: String(localized: "没有匹配的书源"),
                            systemImage: "magnifyingglass"
                        )
                        .listRowBackground(Color.clear)
                    }
                } else {
                    ForEach(groups) { section in
                        let isPinned = section.id == "pinned"
                        SwiftUI.Section {
                            if isSearching || !collapsed.contains(section.id) {
                                ForEach(section.sources) { source in
                                    // SourceSummary.id 就是 alias，定位和列表复用共用 ForEach 的标识。
                                    row(source)
                                        .inkListRowSurface()
                                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                            pinButton(source, isPinned: isPinned)
                                        }
                                        .contextMenu { pinButton(source, isPinned: isPinned) }
                                }
                            }
                        } header: {
                            Button {
                                if collapsed.contains(section.id) { collapsed.remove(section.id) }
                                else { collapsed.insert(section.id) }
                                UserDefaults.standard.set(Array(collapsed), forKey: "discover.collapsedSourceGroups")
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: section.symbol)
                                    Text(section.title)
                                    Spacer()
                                    Text("\(section.sources.count)").monospacedDigit()
                                    if !isSearching {
                                        Image(systemName: collapsed.contains(section.id) ? "chevron.down" : "chevron.up")
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(isSearching)
                            .accessibilityValue(collapsed.contains(section.id) && !isSearching ? "已折叠" : "已展开")
                            .appFont(size: 13, weight: .medium)
                            .foregroundStyle(InkPaper.secondaryStyle)
                            .textCase(nil)
                            .id(Self.sectionAnchor(section.id))
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .overlay(alignment: .trailing) {
                sectionIndex(groups, proxy: proxy)
                    .padding(.trailing, 2)
            }
            .appSettingsSurface()
            .background {
                if !hasInitialScrolled, let target,
                   groups.contains(where: { $0.sources.contains { $0.alias == target } }) {
                    GeometryReader { geometry in
                        if geometry.size.height > 0 {
                            Color.clear.task(id: target) {
                                scrollToTarget(sourceID: target, groups: groups, proxy: proxy)
                            }
                        }
                    }
                }
            }
            .onDisappear {
                scrollTask?.cancel()
                scrollTask = nil
            }
        }
        .searchable(
            text: Binding(get: { state.listing.query }, set: { state.update(catalog: catalog, query: $0) }),
            placement: compactSheet ? .navigationBarDrawer(displayMode: .always) : .automatic,
            prompt: String(localized: "搜索名称与 host")
        )
        .onChangeCompat(of: catalog.sources) { _ in
            state.update(catalog: catalog, query: state.listing.query)
        }
    }

    @ViewBuilder
    private func sectionIndex(_ groups: [Section], proxy: ScrollViewProxy) -> some View {
        let indexed = groups.filter { $0.id != "pinned" }
        if indexed.count > 1 {
            VStack(spacing: 1) {
                Button {
                    scrollTask?.cancel()
                    hasInitialScrolled = true
                    withAnimation(AppMotion.panel(reduceMotion: reduceMotion)) {
                        if current != nil && !isSearching {
                            proxy.scrollTo(Self.topAnchor, anchor: .top)
                        } else if let first = groups.first {
                            proxy.scrollTo(Self.sectionAnchor(first.id), anchor: .top)
                        }
                    }
                } label: {
                    Text("Top")
                        .appFont(size: 10, weight: .semibold)
                        .foregroundStyle(accent)
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("回到顶部")
                .accessibilityIdentifier("discover.sourcePicker.section.top")

                ForEach(indexed) { section in
                    Text("|")
                        .appFont(size: 9, weight: .regular)
                        .foregroundStyle(InkPaper.secondaryStyle.opacity(0.45))
                        .frame(height: 10)
                        .accessibilityHidden(true)

                    Button {
                        scrollTask?.cancel()
                        hasInitialScrolled = true
                        if collapsed.remove(section.id) != nil {
                            UserDefaults.standard.set(Array(collapsed), forKey: "discover.collapsedSourceGroups")
                        }
                        withAnimation(AppMotion.panel(reduceMotion: reduceMotion)) {
                            proxy.scrollTo(Self.sectionAnchor(section.id), anchor: .top)
                        }
                    } label: {
                        Text(section.title.prefix(1))
                            .appFont(size: 11.5, weight: .medium)
                            .foregroundStyle(accent)
                            .frame(width: 24, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(section.title)
                    .accessibilityIdentifier("discover.sourcePicker.section.\(section.id)")
                }
            }
            .padding(.vertical, 6)
            .frame(maxHeight: .infinity)
        }
    }

    private static let topAnchor = "discover-source-top"
    private static func sectionAnchor(_ id: String) -> String { "discover-source-section-" + id }

    private func pinButton(_ source: SourceSummary, isPinned: Bool) -> some View {
        Button {
            var next = state.listing
            guard next.setPinned(!isPinned, alias: source.alias) else { return }
            scrollTask?.cancel()
            // 在行操作的同一事务中提交完整分组，避免下一帧再启动一次跨组移动。
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                hasInitialScrolled = true
                state.listing = next
            }
            UserDefaults.standard.set(Array(next.pinned), forKey: PickerState.pinnedKey)
        } label: {
            Label(isPinned ? "取消置顶" : "置顶", systemImage: isPinned ? "pin.slash" : "pin")
        }
    }

    private func scrollToTarget(sourceID: String?, groups: [Section], proxy: ScrollViewProxy, revealCollapsed: Bool = false) {
        guard let sourceID, let group = groups.first(where: { $0.sources.contains { $0.alias == sourceID } }) else { return }

        if !isSearching, collapsed.contains(group.id) {
            guard revealCollapsed else {
                hasInitialScrolled = true
                return
            }
            collapsed.remove(group.id)
            UserDefaults.standard.set(Array(collapsed), forKey: "discover.collapsedSourceGroups")
        }
        scrollTask?.cancel()
        scrollTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            // 初始定位随面板出现。用户主动点当前书源时保留滚动动画。
            if revealCollapsed {
                withAnimation(AppMotion.panel(reduceMotion: reduceMotion)) {
                    proxy.scrollTo(sourceID, anchor: .center)
                }
            } else {
                proxy.scrollTo(sourceID, anchor: .center)
            }
            hasInitialScrolled = true
        }
    }

    private func currentCard(_ source: SourceSummary, groups: [Section], proxy: ScrollViewProxy) -> some View {
        HStack(spacing: AppSpacing.small) {
            Button {
                scrollToTarget(sourceID: source.alias, groups: groups, proxy: proxy, revealCollapsed: true)
            } label: {
                HStack(spacing: AppSpacing.compact) {
                    SourceMonogram(name: source.name, tint: accent, size: compactSheet ? 40 : 48)
                    VStack(alignment: .leading, spacing: compactSheet ? 2 : 3) {
                        Text("当前书源")
                            .appFont(size: 12, weight: .medium)
                            .foregroundStyle(accent)
                        Text(Self.displayName(source))
                            .appFont(size: compactSheet ? 16 : 17, weight: .semibold)
                            .foregroundStyle(InkPaper.primaryStyle)
                            .lineLimit(1)
                        if let host = Self.host(source) {
                            Text(host)
                                .appFont(size: 12)
                                .foregroundStyle(InkPaper.secondaryStyle)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(AppPressableButtonStyle())
            .accessibilityElement(children: .combine)
            .accessibilityLabel("当前书源 \(Self.displayName(source))，轻点定位至列表位置")

            if let onOpenSourceSettings {
                Button {
                    onOpenSourceSettings(source.alias)
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(accent)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(AppPressableButtonStyle())
                .accessibilityLabel("书源设置")
                .accessibilityIdentifier("discover.sourcePicker.settings")
            }
        }
        .padding(compactSheet ? 12 : AppSpacing.standard)
        .appGlass(
            in: RoundedRectangle(cornerRadius: compactSheet ? 18 : 22, style: .continuous),
            fallback: Color.skin(.sourcePickerCurrentFill),
            opaqueFallback: Color.skin(.sourcePickerCurrentFill),
            forceOpaque: compactSheet
        )
    }

    private func row(_ source: SourceSummary) -> some View {
        let isSelected = source.alias == selectedAlias
        return Button {
            onSelect(source)
        } label: {
            HStack(spacing: AppSpacing.compact) {
                SourceMonogram(name: source.name,
                               tint: isSelected ? accent : (InkPaper.secondaryText),
                               size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.displayName(source))
                        .appFont(size: 16, weight: isSelected ? .semibold : .regular)
                        .foregroundStyle(InkPaper.primaryStyle)
                        .lineLimit(1)
                    if let host = Self.host(source) {
                        Text(host)
                            .appFont(size: 12)
                            .foregroundStyle(InkPaper.secondaryStyle)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if isSelected {
                    AppSelectionCheckmark(isSelected: true, style: .circle)
                }
            }
            .frame(maxWidth: .infinity, minHeight: compactSheet ? 46 : 52, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(AppRowHighlightButtonStyle())
        .accessibilityIdentifier("discover.sourcePicker.row.\(source.alias)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    static func displayName(_ source: SourceSummary) -> String {
        let name = source.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? source.alias : name
    }

    /// 只显示真实网址的域名；聚合源的 bookSourceUrl 常是一个名字，不显示。
    static func host(_ source: SourceSummary) -> String? {
        let raw = source.sourceURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let host = URL(string: raw)?.host, !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

/// 书源名的首个文字（跳过 emoji 与符号）放在圆角方块里，作为书源图标。
struct SourceMonogram: View {
    let name: String
    let tint: Color
    let size: CGFloat

    var body: some View {
        Text(Self.glyph(for: name))
            .font(.system(size: size * 0.44, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .fill(tint.opacity(0.12))
            )
            .accessibilityHidden(true)
    }

    static func glyph(for name: String) -> String {
        let first = name.first { character in
            character.unicodeScalars.contains { $0.properties.isAlphabetic || $0.properties.numericType != nil }
                && !character.unicodeScalars.contains { $0.properties.isEmojiPresentation }
        }
        return first.map { String($0).uppercased() } ?? String(localized: "源")
    }
}
