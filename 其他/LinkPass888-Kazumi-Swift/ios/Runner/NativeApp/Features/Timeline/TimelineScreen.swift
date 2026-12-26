import SwiftUI

struct TimelineScreen: View {
    var zoomNamespace: Namespace.ID?

    @Environment(SettingsStore.self) private var settings
    @State private var controller = TimelineController()
    @State private var selectedWeekday = TimelineScreen.todayIndex
    @State private var weekdayDragX: CGFloat?
    @State private var pageOffsetX: CGFloat = 0
    @State private var pageViewportWidth: CGFloat = 1
    @State private var hasAlignedInitialPage = TimelineScreen.todayIndex == 0

    @Environment(LibraryStore.self) private var library
    @Environment(AppRouter.self) private var router
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var containerSize: CGSize = .zero

    private var isShortTier: Bool {
        containerSize.width >= 700 && containerSize.height < 600
    }

    @State private var detailItemID: Int?
    @State private var flashItemID: Int?
    @State private var flashVisible = true
    @State private var zoomSuppressedIDs: Set<Int> = []

    private static let weekdayTitles = [String(localized: "一"), String(localized: "二"), String(localized: "三"), String(localized: "四"), String(localized: "五"), String(localized: "六"), String(localized: "日")]

    private static var todayIndex: Int {
        max(0, min(6, DateTimeHelper.isoWeekday(Date()) - 1))
    }

    private var collectTypes: [Int: CollectType] {
        library.entries.reduce(into: [Int: CollectType]()) { result, entry in
            result[entry.id] = entry.collectType
        }
    }

    // MARK: - 派生数据缓存

    private struct HorizontalInsets: Equatable {
        var leading: CGFloat = 0
        var trailing: CGFloat = 0
    }

    @State private var watchingIDs: Set<Int> = []
    @State private var watchedIDs: Set<Int> = []
    @State private var droppedIDs: Set<Int> = []
    @State private var filteredCalendar: [[BangumiItem]] = []
    @State private var coverPrefetch: Task<Void, Never>?
    @State private var cachedWindowInsets = HorizontalInsets()

    private func rebuildLibraryIDs() {
        var watching = Set<Int>()
        var watched = Set<Int>()
        var dropped = Set<Int>()
        for entry in library.entries {
            switch entry.collectType {
            case .watching: watching.insert(entry.id)
            case .watched: watched.insert(entry.id)
            case .dropped: dropped.insert(entry.id)
            default: break
            }
        }
        watchingIDs = watching
        watchedIDs = watched
        droppedIDs = dropped
        rebuildFilteredCalendar()
    }

    private func rebuildFilteredCalendar() {
        filteredCalendar = controller.filterCalendar(
            watchingIDs: watchingIDs,
            watchedIDs: watchedIDs,
            droppedIDs: droppedIDs
        )
    }

    var body: some View {
        content
            .onGeometryChange(for: CGSize.self) { proxy in
                proxy.size
            } action: { size in
                guard size.width > 0 else { return }
                containerSize = size
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                weekdaySelector
                    .background(KazumiPalette.background(for: colorScheme), ignoresSafeAreaEdges: .top)
            }
            .background(KazumiPalette.background(for: colorScheme).ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(KazumiPalette.background(for: colorScheme), for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                seasonTitleButton
            }
            ToolbarItem(placement: .topBarTrailing) {
                optionsButton
            }
        }
        .onAppear {
            controller.loadIfNeeded(collectTypes: collectTypes)
            controller.refreshEpisodeCounts()
        }
        .onDisappear {
            coverPrefetch?.cancel()
            coverPrefetch = nil
        }
        .onChange(of: library.entries, initial: true) { oldValue, newValue in
            rebuildLibraryIDs()
            guard !oldValue.isEmpty || !newValue.isEmpty else { return }
            if controller.bangumiCalendar.contains(where: { !$0.isEmpty }) {
                controller.refreshCustomEntries(collectTypes: collectTypes)
            }
        }
        .onChange(of: controller.bangumiCalendar, initial: true) { _, _ in
            rebuildFilteredCalendar()
            prepareWeekdayMove()
            prefetchCovers()
            controller.refreshEpisodeCounts()
        }
        .onChange(of: filterScrollKey) { _, _ in
            rebuildFilteredCalendar()
        }
        .onChange(of: BangumiTimelineStore.shared.revision) { _, _ in
            controller.refreshCustomEntries(collectTypes: collectTypes)
        }
        .onChange(of: openedDetailID) { _, new in
            if let new {
                detailItemID = new
            } else {
                detailItemID = nil
                startFlashIfNeeded()
            }
        }
    }

