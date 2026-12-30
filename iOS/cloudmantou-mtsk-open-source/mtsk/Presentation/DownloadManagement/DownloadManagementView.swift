import SwiftUI

@MainActor
struct DownloadManagementView: View {
    private enum Filter: CaseIterable, Identifiable {
        case all, novel, comic

        var id: Self { self }

        var title: LocalizedStringKey {
            switch self {
            case .all: return "全部"
            case .novel: return "小说"
            case .comic: return "漫画"
            }
        }

        func includes(_ kind: DownloadManagementKind) -> Bool {
            self == .all || (self == .novel && kind == .novel) || (self == .comic && kind == .comic)
        }
    }

    private enum Sort: Hashable {
        case size, recent
    }

    private struct Cleanup {
        let books: Set<DownloadManagementBook>
        let temporaryOnly: Bool
        let hasOffline: Bool
    }

    @ObservedObject private var service: DownloadManagementService
    private let pushBook: ((DownloadManagementBook) -> Void)?
    @State private var filter = Filter.all
    @State private var sort = Sort.size
    @State private var editMode = EditMode.inactive
    @State private var selection = Set<DownloadManagementBook>()
    @State private var cleanup: Cleanup?
    @State private var showsCleanup = false
    @State private var isDeleting = false
    @State private var isLoading = false
    @State private var hasLoaded = false
    @State private var loadError: String?
    @State private var notice: String?
    @State private var presentedBook: DownloadManagementBook?

    init(service: DownloadManagementService, pushBook: ((DownloadManagementBook) -> Void)? = nil) {
        self.service = service
        self.pushBook = pushBook
    }

    private var visibleBooks: [DownloadManagementSummary] {
        service.inventory.filter { filter.includes($0.book.kind) }.sorted { lhs, rhs in
            if sort == .size, lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            let titleOrder = lhs.book.title.localizedStandardCompare(rhs.book.title)
            if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
            if lhs.book.sourceID != rhs.book.sourceID { return lhs.book.sourceID < rhs.book.sourceID }
            return lhs.book.detailURL < rhs.book.detailURL
        }
    }

