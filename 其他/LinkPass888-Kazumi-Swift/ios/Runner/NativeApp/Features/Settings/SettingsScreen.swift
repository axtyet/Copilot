import SwiftUI

struct SettingsCategory: Identifiable, Hashable {
    enum Destination: Hashable {
        case player
        case danmaku
        case pluginList
        case pluginShop
        case download
        case notification
        case theme
        case syncBackup
        case network
        case update
        case logs
        case storage
        case about
    }

    let id: String
    let label: String
    let description: String
    let symbol: String
    /// 非 SF Symbols 的定制图标（目前只有「弹幕设置」）；有值时磁贴优先用它，忽略 `symbol`。
    var glyph: DanmakuGlyph? = nil
    let destination: Destination
}

extension SettingsCategory.Destination {
    /// 左栏设置搜索用到的关键词：分类标题与副标题之外的高频词，让「解码」「WebDAV」「日志」等也能命中对应分类。
    var searchKeywords: [String] {
        switch self {
        case .player:
            ["解码", "硬解", "硬件解码", "超分辨率", "超分", "低内存", "倍速", "画中画", "跳过", "片头", "片尾", "渲染", "播放", "画质", "帧率", "缩放", "HDR", "音轨"]
        case .danmaku:
            ["弹幕", "屏蔽", "关键词", "字号", "透明度", "字体", "描边", "速度", "显示区域", "过滤", "来源", "合并"]
        case .pluginList:
            ["规则", "插件", "仓库", "导入", "导出", "编辑", "测试", "更新", "番剧资源", "分享"]
        case .pluginShop:
            ["规则仓库", "商店", "目录", "安装", "自定义仓库"]
        case .download:
            ["下载", "离线", "缓存", "并发", "分片", "下载位置", "文件夹", "同时下载"]
        case .notification:
            ["通知", "提醒", "追番更新", "排程", "权限", "铃铛"]
        case .theme:
            ["主题", "颜色", "配色", "系统色", "OLED", "深色", "浅色", "外观", "界面", "启动页", "图标", "液态玻璃"]
        case .syncBackup:
            ["同步", "多设备", "多设备同步", "WebDAV", "备份", "恢复", "追番", "Bangumi", "深链"]
        case .network:
            ["网络", "代理", "加速", "访问加速", "反代", "镜像", "UA", "请求头", "超时"]
        case .update:
            ["更新", "检查更新", "自动更新", "规则更新", "版本"]
        case .logs:
            ["日志", "运行日志", "错误日志"]
        case .storage:
            ["存储", "缓存", "日志", "图片缓存", "清理", "空间"]
        case .about:
            ["关于", "版本", "更新日志", "许可", "开源", "致谢", "深链", "第三方许可证"]
        }
    }

    /// 复用到 `AppRouteView` 的同一个路由，窄屏 push 与宽屏右栏根视图共用一套详情页。
    var route: AppRoute {
        switch self {
        case .player: .playerSettings
        case .danmaku: .danmakuSettings
        case .pluginList: .pluginList
        case .pluginShop: .pluginShop
        case .download: .downloadSettings
        case .notification: .notificationSettings
        case .theme: .themeSettings
        case .syncBackup: .syncBackup
        case .network: .networkSettings
        case .update: .updateSettings
        case .logs: .logs
        case .storage: .storage
        case .about: .about
        }
    }
}

struct SettingsGroup: Identifiable, Hashable {
    let id: String
    let title: String
    let categories: [SettingsCategory]
}

