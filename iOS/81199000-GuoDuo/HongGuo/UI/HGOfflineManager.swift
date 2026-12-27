import SwiftUI

/// 离线视频管理：看占用、按剧删、一键清理看过的、全部清理
struct HGOfflineManager: View {
    @State private var offline = HGOffline.shared
    @State private var library = HGLibrary.shared
    @State private var confirmAll = false
    @State private var confirmWatched = false
    @State private var openDetail: HGSeries?

    private func size(_ b: Int64) -> String { b == 0 ? "0 MB" : ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }

    var body: some View {
        List {
            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("离线视频占用").font(.footnote).foregroundStyle(HGTheme.textSecondary)
                        Text(size(offline.totalBytes)).font(.title2.weight(.semibold)).foregroundStyle(HGTheme.textPrimary)
                    }
                    Spacer()
                    Text("\(offline.all.count) 部 · \(offline.all.reduce(0) { $0 + $1.doneCount }) 集")
                        .font(.footnote).foregroundStyle(HGTheme.textSecondary)
                }
                .padding(.vertical, 4)
                Button {
                    confirmWatched = true
                } label: {
                    HStack {
                        Label("一键清理已看过的", systemImage: "checkmark.circle")
                        Spacer()
                        Text(offline.watchedCount == 0 ? "没有看过的" : "\(offline.watchedCount) 集 · \(size(offline.watchedBytes))")
                            .font(.footnote).foregroundStyle(HGTheme.textSecondary)
                    }
                }
                .disabled(offline.watchedCount == 0)
                .accessibilityIdentifier("hg.offline.cleanWatched")
                Button(role: .destructive) { confirmAll = true } label: {
                    Label("全部清理", systemImage: "trash")
                }
                .disabled(offline.all.isEmpty)
                .accessibilityIdentifier("hg.offline.cleanAll")
            } footer: {
                Text("「看过的」= 每部剧看到那集之前的集，正在看的那集和后面的都留着。")
            }

            if offline.all.isEmpty {
                Section {
                    Text("还没有下载的剧。在剧集详情页点下载图标，可以下全集、没看的或自己挑。")
                        .font(.footnote).foregroundStyle(HGTheme.textSecondary)
                }
            } else {
                Section("已下载") {
                    ForEach(offline.all) { e in row(e) }
                        .onDelete { idx in for i in idx { offline.delete(seriesID: offline.all[i].id) } }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(HGTheme.background)
        .navigationTitle("离线视频")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $openDetail) { HGDetailView(series: $0) }
        .confirmationDialog("删掉看过的 \(offline.watchedCount) 集？", isPresented: $confirmWatched, titleVisibility: .visible) {
            Button("清理 \(size(offline.watchedBytes))", role: .destructive) { offline.cleanWatched() }
        }
        .confirmationDialog("删掉全部离线视频？", isPresented: $confirmAll, titleVisibility: .visible) {
            Button("全部清理 \(size(offline.totalBytes))", role: .destructive) { offline.cleanAll() }
        } message: { Text("没下完的也会停掉，删了要联网重新下。") }
    }

    private func row(_ e: HGOffline.Series) -> some View {
        let watched = offline.watchedVids(e)
        return Button { openDetail = e.series } label: {
            HStack(spacing: 12) {
                HGCachedImage(url: offline.coverURL(e.series)) { Rectangle().fill(HGTheme.surfaceHigh) }
                    .frame(width: 48, height: 64).clipShape(RoundedRectangle(cornerRadius: HGTheme.radiusSmall, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text(e.series.series_title).font(.subheadline.weight(.medium)).foregroundStyle(HGTheme.textPrimary).lineLimit(1)
                    Text([
                        "已下 \(e.doneCount)/\(e.items.count) 集",
                        e.pendingCount > 0 ? "下载中" : nil,
                        e.failedCount > 0 ? "失败 \(e.failedCount)" : nil,
                        library.progress(for: e.id).map { "看到第 \($0.episodeIndex + 1) 集" },
                    ].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(HGTheme.textSecondary).lineLimit(1)
                    Text(size(e.bytes)).font(.caption2).foregroundStyle(HGTheme.textTertiary)
                }
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            if !watched.isEmpty { Button("清理看过的 \(watched.count) 集") { offline.delete(seriesID: e.id, vids: watched) } }
            if e.failedCount > 0 { Button("重试失败的") { offline.retryFailed(e.id) } }
            if e.pendingCount > 0 { Button("停止没下完的") { offline.cancelPending(e.id) } }
            Button("删除这部剧", role: .destructive) { offline.delete(seriesID: e.id) }
        }
        .swipeActions {
            Button("删除", role: .destructive) { offline.delete(seriesID: e.id) }
            if !watched.isEmpty { Button("清看过的") { offline.delete(seriesID: e.id, vids: watched) }.tint(HGTheme.accent) }
        }
    }
}
