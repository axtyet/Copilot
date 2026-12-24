import SwiftUI

struct SourceSwitchPage: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectionTask: Task<Void, Never>?
    @State private var selectingSourceID: String?
    @State private var expandsUnmatchedSources = false

    let sources: [AlternativeSource]
    var unmatchedSources: [UnmatchedSwitchSource] = []
    var retryingSourceID: String? = nil
    let currentSourceID: String
    var currentSourceName: String?
    var currentSourceType: String?
    var isLoading: Bool = false
    var progress: CandidateSearchProgress?
    var errorMessage: String?
    @Binding var conflict: SourceSwitchConflict?
    var onOpenExisting: ((SourceSwitchConflict) async -> Bool)?
    var onForceOverwrite: ((SourceSwitchConflict) async -> Bool)?
    let onSelect: (AlternativeSource) async -> Bool
    /// Reloads candidates (e.g. after a load failure). Failed *switches*
    /// keep the list visible, so retrying a selection needs no callback.
    var onRetry: (() async -> Void)?
    /// 搜索中点"停止"：保留已收到的候选。
    var onStop: (() -> Void)?
    /// 长按候选禁用对应书源，返回是否成功。
    var onDisable: ((AlternativeSource) async -> Bool)?
    /// 长按未命中书源禁用对应书源，返回是否成功。
    var onDisableUnmatched: ((UnmatchedSwitchSource) async -> Bool)?
    /// 长按候选标记好/差评（-1/0/1）。
    var onRate: ((AlternativeSource, Int) -> Void)?
    /// 长按书源打开登录页。
    var onLoginSource: ((_ sourceID: String, _ preferredURL: String?) -> Void)?
    /// 长按书源打开原网页（过 CF 盾/验证码）。
    var onOpenOriginWebPage: ((_ sourceID: String, _ preferredURL: String?) -> Void)?
    /// 单独重新搜索未命中书源。
    var onRetryUnmatchedSource: ((UnmatchedSwitchSource) -> Void)? = nil
    /// 新版顶栏的关闭方式：推入用返回箭头，以表单呈现时用关闭叉。经典走系统导航栏，不读这个值。
    var closeStyle: CloseStyle = .back

    enum CloseStyle {
        case back
        case close
    }

    init(
        sources: [AlternativeSource],
        unmatchedSources: [UnmatchedSwitchSource] = [],
        retryingSourceID: String? = nil,
        currentSourceID: String,
        currentSourceName: String? = nil,
        currentSourceType: String? = nil,
        isLoading: Bool = false,
        progress: CandidateSearchProgress? = nil,
        errorMessage: String? = nil,
        conflict: Binding<SourceSwitchConflict?> = .constant(nil),
        onOpenExisting: ((SourceSwitchConflict) async -> Bool)? = nil,
        onForceOverwrite: ((SourceSwitchConflict) async -> Bool)? = nil,
        onSelect: @escaping (AlternativeSource) async -> Bool,
        onRetry: (() async -> Void)? = nil,
        onStop: (() -> Void)? = nil,
        onDisable: ((AlternativeSource) async -> Bool)? = nil,
        onDisableUnmatched: ((UnmatchedSwitchSource) async -> Bool)? = nil,
        onRate: ((AlternativeSource, Int) -> Void)? = nil,
        onLoginSource: ((_ sourceID: String, _ preferredURL: String?) -> Void)? = nil,
        onOpenOriginWebPage: ((_ sourceID: String, _ preferredURL: String?) -> Void)? = nil,
        onRetryUnmatchedSource: ((UnmatchedSwitchSource) -> Void)? = nil,
        closeStyle: CloseStyle = .back
    ) {
        self.sources = sources
        self.unmatchedSources = unmatchedSources
        self.retryingSourceID = retryingSourceID
        self.currentSourceID = currentSourceID
        self.currentSourceName = currentSourceName
        self.currentSourceType = currentSourceType
        self.isLoading = isLoading
        self.progress = progress
        self.errorMessage = errorMessage
        self._conflict = conflict
        self.onOpenExisting = onOpenExisting
        self.onForceOverwrite = onForceOverwrite
        self.onSelect = onSelect
        self.onRetry = onRetry
        self.onStop = onStop
        self.onDisable = onDisable
        self.onDisableUnmatched = onDisableUnmatched
        self.onRate = onRate
        self.onLoginSource = onLoginSource
        self.onOpenOriginWebPage = onOpenOriginWebPage
        self.onRetryUnmatchedSource = onRetryUnmatchedSource
        self.closeStyle = closeStyle
    }

    private var progressText: String {
        if let date = progress?.snapshotDate {
            let time = date.formatted(date: .abbreviated, time: .shortened)
            return isLoading ? String(localized: "上次搜索 \(time) · 正在刷新") : String(localized: "上次搜索 \(time)")
        }
        guard let progress, progress.completedSources > 0 else { return "正在搜索书源…" }
        return "已搜索 \(progress.completedSources) 个书源，找到 \(sources.count) 个匹配"
    }

    var body: some View {
        Group {
            if AppSkinLayout.active.sourceSwitchPage.isInk {
                inkBody
            } else {
                classicList
            }
        }
        .onChangeCompat(of: scenePhase) { phase in
            if phase == .background {
                onStop?()
                selectionTask?.cancel()
            }
        }
        .onDisappear { selectionTask?.cancel(); onStop?() }
        .accessibilityIdentifier("sourceswitch.page")
        .navigationTitle("切换书源")
        .navigationBarTitleDisplayMode(.inline)
        .alert(
            "书源书籍已存在",
            isPresented: Binding(
                get: { conflict != nil },
                set: { if !$0 { conflict = nil; selectingSourceID = nil } }
            ),
            presenting: conflict
        ) { activeConflict in
            Button("打开现有书籍") {
                Task {
                    // A superseded open (e.g. lost a race with another action)
                    // reports false; keep the page so the user can retry.
                    if await onOpenExisting?(activeConflict) ?? false {
                        dismiss()
                    }
                }
            }
            Button("覆盖现有书籍", role: .destructive) {
                Task {
                    // Keep the sheet presented on failure so the user can retry
                    // or cancel with the conflict intact.
                    if await onForceOverwrite?(activeConflict) ?? false {
                        dismiss()
                    }
                }
            }
            Button("取消", role: .cancel) {
                conflict = nil
                selectingSourceID = nil
            }
        } message: { activeConflict in
            let progressInfo = activeConflict.existingChapterTitle != nil ? "（已读至：\(activeConflict.existingChapterTitle!)）" : ""
            Text("书架中已存在该书源的《\(activeConflict.bookTitle)》\(progressInfo)。请选择直接打开已有书籍，或使用当前进度覆盖它。")
        }
    }

    /// 选中候选：两套皮肤共用，避免行为分叉。
    private func select(_ source: AlternativeSource) {
        guard selectingSourceID == nil else { return }
        onStop?()
        selectingSourceID = source.id
        selectionTask = Task { @MainActor in
            defer { selectingSourceID = nil; selectionTask = nil }
            let didSwitch = await onSelect(source)
            if didSwitch, scenePhase == .active { dismiss() }
        }
    }

    @ViewBuilder
    private func candidateContextMenu(_ source: AlternativeSource, isCurrent: Bool) -> some View {
        if let onLoginSource {
            Button {
                onLoginSource(source.sourceID, source.detailUrl)
            } label: {
                Label("登录书源", systemImage: "person.crop.circle")
            }
        }
        if let onOpenOriginWebPage {
            Button {
                onOpenOriginWebPage(source.sourceID, source.detailUrl)
            } label: {
                Label("打开原网页（过验证）", systemImage: "safari")
            }
        }
        if let onRate {
            Button {
                onRate(source, source.bookScore > 0 ? 0 : 1)
            } label: {
                Label(source.bookScore > 0 ? "取消好评" : "标为好源", systemImage: "hand.thumbsup")
            }
            Button {
                onRate(source, source.bookScore < 0 ? 0 : -1)
            } label: {
                Label(source.bookScore < 0 ? "取消差评" : "标为差源", systemImage: "hand.thumbsdown")
            }
        }
        if let onDisable, !isCurrent {
            Button(role: .destructive) {
                Task { _ = await onDisable(source) }
            } label: {
                Label("禁用此书源", systemImage: "nosign")
            }
        }
    }

    @ViewBuilder
    private func currentSourceContextMenu() -> some View {
        if let onLoginSource {
            Button {
                onLoginSource(currentSourceID, nil)
            } label: {
                Label("登录书源", systemImage: "person.crop.circle")
            }
        }
        if let onOpenOriginWebPage {
            Button {
                onOpenOriginWebPage(currentSourceID, nil)
            } label: {
                Label("打开原网页（过验证）", systemImage: "safari")
            }
        }
    }

    @ViewBuilder
    private func unmatchedContextMenu(_ item: UnmatchedSwitchSource) -> some View {
        if let onRetryUnmatchedSource {
            Button {
                onRetryUnmatchedSource(item)
            } label: {
                Label(
                    isLoading ? "单独重新搜索（全量搜索中）" : "单独重新搜索",
                    systemImage: "arrow.clockwise"
                )
            }
            .disabled(isLoading)
        }
        if let onLoginSource {
            Button {
                onLoginSource(item.sourceID, nil)
            } label: {
                Label("登录书源", systemImage: "person.crop.circle")
            }
        }
        if let onOpenOriginWebPage, item.canOpenOriginWebPage != false {
            Button {
                onOpenOriginWebPage(item.sourceID, nil)
            } label: {
                Label("打开原网页（过验证）", systemImage: "safari")
            }
        }
        if let onDisableUnmatched {
            Button(role: .destructive) {
                Task { _ = await onDisableUnmatched(item) }
            } label: {
                Label("禁用此书源", systemImage: "nosign")
            }
        }
    }

    // MARK: - 新版「纸墨」

    private var inkHeaderSubtitle: String {
        if progress?.snapshotDate != nil { return progressText }
        if isLoading {
            guard let progress, progress.completedSources > 0 else { return "正在搜索…" }
            return "已搜 \(progress.completedSources) 源 · \(sources.count) 个候选"
        }
        return sources.isEmpty ? "暂无候选" : "\(sources.count) 个候选"
    }

    private var inkBody: some View {
        VStack(spacing: 0) {
            inkTopBar
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if isLoading {
                        inkSearchingCard
                    }
                    // 换源失败只是横幅：候选列表留在原地，点另一个候选就是重试。
                    if let errorMessage, !errorMessage.isEmpty {
                        inkErrorCard(errorMessage)
                    }
                    if let currentSourceName, !currentSourceName.isEmpty {
                        InkSectionHeader(title: "当前书源")
                            .padding(.horizontal, 4)
                            .padding(.top, 2)
                        inkCurrentCard(currentSourceName)
                    }
                    if sources.isEmpty {
                        if !isLoading {
                            inkEmptyState
                        }
                    } else {
                        InkSectionHeader(title: "推荐书源", trailing: "\(sources.count) 个")
                            .padding(.horizontal, 4)
                            .padding(.top, 6)
                        ForEach(Array(sources.enumerated()), id: \.element.id) { index, source in
                            inkCandidateCard(source, rank: index + 1)
                                .inkStaggeredAppear(index: index, enabled: true)
                        }
                    }

                    if !unmatchedSources.isEmpty {
                        let showsUnmatched = sources.isEmpty || expandsUnmatchedSources
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                expandsUnmatchedSources.toggle()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                InkSectionHeader(title: "未命中 / 需验证书源", trailing: "\(unmatchedSources.count) 个")
                                if !sources.isEmpty {
                                    Image(systemName: showsUnmatched ? "chevron.up" : "chevron.down")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(InkPaper.inkTertiary)
                                }
                            }
                            .padding(.horizontal, 4)
                            .padding(.top, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(sources.isEmpty)

                        if showsUnmatched {
                            Text("长按书源可「登录」或「打开原网页（过 CF 盾）」，关闭后自动重新搜索。")
                                .appFont(size: 12)
                                .foregroundStyle(InkPaper.inkTertiary)
                                .padding(.horizontal, 4)
                            ForEach(unmatchedSources) { item in
                                inkUnmatchedCard(item)
                            }
                        }
                    }
                }
                .padding(.horizontal, AppSpacing.standard)
                .padding(.top, 6)
                .padding(.bottom, 36)
            }
        }
        .background(InkPaper.canvas.ignoresSafeArea())
        .hidesNavigationBarCompat()
    }

    private var inkTopBar: some View {
        AppTopBar(
            showsBottomDivider: false,
            background: InkPaper.canvas,
            leading: {
                Group {
                    switch closeStyle {
                    case .back:
                        AppBackButton(title: nil) { dismiss() }
                    case .close:
                        AppTopBarIconButton(systemImage: "xmark", accessibilityLabel: "关闭") { dismiss() }
                    }
                }
            },
            center: {
                VStack(spacing: 1) {
                    Text("切换书源")
                        .font(AppTypography.topBarTitle)
                        .foregroundStyle(InkPaper.ink)
                    Text(inkHeaderSubtitle)
                        .appFont(size: 11)
                        .monospacedDigit()
                        .foregroundStyle(InkPaper.inkTertiary)
                }
                .lineLimit(1)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("切换书源")
                .accessibilityValue(inkHeaderSubtitle)
                .accessibilityAddTraits(.isHeader)
            },
            trailing: {
                EmptyView()
            }
        )
        .overlay(alignment: .bottom) {
            Rectangle().fill(InkPaper.hairline).frame(height: 0.5)
        }
    }

    private var inkSearchingCard: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text(progressText)
                .appFont(size: 13.5)
                .foregroundStyle(InkPaper.inkSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 8)
            if let onStop {
                Button("停止", action: onStop)
                    .appFont(size: 13.5, weight: .semibold)
                    .foregroundStyle(InkPaper.accent)
                    .buttonStyle(AppPressableButtonStyle())
                    .accessibilityIdentifier("sourceswitch.stop.button")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .inkCard(cornerRadius: 16, fill: InkPaper.fill)
    }

    private func inkErrorCard(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("书源加载失败", systemImage: "exclamationmark.triangle.fill")
                .appFont(size: 14, weight: .semibold)
                .foregroundStyle(InkPaper.accent)
            Text(message)
                .appFont(size: 12.5)
                .foregroundStyle(InkPaper.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if onRetry != nil {
                Button("重试") {
                    Task { await onRetry?() }
                }
                .buttonStyle(AppSecondaryButtonStyle())
                .padding(.top, 2)
                .accessibilityIdentifier("sourceswitch.retry.button")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .inkCard(cornerRadius: 16, fill: InkPaper.accentSoft)
    }

    private func inkCurrentCard(_ name: String) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(InkPaper.accentSoft)
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(InkPaper.accent)
            }
            .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                    .appFont(size: 16.5, weight: .semibold)
                    .foregroundStyle(InkPaper.ink)
                    .lineLimit(1)
                Text("\(sourceTypeDisplayName(currentSourceType)) · 正在使用")
                    .appFont(size: 12.5)
                    .foregroundStyle(InkPaper.inkTertiary)
            }
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .inkCard(cornerRadius: 18)
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contextMenu { currentSourceContextMenu() }
        .accessibilityElement(children: .combine)
    }

    private func inkUnmatchedCard(_ item: UnmatchedSwitchSource) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.sourceName)
                    .appFont(size: 15, weight: .medium)
                    .foregroundStyle(InkPaper.ink)
                    .lineLimit(1)
                Text(item.message ?? (item.failed ? "搜索失败 · 长按可过验证或登录" : "未搜到结果 · 长按可打开原网页"))
                    .appFont(size: 12)
                    .foregroundStyle(item.failed ? InkPaper.accent : InkPaper.inkTertiary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            if retryingSourceID == item.sourceID {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: item.failed ? "exclamationmark.shield" : "safari")
                    .font(.system(size: 14))
                    .foregroundStyle(item.failed ? InkPaper.accent : InkPaper.inkTertiary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .inkCard(cornerRadius: 16, fill: InkPaper.fill)
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contextMenu { unmatchedContextMenu(item) }
        .accessibilityIdentifier("sourceswitch.unmatched.\(item.sourceID)")
    }

    private var inkEmptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "books.vertical")
                .font(.system(size: 26, weight: .regular))
                .foregroundStyle(InkPaper.inkTertiary)
                .accessibilityHidden(true)
            Text("暂时没有可切换的书源")
                .appFont(size: 15)
                .foregroundStyle(InkPaper.inkSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    /// 候选卡：序号 + 源名 + 元信息标签 + 最新章节，当前/切换中用朱砂浅底。
    private func inkCandidateCard(_ source: AlternativeSource, rank: Int) -> some View {
        let isCurrent = source.sourceID == currentSourceID
        let isSelecting = selectingSourceID == source.id
        let highlighted = isCurrent || isSelecting
        return Button {
            select(source)
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Text(String(format: "%02d", rank))
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .foregroundStyle(highlighted ? InkPaper.accent : InkPaper.inkTertiary)
                    .frame(width: 22, alignment: .leading)
                    .padding(.top, 3)

                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Text(source.sourceName)
                            .appFont(size: 16, weight: highlighted ? .semibold : .medium)
                            .foregroundStyle(InkPaper.ink)
                            .lineLimit(1)
                        if source.bookScore != 0 {
                            Image(systemName: source.bookScore > 0 ? "hand.thumbsup.fill" : "hand.thumbsdown.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(source.bookScore > 0 ? InkPaper.accent : InkPaper.inkTertiary)
                                .accessibilityLabel(source.bookScore > 0 ? "已标为好源" : "已标为差源")
                        }
                    }

                    HStack(spacing: 6) {
                        InkChip(text: source.sourceTypeLabel)
                        InkChip(text: source.matchLevelLabel, emphasized: source.matchScore >= 4)
                        InkChip(text: "权重 \(source.weight)")
                    }

                    if let detailLine = inkDetailLine(for: source) {
                        Text(detailLine)
                            .appFont(size: 12.5)
                            .foregroundStyle(InkPaper.inkSecondary)
                            .lineLimit(1)
                    }

                    if let latest = source.displayLastChapterTitle {
                        Text("最新：\(latest)")
                            .appFont(size: 12.5)
                            .foregroundStyle(InkPaper.inkTertiary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                Group {
                    if isSelecting {
                        ProgressView().controlSize(.small)
                    } else if isCurrent {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 17))
                            .foregroundStyle(InkPaper.accent)
                    } else {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(InkPaper.inkTertiary)
                    }
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .inkCard(cornerRadius: 18, fill: highlighted ? InkPaper.accentSoft : InkPaper.surface)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(AppPressableButtonStyle())
        .contextMenu { candidateContextMenu(source, isCurrent: isCurrent) }
        .accessibilityIdentifier("sourceswitch.candidate.\(source.sourceID)")
        .disabled(selectingSourceID != nil && !isSelecting)
        .accessibilityValue(highlighted ? "已选中" : "未选中")
        .accessibilityHint("双击切换到该书源")
    }

    /// 作者 · 字数 · 响应耗时，有哪项显示哪项。
    private func inkDetailLine(for source: AlternativeSource) -> String? {
        var parts: [String] = []
        if let author = source.displayAuthor {
            parts.append(author)
        }
        if let words = source.wordCount?.trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty {
            parts.append(words)
        }
        if let ms = source.respondTimeMs, ms > 0 {
            parts.append("\(ms)ms")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var classicList: some View {
        List {
            // Loading is an indicator, not a replacement: already-loaded
            // candidates stay visible and tappable underneath it.
            if isLoading || progress?.snapshotDate != nil {
                HStack(spacing: 10) {
                    if isLoading {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(progressText)
                        .appFont(size: 15)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    if isLoading, let onStop {
                        Button("停止", action: onStop)
                            .appFont(size: 15, weight: .medium)
                            .accessibilityIdentifier("sourceswitch.stop.button")
                    }
                }
                .frame(minHeight: 52)
            }
            // A failed switch must not evict the candidate list: the error
            // is a banner, and picking another candidate is the retry.
            if let errorMessage, !errorMessage.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: AppSpacing.small) {
                        Label("书源加载失败", systemImage: "exclamationmark.triangle")
                            .appFont(size: 15, weight: .semibold)
                            .foregroundStyle(.red)
                        Text(errorMessage)
                            .appFont(size: 13)
                            .foregroundStyle(.secondary)
                        if onRetry != nil {
                            Button("重试") {
                                Task { await onRetry?() }
                            }
                            .buttonStyle(AppSecondaryButtonStyle())
                            .padding(.top, AppSpacing.xSmall)
                            .accessibilityIdentifier("sourceswitch.retry.button")
                        }
                    }
                    .frame(minHeight: 64, alignment: .leading)
                }
            }
            if let currentSourceName, !currentSourceName.isEmpty {
                Section("当前书源") {
                    SourceSwitchCurrentRow(
                        sourceName: currentSourceName,
                        sourceType: currentSourceType
                    )
                    .contentShape(Rectangle())
                    .contextMenu { currentSourceContextMenu() }
                }
            }

            if sources.isEmpty {
                if !isLoading {
                    Text("暂时没有可切换的书源")
                        .appFont(size: 15)
                        .foregroundStyle(.secondary)
                        .frame(minHeight: 52)
                }
            } else {
                Section("推荐书源") {
                        ForEach(sources) { source in
                            let isCurrent = source.sourceID == currentSourceID
                            let isSelecting = selectingSourceID == source.id

                            Button {
                                select(source)
                            } label: {
                                SourceSwitchRow(
                                    source: source,
                                    isCurrent: isCurrent,
                                    isSelecting: isSelecting
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(AppRowHighlightButtonStyle())
                            .contentShape(Rectangle())
                            .contextMenu { candidateContextMenu(source, isCurrent: isCurrent) }
                            .accessibilityIdentifier("sourceswitch.candidate.\(source.sourceID)")
                            .disabled(selectingSourceID != nil && !isSelecting)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(isCurrent || isSelecting ? Color(.secondarySystemBackground) : Color(.systemBackground))
                            .accessibilityValue(isCurrent || isSelecting ? "已选中" : "未选中")
                            .accessibilityHint("双击切换到该书源")
                        }
                    }
                }

            if !unmatchedSources.isEmpty {
                Section {
                    ForEach(unmatchedSources) { item in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.sourceName)
                                    .appFont(size: 15, weight: .medium)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(item.message ?? (item.failed ? "搜索失败 · 长按可过验证或登录" : "未搜到结果 · 长按可打开原网页"))
                                    .appFont(size: 12)
                                    .foregroundStyle(item.failed ? Color.red : Color.secondary)
                                    .lineLimit(2)
                            }
                            Spacer(minLength: 8)
                            if retryingSourceID == item.sourceID {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: item.failed ? "exclamationmark.shield" : "safari")
                                    .font(.system(size: 14))
                                    .foregroundStyle(item.failed ? Color.red : Color.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                        .contextMenu { unmatchedContextMenu(item) }
                        .accessibilityIdentifier("sourceswitch.unmatched.\(item.sourceID)")
                    }
                } header: {
                    Text("未命中 / 需验证书源（\(unmatchedSources.count)）")
                } footer: {
                    Text("长按书源可「登录」或「打开原网页（过 CF 盾）」，关闭后自动重新搜索。")
                }
            }
        }
    }
}

private struct SourceSwitchRow: View {
    let source: AlternativeSource
    let isCurrent: Bool
    let isSelecting: Bool

    var body: some View {
        HStack(spacing: AppSpacing.compact) {
            VStack(alignment: .leading, spacing: AppSpacing.xSmall) {
                HStack(spacing: 6) {
                    Text(source.sourceName)
                        .appFont(size: 17, weight: isCurrent || isSelecting ? .semibold : .regular)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if source.bookScore != 0 {
                        Image(systemName: source.bookScore > 0 ? "hand.thumbsup.fill" : "hand.thumbsdown.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(source.bookScore > 0 ? XiangseStyle.accent : Color.secondary)
                            .accessibilityLabel(source.bookScore > 0 ? "已标为好源" : "已标为差源")
                    }
                }

                HStack(spacing: 5) {
                    if let author = source.displayAuthor {
                        Text(author)
                            .lineLimit(1)
                        Text("·")
                    }
                    Text(source.sourceTypeLabel)
                    Text("·")
                    Text(source.matchLevelLabel)
                    Text("·")
                    Text("权重 \(source.weight)")
                }
                .appFont(size: 13)
                .foregroundStyle(.secondary)

                if let latest = source.displayLastChapterTitle {
                    Text("最新：\(latest)")
                        .appFont(size: 13)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if isSelecting {
                ProgressView()
                    .controlSize(.small)
            } else if isCurrent {
                AppSelectionCheckmark(isSelected: true, style: .circle, size: 18)
            } else {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, AppSpacing.standard)
        .padding(.vertical, AppSpacing.compact)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .contentShape(Rectangle())
        .background(isCurrent || isSelecting ? Color(.secondarySystemBackground) : Color(.systemBackground))
    }
}

private struct SourceSwitchCurrentRow: View {
    let sourceName: String
    let sourceType: String?

    var body: some View {
        HStack(spacing: AppSpacing.compact) {
            AppSelectionCheckmark(isSelected: true, style: .circle, size: 18)
            VStack(alignment: .leading, spacing: AppSpacing.xSmall) {
                Text(sourceName)
                    .appFont(size: 17, weight: .semibold)
                    .lineLimit(1)
                Text("\(sourceTypeDisplayName(sourceType)) · 正在使用")
                    .appFont(size: 13)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
        }
        .padding(.horizontal, AppSpacing.standard)
        .padding(.vertical, AppSpacing.compact)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
    }
}

private func sourceTypeDisplayName(_ sourceType: String?) -> String {
    switch sourceType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "comic", "image", "manga", "picture":
        return "漫画"
    case "audio", "tts":
        return "音频"
    case "video":
        return "视频"
    default:
        return "小说"
    }
}
