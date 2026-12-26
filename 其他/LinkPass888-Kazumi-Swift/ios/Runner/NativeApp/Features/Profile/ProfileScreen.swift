import SwiftUI

struct ProfileScreen: View {
    @Environment(LibraryStore.self) private var library
    @Environment(PluginsController.self) private var plugins
    @Environment(AppRouter.self) private var router
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var containerSize: CGSize = .zero

    private var isWideTier: Bool {
        containerSize.width >= 700 && containerSize.height >= 600
    }

    private var isShortTier: Bool {
        containerSize.width >= 700 && containerSize.height < 600
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                    watchStats
                    contentSection
                    section("数据与应用", rows: [
                        Row(symbol: "icloud", title: "同步设置", route: .syncBackup),
                        Row(symbol: "externaldrive", title: "存储与日志", route: .storage),
                        Row(symbol: "info.circle", title: "关于 Kazumi", route: .about),
                    ])
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
                .frame(maxWidth: 700)
                .frame(maxWidth: .infinity)
        }
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { size in
            guard size.width > 0 else { return }
            containerSize = size
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background(KazumiPalette.groupedBackground(for: colorScheme).ignoresSafeArea())
        .task {
            let coverPixelSize = KazumiImageLoader.pixelSize(
                for: CGSize(width: Self.recentCoverWidth, height: Self.recentCoverWidth / BangumiPosterCard.coverAspectRatio)
            )
            KazumiImageLoader.shared.prefetch(recentRecords.map(\.imageURL), pixelSize: coverPixelSize)
            WatchRecordMetaBackfill.fill(recentRecords, in: library)
        }
        .navigationTitle("我的")
        .navigationBarTitleDisplayMode(isShortTier ? .inline : .large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    router.push(.settings)
                } label: {
                    Image(systemName: "gearshape")
                        .foregroundStyle(Color.primary)
                }
                .accessibilityLabel("全部设置")
            }
        }
    }

    // MARK: - 头部

    // MARK: - 观看足迹

    private var watchStats: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("观看足迹")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)

            let stacked = dynamicTypeSize.isAccessibilitySize
            let layout = stacked
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                : AnyLayout(HStackLayout(spacing: 20))
            layout {
                stat(value: "\(library.entries.count)", title: "看过番剧")
                stat(value: "\(library.history.count)", title: "观看集数")
            }
            .frame(minHeight: 52)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(KazumiPalette.groupedRow(for: colorScheme))
            )
        }
    }

    private func stat(value: String, title: LocalizedStringKey) -> some View {
        HStack(spacing: 6) {
            Text(value)
                .font(.system(.title2, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(KazumiPalette.accent(for: colorScheme))
            Text(title)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 14)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(Text(verbatim: value + "，"))\(Text(title))"))
    }

    // MARK: - 内容与偏好

    private var contentSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("内容管理")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                rowButton(
                    symbol: "puzzlepiece.extension",
                    title: "规则管理",
                    badgeCount: plugins.updatablePluginCount
                ) {
                    router.push(.pluginList)
                }
                Divider().padding(.leading, 54)
                rowButton(symbol: "arrow.down.circle", title: "离线下载") {
                    router.push(.download)
                }
                Divider().padding(.leading, 54)
                rowButton(symbol: "clock.arrow.circlepath", title: "观看历史") {
                    router.push(.history)
                }
                if recentRecords.isEmpty {
                    emptyHistoryNote
                } else {
                    Divider().padding(.leading, 54)
                    recentStrip
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(KazumiPalette.groupedRow(for: colorScheme))
            )
        }
    }

    private var emptyHistoryNote: some View {
        HStack {
            Text("暂无观看历史")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.leading, 54)
        .padding(.trailing, 14)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    private var recentRecords: [WatchRecord] {
        library.recentTopRecords(limit: 3)
    }

    private var recentStrip: some View {
        VStack(spacing: 0) {
            ForEach(Array(recentRecords.enumerated()), id: \.element.id) { index, record in
                if index > 0 {
                    Divider().padding(.leading, 88)
                }
                recentRow(record)
            }
        }
    }

    private func recentRow(_ record: WatchRecord) -> some View {
        Button {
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
        } label: {
            HStack(spacing: 12) {
                recentPoster(record)

                VStack(alignment: .leading, spacing: 4) {
                    Text(record.bangumiName)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    Text(episodeLine(for: record))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    if let position = record.positionText {
                        Text(position)
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .padding(.top, 2)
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
                .frame(minHeight: Self.recentCoverWidth / BangumiPosterCard.coverAspectRatio, alignment: .top)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            Text(verbatim: "\(record.bangumiName)，\(episodeLine(for: record))，\(record.positionText ?? String(localized: "继续观看"))")
        )
        .accessibilityAddTraits(.isButton)
    }

    private func recentPoster(_ record: WatchRecord) -> some View {
        BangumiRemoteImage(url: record.imageURL)
            .frame(width: Self.recentCoverWidth, height: Self.recentCoverWidth / BangumiPosterCard.coverAspectRatio)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: record.isFinished ? "arrow.counterclockwise" : "play.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(.black.opacity(0.45), in: Circle())
                    .padding(5)
            }
    }

    private static let recentCoverWidth: CGFloat = 64

    private func metaLine(for record: WatchRecord) -> String {
        let time = KazumiTimeText.relative(record.updatedAt)
        let rule = record.sourceRuleName.trimmingCharacters(in: .whitespacesAndNewlines)
        return rule.isEmpty ? time : "\(rule) · \(time)"
    }

    private func episodeLine(for record: WatchRecord) -> String {
        let number = String(localized: "第 \(record.episodeNumber) 集")
        let title = record.episodeTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let legacy = String(localized: "第 \(record.episodeNumber) 话")
        return title.isEmpty || title == number || title == legacy ? number : "\(number) · \(title)"
    }

    private func rowButton(
        symbol: String,
        title: LocalizedStringKey,
        badgeCount: Int = 0,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(KazumiPalette.accent(for: colorScheme))
                    .frame(width: 28)
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                Spacer(minLength: 4)
                if badgeCount > 0 {
                    Text(String(localized: "\(badgeCount) 可更新"))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(KazumiPalette.onAccent(for: colorScheme))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .continuous)
                                .fill(KazumiPalette.accent(for: colorScheme))
                        )
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 分组列表

    private struct Row: Identifiable {
        var id: String { symbol }
        var symbol: String
        var title: LocalizedStringKey
        var route: AppRoute
    }

    private func section(_ title: LocalizedStringKey, rows: [Row]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    rowButton(symbol: row.symbol, title: row.title) {
                        router.push(row.route)
                    }
                    if index < rows.count - 1 {
                        Divider().padding(.leading, 54)
                    }
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(KazumiPalette.groupedRow(for: colorScheme))
            )
        }
    }
}