extension SettingsGroup {
    static let all: [SettingsGroup] = [
        SettingsGroup(
            id: "playback",
            title: String(localized: "播放"),
            categories: [
                SettingsCategory(
                    id: "player",
                    label: String(localized: "播放设置"),
                    description: String(localized: "解码、渲染与播放行为"),
                    symbol: "play.rectangle.on.rectangle",
                    destination: .player
                ),
                SettingsCategory(
                    id: "danmaku",
                    label: String(localized: "弹幕设置"),
                    description: String(localized: "弹幕来源与显示效果"),
                    symbol: "",
                    glyph: .settings,
                    destination: .danmaku
                ),
            ]
        ),
        SettingsGroup(
            id: "resource",
            title: String(localized: "资源"),
            categories: [
                SettingsCategory(
                    id: "plugin",
                    label: String(localized: "规则管理"),
                    description: String(localized: "番剧资源规则"),
                    symbol: "puzzlepiece.extension",
                    destination: .pluginList
                ),
                SettingsCategory(
                    id: "download",
                    label: String(localized: "下载设置"),
                    description: String(localized: "离线下载"),
                    symbol: "arrow.down.circle",
                    destination: .download
                ),
            ]
        ),
        SettingsGroup(
            id: "application",
            title: String(localized: "应用"),
            categories: [
                SettingsCategory(
                    id: "notification",
                    label: String(localized: "通知设置"),
                    description: String(localized: "追番更新提醒"),
                    symbol: "bell",
                    destination: .notification
                ),
                SettingsCategory(
                    id: "theme",
                    label: String(localized: "外观与界面"),
                    description: String(localized: "主题、显示效果与启动页"),
                    symbol: "paintpalette",
                    destination: .theme
                ),
                SettingsCategory(
                    id: "syncBackup",
                    label: String(localized: "同步设置"),
                    description: String(localized: "追番同步与多设备同步"),
                    symbol: "icloud",
                    destination: .syncBackup
                ),
                SettingsCategory(
                    id: "network",
                    label: String(localized: "网络设置"),
                    description: String(localized: "访问加速"),
                    symbol: "globe",
                    destination: .network
                ),
            ]
        ),
        SettingsGroup(
            id: "other",
            title: String(localized: "其他"),
            categories: [
                SettingsCategory(
                    id: "update",
                    label: String(localized: "更新设置"),
                    description: String(localized: "应用与规则更新"),
                    symbol: "arrow.down.app",
                    destination: .update
                ),
                SettingsCategory(
                    id: "storage",
                    label: String(localized: "存储与日志"),
                    description: String(localized: "图片缓存与错误日志"),
                    symbol: "externaldrive",
                    destination: .storage
                ),
                SettingsCategory(
                    id: "about",
                    label: String(localized: "关于"),
                    description: String(localized: "版本与开源信息"),
                    symbol: "info.circle",
                    destination: .about
                ),
            ]
        ),
    ]
}

