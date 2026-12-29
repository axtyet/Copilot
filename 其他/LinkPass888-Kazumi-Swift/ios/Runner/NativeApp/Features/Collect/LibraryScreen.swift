import SwiftUI

struct LibraryScreen: View {
    var zoomNamespace: Namespace.ID?

    @Environment(AppEnvironment.self) private var environment
    @Environment(LibraryStore.self) private var library
    @Environment(AppRouter.self) private var router
    @Environment(SettingsStore.self) private var settings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private static let categories: [CollectType?] = [
        nil, .watching, .wish, .watched, .onHold, .dropped,
    ]

    @State private var selectedType: CollectType? = .watching
    @State private var sort: CollectSort = .updateTime
    @State private var otherSort: CollectSort = .recentlyChanged
    @State private var query = ""
    @State private var isSearching = false
    @State private var pendingID: Int?
    @State private var toastMessage: String?
    @State private var isSyncingBangumi = false


    @State private var updateTimes: [Int: Date] = [:]
    @State private var updateTimesLoaded = false
    @State private var coverPrefetchTask: Task<Void, Never>?

    @FocusState private var searchFocused: Bool

    private var columnCount: Int {
        if dynamicTypeSize >= .accessibility4 { return 1 }
        if dynamicTypeSize >= .accessibility1 { return 2 }
        let step: CGFloat = (libraryContainerSize.height > 0
            && libraryContainerSize.height < 600
            && libraryContainerSize.width > libraryContainerSize.height) ? 120 : 160
        return max(3, Int(floor((libraryContainerSize.width - 32 + 10) / step)))
    }
    private static let columnSpacing: CGFloat = 10

    @State private var libraryContainerSize: CGSize = .zero

    @State private var controlBarHeight: CGFloat = 0

    private var isShortTier: Bool {
        libraryContainerSize.width >= 700 && libraryContainerSize.height < 600
    }

    private var libraryContentWidth: CGFloat {
        max(0, libraryContainerSize.width - 32)
    }

    private func columnWidth(for width: CGFloat) -> CGFloat {
        let count = columnCount
        guard width > 0 else { return 0 }
        let total = width - Self.columnSpacing * CGFloat(count - 1)
        let each = max(1, total / CGFloat(count))
        return libraryContainerSize.width >= 700 ? min(each, 200) : each
    }

    private var libraryColumnWidth: CGFloat {
        columnWidth(for: libraryContentWidth)
    }

    private func gridColumns(width: CGFloat) -> [GridItem] {
        let count = columnCount
        guard width > 0 else {
            return Array(repeating: GridItem(.flexible(), spacing: Self.columnSpacing), count: count)
        }
        return Array(repeating: GridItem(.fixed(columnWidth(for: width)), spacing: Self.columnSpacing), count: count)
    }

    // MARK: - 数据

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var categoryTitle: String {
        selectedType?.title ?? "全部"
    }

    private var effectiveSort: CollectSort {
        guard selectedType == .watching else { return otherSort }
        if sort == .updateTime, !updateTimesLoaded { return .recentlyChanged }
        return sort
    }

    private var filteredEntries: [LibraryEntry] {
        let filtered = CollectLibraryQuery.filter(library.entries, type: selectedType, query: query)
        return CollectLibraryQuery.sort(filtered, by: effectiveSort, updateTimes: updateTimes)
    }