    var body: some View {
        let visible = visibleBooks
        let editable = visible.filter(\.canDelete)
        let eligible = Set(editable.map(\.id))
        let selected = selection.intersection(eligible)

        List(selection: editMode.isEditing ? $selection : nil) {
            Section {
                Picker("作品类型", selection: $filter) {
                    ForEach(Filter.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .disabled(isDeleting)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }

            if let loadError {
                AppPageStateView(
                    kind: .error, title: String(localized: "无法读取下载记录"), message: loadError,
                    actionTitle: String(localized: "重试"), action: { Task { await refresh() } }
                )
                .downloadManagementRow()
            }

            let rows = editMode.isEditing ? editable : visible
            if rows.isEmpty, loadError == nil {
                AppPageStateView(
                    kind: !hasLoaded ? .loading : .empty,
                    title: !hasLoaded ? String(localized: "正在读取下载记录…") :
                        (editMode.isEditing ? String(localized: "暂无可清理的作品") : String(localized: "暂无下载记录"))
                )
                .downloadManagementRow()
            }
            if !rows.isEmpty {
                Section {
                    ForEach(rows) { summary in
                        bookRow(summary)
                            .tag(summary.id)
                            .simultaneousGesture(
                                LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                                    beginEditingByLongPress(summary)
                                }
                            )
                            .downloadManagementRow()
                    }
                }
            }
        }
        .environment(\.editMode, $editMode)
        .downloadManagementListStyle()
        .compatibleNavigationDestination(item: $presentedBook) { book in
            DownloadManagementBookView(service: service, book: book)
        }
        .navigationTitle("下载管理")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if !editMode.isEditing { sortMenu }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(editMode.isEditing ? String(localized: "完成") : String(localized: "选择")) { toggleEditing() }
                    .disabled(isDeleting || (!editMode.isEditing && eligible.isEmpty))
            }
            ToolbarItemGroup(placement: .bottomBar) {
                if editMode.isEditing {
                    DownloadSelectionBar(selectedCount: selected.count, eligibleCount: eligible.count) {
                        selection = selected == eligible ? [] : eligible
                    } action: {
                        Menu("清理") {
                            Button {
                                prepareCleanup(selected, temporaryOnly: true)
                            } label: {
                                Label("清理临时缓存", systemImage: "trash")
                            }
                            Button(role: .destructive) {
                                prepareCleanup(selected, temporaryOnly: false)
                            } label: {
                                Label("删除缓存…", systemImage: "trash")
                            }
                        }
                        .disabled(selected.isEmpty || isDeleting)
                    }
                }
            }
        }
        .task { await refresh() }
        .refreshable { await refresh() }
        .onChangeCompat(of: filter) { _ in selection.removeAll() }
        .onChangeCompat(of: eligible) { selection.formIntersection($0) }
        .alert(cleanupTitle, isPresented: $showsCleanup) {
            Button("取消", role: .cancel) {}
            Button(cleanupButtonTitle, role: .destructive) {
                if let request = cleanup { executeCleanup(request) }
            }
        } message: {
            Text(cleanupMessage)
        }
        .downloadManagementNotice($notice)
    }

    private var cleanupTitle: String {
        cleanup?.temporaryOnly == true ? String(localized: "清理临时缓存？") : String(localized: "删除作品缓存？")
    }

    private var cleanupButtonTitle: String {
        cleanup?.temporaryOnly == true ? String(localized: "清理") : String(localized: "删除")
    }

    private var cleanupMessage: String {
        guard let request = cleanup else { return "" }
        if request.temporaryOnly {
            return String(localized: "清理所选 \(request.books.count) 部作品的临时缓存，保留离线下载和旧版缓存。")
        }
        if request.hasOffline {
            return String(localized: "删除所选 \(request.books.count) 部作品的本地缓存，包括旧版缓存。重新打开离线章节时需要联网。")
        }
        return String(localized: "删除所选 \(request.books.count) 部作品的本地缓存，包括旧版缓存。")
    }

    private var sortMenu: some View {
        Menu {
            Picker("排序", selection: $sort) {
                Text("占用空间").tag(Sort.size)
                Text("最近使用").tag(Sort.recent)
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
        }
        .accessibilityLabel("排序")
    }

    @ViewBuilder
    private func bookRow(_ summary: DownloadManagementSummary) -> some View {
        if editMode.isEditing {
            bookLabel(summary)
        } else {
            // 行点击自己处理：系统 NavigationLink 与行上的长按手势互斥，
            // 挂上长按后链接的点击会被吞掉，作品页点不进去。
            Button {
                open(summary)
            } label: {
                bookLabel(summary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(Color.skin(.primaryText))
        }
    }

    /// 编辑态交给列表多选；长按进入多选后松手不会再跳转。
    private func open(_ summary: DownloadManagementSummary) {
        guard !editMode.isEditing, !isDeleting else { return }
        if let pushBook {
            pushBook(summary.book)
        } else {
            presentedBook = summary.book
        }
    }

    private func bookLabel(_ summary: DownloadManagementSummary) -> some View {
        HStack(spacing: 6) {
            AppAdaptivePair {
                VStack(alignment: .leading, spacing: 4) {
                    Text(summary.book.title)
                        .foregroundStyle(Color.skin(.primaryText))
                    Text(summary.sourceName)
                        .foregroundStyle(Color.skin(.secondaryText))
                        .font(.subheadline)
                    bookStatus(summary)
                        .font(.footnote)
                        .foregroundStyle(Color.skin(.secondaryText))
                }
            } second: {
                Text(downloadManagementSize(summary.bytes))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(Color.skin(.secondaryText))
            }
            if !editMode.isEditing {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.skin(.secondaryText))
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func bookStatus(_ summary: DownloadManagementSummary) -> some View {
        if let job = service.jobs[summary.book] {
            Text("正在下载 \(job.completed) / \(job.total)")
        } else if summary.failureCount > 0 {
            Text("已下载 \(summary.downloadedCount) 项，\(summary.failureCount) 项失败")
        } else if summary.downloadedCount > 0 {
            Text("已下载 \(summary.downloadedCount) 项")
        } else {
            Text("本地缓存")
        }
    }

    private func toggleEditing() {
        selection.removeAll()
        editMode = editMode.isEditing ? .inactive : .active
    }

    /// 长按可选行直接进入多选（Mail/Files 同款入口手势），并预选中该行。
    private func beginEditingByLongPress(_ summary: DownloadManagementSummary) {
        guard !editMode.isEditing, !isDeleting, summary.canDelete else { return }
        AppHaptics.light()
        selection = [summary.id]
        editMode = .active
    }

    private func prepareCleanup(_ books: Set<DownloadManagementBook>, temporaryOnly: Bool) {
        guard !books.isEmpty else { return }
        let hasOffline = service.inventory.contains { books.contains($0.id) && $0.hasOffline }
        cleanup = Cleanup(books: books, temporaryOnly: temporaryOnly, hasOffline: hasOffline)
        showsCleanup = true
    }

    private func executeCleanup(_ request: Cleanup) {
        let books = Set(visibleBooks.filter(\.canDelete).map(\.id)).intersection(request.books)
        guard !isDeleting else { return }
        guard !books.isEmpty else {
            notice = String(localized: "所选内容暂时无法删除")
            return
        }
        isDeleting = true
        Task {
            let result = await service.deleteBooks(books, temporaryOnly: request.temporaryOnly)
            notice = downloadManagementDeletionNotice(result, additionallySkipped: request.books.count - books.count)
            isDeleting = false
            if result.failed == 0, result.skipped == 0, books == request.books, editMode.isEditing {
                toggleEditing()
            }
        }
    }

    private func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            try await service.refreshInventory()
            loadError = nil
            hasLoaded = true
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            loadError = error.localizedDescription
        }
    }
}

@MainActor
struct DownloadManagementBookView: View {
    private enum Filter: CaseIterable, Identifiable {
        case all, downloaded, pending

        var id: Self { self }

        var title: LocalizedStringKey {
            switch self {
            case .all: return "全部"
            case .downloaded: return "已下载"
            case .pending: return "未下载"
            }
        }

        func includes(_ item: DownloadManagementItem) -> Bool {
            self == .all || (self == .downloaded) == (item.state == .downloaded)
        }
    }

    private struct Deletion {
        let ids: Set<String>
        let bytes: Int64
        let hasOffline: Bool
    }

    private static var descendingBooks = Set<DownloadManagementBook>()
    @ObservedObject private var service: DownloadManagementService
    let book: DownloadManagementBook
    @State private var descending: Bool
    @State private var filter = Filter.all
    @State private var editMode = EditMode.inactive
    @State private var selection = Set<String>()
    @State private var deletion: Deletion?
    @State private var showsDeletion = false
    @State private var showsDownloadOptions = false
    @State private var isDeleting = false
    @State private var isLoading = false
    @State private var loadError: String?
    @State private var notice: String?
    @State private var submittedIDs = Set<String>()

    init(service: DownloadManagementService, book: DownloadManagementBook) {
        self.service = service
        self.book = book
        _descending = State(initialValue: Self.descendingBooks.contains(book))
    }

    private var catalog: DownloadManagementCatalog? { service.catalogs[book] }
    private var items: [DownloadManagementItem] { catalog?.items ?? [] }
    private var job: DownloadManagementJob? { service.jobs[book] }
    private var isComic: Bool { book.kind == .comic }

    var body: some View {
        let currentItems = items
        let editable = currentItems.filter(\.canDelete)
        let eligible = Set(editable.map(\.id))
        let selected = selection.intersection(eligible)
        let downloadable = currentItems.filter(\.canDownload)
        let failed = downloadable.filter { $0.state == .failed }
        let filtered = editMode.isEditing ? editable : currentItems.filter { filter.includes($0) }
        let visible = descending ? Array(filtered.reversed()) : filtered

        List(selection: editMode.isEditing ? $selection : nil) {
            if !editMode.isEditing {
                if let catalog {
                    overview(catalog: catalog, downloadable: downloadable, failed: failed)
                }
                if let loadError {
                    AppPageStateView(
                        kind: .error, title: String(localized: "无法读取章节目录"), message: loadError,
                        actionTitle: String(localized: "重试"), action: { Task { await load(forceRefresh: true) } }
                    )
                    .downloadManagementRow()
                }
                if !currentItems.isEmpty { filterSection }
            }
            if visible.isEmpty, loadError == nil || !currentItems.isEmpty {
                emptySection
            }
            if !visible.isEmpty {
                Section {
                    ForEach(visible) { item in
                        itemRow(item)
                            .tag(item.id)
                            .simultaneousGesture(
                                LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                                    beginEditingByLongPress(item)
                                }
                            )
                            .downloadManagementRow()
                    }
                }
            }
        }
        .environment(\.editMode, $editMode)
        .downloadManagementListStyle()
        .navigationTitle(book.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if !editMode.isEditing { sortMenu }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(editMode.isEditing ? String(localized: "完成") : String(localized: "选择")) { toggleEditing() }
                    .disabled(isDeleting || (!editMode.isEditing && eligible.isEmpty))
            }
            ToolbarItemGroup(placement: .bottomBar) {
                if editMode.isEditing {
                    DownloadSelectionBar(selectedCount: selected.count, eligibleCount: eligible.count) {
                        selection = selected == eligible ? [] : eligible
                    } action: {
                        Button("删除", role: .destructive) { prepareDeletion(selected) }
                            .disabled(selected.isEmpty || isDeleting)
                    }
                }
            }
        }
        .task { await load() }
        .refreshable { await load(forceRefresh: true) }
        .onChangeCompat(of: eligible) { selection.formIntersection($0) }
        .onChangeCompat(of: job != nil) { isRunning in
            if !isRunning { showDownloadResult() }
        }
        .alert(deletionTitle, isPresented: $showsDeletion) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                if let request = deletion { executeDeletion(request) }
            }
        } message: {
            Text(deletionMessage)
        }
        .downloadManagementNotice($notice)
    }

    private var filterSection: some View {
        Section {
            Picker("下载状态", selection: $filter) {
                ForEach(Filter.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
    }

    private var emptySection: some View {
        AppPageStateView(
            kind: catalog == nil ? .loading : .empty,
            title: catalog == nil ? String(localized: "正在读取目录…") :
                (editMode.isEditing ? String(localized: "暂无可删除的缓存") : String(localized: "没有符合条件的条目"))
        )
        .downloadManagementRow()
    }

    private var sortMenu: some View {
        Menu {
            Picker("章节顺序", selection: $descending) {
                Text("目录正序").tag(false)
                Text("目录倒序").tag(true)
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
        }
        .accessibilityLabel("章节顺序")
        .onChangeCompat(of: descending) { isDescending in
            if isDescending {
                Self.descendingBooks.insert(book)
            } else {
                Self.descendingBooks.remove(book)
            }
        }
    }

    private func overview(
        catalog: DownloadManagementCatalog,
        downloadable: [DownloadManagementItem],
        failed: [DownloadManagementItem]
    ) -> some View {
        let downloadedCount = catalog.items.filter { $0.state == .downloaded }.count
        let occupied = service.inventory.first { $0.id == book }?.bytes ?? totalBytes(catalog.items)
        let allDownloaded = catalog.isComplete && !catalog.items.isEmpty && downloadedCount == catalog.items.count
        let next = downloadable.prefix(10)

        return Section {
            AppAdaptivePair {
                if catalog.isComplete {
                    Text("离线完成 \(downloadedCount) / \(catalog.items.count)")
                } else {
                    Text("离线完成 \(downloadedCount) 项")
                }
            } second: {
                Text(downloadManagementSize(occupied))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(Color.skin(.secondaryText))
                    .accessibilityLabel(Text("缓存占用 \(downloadManagementSize(occupied))"))
            }
            .downloadManagementRow()

            if let job {
                ProgressView(value: Double(job.completed), total: Double(max(job.total, 1))) {
                    Text("正在下载 \(job.completed) / \(job.total)")
                }
                .downloadManagementRow()
                Button("停止下载") {
                    submittedIDs.removeAll()
                    service.stop(book)
                }
                .downloadManagementRow()
            } else if allDownloaded {
                Label("已全部下载", systemImage: "checkmark.circle")
                    .foregroundStyle(Color.skin(.secondaryText))
                    .downloadManagementRow()
            } else if !downloadable.isEmpty {
                Button {
                    showsDownloadOptions = true
                } label: {
                    Label("下载更多", systemImage: "arrow.down.circle")
                }
                .disabled(isDeleting)
                .confirmationDialog("下载更多", isPresented: $showsDownloadOptions, titleVisibility: .visible) {
                    if !catalog.isComplete || next.count < downloadable.count {
                        Button(nextDownloadTitle(next.count)) { start(Set(next.map(\.id))) }
                    }
                    if catalog.isComplete {
                        Button("下载全部剩余") { start(Set(downloadable.map(\.id))) }
                    }
                    Button("取消", role: .cancel) {}
                }
                .downloadManagementRow()

                if !failed.isEmpty {
                    Button("重试失败（\(failed.count)）") { start(Set(failed.map(\.id))) }
                        .disabled(isDeleting)
                        .downloadManagementRow()
                }
            }

            if !catalog.isComplete {
                Button("刷新目录") { Task { await load(forceRefresh: true) } }
                    .disabled(isLoading)
                    .downloadManagementRow()
            }
        } footer: {
            if !catalog.isComplete {
                Text("目录尚未加载完整。刷新目录后可检查剩余内容。")
            }
        }
    }

    private func itemRow(_ item: DownloadManagementItem) -> some View {
        AppAdaptivePair {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .foregroundStyle(Color.skin(.primaryText))
                Text(item.downloadManagementStatus)
                    .font(.subheadline)
                    .foregroundStyle(Color.skin(.secondaryText))
                if item.bytes != 0 {
                    Text(downloadManagementSize(item.bytes))
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(Color.skin(.secondaryText))
                }
                if let error = item.error, !error.isEmpty {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(Color.skin(.secondaryText))
                }
            }
            .accessibilityElement(children: .combine)
        } second: {
            if !editMode.isEditing, item.canDownload, job == nil {
                Button {
                    start([item.id])
                } label: {
                    Text(item.downloadManagementAction)
                        .appControlTarget()
                }
                .buttonStyle(.borderless)
                .disabled(isDeleting)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !editMode.isEditing, item.canDelete, !isDeleting {
                Button(role: .destructive) { prepareDeletion([item.id]) } label: {
                    Label("删除", systemImage: "trash")
                }
            }
        }
    }

    private var deletionTitle: String {
        let count = deletion?.ids.count ?? 0
        return isComic ? String(localized: "删除 \(count) 话缓存？") : String(localized: "删除 \(count) 章缓存？")
    }

    private var deletionMessage: String {
        guard let request = deletion else { return "" }
        let size = downloadManagementSize(request.bytes)
        if request.hasOffline {
            return String(localized: "预计释放 \(size)。再次打开这些离线内容时需要联网。")
        }
        return String(localized: "预计释放 \(size)。")
    }

    private func nextDownloadTitle(_ count: Int) -> String {
        isComic ? String(localized: "下载接下来的 \(count) 话") : String(localized: "下载接下来的 \(count) 章")
    }

    private func toggleEditing() {
        selection.removeAll()
        editMode = editMode.isEditing ? .inactive : .active
    }

    /// 长按可选行直接进入多选（Mail/Files 同款入口手势），并预选中该行。
    private func beginEditingByLongPress(_ item: DownloadManagementItem) {
        guard !editMode.isEditing, !isDeleting, item.canDelete else { return }
        AppHaptics.light()
        selection = [item.id]
        editMode = .active
    }

    private func start(_ ids: Set<String>) {
        guard job == nil, !isDeleting else { return }
        let eligible = Set(items.filter(\.canDownload).map(\.id)).intersection(ids)
        guard !eligible.isEmpty else { return }
        service.start(book, ids: eligible)
        if job != nil { submittedIDs = eligible }
    }

    private func showDownloadResult() {
        guard !submittedIDs.isEmpty else { return }
        let affected = items.filter { submittedIDs.contains($0.id) }
        let successes = affected.filter { $0.state == .downloaded }.count
        let failures = affected.filter { $0.state == .failed }.count
        submittedIDs.removeAll()
        if successes + failures > 0 {
            notice = String(localized: "下载结束，\(successes) 项成功，\(failures) 项失败")
        }
    }

    private func prepareDeletion(_ ids: Set<String>) {
        let eligible = items.filter { ids.contains($0.id) && $0.canDelete }
        guard !eligible.isEmpty else { return }
        deletion = Deletion(
            ids: Set(eligible.map(\.id)), bytes: totalBytes(eligible), hasOffline: eligible.contains(where: \.hasOffline)
        )
        showsDeletion = true
    }

    private func executeDeletion(_ request: Deletion) {
        let ids = Set(items.filter(\.canDelete).map(\.id)).intersection(request.ids)
        guard !isDeleting else { return }
        guard !ids.isEmpty else {
            notice = String(localized: "所选内容暂时无法删除")
            return
        }
        isDeleting = true
        Task {
            let result = await service.delete(book, ids: ids)
            notice = downloadManagementDeletionNotice(result, additionallySkipped: request.ids.count - ids.count)
            isDeleting = false
            if result.failed == 0, result.skipped == 0, ids == request.ids, editMode.isEditing {
                toggleEditing()
            }
        }
    }

    private func load(forceRefresh: Bool = false) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            try await service.load(book, forceRefresh: forceRefresh)
            loadError = nil
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            loadError = error.localizedDescription
        }
    }

    private func totalBytes(_ items: [DownloadManagementItem]) -> Int64 {
        items.reduce(0) { $0 + $1.bytes }
    }
}

private struct DownloadSelectionBar<Action: View>: View {
    let selectedCount: Int
    let eligibleCount: Int
    let toggleAll: () -> Void
    @ViewBuilder let action: () -> Action

    var body: some View {
        Button(selectedCount > 0 && selectedCount == eligibleCount ? "取消全选" : "全选", action: toggleAll)
            .disabled(eligibleCount == 0)
        Spacer()
        Text("已选 \(selectedCount) 项")
            .font(.footnote)
            .foregroundStyle(Color.skin(.secondaryText))
        Spacer()
        action()
    }
}

private extension DownloadManagementItem {
    var downloadManagementStatus: LocalizedStringKey {
        switch state {
        case .notDownloaded: return "未下载"
        case .temporary: return "临时缓存"
        case .legacy: return "旧版缓存"
        case .partial: return "部分下载"
        case .queued: return "等待下载"
        case .running: return "下载中"
        case .failed: return "下载失败"
        case .downloaded: return "已下载"
        }
    }

    var downloadManagementAction: LocalizedStringKey {
        switch state {
        case .failed: return "重试"
        case .partial: return "继续下载"
        case .temporary, .legacy: return "下载为离线"
        default: return "下载"
        }
    }
}

private extension View {
    func downloadManagementListStyle() -> some View {
        listStyle(.insetGrouped)
            .appReadableWidth(AppWideLayout.listWidth)
            .appListCanvasBackgroundCompat(.skin(.groupedCanvas), legacyOnIOS15: false)
            .background(Color.skin(.groupedCanvas))
            .tint(AppSkinPalette.active.optional(.appTint) ?? .accentColor)
            .hidesNavigationBarCompat(false)
            .hidesTabBarOnPush()
    }

    func downloadManagementRow() -> some View {
        listRowBackground(Color.skin(.cardSurface))
            .listRowSeparatorTint(Color.skin(.separator))
    }

    func downloadManagementNotice(_ message: Binding<String?>) -> some View {
        appToast(message: message.wrappedValue)
            .task(id: message.wrappedValue) {
                guard message.wrappedValue != nil else { return }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if !Task.isCancelled { message.wrappedValue = nil }
            }
    }
}

private func downloadManagementSize(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal)
}

private func downloadManagementDeletionNotice(_ result: DownloadManagementDeletion, additionallySkipped: Int) -> String {
    let skipped = result.skipped + additionallySkipped
    let size = downloadManagementSize(result.freedBytes)
    if skipped > 0 || result.failed > 0 {
        return String(localized: "已释放 \(size)，跳过 \(skipped) 项，\(result.failed) 项失败")
    }
    return String(localized: "已释放 \(size)")
}
