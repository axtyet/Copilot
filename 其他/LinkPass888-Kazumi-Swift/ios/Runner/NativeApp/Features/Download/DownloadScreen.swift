//
//  DownloadScreen.swift
//  Kazumi
//
//  「下载管理」：按番列出下载记录，每集的状态、进度、文件大小都在这里。
//
//  以前这页是去文件夹里数文件（老实现），下载记录根本没读，所以下完也看不见。
//  现在直接读 DownloadCenter.records——记录是唯一的事实来源，文件由它指向。
//
//  结构（Colo 5174/5176 v2）：换成 List，因为左滑删除只有 List 行才有。
//    * 已下载那行点整行就播（放本地文件），行尾留一颗播放键
//    * 删除全在左滑里：滑一集删一集，滑番剧名删这一部全部
//    * 长按一集进多选，底部出「删除所选 / 全选 / 取消」
//  外观尽量保住：实面、圆角、不分隔线，跟分组页一个口径。
//

import SwiftUI

/// 复用静态 `ByteCountFormatter`，避免下载列表高频刷新时在热路径反复初始化格式化器。
@MainActor
private enum DownloadByteFormatter {
    private static let formatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    static func string(fromByteCount count: Int64) -> String {
        formatter.string(fromByteCount: count)
    }
}

struct DownloadScreen: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(AppEnvironment.self) private var environment
    @Environment(AppRouter.self) private var router

    private var downloads: DownloadCenter { environment.downloads }

    /// 展开着的番（默认都展开；收起为了长列表好翻）。
    @State private var collapsed: Set<String> = []
    @State private var pendingDelete: DownloadRecord?
    /// 多选态：选中的键是「记录 id#集号」。
    @State private var isSelecting = false
    @State private var selection: Set<String> = []

    var body: some View {
        Group {
            if downloads.records.isEmpty {
                emptyState
            } else {
                list
            }
        }
        .background(KazumiPalette.groupedBackground(for: colorScheme).ignoresSafeArea())
        .navigationTitle("下载管理")
        .navigationBarTitleDisplayMode(.inline)
        // LP 5198：多选不再靠长按，右上角给一颗「编辑」。
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(isSelecting ? "完成" : "编辑") {
                    withAnimation(.easeOut(duration: 0.15)) {
                        isSelecting.toggle()
                        selection.removeAll()
                    }
                }
                .tint(.primary)
                .disabled(downloads.records.isEmpty)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isSelecting { selectionBar }
        }
        // 只删记录也要问一句：连同文件一起删，捡不回来。
        .confirmationDialog(
            String(localized: "删除「\(pendingDelete?.title ?? "")」的全部下载？"),
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let record = pendingDelete { downloads.removeRecord(record) }
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("这一部已经下好的文件会一起删掉。")
        }
    }

    private var list: some View {
        List {
            if !isSelecting {
                Section {
                    globalControlBar
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            ForEach(downloads.records) { record in
                Section {
                    header(record)
                    if !collapsed.contains(record.id) {
                        ForEach(record.episodes) { episode in
                            let key = selectionKey(record: record, number: episode.number)
                            DownloadEpisodeRowView(
                                episode: episode,
                                progressState: downloads.progressState(recordKey: record.id, episode: episode),
                                isPausing: isPausing(episode, recordKey: record.id),
                                isSelecting: isSelecting,
                                isSelected: selection.contains(key),
                                onTap: {
                                    if isSelecting {
                                        toggleSelection(key)
                                    } else {
                                        // 点任意一集都能进播放器（Colo v3）：本地有文件就放本地，
                                        // 没有就走在线解析，不会点了没动静。
                                        play(record: record, episode: episode)
                                    }
                                },
                                onLongPress: {
                                    guard !isSelecting else { return }
                                    withAnimation(.easeOut(duration: 0.15)) {
                                        isSelecting = true
                                        selection = [key]
                                    }
                                },
                                onDelete: {
                                    downloads.removeEpisode(recordKey: record.id, number: episode.number)
                                },
                                onRetryOrResume: {
                                    guard !downloads.downloadingNumbers(recordKey: record.id).contains(episode.number)
                                    else { return }
                                    downloads.enqueue(
                                        bangumiID: record.bangumiID,
                                        title: record.title,
                                        coverURL: record.coverURL,
                                        pluginName: record.pluginName,
                                        road: record.road,
                                        episodes: [(number: episode.number, title: episode.title, pageURL: episode.pageURL)]
                                    )
                                },
                                onPause: {
                                    downloads.cancel(recordKey: record.id, numbers: [episode.number])
                                }
                            )
                        }
                    }
                }
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
                .listRowSeparator(.hidden)
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(10)
        .scrollContentBackground(.hidden)
        .scrollIndicators(.hidden)
        .scrollEdgeEffectStyle(.soft, for: .top)
        // 多选时不要再让人点到左滑删除：误触会删文件。
        .environment(\.defaultMinListRowHeight, 44)
    }

    private func isPausing(_ episode: DownloadEpisode, recordKey: String) -> Bool {
        episode.status == .paused && downloads.downloadingNumbers(recordKey: recordKey).contains(episode.number)
    }

    private var canStartAll: Bool {
        downloads.hasStartableEpisodes && !downloads.records.contains { record in
            record.episodes.contains { isPausing($0, recordKey: record.id) }
        }
    }

    /// 顶部全局控制栏：保持分组页实面圆角卡片风格，提供「全部开始」与「全部暂停」。
    private var globalControlBar: some View {
        let canStart = canStartAll
        let canPause = downloads.hasActiveEpisodes
        let accent = KazumiPalette.accent(for: colorScheme)
        let rowFill = KazumiPalette.groupedRow(for: colorScheme)

        return HStack(spacing: 10) {
            Button {
                guard canStartAll else { return }
                downloads.startAll()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "play.fill")
                        .font(.caption.weight(.semibold))
                    Text("全部开始")
                        .font(.subheadline.weight(.medium))
                }
                .foregroundStyle(canStart ? accent : Color.secondary.opacity(0.45))
                .frame(maxWidth: .infinity, minHeight: 42)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(rowFill)
                )
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!canStart)

            Button {
                downloads.pauseAll()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "pause.fill")
                        .font(.caption.weight(.semibold))
                    Text("全部暂停")
                        .font(.subheadline.weight(.medium))
                }
                .foregroundStyle(canPause ? Color.primary : Color.secondary.opacity(0.45))
                .frame(maxWidth: .infinity, minHeight: 42)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(rowFill)
                )
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!canPause)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 38, weight: .semibold))
                .foregroundStyle(.tertiary)
            Text("暂无下载")
                .font(.headline)
            Text("在剧集列表点下载按钮缓存整部番，下好的会出现在这里。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 多选底栏

    private var selectionBar: some View {
        HStack(spacing: 12) {
            Button("取消") {
                withAnimation(.easeOut(duration: 0.15)) {
                    isSelecting = false
                    selection.removeAll()
                }
            }
            .font(.subheadline)

            Spacer(minLength: 0)

            Button(allSelectedForSelection() ? "取消全选" : "全选") {
                selectAll()
            }
            .font(.subheadline)
            .disabled(allSelectableNumbers().isEmpty)

            // Colo 5190：危险动作要看出危险——红底白字实心，不是红字。
            Button {
                deleteSelected()
            } label: {
                Text(selection.isEmpty ? "删除" : String(localized: "删除所选 \(String(describing: selection.count)) 集"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(
                        Capsule(style: .continuous)
                            // 没选中时灰底，别用浅红：白字在浅红上看不清。
                            .fill(selection.isEmpty ? Color(.tertiarySystemFill) : Color.red)
                    )
            }
            .buttonStyle(.plain)
            .disabled(selection.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.bar)
    }

    // MARK: - 一部番

    private func header(_ record: DownloadRecord) -> some View {
        let done = record.episodes.filter(\.isPlayableOffline).count
        let total = record.episodes.count
        let running = record.episodes.contains { $0.status.isActive }

        return HStack(spacing: 10) {
            Button {
                // LP 5482：编辑时点番剧名就该把这部番的集全选上，别只能一集一集点。
                if isSelecting {
                    toggleSelection(for: record)
                    return
                }
                withAnimation(.easeOut(duration: 0.18)) {
                    if collapsed.contains(record.id) { collapsed.remove(record.id) }
                    else { collapsed.insert(record.id) }
                }
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(record.title.isEmpty ? "未命名番剧" : record.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .foregroundStyle(.primary)
                        // Colo 5174：卡片头写总占用空间。
                        Text(subtitle(record: record, done: done, total: total, running: running))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if isSelecting {
                        // 编辑态：勾 / 半勾 / 空，一眼看出这部是整部选中还是只选了几集。
                        Image(systemName: recordSelectionSymbol(record))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(
                                recordSelectionIsEmpty(record) ? Color.secondary : Color.accentColor
                            )
                    } else {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(collapsed.contains(record.id) ? -90 : 0))
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !isSelecting {
                Button(role: .destructive) {
                    pendingDelete = record
                } label: {
                    Label("删除", systemImage: "trash")
                }
                // LP 5189：删除用系统删的红，不要跟主题色。
                .tint(.red)
            }
        }
    }

    private func subtitle(record: DownloadRecord, done: Int, total: Int, running: Bool) -> String {
        let count = String(localized: "\(String(describing: done))/\(String(describing: total)) 集")
        let size = DownloadByteFormatter.string(fromByteCount: record.totalBytes)
        let body = record.totalBytes > 0 ? "\(count) · \(size)" : count
        if running {
            return String(localized: "下载中 · \(String(describing: body))")
        }
        if done == total, total > 0 {
            return String(localized: "已下载完 · \(String(describing: body))")
        }
        return body
    }

    // MARK: - 播放

    /// 放本地那份文件（Colo 5174）。播放器里先看本地，有就跳过解析。
    private func play(record: DownloadRecord, episode: DownloadEpisode) {
        // detailURL 要的是**条目身份**，不是这集的地址：接口模式的规则把它当 vod_id 发给站点，
        // 站点只收数字 id（LP 5512 的规则：sourcePath = $.vod_id，vod_id = @source）。
        // 这里原来塞的是 episode.pageURL（这一集的 m3u8），抓包里就成了
        // `get_detail?vod_id=<m3u8 地址>` → code 1001「vod_id必须是数字」（LP 5508）。
        // 老记录没存 itemSource，退回 pageURL 保持原样，至少不比以前更差。
        let identity = record.itemSource.isEmpty ? episode.pageURL : record.itemSource
        router.push(.player(
            bangumiID: record.bangumiID,
            episode: episode.number,
            source: PlaybackSource(
                pluginName: record.pluginName,
                itemName: record.title,
                detailURL: identity,
                directMediaURL: nil
            ),
            resumeRoad: record.road,
            resumeFromHistory: false,
            resumeRule: record.pluginName
        ))
    }

    // MARK: - 多选

    private func selectionKey(record: DownloadRecord, number: Int) -> String {
        "\(record.id)#\(number)"
    }

    private func toggleSelection(_ key: String) {
        if selection.contains(key) { selection.remove(key) } else { selection.insert(key) }
    }

    /// 能选的：记录里所有集（正在下载的也能删，removeEpisode 先取消再删）。
    private func allSelectableNumbers() -> Set<String> {
        var keys: Set<String> = []
        for record in downloads.records {
            for episode in record.episodes {
                keys.insert(selectionKey(record: record, number: episode.number))
            }
        }
        return keys
    }

    /// 这部番的全部集键。
    private func selectionKeys(for record: DownloadRecord) -> Set<String> {
        Set(record.episodes.map { selectionKey(record: record, number: $0.number) })
    }

    private func recordSelectionIsEmpty(_ record: DownloadRecord) -> Bool {
        selectionKeys(for: record).isDisjoint(with: selection)
    }

    private func recordSelectionIsFull(_ record: DownloadRecord) -> Bool {
        let keys = selectionKeys(for: record)
        return !keys.isEmpty && keys.isSubset(of: selection)
    }

    private func recordSelectionSymbol(_ record: DownloadRecord) -> String {
        if recordSelectionIsFull(record) { return "checkmark.circle.fill" }
        if recordSelectionIsEmpty(record) { return "circle" }
        return "minus.circle.fill"
    }

    /// 点番剧名：整部没选满就全选，已经选满就整部取消。
    private func toggleSelection(for record: DownloadRecord) {
        let keys = selectionKeys(for: record)
        withAnimation(.easeOut(duration: 0.15)) {
            if keys.isSubset(of: selection) {
                selection.subtract(keys)
            } else {
                selection.formUnion(keys)
            }
        }
    }

    private func selectAll() {
        let all = allSelectableNumbers()
        if selection.count >= all.count {
            selection.removeAll()
        } else {
            selection = all
        }
    }

    /// 全选之后标签要变成「取消全选」，跟播放器格子那边一个口径。
    private func allSelectedForSelection() -> Bool {
        let all = allSelectableNumbers()
        return !all.isEmpty && selection.count >= all.count
    }

    private func deleteSelected() {
        for record in downloads.records {
            let numbers = record.episodes
                .filter { selection.contains(selectionKey(record: record, number: $0.number)) }
                .map(\.number)
            if !numbers.isEmpty {
                downloads.removeEpisodes(recordKey: record.id, numbers: numbers)
            }
        }
        withAnimation(.easeOut(duration: 0.15)) {
            selection.removeAll()
            isSelecting = false
        }
    }
}

/// 单集下载行：只订阅该集独立的 `EpisodeProgressState`，避免单集高频进度刷新触发整页 `DownloadScreen` 重绘。
struct DownloadEpisodeRowView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let episode: DownloadEpisode
    let progressState: DownloadCenter.EpisodeProgressState
    let isPausing: Bool
    let isSelecting: Bool
    let isSelected: Bool
    let onTap: () -> Void
    let onLongPress: () -> Void
    let onDelete: () -> Void
    let onRetryOrResume: () -> Void
    let onPause: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            rowContent
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(.rect)
                .onTapGesture(perform: onTap)
                .onLongPressGesture(minimumDuration: 0.35, perform: onLongPress)

            // 只给左侧内容绑播放/选择手势，行尾按钮有独立的点击区域。
            if !isSelecting {
                trailingAction
            }
        }
        .padding(.vertical, 2)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !isSelecting {
                Button(role: .destructive, action: onDelete) {
                    Label("删除", systemImage: "trash")
                }
                // LP 5189：删除用系统删的红，不要跟主题色。
                .tint(.red)
            }
        }
    }

    private var rowContent: some View {
        HStack(spacing: 10) {
            if isSelecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            } else {
                statusIcon
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(episode.displayTitle)
                    .font(.subheadline)
                    .lineLimit(1)
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(episode.status == .failed ? Color.red : .secondary)
                    .lineLimit(2, reservesSpace: true)
            }
        }
    }

    @ViewBuilder
    private var statusIcon: some View {
        // LP 5196：下载中、排队、暂停都是「加进下载但没下完」，统一用虚线下箭头；
        // 下完的实心，失败一颗感叹号。行下方那行小字仍然写清具体状态。
        // LP 5213：符号不用主题色，跟文字一个色。
        switch episode.status {
        case .downloading, .resolving, .paused, .pending:
            Image(systemName: "arrow.down.circle.dotted")
                .foregroundStyle(.primary)
        case .completed where episode.fileName != nil:
            Image(systemName: "arrow.down.circle.fill")
                .foregroundStyle(.primary)
        // 记录说下完、文件却不在：跟其他没下完的一个符号，别让行里留一个放不了的实心勾。
        case .completed:
            Image(systemName: "arrow.down.circle.dotted")
                .foregroundStyle(.primary)
        case .failed:
            Image(systemName: "exclamationmark.circle")
                .foregroundStyle(.red)
        }
    }

    private var statusText: String {
        switch episode.status {
        case .pending:
            return String(localized: "排队中")
        case .resolving:
            return String(localized: "正在解析播放地址")
        case .downloading:
            let progress = progressFraction
            let totalBytes = progressState.totalBytes
            let downloadedBytes = progressState.downloadedBytes
            let percent = Int((progress * 100).rounded())
            if totalBytes > 0 {
                let totalSize = DownloadByteFormatter.string(fromByteCount: totalBytes)
                if downloadedBytes > 0 {
                    let downloadedSize = DownloadByteFormatter.string(fromByteCount: downloadedBytes)
                    return String(localized: "下载中 \(String(describing: percent))% · \(String(describing: downloadedSize)) / \(String(describing: totalSize))")
                }
                return String(localized: "下载中 \(String(describing: percent))% · \(String(describing: totalSize))")
            }
            if progress == 0 {
                let downloadedSize = DownloadByteFormatter.string(fromByteCount: downloadedBytes)
                return String(localized: "下载中 · \(String(describing: downloadedSize))")
            }
            if downloadedBytes > 0 {
                let downloadedSize = DownloadByteFormatter.string(fromByteCount: downloadedBytes)
                return String(localized: "下载中 \(String(describing: percent))% · \(String(describing: downloadedSize))")
            }
            return String(localized: "下载中 \(String(describing: percent))%")
        case .paused:
            let percent = Int((progressFraction * 100).rounded())
            return percent > 0
                ? String(localized: "已暂停 · \(String(describing: percent))%")
                : String(localized: "已暂停")
        case .completed:
            // 文件不在时大小是假的，写清楚能重下，别只写一个数。
            guard episode.fileName != nil else { return String(localized: "文件不在，可重新下载") }
            return DownloadByteFormatter.string(fromByteCount: episode.totalBytes)
        case .failed:
            // 失败原因直接说，不再只画个红点。
            return episode.errorMessage ?? String(localized: "下载失败")
        }
    }

    /// 行尾状态共用同一空间；下载完成时播放按钮接替圆环的点击位置。
    private var trailingAction: some View {
        downloadAction
            .font(.footnote.weight(.medium))
            .lineLimit(1)
            .foregroundStyle(KazumiPalette.accent(for: colorScheme))
            .buttonStyle(.plain)
    }

    @ViewBuilder
    private var downloadAction: some View {
        switch episode.status {
        case .failed:
            Button(action: onRetryOrResume) { actionHitTarget { Text("重试") } }
        case .downloading, .resolving, .pending, .paused:
            progressAction
        case .completed where episode.isPlayableOffline:
            Button(action: onTap) {
                actionHitTarget {
                    actionCapsule("播放", systemImage: "play.fill")
                }
            }
            .accessibilityLabel("播放")
        case .completed:
            // 文件不在了，仍然可以重下。
            Button(action: onRetryOrResume) { actionHitTarget { Text("重下") } }
        }
    }

    private var progressAction: some View {
        let isPaused = episode.status == .paused
        return Button(action: isPaused ? onRetryOrResume : onPause) {
            actionHitTarget {
                if isPaused {
                    actionCapsule("继续", systemImage: "icloud.and.arrow.down")
                } else {
                    progressRing
                }
            }
        }
        .accessibilityLabel(isPaused ? Text("继续") : Text("暂停"))
        .accessibilityValue(Text(verbatim: statusText))
        // 旧任务可能还在写断点；等它退出后才允许同一集重新入队。
        .disabled(isPausing)
        .opacity(isPausing ? 0.5 : 1)
    }

    private func actionCapsule(_ title: LocalizedStringKey, systemImage: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.caption2.weight(.semibold))
            Text(title)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            Capsule(style: .continuous)
                .fill(KazumiPalette.accent(for: colorScheme).opacity(0.14))
        )
    }

    private func actionHitTarget<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ZStack(alignment: .trailing) {
            // 用同字号的实际标签测量，不写死宽度；留白也是按钮点击区。
            ZStack {
                actionCapsule("继续", systemImage: "icloud.and.arrow.down")
                actionCapsule("播放", systemImage: "play.fill")
                Text("重试")
                Text("重下")
            }
            .hidden()
            .accessibilityHidden(true)
            .allowsHitTesting(false)

            content()
        }
        .fixedSize(horizontal: true, vertical: false)
        .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
        .contentShape(.rect)
    }

    private var progressFraction: Double {
        let progress = progressState.progress
        return progress.isFinite ? min(max(progress, 0), 1) : 0
    }

    private var progressRing: some View {
        let tint = KazumiPalette.accent(for: colorScheme)
        let fraction = progressFraction
        let isIndeterminate = episode.status == .resolving
            || (episode.status == .downloading && progressState.totalBytes <= 0 && fraction == 0)

        return ZStack {
            Circle().strokeBorder(tint.opacity(0.22), lineWidth: 2.5)
            if isIndeterminate {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
                    let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
                    progressArc(0.24, tint: tint)
                        .rotationEffect(.degrees(360 * phase))
                }
            } else if fraction > 0 {
                progressArc(fraction, tint: tint)
            }
            Image(systemName: "pause")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(tint)
        }
        .frame(width: 24, height: 24)
    }

    private func progressArc(_ fraction: Double, tint: Color) -> some View {
        Circle()
            .inset(by: 1.25)
            .trim(from: 0, to: fraction)
            .stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            .rotationEffect(.degrees(-90))
    }
}