    // MARK: - 详情开合

    private var openedDetailID: Int? {
        if case .bangumiInfo(let bangumiID, _) = router.timelinePath.last { return bangumiID }
        return nil
    }

    private func prepareWeekdayMove() {
        guard let detailItemID else { return }
        let newDay = filteredCalendar.firstIndex { day in
            day.contains { $0.id == detailItemID }
        }
        guard let newDay, newDay != selectedWeekday else { return }
        zoomSuppressedIDs.insert(detailItemID)
        flashItemID = detailItemID
        flashVisible = false
        selectedWeekday = newDay
    }

    private func startFlashIfNeeded() {
        guard let flashItemID else { return }
        withAnimation(.easeOut(duration: 0.18)) {
            flashVisible = true
        }
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            if self.flashItemID == flashItemID {
                self.flashItemID = nil
                self.zoomSuppressedIDs.remove(flashItemID)
            }
        }
    }

    // MARK: - 头部

    private var seasonTitleButton: some View {
        let selectedYear = Calendar(identifier: .gregorian).component(.year, from: controller.selectedDate)
        return Menu {
            if let currentYear = Self.seasonYears.first {
                Section(String(currentYear)) {
                    seasonMenuItems(for: currentYear)
                }
            }
            Section("往年") {
                ForEach(Array(Self.seasonYears.dropFirst()), id: \.self) { year in
                    Menu {
                        seasonMenuItems(for: year)
                    } label: {
                        if selectedYear == year {
                            Label(String(year), systemImage: "checkmark")
                        } else {
                            Text(String(year))
                        }
                    }
                }
            }
        } label: {
            let label = Group {
                HStack(spacing: 4) {
                    Text("新番")
                        .font(isShortTier ? Font.title3.weight(.semibold) : Font.largeTitle.weight(.semibold))
                        .tracking(-0.4)
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.secondary)
                }
                Text(controller.seasonLabel)
                    .font(.footnote)
                    .foregroundStyle(Color.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            }
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 2) { label }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 10) { label }
                }
            }
        }
        .tint(Color.primary)
        .accessibilityLabel(String(localized: "新番，切换放送季度，当前 \(controller.seasonLabel)"))
    }

    @ViewBuilder
    private func seasonMenuItems(for year: Int) -> some View {
        ForEach([10, 7, 4, 1], id: \.self) { month in
            let date = Self.seasonStart(year: year, month: month)
            if date <= Date() {
                let selected = AnimeSeason.isSameSeason(controller.selectedDate, date)
                Button {
                    selectSeason(date)
                } label: {
                    let title = String(localized: "\(AnimeSeason.seasonString(month: month))季")
                    if selected {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Text(title)
                    }
                }
            }
        }
    }

    private var optionsButton: some View {
        let filterCount = controller.activeFilterCount
        let hasFilters = filterCount > 0
        return Menu {
            Picker("排序", selection: sortBinding) {
                ForEach(TimelineSort.allCases) { option in
                    Text(option.title).tag(option)
                }
            }

            Section {
                Toggle("隐藏看过的番剧", isOn: notShowWatchedBinding)
                Toggle("隐藏抛弃的番剧", isOn: notShowAbandonedBinding)
                Toggle("只看正在追的番剧", isOn: onlyShowWatchingBinding)
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .foregroundStyle(hasFilters ? KazumiPalette.accent(for: colorScheme) : Color.secondary)
        }
        .accessibilityLabel("排序与筛选")
        .accessibilityValue(
            hasFilters
                ? String(localized: "\(controller.sort.title)，已启用 \(filterCount) 项筛选")
                : String(localized: "\(controller.sort.title)，未启用筛选")
        )
    }

    private var sortBinding: Binding<TimelineSort> {
        Binding(
            get: { controller.sort },
            set: { newValue in
                guard newValue != controller.sort else { return }
                controller.changeSort(newValue)
            }
        )
    }

    // MARK: - 星期选择器

    private static let weekdayTrackHeight: CGFloat = 44
    private static let weekdayGlassInset: CGFloat = 3

    private var weekdaySelector: some View {
        Group {
            if settings.timelineShowCount {
                sliderWeekdaySelector
            } else {
                segmentedWeekdaySelector
            }
        }
    }

    private var segmentedWeekdaySelector: some View {
        Picker("星期", selection: Binding(
            get: { selectedWeekday },
            set: { selectWeekday($0) }
        )) {
            ForEach(Array(Self.weekdayTitles.indices), id: \.self) { day in
                Text(dayTitle(day)).tag(day)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    private var sliderWeekdaySelector: some View {
        GeometryReader { proxy in
            let cellWidth = max(proxy.size.width, 1) / 7
            let pageFloat = pageViewportWidth > 1 ? pageOffsetX / max(pageViewportWidth, 1) : CGFloat(selectedWeekday)
            let trackingX = cellWidth * (pageFloat + 0.5)
            let restX = cellWidth * (CGFloat(selectedWeekday) + 0.5)
            let isPaging = hasAlignedInitialPage && abs(pageFloat - CGFloat(selectedWeekday)) > 0.01
            let baseX: CGFloat = isPaging ? trackingX : restX
            let centerX: CGFloat = {
                guard let x = weekdayDragX else { return baseX }
                return min(max(x, cellWidth / 2), max(proxy.size.width - cellWidth / 2, cellWidth / 2))
            }()

            ZStack(alignment: .topLeading) {
                Capsule(style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.06), radius: 6, y: 2)

                weekdaySlider(centerX: centerX, cellWidth: cellWidth)

                weekdayLabels
            }
            .frame(height: Self.weekdayTrackHeight)
            .contentShape(Capsule(style: .continuous))
            .onTapGesture { location in
                selectWeekday(weekdayIndex(at: location.x, cellWidth: cellWidth))
            }
            .gesture(weekdayDragGesture(width: proxy.size.width))
        }
        .frame(height: Self.weekdayTrackHeight)
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private func weekdaySlider(centerX: CGFloat, cellWidth: CGFloat) -> some View {
        let inset = Self.weekdayGlassInset
        let width = max(cellWidth - inset * 2, 1)
        return Capsule(style: .continuous)
            .fill(Color.primary.opacity(0.08))
            .frame(width: width, height: Self.weekdayTrackHeight - inset * 2)
            .offset(x: centerX - width / 2, y: inset)
    }

    private var weekdayLabels: some View {
        HStack(spacing: 0) {
            ForEach(0..<7, id: \.self) { day in
                weekdayCell(day)
            }
        }
        .frame(height: Self.weekdayTrackHeight)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("放送星期")
    }

    private func weekdayCell(_ day: Int) -> some View {
        let isSelected = day == selectedWeekday
        return VStack(spacing: 1) {
            Text(dayTitle(day))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(countText(day))
                .font(.caption2.weight(.medium))
                .foregroundStyle(KazumiPalette.secondaryText(for: colorScheme))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.weekdayTrackHeight)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "\(spokenDayTitle(day))，\(countText(day)) 部"))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { selectWeekday(day) }
    }

    private func dayTitle(_ day: Int) -> String {
        isTodayColumn(day) ? String(localized: "今天") : String(localized: "周\(Self.weekdayTitles[day])")
    }

    private func spokenDayTitle(_ day: Int) -> String {
        isTodayColumn(day) ? String(localized: "今天") : String(localized: "星期\(Self.weekdayTitles[day])")
    }

    private func isTodayColumn(_ day: Int) -> Bool {
        controller.isCurrentSeason && day == Self.todayIndex
    }

    private func countText(_ day: Int) -> String {
        if controller.isLoading && controller.bangumiCalendar.allSatisfy({ $0.isEmpty }) {
            return "—"
        }
        return "\(filteredCalendar.indices.contains(day) ? filteredCalendar[day].count : 0)"
    }

    private func selectWeekday(_ day: Int) {
        guard day != selectedWeekday else { return }
        withAnimation(.spring(response: 0.48, dampingFraction: 0.86)) {
            selectedWeekday = day
        }
    }

    private func weekdayDragGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let cellWidth = max(width, 1) / 7
                if abs(value.translation.width) > 4 || weekdayDragX != nil {
                    let x = min(max(value.location.x, cellWidth / 2),
                                max(width - cellWidth / 2, cellWidth / 2))
                    withAnimation(.interactiveSpring(response: 0.18, dampingFraction: 0.82)) {
                        weekdayDragX = x
                    }
                    let day = weekdayIndex(at: value.location.x, cellWidth: cellWidth)
                    if day != selectedWeekday {
                        withAnimation(.spring(response: 0.48, dampingFraction: 0.86)) {
                            selectedWeekday = day
                        }
                    }
                }
            }
            .onEnded { value in
                let cellWidth = max(width, 1) / 7
                let x = min(max(value.location.x, 0), max(width, 1) - 0.001)
                let day = weekdayIndex(at: x, cellWidth: cellWidth)
                withAnimation(.spring(response: 0.48, dampingFraction: 0.86)) {
                    selectedWeekday = day
                    weekdayDragX = nil
                }
            }
    }

    private func weekdayIndex(at x: CGFloat, cellWidth: CGFloat) -> Int {
        min(max(Int((x / cellWidth).rounded(.down)), 0), 6)
    }

    // MARK: - 内容

    @ViewBuilder
    private var content: some View {
        if controller.isLoading && controller.bangumiCalendar.allSatisfy({ $0.isEmpty }) {
            TimelineSkeletonList()
        } else if controller.isTimeOut {
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 38, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("本季时间表加载失败")
                    .font(.headline)
                Button("重试") {
                    selectSeason(controller.selectedDate)
                }
                .buttonStyle(.borderedProminent)
                .foregroundStyle(KazumiPalette.onAccent(for: colorScheme))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            GeometryReader { pageProxy in
                let windowInsets = cachedWindowInsets
                let leadingInset = max(pageProxy.safeAreaInsets.leading, windowInsets.leading)
                let trailingInset = max(pageProxy.safeAreaInsets.trailing, windowInsets.trailing)
                let pageW = max(pageProxy.size.width
                    + pageProxy.safeAreaInsets.leading
                    + pageProxy.safeAreaInsets.trailing, 1)
                let contentW = max(1, pageW - leadingInset - trailingInset)
                ScrollViewReader { scrollProxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(0..<7, id: \.self) { day in
                            dayPage(
                                day,
                                contentWidth: contentW,
                                leadingInset: leadingInset,
                                trailingInset: trailingInset
                            )
                            .frame(width: pageW)
                            .id(day)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.paging)
                .scrollPosition(id: Binding<Int?>(get: { selectedWeekday }, set: { if let v = $0 { selectedWeekday = v } }))
                .scrollIndicators(.hidden)
                .frame(width: pageW)
                .ignoresSafeArea(.container, edges: .horizontal)
                .opacity(hasAlignedInitialPage ? 1 : 0)
                .onScrollGeometryChange(for: CGFloat.self, of: { geo in
                    geo.contentOffset.x
                }, action: { _, new in
                    guard settings.timelineShowCount, hasAlignedInitialPage else { return }
                    pageOffsetX = new
                })
                .onAppear {
                    pageViewportWidth = pageW
                    cachedWindowInsets = Self.windowHorizontalSafeArea(for: pageProxy)
                    let target = selectedWeekday
                    if target == 0 {
                        pageOffsetX = 0
                        hasAlignedInitialPage = true
                        return
                    }
                    hasAlignedInitialPage = false
                    Task { @MainActor in
                        var tx = Transaction()
                        tx.disablesAnimations = true
                        withTransaction(tx) {
                            scrollProxy.scrollTo(target, anchor: .leading)
                        }
                        pageOffsetX = CGFloat(target) * pageW
                        hasAlignedInitialPage = true
                    }
                }
                .onDisappear {
                    hasAlignedInitialPage = selectedWeekday == 0
                }
                .onChange(of: pageProxy.size) { _, _ in
                    cachedWindowInsets = Self.windowHorizontalSafeArea(for: pageProxy)
                }
                .onChange(of: pageProxy.safeAreaInsets) { _, _ in
                    cachedWindowInsets = Self.windowHorizontalSafeArea(for: pageProxy)
                }
                .onChange(of: pageW) { _, new in
                    let resolvedWidth = max(new, 1)
                    pageViewportWidth = resolvedWidth
                    var tx = Transaction()
                    tx.disablesAnimations = true
                    withTransaction(tx) {
                        scrollProxy.scrollTo(selectedWeekday, anchor: .leading)
                    }
                    pageOffsetX = CGFloat(selectedWeekday) * resolvedWidth
                }
                }
            }
            .sensoryFeedback(.selection, trigger: hapticTrigger)
        }
    }

    private var filterScrollKey: String {
        "\(controller.notShowWatchedBangumis)-\(controller.notShowAbandonedBangumis)-\(controller.onlyShowWatchingBangumis)-\(controller.sort.rawValue)"
    }

    private var hapticTrigger: Int? {
        settings.hapticFeedbackEnabled ? selectedWeekday : nil
    }

    private static func windowHorizontalSafeArea(for proxy: GeometryProxy) -> HorizontalInsets {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard let window = scene?.windows.first(where: \.isKeyWindow) ?? scene?.windows.first else {
            return HorizontalInsets()
        }
        let frame = proxy.frame(in: .global)
        let leading = max(0, window.safeAreaInsets.left - frame.minX)
        let trailing = max(0, frame.maxX - (window.bounds.width - window.safeAreaInsets.right))
        return HorizontalInsets(leading: leading, trailing: trailing)
    }

    @ViewBuilder
    private func dayPage(
        _ day: Int,
        contentWidth: CGFloat,
        leadingInset: CGFloat,
        trailingInset: CGFloat
    ) -> some View {
        let items = filteredCalendar.indices.contains(day) ? filteredCalendar[day] : []
        if items.isEmpty {
            emptyState(day: day)
                .padding(.leading, leadingInset)
                .padding(.trailing, trailingInset)
        } else {
            ScrollViewReader { proxy in
            ScrollView {
                if contentWidth > 0 {
                    Group {
                        if contentWidth >= 700 {
                            LazyVGrid(columns: wideDayColumns(for: contentWidth), spacing: 10) {
                                dayCards(items, isWide: true)
                            }
                        } else {
                            LazyVStack(spacing: 10) {
                                dayCards(items, isWide: false)
                            }
                        }
                    }
                    .padding(.leading, 12 + leadingInset)
                    .padding(.trailing, 12 + trailingInset)
                    .padding(.top, 12)
                    .padding(.bottom, 24)
                }
            }
            .scrollIndicators(.hidden)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .refreshable {
                await controller.loadSeason(collectTypes: collectTypes)
            }
            .onChange(of: flashItemID) { _, new in
                guard let new, items.contains(where: { $0.id == new }) else { return }
                proxy.scrollTo(new, anchor: .center)
            }
            .id(filterScrollKey)
            }
        }
    }

    private func wideDayColumns(for width: CGFloat) -> [GridItem] {
        let count = min(max(Int(floor((width - 24 + 12) / 360)), 1), 3)
        let spacing: CGFloat = 12
        let each = max(1, (width - 24 - spacing * CGFloat(count - 1)) / CGFloat(count))
        return Array(repeating: GridItem(.fixed(each), spacing: spacing), count: count)
    }

    @ViewBuilder
    private func dayCards(_ items: [BangumiItem], isWide: Bool) -> some View {
        ForEach(items) { item in
            BangumiTimelineCard(
                item: item,
                showRating: settings.showRating,
                isWatching: watchingIDs.contains(item.id),
                updateText: controller.updateText(for: item),
                currentEpisode: controller.currentEpisode(for: item),
                cardMinHeight: isWide ? 176 : nil,
                zoomNamespace: zoomSuppressedIDs.contains(item.id) ? nil : zoomNamespace
            )
            .opacity(isFlashing(item.id) ? 0 : 1)
            .offset(y: isFlashing(item.id) ? 8 : 0)
        }
    }

    private func isFlashing(_ id: Int) -> Bool {
        flashItemID == id && !flashVisible
    }

    private func emptyState(day: Int) -> some View {
        let filteredOut = controller.bangumiCalendar.indices.contains(day)
            && !controller.bangumiCalendar[day].isEmpty
        return VStack(spacing: 10) {
            Image(
                systemName: filteredOut
                    ? "line.3.horizontal.decrease.circle"
                    : "calendar.badge.exclamationmark"
            )
            .font(.system(size: 38, weight: .semibold))
            .foregroundStyle(.secondary)
            Text(filteredOut ? "没有符合筛选的番剧" : "这一天没有播出番剧")
                .font(.headline)
            if filteredOut {
                Button("清除筛选") {
                    controller.clearFilters()
                }
                .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 筛选绑定

    private var notShowWatchedBinding: Binding<Bool> {
        Binding(
            get: { controller.notShowWatchedBangumis },
            set: { controller.setNotShowWatchedBangumis($0) }
        )
    }

    private var notShowAbandonedBinding: Binding<Bool> {
        Binding(
            get: { controller.notShowAbandonedBangumis },
            set: { controller.setNotShowAbandonedBangumis($0) }
        )
    }

    private var onlyShowWatchingBinding: Binding<Bool> {
        Binding(
            get: { controller.onlyShowWatchingBangumis },
            set: { controller.setOnlyShowWatchingBangumis($0) }
        )
    }

    // MARK: - 动作

    private func selectSeason(_ date: Date) {
        controller.selectSeason(date, collectTypes: collectTypes)
    }

    private static func seasonStart(year: Int, month: Int) -> Date {
        Calendar(identifier: .gregorian)
            .date(from: DateComponents(year: year, month: month, day: 1)) ?? Date()
    }

    private static var seasonYears: [Int] {
        let year = Calendar(identifier: .gregorian).component(.year, from: Date())
        return (0..<20).map { year - $0 }
    }

    private func prefetchCovers() {
        let others = (0..<7).filter { $0 != selectedWeekday }
        let urls = ([selectedWeekday] + others).flatMap { day -> [String] in
            guard day < controller.bangumiCalendar.count else { return [] }
            return controller.bangumiCalendar[day].map(\.largeImage)
        }
        let cover = CGSize(width: 88, height: 88 / BangumiPosterCard.coverAspectRatio)
        coverPrefetch?.cancel()
        coverPrefetch = urls.isEmpty ? nil : KazumiImageLoader.shared.prefetch(
            urls, pixelSize: KazumiImageLoader.pixelSize(for: cover)
        )
    }
}

