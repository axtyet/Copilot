import SwiftUI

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

    @State private var collapsed: Set<String> = []
    @State private var pendingDelete: DownloadRecord?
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
                        Text(subtitle(record: record, done: done, total: total, running: running))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if isSelecting {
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

    private func play(record: DownloadRecord, episode: DownloadEpisode) {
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

    private func allSelectableNumbers() -> Set<String> {
        var keys: Set<String> = []
        for record in downloads.records {
            for episode in record.episodes {
                keys.insert(selectionKey(record: record, number: episode.number))
            }
        }
        return keys
    }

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
        switch episode.status {
        case .downloading, .resolving, .paused, .pending:
            Image(systemName: "arrow.down.circle.dotted")
                .foregroundStyle(.primary)
        case .completed where episode.fileName != nil:
            Image(systemName: "arrow.down.circle.fill")
                .foregroundStyle(.primary)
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
            guard episode.fileName != nil else { return String(localized: "文件不在，可重新下载") }
            return DownloadByteFormatter.string(fromByteCount: episode.totalBytes)
        case .failed:
            return episode.errorMessage ?? String(localized: "下载失败")
        }
    }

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