struct SettingsScreen: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(AppRouter.self) private var router

    @State private var containerSize: CGSize = .zero
    @State private var safeAreaWidth: CGFloat = 0
    @State private var currentLocation = SettingsDetailLocation(category: .player, entry: nil)
    @State private var backStack: [SettingsDetailLocation] = []
    @State private var forwardStack: [SettingsDetailLocation] = []
    @State private var searchQuery = ""

    private var selectedDestination: SettingsCategory.Destination {
        currentLocation.category
    }

    /// 宽且高（iPad、Mac Catalyst、宽分屏）。
    private var isWideTier: Bool {
        containerSize.width >= 700 && containerSize.height >= 600
    }

    /// 宽但矮（iPhone 横屏），顶部标题用 inline。
    private var isShortTier: Bool {
        containerSize.width >= 700 && containerSize.height < 600
    }

    /// 宽屏双栏（含 iPhone 横屏）；窄屏保持原有单栏列表。
    private var usesSplitLayout: Bool {
        isWideTier || isShortTier
    }

    /// 左栏宽度按容器安全区宽度自适应：iPhone 横屏（安全区宽约 734）约 260pt，iPad / 大屏约 320–340pt。
    private var sidebarWidth: CGFloat {
        let base = safeAreaWidth > 0 ? safeAreaWidth : containerSize.width
        return min(max(base * 0.33, 260), 340)
    }

    var body: some View {
        Group {
            if usesSplitLayout {
                splitLayout
            } else {
                compactList
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(KazumiPalette.groupedBackground(for: colorScheme).ignoresSafeArea())
        .onChange(of: usesSplitLayout) { _, isSplit in
            if !isSplit {
                backStack = []
                forwardStack = []
                currentLocation = SettingsDetailLocation(category: currentLocation.category, entry: nil)
            }
        }
        .background {
            // 这里量的是忽略安全区后的整个容器尺寸，阈值判断不受刘海/灵动岛影响；
            // 两栏本身仍在安全区内排版，只有背景铺到屏幕边缘。
            GeometryReader { proxy in
                Color.clear
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                        guard size.width > 0 else { return }
                        containerSize = size
                    }
            }
            .ignoresSafeArea()
        }
        .background {
            // 安全区内的宽度，用于按比例计算左栏宽度。
            GeometryReader { proxy in
                Color.clear
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                        guard width > 0 else { return }
                        safeAreaWidth = width
                    }
            }
        }
        .navigationTitle(pageNavigationTitle)
        .navigationBarTitleDisplayMode(usesSplitLayout ? .inline : .large)
        .toolbar {
            if usesSplitLayout {
                splitHistoryToolbar
            }
        }
    }

    // MARK: - 窄屏单栏

    private var compactList: some View {
        let groups = filteredSidebarGroups
        let isSearching = !searchTokens.isEmpty
        return List {
            if groups.isEmpty {
                Section {
                    noSearchResultsRow
                }
            } else {
                ForEach(groups) { group in
                    Section {
                        ForEach(group.categories) { category in
                            categoryRow(category)
                                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
                        }
                    } header: {
                        Text(group.title)
                    }
                }
            }
            if !isSearching {
                debugSection
            }
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .scrollContentBackground(.hidden)
        .searchable(
            text: $searchQuery,
            placement: .navigationBarDrawer(displayMode: .automatic),
            prompt: "搜索"
        )
        // iOS 26 默认在搜索激活时藏起导航栏与底部标签栏，取消时再弹回来会让顶部淡出效果和底部一起跳；
        // 保持它们原位，只收起搜索框。
        .searchPresentationToolbarBehavior(.avoidHidingContent)
        .background(KazumiPalette.groupedBackground(for: colorScheme))
    }

    // MARK: - 宽屏双栏

    private var splitLayout: some View {
        HStack(spacing: 0) {
            sidebarList
                .frame(width: sidebarWidth)
                .padding(.trailing, 8)
            Divider()
            detailPane
                .padding(.leading, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var sidebarSearchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(Color.secondary)
            TextField("搜索", text: $searchQuery)
                .font(.subheadline)
                .textFieldStyle(.plain)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 36)
        .frame(maxWidth: .infinity)
        .kazumiGlassCapsule()
        .frame(minHeight: 44)
    }

    private var searchTokens: [String] {
        searchQuery
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
    }

    private var filteredSidebarGroups: [SettingsGroup] {
        let tokens = searchTokens
        guard !tokens.isEmpty else { return SettingsGroup.all }
        return SettingsGroup.all.compactMap { group in
            let categories = group.categories.filter { category in
                matchesSearch(category, groupTitle: group.title, tokens: tokens)
            }
            guard !categories.isEmpty else { return nil }
            return SettingsGroup(id: group.id, title: group.title, categories: categories)
        }
    }

    private var noSearchResultsRow: some View {
        Text("未找到匹配的设置项")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 12)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }

    private func matchesSearch(_ category: SettingsCategory, groupTitle: String, tokens: [String]) -> Bool {
        let haystack = [category.label, category.description, groupTitle] + category.destination.searchKeywords
        return tokens.allSatisfy { token in
            haystack.contains { $0.localizedCaseInsensitiveContains(token) }
        }
    }

    private var sidebarList: some View {
        let groups = filteredSidebarGroups
        let isSearching = !searchTokens.isEmpty
        return List {
            if groups.isEmpty {
                Section {
                    noSearchResultsRow
                }
            } else {
                ForEach(groups) { group in
                    Section {
                        ForEach(Array(group.categories.enumerated()), id: \.element.id) { index, category in
                            let previousSelected = index > 0
                                && group.categories[index - 1].destination == selectedDestination
                            let nextSelected = index + 1 < group.categories.count
                                && group.categories[index + 1].destination == selectedDestination
                            sidebarRow(
                                category,
                                hidesTopSeparator: previousSelected,
                                hidesBottomSeparator: nextSelected
                            )
                        }
                    } header: {
                        Text(group.title)
                    }
                }
            }
            if !isSearching {
                debugSection
            }
        }
        .scrollContentBackground(.hidden)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .safeAreaInset(edge: .top, spacing: 0) {
            // 搜索条不随列表滚动；底色用与列表背景完全一致的不透明色（OLED 纯黑也是同一色），
            // 不再用 `.bar` 材质（会在纯黑上发灰成一块明显长方形）；
            // 底色向上延伸到导航栏下方，底部 10pt 渐隐让滚动内容干净收进搜索条下沿。
            sidebarSearchField
                .padding(.horizontal, 12)
                .padding(.top, 2)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity)
                .background {
                    Rectangle()
                        .fill(KazumiPalette.groupedBackground(for: colorScheme))
                        .mask {
                            VStack(spacing: 0) {
                                Rectangle()
                                LinearGradient(
                                    colors: [Color.black, Color.black.opacity(0)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                                .frame(height: 10)
                            }
                        }
                        .ignoresSafeArea(edges: .top)
                }
        }
    }

    /// 双栏模式下原生导航栏不显示标题（右栏二级页标题显示在 `.topBarLeading` 胶囊右侧），
    /// 窄屏单栏保持原来的「设置」大标题。
    private var pageNavigationTitle: LocalizedStringKey {
        usesSplitLayout ? "" : "设置"
    }

    /// 右栏：零嵌套 `NavigationStack`，由外层唯一 `NavigationStack` 承载原生导航栏，
    /// 这里用轻量 SwiftUI 历史栈切换分类根页（`entry == nil`）与二级页（`entry != nil`）。
    private var detailPane: some View {
        Group {
            if let entry = currentLocation.entry {
                detailView(for: entry)
            } else {
                AppRouteView(route: currentLocation.category.route)
            }
        }
        .id(currentLocation)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.settingsDetailPush, SettingsDetailPush(
            pushEntry: { entry in
                push(entry)
            },
            pop: {
                goBack()
            }
        ))
    }

    @ViewBuilder
    private func detailView(for entry: SettingsDetailEntry) -> some View {
        switch entry {
        case .route(let route):
            AppRouteView(route: route)
        case .page(let page):
            SettingsDetailPageView(page: page)
        }
    }

    /// 选中行按原生设置页的做法隐藏它上下两条分割线；
    /// 相邻行面向选中行的那一条也一起隐藏，避免共享的分隔线由邻行画出来。
    private func sidebarRow(
        _ category: SettingsCategory,
        hidesTopSeparator: Bool,
        hidesBottomSeparator: Bool
    ) -> some View {
        let isSelected = category.destination == selectedDestination
        let selectedFill = KazumiPalette.accent(for: colorScheme)
            .opacity(colorScheme == .dark ? 0.24 : 0.14)
        var hiddenSeparatorEdges: VerticalEdge.Set = []
        if isSelected || hidesTopSeparator { hiddenSeparatorEdges.insert(.top) }
        if isSelected || hidesBottomSeparator { hiddenSeparatorEdges.insert(.bottom) }
        return Button {
            select(category.destination)
        } label: {
            HStack(spacing: 12) {
                settingsIcon(category)
                    .foregroundStyle(KazumiPalette.accent(for: colorScheme))
                    .frame(width: 30)
                Text(category.label)
                    .font(.body.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(isSelected ? selectedFill : KazumiPalette.groupedRow(for: colorScheme))
        .listRowSeparator(.hidden, edges: hiddenSeparatorEdges)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - 右栏历史栈

    private func select(_ destination: SettingsCategory.Destination) {
        navigate(to: SettingsDetailLocation(category: destination, entry: nil))
    }

    private func push(_ entry: SettingsDetailEntry) {
        navigate(to: SettingsDetailLocation(category: currentLocation.category, entry: entry))
    }

    private func navigate(to target: SettingsDetailLocation) {
        guard target != currentLocation else { return }
        backStack.append(currentLocation)
        forwardStack.removeAll()
        currentLocation = target
    }

    private func goBack() {
        guard let previous = backStack.popLast() else { return }
        forwardStack.append(currentLocation)
        currentLocation = previous
    }

    private func goForward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(currentLocation)
        currentLocation = next
    }

    // MARK: - 原生导航栏：< | > 原生液态玻璃胶囊 + 二级页标题

    /// `.topBarLeading` 紧跟系统返回按钮自然排布；iPhone Duo 上系统会把它和返回按钮一起收进竖栏。
    /// 两个箭头放进 `ToolbarItemGroup`，由系统共享同一颗原生液态玻璃胶囊（不再自绘 `.kazumiGlassCapsule`，避免叠两层玻璃）；
    /// 二级页标题单独作为 `.topBarLeading` 项并隐藏共享玻璃背景，只显示文字、不会被包进箭头胶囊里。
    @ToolbarContentBuilder
    private var splitHistoryToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarLeading) {
            historyButton(
                systemName: "chevron.left",
                label: "后退",
                isEnabled: !backStack.isEmpty,
                action: goBack
            )
            historyButton(
                systemName: "chevron.right",
                label: "前进",
                isEnabled: !forwardStack.isEmpty,
                action: goForward
            )
        }

        if let entry = currentLocation.entry {
            let title = entry.splitTitle
            if !title.isEmpty {
                ToolbarItem(placement: .topBarLeading) {
                    Text(title)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 280, alignment: .leading)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(Color.primary)
                        .accessibilityAddTraits(.isHeader)
                }
                .hidesSharedToolbarBackground()
            }
        }
    }

    private func historyButton(
        systemName: String,
        label: LocalizedStringKey,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isEnabled ? Color.primary : Color.primary.opacity(0.28))
                .frame(width: 44, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(Text(label))
    }

    // MARK: - 分类行

    private func categoryRow(_ category: SettingsCategory) -> some View {
        Button { router.push(category.destination.route) } label: { tile(category) }
            .buttonStyle(.plain)
    }

    @ViewBuilder
    private var debugSection: some View {
        #if DEBUG
        Section("开发验证") {
            NavigationLink {
                KazumiIntentDebugView()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "command")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(KazumiPalette.accent(for: colorScheme))
                        .frame(width: 30)
                    Text("快捷指令验证")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
            }
            .accessibilityIdentifier("debug-intents")
        }
        #endif
    }

    @ViewBuilder
    private func settingsIcon(_ category: SettingsCategory) -> some View {
        if let glyph = category.glyph {
            Image.danmaku(glyph, size: DanmakuGlyph.Size.settingsTile)
        } else {
            Image(systemName: category.symbol)
                .font(.system(size: 18, weight: .semibold)) // 图标尺寸：与列表其他分类图标的视觉大小对齐
        }
    }

    private func tile(_ category: SettingsCategory) -> some View {
        HStack(spacing: 12) {
            settingsIcon(category)
                .foregroundStyle(KazumiPalette.accent(for: colorScheme))
                .frame(width: 30)
            Text(category.label)
                .font(.body)
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

private extension ToolbarContent {
    /// iOS 26 起同一侧相邻的工具栏项默认共享一颗液态玻璃胶囊；`.hidden` 让这一项不带玻璃、独立排在胶囊外。
    @ToolbarContentBuilder
    func hidesSharedToolbarBackground() -> some ToolbarContent {
        if #available(iOS 26.0, *) {
            sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}
