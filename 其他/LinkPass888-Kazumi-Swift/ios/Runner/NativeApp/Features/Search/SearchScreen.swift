//
//  SearchScreen.swift
//  Kazumi
//
//  1:1 复刻 lib/pages/search/search_page.dart：
//  * 顶部使用导航栏原生搜索，以图搜番保留在工具栏；
//  * 未搜索时展示「按条件查找」入口（条件串只在内部拼，屏上不出现搜索语法）；
//  * 搜索结果复用推荐页的竖版卡片网格，滚到底自动续页。
//

import SwiftUI

struct SearchScreen: View {
    var initialKeyword: String = ""
    /// 卡片 → 详情页缩放转场所属的命名空间（由所在导航栈提供）。
    var zoomNamespace: Namespace.ID?

    @State private var controller = SearchController()
    /// 当前这一轮主动搜索的任务：换词 / 清空时先取消旧的，别让它继续翻页或回写结果。
    @State private var searchTask: Task<Void, Never>?
    /// 绑定搜索页生命周期：只要还在搜索页会话内（进出以图搜番、看番剧详情）就保留识图结果；
    /// 真正退出搜索页销毁时才自动清空 `ImageSearchSession`。
    @State private var imageSearchLifetime = SearchSessionImageLifetime()
    @State private var submittedQuery: String?
    @State private var input = ""
    @State private var didHandleInitialKeyword = false
    @State private var isShowingFilters = false
    @State private var isShowingImageSearch = false
    /// 两颗「隐藏」开关：不在条件串里，是搜索页自己的设置（与 main 一致），落盘记住。
    @State private var notShowWatched = UserDefaults.standard.bool(forKey: "kazumi.settings.searchNotShowWatched")
    @State private var notShowAbandoned = UserDefaults.standard.bool(forKey: "kazumi.settings.searchNotShowAbandoned")
    /// 缓存最近搜索及其可读文案，避免搜索框每次击键重读磁盘并反复跑 9 个正则。
    @State private var recentItems: [RecentSearchItem] = []
    /// 当前搜索结果的条件缓存：只在 submittedQuery 变化时重新解析，
    /// 不再每次 body 求值都重跑 9 轮正则。
    @State private var cachedFilterState = SearchFilterState()
    /// 当前要隐藏的番剧 id 集合：随 library 收藏状态与两颗隐藏开关更新。
    @State private var hiddenIDs: Set<Int> = []
    /// 隐藏看过／抛弃之后剩下的可见条目：只在列表或隐藏集合变化时重算。
    @State private var cachedVisibleItems: [BangumiItem] = []
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(AppRouter.self) private var router
    @Environment(LibraryStore.self) private var library
    /// 量到的页面尺寸（§6.0：列数与限宽都按容器算，不按整屏）。
    @State private var containerSize: CGSize = .zero

    private var isWideTier: Bool {
        containerSize.width >= 700 && containerSize.height >= 600
    }

