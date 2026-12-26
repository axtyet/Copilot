import SwiftUI

struct WatchHistoryScreen: View {
    @Environment(LibraryStore.self) private var library
    @Environment(AppRouter.self) private var router
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isConfirmingClear = false
    @State private var isConfirmingBatchDelete = false
    @State private var isSelecting = false
    @State private var selectedIDs: Set<String> = []
    @State private var searchText = ""
    @State private var allRecords: [WatchRecord] = []
    @State private var visibleRecords: [WatchRecord] = []

    private func refreshRecords() {
        let base = library.history
            .filter { $0.progressSeconds > 0 || $0.durationSeconds > 0 }
            .sorted { $0.updatedAt > $1.updatedAt }
        if allRecords != base { allRecords = base }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let visible: [WatchRecord]
        if q.isEmpty {
            visible = base
        } else {
            visible = base.filter {
                $0.bangumiName.localizedStandardContains(q)
                    || $0.sourceRuleName.localizedStandardContains(q)
            }
        }
        if visibleRecords != visible { visibleRecords = visible }
    }

    var body: some View {
        Group {
            if allRecords.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 38, weight: .semibold))
                        .foregroundStyle(.tertiary)
                    Text("暂无观看历史")
                        .font(.headline)
                    Button("去推荐看看") {
                        router.selectedDestination = .popular
                    }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(KazumiPalette.onAccent(for: colorScheme))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visibleRecords.isEmpty {
                ContentUnavailableView.search(text: searchText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { proxy in
                    let containerWidth = proxy.size.width
                    let isWide = containerWidth >= 700 && !dynamicTypeSize.isAccessibilitySize
                    let columns = wideColumns(for: containerWidth)

                    ScrollView {
                        if containerWidth > 0 {
                            Group {
                                if isWide {
                                    LazyVGrid(columns: columns, spacing: 10) {
                                        ForEach(visibleRecords) { record in
                                            card(record)
                                        }
                                    }
                                    .id(columns.count)
                                } else {
                                    LazyVStack(spacing: 8) {
                                        ForEach(visibleRecords) { record in
                                            card(record)
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.top, 8)
                            .padding(.bottom, isSelecting ? 84 : 24)
                        }
                    }
                    .scrollIndicators(.hidden)
                    .scrollEdgeEffectStyle(.soft, for: .top)
                    .safeAreaInset(edge: .bottom) {
                        if isSelecting {
                            HStack(spacing: 12) {
                                Button(selectedIDs.count == visibleRecords.count ? "取消全选" : "全选") {
                                    if selectedIDs.count == visibleRecords.count {
                                        selectedIDs.removeAll()
                                    } else {
                                        selectedIDs = Set(visibleRecords.map(\.id))
                                    }
                                }
                                .buttonStyle(.bordered)

                                Spacer(minLength: 0)

                                Button(role: .destructive) {
                                    isConfirmingBatchDelete = true
                                } label: {
                                    Text(selectedIDs.isEmpty
                                        ? String(localized: "删除所选")
                                        : String(localized: "删除所选（\(selectedIDs.count)）"))
                                }
                                .buttonStyle(.borderedProminent)
                                .foregroundStyle(KazumiPalette.onAccent(for: colorScheme))
                                .disabled(selectedIDs.isEmpty)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity)
                            .background(.bar)
                        }
                    }
                }
            }
        }
        .background(KazumiPalette.groupedBackground(for: colorScheme).ignoresSafeArea())
        .navigationTitle("观看历史")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "搜索番名或规则")
        .onAppear {
            refreshRecords()
        }
        .onChange(of: searchText) { _, _ in
            refreshRecords()
        }
        .onChange(of: library.history) { _, _ in
            refreshRecords()
        }
        .toolbar {
            if !allRecords.isEmpty {
                if !isSelecting {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            isConfirmingClear = true
                        } label: {
                            Text("清空")
                                .foregroundStyle(Color.primary)
                        }
                        .confirmationDialog("确定清空全部观看历史？", isPresented: $isConfirmingClear, titleVisibility: .visible) {
                            Button("清空全部", role: .destructive) {
                                library.removeHistory(recordIDs: Set(allRecords.map(\.id)))
                            }
                            Button("取消", role: .cancel) {}
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        withAnimation(.easeOut(duration: 0.18)) {
                            isSelecting.toggle()
                            selectedIDs.removeAll()
                        }
                    } label: {
                        Text(isSelecting ? "完成" : "选择")
                            .foregroundStyle(Color.primary)
                    }
                }
            }
        }
        .confirmationDialog(
            String(localized: "确定删除选中的 \(selectedIDs.count) 条观看历史？"),
            isPresented: $isConfirmingBatchDelete,
            titleVisibility: .visible
        ) {
            Button("删除所选", role: .destructive) {
                library.removeHistory(recordIDs: selectedIDs)
                selectedIDs.removeAll()
                isSelecting = false
            }
            Button("取消", role: .cancel) {}
        }
        .task {
            KazumiImageLoader.shared.prefetch(library.history.map(\.imageURL))
            WatchRecordMetaBackfill.fill(library.history, in: library)
        }
    }

