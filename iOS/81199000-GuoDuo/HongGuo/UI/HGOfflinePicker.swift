import SwiftUI

/// 详情页「下载」：一次挑一批，不一集一集点。
/// 三个快捷：全集 / 没看的（从看到的那集起往后）/ 自己勾；下方显示已下好的、在下的、失败的
struct HGOfflinePicker: View {
    let series: HGSeries
    let detail: HGDetail
    /// 看到第几集（0 起）；没看过 = nil
    let watched: Int?
    @State private var offline = HGOffline.shared
    @State private var picked: Set<String> = []
    @State private var custom = false
    @Environment(\.dismiss) private var dismiss

    private let grid = [GridItem(.adaptive(minimum: 52), spacing: 8)]
    private var free: [HGEpisode] { detail.episodes.filter { $0.locked != true } }
    private func notDownloaded(_ eps: [HGEpisode]) -> [HGEpisode] { eps.filter { offline.state($0.vid) == nil || isFailed($0.vid) } }
    private func isFailed(_ vid: String) -> Bool { if case .failed = offline.state(vid) { true } else { false } }
    private var unwatched: [HGEpisode] {
        let from = watched ?? 0
        return Array(detail.episodes.enumerated().filter { $0.offset >= from }.map(\.element)).filter { $0.locked != true }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let e = offline.entry(series.id) { status(e) }
                    HStack(spacing: 10) {
                        option("全集", sub: "\(free.count) 集", eps: free, id: "all")
                        option("没看的", sub: watched.map { "第 \($0 + 1) 集起 · \(unwatched.count) 集" } ?? "还没看过 · \(unwatched.count) 集", eps: unwatched, id: "unwatched")
                        Button { custom.toggle(); picked = [] } label: {
                            card("自选", sub: custom ? "点集数勾选" : "挑几集", on: custom)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("hg.offline.custom")
                    }
                    if custom { picker }
                }
                .padding(16)
            }
            .background(HGTheme.background)
            .navigationTitle("下载到本机")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                if custom {
                    Button {
                        offline.enqueue(series, detail: detail, episodes: detail.episodes.filter { picked.contains($0.vid) })
                        picked = []; custom = false
                    } label: {
                        Text(picked.isEmpty ? "选择要下载的集" : "下载 \(picked.count) 集")
                            .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 13)
                            .background(picked.isEmpty ? HGTheme.surfaceHigh : HGTheme.accent, in: RoundedRectangle(cornerRadius: HGTheme.radius))
                            .foregroundStyle(HGTheme.textPrimary)
                    }
                    .disabled(picked.isEmpty)
                    .padding(.horizontal, 16).padding(.bottom, 8)
                    .accessibilityIdentifier("hg.offline.confirm")
                }
            }
        }
    }

    private func option(_ t: String, sub: String, eps: [HGEpisode], id: String) -> some View {
        let todo = notDownloaded(eps)
        return Button {
            custom = false
            offline.enqueue(series, detail: detail, episodes: todo)
        } label: {
            card(t, sub: todo.isEmpty && !eps.isEmpty ? "都下好了" : todo.count < eps.count ? "还差 \(todo.count) 集" : sub, on: false)
        }
        .buttonStyle(.plain)
        .disabled(todo.isEmpty)
        .opacity(todo.isEmpty ? 0.5 : 1)
        .accessibilityIdentifier("hg.offline.\(id)")
    }

    private func card(_ t: String, sub: String, on: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(t).font(.subheadline.weight(.semibold)).foregroundStyle(on ? HGTheme.accent : HGTheme.textPrimary)
            Text(sub).font(.caption2).foregroundStyle(HGTheme.textSecondary).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading).padding(.horizontal, 12)
        .background(on ? HGTheme.accent.opacity(0.15) : HGTheme.surface, in: RoundedRectangle(cornerRadius: HGTheme.radius + 2, style: .continuous))
    }

    @ViewBuilder private func status(_ e: HGOffline.Series) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("已下载 \(e.doneCount)/\(e.items.count) 集").font(.subheadline.weight(.semibold)).foregroundStyle(HGTheme.textPrimary)
                Text(ByteCountFormatter.string(fromByteCount: e.bytes, countStyle: .file)).font(.caption).foregroundStyle(HGTheme.textSecondary)
                Spacer()
                if e.failedCount > 0 { Button("重试失败的 \(e.failedCount) 集") { offline.retryFailed(series.id) }.font(.caption) }
                Menu {
                    if e.pendingCount > 0 { Button("停止没下完的") { offline.cancelPending(series.id) } }
                    let w = offline.watchedVids(e)
                    if !w.isEmpty { Button("清理看过的 \(w.count) 集") { offline.delete(seriesID: series.id, vids: w) } }
                    Button("删除这部剧的离线视频", role: .destructive) { offline.delete(seriesID: series.id) }
                } label: { Image(systemName: "ellipsis.circle").foregroundStyle(HGTheme.textSecondary) }
            }
            if e.pendingCount > 0 {
                ProgressView(value: (Double(e.doneCount) + (e.activeProgress ?? 0)) / Double(max(1, e.items.count))).tint(HGTheme.accent)
                Text("按集数顺序一集一集下，退到后台会暂停，回来接着下").font(.caption2).foregroundStyle(HGTheme.textTertiary)
            }
        }
        .padding(12)
        .background(HGTheme.surface, in: RoundedRectangle(cornerRadius: HGTheme.radius + 2, style: .continuous))
    }

    private var picker: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("已选 \(picked.count) 集").font(.footnote).foregroundStyle(HGTheme.textSecondary)
                Spacer()
                let all = Set(notDownloaded(free).map(\.vid))
                Button(picked == all && !all.isEmpty ? "全不选" : "全选") { picked = picked == all ? [] : all }.font(.footnote)
            }
            LazyVGrid(columns: grid, spacing: 8) {
                ForEach(detail.episodes) { ep in
                    let st = offline.state(ep.vid)
                    let done = st?.isDone == true
                    let busy = st != nil && !done && !isFailed(ep.vid)
                    let on = picked.contains(ep.vid)
                    Button { picked.formSymmetricDifference([ep.vid]) } label: {
                        Text("\(ep.number)").font(.subheadline.monospacedDigit())
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .background(on ? HGTheme.accent.opacity(0.85) : HGTheme.surface,
                                        in: RoundedRectangle(cornerRadius: HGTheme.radiusSmall, style: .continuous))
                            .foregroundStyle(on ? HGTheme.textPrimary : (done || busy || ep.locked == true ? HGTheme.textTertiary : HGTheme.textPrimary))
                            .overlay(alignment: .topTrailing) {
                                if done { Image(systemName: "checkmark.circle.fill").font(.system(size: 9)).padding(3).foregroundStyle(HGTheme.textSecondary) }
                                else if ep.locked == true { Image(systemName: "lock.fill").font(.system(size: 8)).padding(4).foregroundStyle(HGTheme.textTertiary) }
                            }
                    }
                    .buttonStyle(.plain)
                    .disabled(done || busy || ep.locked == true)
                }
            }
        }
    }
}