    private var hasSearched: Bool { submittedQuery != nil }



    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                // 量到 0 不排版（N4）：首帧没量到容器宽之前不画、也不按满宽排。
                if containerSize.width > 0 {
                    if hasSearched {
                        results
                    } else {
                        discovery
                    }
                }
            }
            .padding(.top, hasSearched ? 8 : 16)
        }
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { size in
            // 量到 0 不覆盖上一帧（N4）。
            if size.width > 0 { containerSize = size }
        }
        // 顶部滚动边缘：渐进模糊（.soft）。
        .scrollEdgeEffectStyle(.soft, for: .top)
        .scrollDismissesKeyboard(.immediately)
        .background(KazumiPalette.background(for: colorScheme).ignoresSafeArea())
        .navigationTitle("搜索")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $input,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "搜索番剧名称"
        )
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .onSubmit(of: .search) { submit(input) }
        .onChange(of: input) { oldValue, newValue in
            if newValue.isEmpty, !oldValue.isEmpty {
                clearSearch()
            }
        }
        .onChange(of: submittedQuery, initial: true) { _, newValue in
            refreshFilterState(for: newValue)
        }
        .onChange(of: library.entries, initial: true) { _, _ in
            refreshVisibility()
        }
        .onChange(of: controller.bangumiList, initial: true) { _, _ in
            refreshVisibleItems()
        }
        .onChange(of: notShowWatched) { _, _ in
            refreshVisibility()
        }
        .onChange(of: notShowAbandoned) { _, _ in
            refreshVisibility()
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    openImageSearch()
                } label: {
                    Label("以图搜番", systemImage: "photo.on.rectangle")
                        .foregroundStyle(.primary)
                }
                .tint(.primary)
                .accessibilityLabel("以图搜番")
            }
        }
        .sheet(isPresented: $isShowingFilters) {
            SearchFilterSheet(
                initial: SearchParser(input).toFilterState(),
                notShowWatched: notShowWatched,
                notShowAbandoned: notShowAbandoned
            ) { result in
                notShowWatched = result.notShowWatched
                notShowAbandoned = result.notShowAbandoned
                UserDefaults.standard.set(notShowWatched, forKey: "kazumi.settings.searchNotShowWatched")
                UserDefaults.standard.set(notShowAbandoned, forKey: "kazumi.settings.searchNotShowAbandoned")
                submit(SearchParser.fromFilterState(result.state))
            }
        }
        .navigationDestination(isPresented: $isShowingImageSearch) {
            ImageSearchScreen { keyword in
                submit(keyword)
            }
        }
        .onAppear {
            reloadRecentItems()
            submitIncomingSearch()
        }
        .onChange(of: router.pendingSearchKeyword) {
            submitIncomingSearch()
        }
    }

    // MARK: - 发现态

    private var discovery: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                isShowingFilters = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 36, height: 36)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.secondary.opacity(0.14))
                        )
                        .fixedSize()
                    VStack(alignment: .leading, spacing: 2) {
                        Text("按条件查找")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("题材、放送时间与评分")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .background(
                    KazumiPalette.cardShape(cornerRadius: 16, scheme: colorScheme)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.1 : 0.06), lineWidth: 0.5)
                )
            }
            .buttonStyle(SearchCardButtonStyle())
            .padding(.horizontal, 16)

            recentSearches
        }
        // 入口宽档限宽 700 居中（§6.3）。
        .frame(maxWidth: isWideTier ? 700 : .infinity)
        .frame(maxWidth: .infinity)
    }

    private struct RecentSearchItem: Identifiable, Hashable {
        let query: String
        let label: String
        var id: String { query }
    }

    private func reloadRecentItems() {
        recentItems = SearchHistoryStore.load().prefix(8).map { keyword in
            RecentSearchItem(query: keyword, label: readable(keyword))
        }
    }

    /// 最近搜索：与原版一致，最多 10 条，点击即搜。
    @ViewBuilder
    private var recentSearches: some View {
        if !recentItems.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("最近搜索")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("查看全部") { router.push(.webSearchHistory) }
                        .font(.caption)
                }
                .padding(.horizontal, 20)

                // 流式排法照详情页那排标签（`KazumiFlowLayout`）：每颗胶囊按自己文字的
                // 宽度拉长，一行装不下就整颗换到下一行——不再挤在等宽格子里把番名
                // 折成两行。只有单颗比整行还宽时才在胶囊里折行，绝不出现省略号。
                KazumiFlowLayout(spacing: 8, rowSpacing: 8) {
                    ForEach(recentItems) { item in
                        Button {
                            // LP 3072：历史里那条写人话（后宫），点它搜索框里要放查询串
                            // （tag:后宫），按条件查找里那颗标签也就是选中的——都走同一份状态。
                            submit(item.query)
                        } label: {
                            Text(item.label)
                                .font(.footnote)
                                .lineLimit(nil)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(Color.secondary.opacity(0.12))
                                )
                                .foregroundStyle(.primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }
            .padding(.top, 28)
        }
    }

    // MARK: - 结果

    private func refreshFilterState(for query: String?) {
        cachedFilterState = SearchParser(query ?? "").toFilterState()
    }

    /// 重建「看过／抛弃」隐藏集合并重新过滤可见条目（对应 main 的 _resultSlivers 前半段）。
    private func refreshVisibility() {
        var hidden: Set<Int> = []
        if notShowWatched || notShowAbandoned {
            for entry in library.entries {
                let type = CollectType(rawValue: entry.type)
                if notShowWatched, type == .watched { hidden.insert(entry.id) }
                if notShowAbandoned, type == .dropped { hidden.insert(entry.id) }
            }
        }
        if hidden != hiddenIDs { hiddenIDs = hidden }
        applyVisibleFilter(hidden)
    }

    private func refreshVisibleItems() {
        applyVisibleFilter(hiddenIDs)
    }

    private func applyVisibleFilter(_ hidden: Set<Int>) {
        let list = controller.bangumiList
        let visible = hidden.isEmpty ? list : list.filter { !hidden.contains($0.id) }
        if visible != cachedVisibleItems { cachedVisibleItems = visible }
    }

    /// 结果表头：标题 + 结果数 + 排序 + 筛选入口，一行读完（LP 3068）。
    private func resultsHeader(shownCount: Int) -> some View {
        let state = cachedFilterState
        let countLabel = countText(shownCount: shownCount)
        // LP 3068：「搜索结果」右边只放搜到多少部，条件串本身不在这儿重复一遍
        // （它就在上面搜索框里，能直接改）。
        return VStack(alignment: .leading, spacing: 6) {
            // 辅助功能字号下「搜索结果」加结果数就把一行占满，排序和筛选按钮被挤，
            // 结果数被截成「11…」、排序名竖成一字一行（Ato 6561）。
            // 大字号下拆两行：第一行标题加结果数，第二行排序和筛选。
            if dynamicTypeSize.isAccessibilitySize {
                HStack(spacing: 4) {
                    Text("搜索结果")
                        .font(.headline)
                    Text(countLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)
                }
                HStack(spacing: 4) {
                    Spacer(minLength: 8)
                    sortControl(state)
                    filterButton(state)
                }
            } else {
                HStack(spacing: 4) {
                    Text("搜索结果")
                        .font(.headline)
                    Text(countLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.leading, 4)
                    Spacer(minLength: 8)
                    sortControl(state)
                    filterButton(state)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    @ViewBuilder
    private func sortControl(_ state: SearchFilterState) -> some View {
        if !state.isIdSearch {
            sortMenu(current: state.sort)
                .padding(.trailing, 4)
        }
    }

    private func filterButton(_ state: SearchFilterState) -> some View {
        Button {
            isShowingFilters = true
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .overlay(alignment: .topTrailing) {
                    if state.hasAdvancedFilters {
                        Circle()
                            .fill(KazumiPalette.accent(for: colorScheme))
                            .frame(width: 7, height: 7)
                            .padding(.top, 8)
                            .padding(.trailing, 8)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("筛选番剧")
    }

    /// 结果数那行：搜索中 / 共几部 / 被隐藏了几部（与 main 同一句）。
    private func countText(shownCount: Int) -> String {
        let allCount = controller.bangumiList.count
        if controller.isLoading && allCount == 0 { return String(localized: "正在搜索…") }
        if shownCount < allCount {
            return String(localized: "\(String(describing: shownCount)) 部番剧 · 隐藏 \(String(describing: allCount - shownCount)) 部")
        }
        return String(localized: "\(String(describing: shownCount)) 部番剧")
    }

    /// 排序：按热度 / 排名 / 评分 / 匹配（原版是同一颗菜单，改完立刻重搜）。
    private func sortMenu(current: String) -> some View {
        Menu {
            ForEach(["heat", "rank", "score", "match"], id: \.self) { value in
                Button {
                    var state = cachedFilterState
                    state.sort = value
                    submit(SearchParser.fromFilterState(state))
                } label: {
                    if value == current {
                        Label(String(localized: "按\(String(describing: SearchFilterState.sortLabel(value)))排序"), systemImage: "checkmark")
                    } else {
                        Text(String(localized: "按\(String(describing: SearchFilterState.sortLabel(value)))排序"))
                    }
                }
            }
        } label: {
            // LP 3048 / 3072：只写「热度」这类名字，颜色提上来，右边跟一个下箭头——
            // 跟别的菜单长一个样，让人看得出这是能点的。
            HStack(spacing: 4) {
                Text(SearchFilterState.sortLabel(current))
                    .font(.subheadline.weight(.medium))
                // 尖角 17 半粗，跟时间表标题那颗一档（Colo 3085）。
                Image(systemName: "chevron.down")
                    .font(.system(size: 17, weight: .semibold))
            }
            .foregroundStyle(.primary)
            // 内边距 12 / 14，命中区撑到 44（Colo 3085）。
            .padding(.horizontal, 12)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
    }

    /// 历史串翻成人话：条件串本身不给用户看（LP 3022）。
    private func readable(_ query: String) -> String {
        let text = SearchParser(query).toFilterState().readableQuery
        return text.isEmpty ? query : text
    }

    @ViewBuilder
    private var results: some View {
        let items = cachedVisibleItems
        resultsHeader(shownCount: items.count)

        if controller.isLoading && controller.bangumiList.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
        } else if controller.bangumiList.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 36, weight: .semibold))
                    .foregroundStyle(.tertiary)
                Text("没有找到番剧")
                    .font(.headline)
                Button("修改条件") { isShowingFilters = true }
                    .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 60)
        } else {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                ForEach(items) { item in
                    SearchResultCard(item: item, width: cardWidth, zoomNamespace: zoomNamespace)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)

            Color.clear
                .frame(height: 1)
                .task(id: "\(controller.bangumiList.count)/\(items.count)") {
                    await loadMoreIfNeeded()
                }
        }
    }

    /// 列数按容器宽算（§6.0 / §6.3）：max(2, floor(可用宽 / 180))，宽档再封顶 6 列。
    /// 列间距 12、行间距 20；卡宽 =(可用宽 −(列数−1)×12)/列数，402 屏是 179。
    /// Ato 6561：辅助功能字号下两列装不下评分和年份（「3.1 202 5」就是这么断的），
    /// 改成一列。
    private var availableWidth: CGFloat {
        max(0, containerSize.width - 32)
    }

    private var columnCount: Int {
        if dynamicTypeSize.isAccessibilitySize { return 1 }
        let count = max(2, Int(floor(availableWidth / 180)))
        return isWideTier ? min(count, 6) : count
    }

    private var cardWidth: CGFloat {
        guard availableWidth > 0 else { return 0 }
        let width = (availableWidth - CGFloat(columnCount - 1) * 12) / CGFloat(columnCount)
        // 辅助功能字号单列时卡片不跟着整屏长（§6.3）：封顶到宽档 6 列的列宽。
        if isWideTier && dynamicTypeSize.isAccessibilitySize {
            return min(width, 218)
        }
        return width
    }

    private var columns: [GridItem] {
        Array(
            repeating: GridItem(.fixed(cardWidth), spacing: 12, alignment: .top),
            count: columnCount
        )
    }

    // MARK: - 行为

    /// 对应 _imageSearch：打开以图搜番。
    private func openImageSearch() {
        isShowingImageSearch = true
    }

    private func submitIncomingSearch() {
        let prefill = didHandleInitialKeyword ? "" : initialKeyword
        // 即使随后清空或从子页返回，也不再提交路由的预填词。
        didHandleInitialKeyword = true
        if let picked = router.pendingSearchKeyword {
            router.pendingSearchKeyword = nil
            submit(picked)
        } else if !prefill.isEmpty {
            submit(prefill)
        }
    }

    private func clearSearch() {
        searchTask?.cancel()
        searchTask = nil
        submittedQuery = nil
        cachedFilterState = SearchFilterState()
        controller.clear()
    }

    private func submit(_ value: String) {
        searchTask?.cancel()
        let state = SearchParser(value).toFilterState()
        let query = SearchParser.fromFilterState(state)
        input = query
        submittedQuery = query
        cachedFilterState = state
        if !query.isEmpty {
            SearchHistoryStore.record(query)
            reloadRecentItems()
        }
        searchTask = Task {
            guard submittedQuery == query else { return }
            await controller.searchBangumi(query, type: "init")
        }
    }

    private func loadMoreIfNeeded() async {
        guard !controller.isLoading, controller.hasMoreSearchResults,
              let query = submittedQuery else { return }
        await controller.searchBangumi(query)
    }
}



private struct SearchCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// 搜索页退出导航栈被释放时自动清空以图搜番会话缓存（退以图搜番不清，退搜索页才清）。
private final class SearchSessionImageLifetime {
    deinit {
        Task { @MainActor in
            ImageSearchSession.shared.reset()
        }
    }
}