    var body: some View {
        let entries = filteredEntries
        ScrollView {
            LazyVStack(spacing: 0) {
                controlBar(count: entries.count)
                    .frame(maxWidth: .infinity)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        controlBarHeight = height
                    }
                contentBody(entries)
                    .frame(
                        maxWidth: .infinity,
                        minHeight: max(0, libraryContainerSize.height - controlBarHeight),
                        alignment: entries.isEmpty ? .center : .top
                    )
                    .background {
                        if isSearching {
                            Color.clear
                                .contentShape(Rectangle())
                                .onTapGesture { cancelSearch() }
                        }
                    }
            }
        }
        .scrollIndicators(.hidden)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .frame(width: libraryContainerSize.width > 0 ? libraryContainerSize.width : nil)
        .frame(minWidth: 0, maxWidth: .infinity)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            let win = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }.first?.keyWindow
            let usable = win.map { $0.bounds.width - $0.safeAreaInsets.left - $0.safeAreaInsets.right } ?? size.width
            libraryContainerSize = CGSize(width: min(size.width, usable), height: size.height)
        }
        .background(KazumiPalette.background(for: colorScheme).ignoresSafeArea())
        .navigationTitle("追番")
        .navigationBarTitleDisplayMode(isShortTier ? .inline : .large)
        .task {
            sort = CollectSort(rawValue: settings.librarySort) ?? .updateTime
        }
        .onDisappear {
            coverPrefetchTask?.cancel()
            coverPrefetchTask = nil
        }
        .task(id: library.watchingEntries.map(\.id)) {
            await loadUpdateTimes()
        }
        .onChange(of: BangumiTimelineStore.shared.revision) { _, _ in
            guard updateTimesLoaded else { return }
            updateTimes = makeUpdateTimes(for: library.watchingEntries)
        }
        .onChange(of: isSearching) { _, value in
            searchFocused = value
        }
        .overlay(alignment: .top) { toastView }
        .animation(.easeOut(duration: 0.2), value: toastMessage)
    }

    // MARK: - 控制条

    private func controlBar(count: Int) -> some View {
        Group {
            if isSearching {
                searchRow
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .trailing)))
            } else {
                defaultRow(count: count)
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .trailing)))
            }
        }
        .animation(.smooth(duration: 0.32), value: isSearching)
        .padding(.horizontal, 16)
        .padding(.top, 2)
    }

    private func defaultRow(count: Int) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                categoryMenu
                sortMenu
                categoryCount(count)

                Spacer(minLength: 0)

                searchIconButton
                syncButton
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    categoryMenu
                    sortMenu
                }
                HStack(spacing: 8) {
                    categoryCount(count)
                    Spacer(minLength: 0)
                    searchIconButton
                    syncButton
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(minHeight: 44)
    }

    private var categoryMenu: some View {
        Menu {
            Picker("分类", selection: categoryBinding) {
                ForEach(Array(Self.categories.enumerated()), id: \.offset) { index, type in
                    Text(type?.title ?? "全部").tag(index)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            menuCapsule(title: categoryTitle)
        }
        .accessibilityLabel(Text(String(localized: "筛选，\(String(describing: categoryTitle))")))
        .accessibilityHint(Text("选择追番状态"))
    }

    private var sortMenu: some View {
        Menu {
            if selectedType != .watching {
                Button {} label: {
                    Text(CollectSort.updateTime.label)
                }
                .disabled(true)
                .accessibilityHint(Text("只有「在看」里能按放送时间排"))
            }

            Picker("排序", selection: sortBinding) {
                ForEach(availableSorts) { option in
                    Text(option.label).tag(option)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            menuCapsule(title: effectiveSort.label)
        }
        .accessibilityLabel(Text(String(localized: "排序，\(String(describing: effectiveSort.label))")))
        .accessibilityHint(Text("选择排序方式"))
    }

    private var availableSorts: [CollectSort] {
        selectedType == .watching
            ? CollectSort.allCases
            : CollectSort.allCases.filter { $0 != .updateTime }
    }

    private func menuCapsule(title: String) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.primary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            Image(systemName: "chevron.down")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.secondary)
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 36)
        .kazumiGlassCapsule(interactive: true)
        .fixedSize(horizontal: true, vertical: false)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func categoryCount(_ total: Int) -> some View {
        Text(String(localized: "\(String(describing: total)) 部"))
            .font(.footnote)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel(Text(String(localized: "当前分类，\(String(describing: total)) 部")))
    }

    private var categoryBinding: Binding<Int> {
        Binding(
            get: { Self.categories.firstIndex(of: selectedType) ?? 0 },
            set: { index in
                let newType = Self.categories[index]
                if newType != selectedType, newType != .watching {
                    let current = effectiveSort
                    otherSort = current == .updateTime ? .recentlyChanged : current
                }
                selectedType = newType
            }
        )
    }

    private var sortBinding: Binding<CollectSort> {
        Binding(
            get: { effectiveSort },
            set: { newValue in
                guard newValue != .updateTime || selectedType == .watching else { return }
                if selectedType == .watching {
                    sort = newValue
                    settings.librarySort = newValue.rawValue
                } else {
                    otherSort = newValue
                }
            }
        )
    }

    private var searchHint: String {
        String(localized: "在「\(String(describing: categoryTitle))」里搜索")
    }

    // MARK: - 搜索

    private var searchEntryButton: some View {
        Button {
            isSearching = true
            searchFocused = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(Color.secondary)
                Text("搜索追番")
                    .font(.subheadline)
                    .foregroundStyle(Color.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .frame(maxWidth: .infinity)
            .kazumiGlassCapsule(interactive: true)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("搜索追番"))
        .accessibilityHint(Text(searchHint))
    }

    private var hasBangumiToken: Bool {
        !settings.bangumiAccessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func performQuickSync() async {
        guard hasBangumiToken else {
            router.push(.syncBackup)
            return
        }
        guard !isSyncingBangumi else { return }
        isSyncingBangumi = true
        defer { isSyncingBangumi = false }
        do {
            try await environment.bangumiSync.syncCollectibles(allowWhenAutoSyncDisabled: true) { _, _, _ in }
            toastMessage = String(localized: "追番已同步")
        } catch {
            toastMessage = String(localized: "同步失败：\(error.localizedDescription)")
        }
    }

    private var syncButton: some View {
        Button {
            if hasBangumiToken {
                Task { await performQuickSync() }
            } else {
                router.push(.syncBackup)
            }
        } label: {
            HStack(spacing: 6) {
                if isSyncingBangumi {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(Color.primary)
                }
                Text(isSyncingBangumi ? "同步中" : "同步")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .kazumiGlassCapsule(interactive: true)
            .frame(height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isSyncingBangumi)
        .contextMenu {
            Button {
                router.push(.syncBackup)
            } label: {
                Label("同步设置", systemImage: "icloud")
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel(Text("同步"))
    }

    private var searchIconButton: some View {
        Button {
            withAnimation(.smooth(duration: 0.32)) { isSearching = true }
            searchFocused = true
        } label: {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .regular))
                .frame(width: 44, height: 36)
                .contentShape(Rectangle())
                .kazumiGlassCapsule(interactive: true)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("搜索追番"))
        .accessibilityHint(Text(searchHint))
    }

    private var searchRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(.secondary)
                TextField("搜索追番", text: $query)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityLabel(Text("搜索追番"))
                    .accessibilityHint(Text(searchHint))
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(Color.secondary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("清空搜索"))
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .frame(maxWidth: .infinity)
            .kazumiGlassCapsule()
            .frame(minHeight: 44)
            .contentShape(Rectangle())

            Button {
                cancelSearch()
            } label: {
                Text("取消")
                    .font(.subheadline)
                    .foregroundStyle(Color.primary)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("取消搜索"))
        }
        .frame(minHeight: 44)
    }

    private func cancelSearch() {
        query = ""
        searchFocused = false
        withAnimation(.smooth(duration: 0.32)) { isSearching = false }
    }

    // MARK: - 时刻表

    private func loadUpdateTimes() async {
        let entries = library.watchingEntries
        await BangumiAirTimeService.shared.ensureLoaded(entries: entries)
        if Task.isCancelled { return }
        let times = makeUpdateTimes(for: entries)
        updateTimes = times
        updateTimesLoaded = !times.isEmpty
    }

    private func makeUpdateTimes(for entries: [LibraryEntry]) -> [Int: Date] {
        let service = BangumiAirTimeService.shared
        let weekdays = resolvedWeekdays(for: entries)
        let now = Date()
        var result: [Int: Date] = [:]

        for entry in entries {
            guard let weekday = weekdays[entry.id],
                  let text = service.airTime(for: entry.id),
                  let time = Self.hourMinute(text),
                  let schedule = service.schedules[entry.id],
                  let epoch = CollectLibraryQuery.updateTimeForWeekday(
                      hour: time.hour,
                      minute: time.minute,
                      weekday: weekday,
                      now: now,
                      firstAir: schedule.first
                  )
            else { continue }
            result[entry.id] = epoch
        }
        return result
    }

    private func resolvedWeekdays(for entries: [LibraryEntry]) -> [Int: Int] {
        let store = BangumiTimelineStore.shared
        let collectTypes = library.entries.reduce(into: [Int: CollectType]()) { result, entry in
            result[entry.id] = entry.collectType
        }
        let custom = store.resolveWeekdays(
            inCalendar: Set(entries.map(\.id)),
            collectTypes: collectTypes
        )

        var weekdays: [Int: Int] = [:]
        for entry in entries {
            if let custom = custom[entry.id] {
                weekdays[entry.id] = custom
                continue
            }
            if let column = TimelineWeekdayCache.weekday(of: entry.id) {
                weekdays[entry.id] = column
                continue
            }
            let airWeekday = DateTimeHelper.dateStringToWeekday(
                entry.airDate.isEmpty ? "2000-11-11" : entry.airDate
            )
            weekdays[entry.id] = TimelineColumn.weekday(
                bangumiWeekday: airWeekday,
                airTimeOf: entry.id
            )
        }
        return weekdays
    }

    private static func hourMinute(_ text: String) -> (hour: Int, minute: Int)? {
        let parts = text.split(separator: ":")
        guard parts.count == 2,
              let hour = Int(parts[0]),
              let minute = Int(parts[1]),
              (0...23).contains(hour),
              (0...59).contains(minute)
        else { return nil }
        return (hour, minute)
    }

    // MARK: - 列表

    @ViewBuilder
    private func contentBody(_ entries: [LibraryEntry]) -> some View {
        if entries.isEmpty {
            if !trimmedQuery.isEmpty {
                searchEmptyState
            } else {
                libraryEmptyState
            }
        } else if libraryContainerSize.width > 0 {
            LazyVGrid(
                columns: gridColumns(width: libraryContentWidth),
                spacing: 14
            ) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    LibraryPosterCard(
                        entry: entry,
                        isPending: pendingID == entry.id,
                        zoomNamespace: zoomNamespace,
                        cardWidth: libraryColumnWidth,
                        onOpen: { router.push(.bangumiInfo(bangumiID: entry.id)) },
                        onChangeType: { type in changeType(entry, to: type) }
                    )
                    .transition(cardRemovalTransition)
                    .onAppear {
                        schedulePrefetchAhead(from: index, in: entries)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 24)
        }
    }

    private var libraryEmptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "heart.text.square")
                .font(.system(size: 38, weight: .semibold))
                .foregroundStyle(.tertiary)
            Text(library.entries.isEmpty ? "还没有追番" : "这个分类还没有番剧")
                .font(.headline)
            Text(library.entries.isEmpty
                 ? "在番剧详情页点「追番」即可加入这里。"
                 : "换一个分类，或者去推荐页找番剧。")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if library.entries.isEmpty {
                Button("去推荐看看") {
                    router.selectedDestination = .popular
                }
                .buttonStyle(.borderedProminent)
                .foregroundStyle(KazumiPalette.onAccent(for: colorScheme))
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var searchEmptyState: some View {
        VStack(spacing: 12) {
            Text("没有匹配的番剧")
                .font(.headline)
            Button("清空搜索") {
                query = ""
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func changeType(_ entry: LibraryEntry, to type: CollectType) {
        guard pendingID == nil else { return }
        let previousType = entry.collectType
        commitType(entry, to: type)
        guard settings.bangumiSyncEnable else { return }
        if type == .none {
            toastMessage = String(localized: "Bangumi 不支持在 App 内取消追番，请到网站删除")
            return
        }
        pendingID = entry.id
        Task {
            let result = await environment.bangumiSync.pushCollectible(
                bangumiID: entry.id,
                type: type,
                revertingTo: previousType
            )
            switch result {
            case let .failed(reason, revertTo):
                rollbackType(entry, to: revertTo ?? previousType)
                pendingID = nil
                toastMessage = String(localized: "同步到 Bangumi 失败（\(reason)），已取消本次状态修改")
            case let .uncertain(hint):
                pendingID = nil
                toastMessage = hint
            case .synced:
                pendingID = nil
                if settings.bangumiImmediateSyncToastEnable { toastMessage = String(localized: "已同步到 Bangumi") }
            case .superseded:
                pendingID = nil
            }
        }
    }

    private func rollbackType(_ entry: LibraryEntry, to type: CollectType) {
        if type == .none {
            library.remove(bangumiID: entry.id)
            return
        }
        var restored = entry
        restored.type = type.rawValue
        library.upsert(restored)
    }

    private func commitType(_ entry: LibraryEntry, to type: CollectType) {
        if type == .none {
            withAnimation(removalAnimation) {
                library.remove(bangumiID: entry.id)
            }
        } else {
            var updated = entry
            updated.type = type.rawValue
            updated.updatedAt = Date()
            library.upsert(updated)
        }
    }

    private var removalAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.2) : .snappy(duration: 0.3)
    }

    @ViewBuilder
    private var toastView: some View {
        if let message = toastMessage {
            Text(message)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(.ultraThinMaterial)
                )
                .padding(.top, 6)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(100)
                .task(id: message) {
                    try? await Task.sleep(for: .seconds(2.5))
                    guard !Task.isCancelled else { return }
                    toastMessage = nil
                }
        }
    }

    private var cardRemovalTransition: AnyTransition {
        reduceMotion
            ? .asymmetric(insertion: .opacity, removal: .opacity)
            : .asymmetric(
                insertion: .opacity,
                removal: .opacity.combined(with: .scale(scale: 0.92))
            )
    }

    private func schedulePrefetchAhead(from index: Int, in entries: [LibraryEntry]) {
        guard libraryContainerSize.width > 0 else { return }
        let start = index + 1
        guard start < entries.count else { return }
        let end = min(entries.count, start + 15)
        let urls = entries[start..<end].map(\.imageURL).filter { !$0.isEmpty }
        guard !urls.isEmpty else { return }
        coverPrefetchTask?.cancel()
        coverPrefetchTask = KazumiImageLoader.shared.prefetch(urls, pixelSize: libraryCoverPixelSize)
    }

    private var libraryCoverPixelSize: Int {
        let count = CGFloat(columnCount)
        let available = libraryContentWidth - Self.columnSpacing * max(0, count - 1)
        let width = available > 0 ? min(200, available / count) : 200
        return KazumiImageLoader.pixelSize(
            for: CGSize(width: width, height: width / BangumiPosterCard.coverAspectRatio)
        )
    }
}

private struct LibraryEntryCard: View {
    let entry: LibraryEntry
    let isPending: Bool
    var zoomNamespace: Namespace.ID?
    var onOpen: () -> Void
    var onChangeType: (CollectType) -> Void

    @Environment(\.colorScheme) private var colorScheme

    private static let coverWidth: CGFloat = 88

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            NavigationLink(value: AppRoute.bangumiInfo(bangumiID: entry.id)) {
                HStack(alignment: .top, spacing: 12) {
                    BangumiRemoteImage(url: entry.imageURL)
                        .frame(
                            width: Self.coverWidth,
                            height: Self.coverWidth / BangumiPosterCard.coverAspectRatio
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                    VStack(alignment: .leading, spacing: 6) {
                        Text(entry.displayName)
                            .font(.callout.weight(.bold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)

                        if entry.rating > 0 {
                            HStack(spacing: 3) {
                                Image(systemName: "star.fill")
                                    .font(.system(size: 11, weight: .semibold))
                                Text(String(format: "%.1f", entry.rating))
                                    .font(.caption.weight(.bold))
                            }
                            .foregroundStyle(KazumiPalette.accent(for: colorScheme))
                        }

                        Text(entry.collectType.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(KazumiPalette.accent(for: colorScheme))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Capsule(style: .continuous).fill(KazumiPalette.accent(for: colorScheme).opacity(0.14)))

                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .buttonStyle(.plain)
            .kazumiZoomSource(id: entry.id, namespace: zoomNamespace, cornerRadius: 20)

            CollectStatusMenu(
                current: entry.collectType,
                onChange: onChangeType
            ) {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 32, height: 32)
                    .hitTarget44()
                    .opacity(isPending ? 0.4 : 1)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("修改追番状态")
        }
        .padding(12)
        .background(
            KazumiPalette.cardShape(cornerRadius: 28, scheme: colorScheme)
        )
        .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .onTapGesture { onOpen() }
    }
}