    private func openPlayer(for record: WatchRecord) {
        let cachedSource: PlaybackSource? = {
            guard let url = record.detailURL, !url.isEmpty, !record.sourceRuleName.isEmpty else { return nil }
            return PlaybackSource(
                pluginName: record.sourceRuleName,
                itemName: record.bangumiName,
                detailURL: url,
                directMediaURL: MediaUtility.isMediaURL(url) ? url : nil
            )
        }()
        router.push(.player(
            bangumiID: record.bangumiID,
            episode: record.episodeNumber,
            source: cachedSource,
            resumeRoad: record.roadIndex,
            resumeFromHistory: true,
            resumeRule: record.sourceRuleName
        ))
    }

    private func card(_ record: WatchRecord) -> some View {
        let isSelected = selectedIDs.contains(record.id)
        return Button {
            if isSelecting {
                if isSelected {
                    selectedIDs.remove(record.id)
                } else {
                    selectedIDs.insert(record.id)
                }
            } else {
                openPlayer(for: record)
            }
        } label: {
            HStack(spacing: 12) {
                if isSelecting {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 20))
                        .foregroundStyle(isSelected ? KazumiPalette.accent(for: colorScheme) : .secondary)
                }
                poster(record)

                VStack(alignment: .leading, spacing: 6) {
                    Text(record.bangumiName)
                        .font(.callout.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    Text(episodeLine(for: record))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    if let position = record.positionText {
                        Text(position)
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(KazumiPalette.accent(for: colorScheme))
                            .lineLimit(1)
                            .padding(.top, 4)
                    }

                    Spacer(minLength: 0)

                    KazumiGlassProgressBar(
                        progress: record.fraction,
                        tint: KazumiPalette.accent(for: colorScheme)
                    )

                    Text(metaLine(for: record))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: Self.coverWidth / BangumiPosterCard.coverAspectRatio, alignment: .top)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                KazumiPalette.cardShape(cornerRadius: 20, scheme: colorScheme, bordered: false)
            )
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(record.isFinished ? "重新观看" : "继续观看", systemImage: "play.fill") {
                openPlayer(for: record)
            }
            Button("查看番剧详情", systemImage: "info.circle") {
                router.push(.bangumiInfo(bangumiID: record.bangumiID))
            }
            Button("删除记录", systemImage: "trash", role: .destructive) {
                library.removeHistory(recordID: record.id)
            }
        }
    }

    private func poster(_ record: WatchRecord) -> some View {
        BangumiRemoteImage(url: record.imageURL)
            .frame(width: Self.coverWidth, height: Self.coverWidth / BangumiPosterCard.coverAspectRatio)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: record.isFinished ? "arrow.counterclockwise" : "play.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(.black.opacity(0.45), in: Circle())
                    .padding(6)
            }
    }

    private static let coverWidth: CGFloat = 84

    private func wideColumns(for width: CGFloat) -> [GridItem] {
        let spacing: CGFloat = 12
        let count = min(max(Int(floor((width - 32 + spacing) / 360)), 2), 3)
        let each = max(1, (width - 32 - spacing * CGFloat(count - 1)) / CGFloat(count))
        return Array(repeating: GridItem(.fixed(each), spacing: spacing), count: count)
    }

    private func episodeLine(for record: WatchRecord) -> String {
        let number = String(localized: "第 \(String(describing: record.episodeNumber)) 集")
        let title = record.episodeTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let legacy = String(localized: "第 \(String(describing: record.episodeNumber)) 话")
        return title.isEmpty || title == number || title == legacy ? number : "\(number) · \(title)"
    }

    private func metaLine(for record: WatchRecord) -> String {
        let time = whenText(record.updatedAt)
        let rule = record.sourceRuleName.trimmingCharacters(in: .whitespacesAndNewlines)
        return rule.isEmpty ? time : "\(rule) · \(time)"
    }

    private func whenText(_ date: Date) -> String {
        KazumiTimeText.relative(date)
    }
}

