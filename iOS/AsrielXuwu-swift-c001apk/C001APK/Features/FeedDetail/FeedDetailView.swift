import CoolapkKit
import SwiftUI
import UIKit

public struct FeedDetailView: View {
    public let feedID: String
    public let scrollToComments: Bool

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.zoomNamespace) private var zoomNamespace
    @State private var viewModel: FeedDetailViewModel
    @State private var detailSeed = UUID().uuidString
    @State private var selectedReplyForThread: ReplyItem?
    @State private var pendingReplySheetAction: (@MainActor () -> Void)?
    @State private var engagementMode: EngagementSelection?
    @State private var isExporting = false
    @State private var pendingExport: PreparedExportResult?
    @State private var showExportWarningAlert = false
    @State private var shareURL: URL?
    @State private var articleShareImageURL: URL?
    @State private var showCollapsedNavToolbar = false
    @State private var scrollToTopTrigger = 0
    @State private var scrollToCommentsTrigger = 0
    @State private var lastCommentLongPressAt: Date = .distantPast
    @State private var didScrollToInitialComments = false
    @State private var showDeleteFeedConfirmation = false

    private enum EngagementSelection: Identifiable {
        case likes(String)
        case forwards(String)
        case history(String)

        var id: String {
            switch self {
            case let .likes(id): return "likes-\(id)"
            case let .forwards(id): return "forwards-\(id)"
            case let .history(id): return "history-\(id)"
            }
        }

        var mode: EngagementListView.Mode {
            switch self {
            case let .likes(id): return .likes(feedID: id)
            case let .forwards(id): return .forwards(feedID: id)
            case let .history(id): return .history(feedID: id)
            }
        }
    }

    public init(feedID: String, initialFeed: FeedItem? = nil, scrollToComments: Bool = false) {
        self.feedID = feedID
        self.scrollToComments = scrollToComments
        self._viewModel = State(initialValue: FeedDetailViewModel(feedID: feedID, initialFeed: initialFeed))
    }

    public var body: some View {
        mainContent
            .navigationTitle(viewModel.feed.map { $0.username.isEmpty ? "匿名酷友" : $0.username } ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .c001PageBackground()
        .toolbar {
            if let feed = viewModel.feed {
                if showCollapsedNavToolbar {
                    let isFollowed = (appState.accounts.isLoggedIn && appState.settings.enableCloudFollowLoad && feed.isAuthorFollowed)
                        || appState.localFollow.contains(uid: feed.uid)
                    let primaryStatus = feed.authorLoginTime.map { "活跃 · \(Formatting.relativeTime($0))" }
                        ?? Formatting.relativeTime(feed.dateline, fallback: feed.datelineText)
                    let secondaryDevice = !feed.deviceTitle.isEmpty
                        ? feed.deviceTitle
                        : (!feed.ipLocation.isEmpty ? feed.ipLocation : "楼主")
                    CollapsedNavEntityToolbar(
                        avatarURL: feed.avatar,
                        primaryLine: primaryStatus,
                        secondaryLine: secondaryDevice,
                        isFollowed: isFollowed,
                        showFollowButton: !feed.uid.isEmpty && feed.uid != appState.accounts.activeUID,
                        isDisabled: viewModel.isTogglingAuthorFollow,
                        onTapAvatar: {
                            scrollToTopTrigger += 1
                        },
                        onTapFollow: {
                            Task { await viewModel.toggleAuthorFollow(appState: appState) }
                        }
                    )
                }

                ToolbarItem(placement: .topBarTrailing) {
                    if isExporting {
                        ProgressView()
                    } else {
                        toolbarMoreMenu(feed)
                    }
                }
            }
        }
        .animation(.easeInOut(duration: 0.18), value: showCollapsedNavToolbar)
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .sheet(item: $selectedReplyForThread, onDismiss: {
            if let action = pendingReplySheetAction {
                pendingReplySheetAction = nil
                action()
            }
        }) { reply in
            ReplyThreadSheet(
                rootReply: reply,
                feedAuthorUID: viewModel.feed?.uid ?? "",
                onRootReplyUpdated: { updatedRoot in
                    if let idx = viewModel.replies.firstIndex(where: { $0.id == updatedRoot.id }) {
                        viewModel.replies[idx] = updatedRoot
                    }
                    if let topIdx = viewModel.feed?.topReplyRows.firstIndex(where: { $0.id == updatedRoot.id }) {
                        var synced = updatedRoot
                        synced.isTop = true
                        viewModel.feed?.topReplyRows[topIdx] = synced
                    }
                },
                onRequestDismissAndRun: { action in
                    pendingReplySheetAction = action
                    selectedReplyForThread = nil
                }
            )
        }
        .sheet(item: $engagementMode) { selection in
            EngagementListView(mode: selection.mode)
        }
        .sheet(item: Binding(
            get: { shareURL.map { ExportShareItem(url: $0) } },
            set: { if $0 == nil { shareURL = nil } }
        )) { item in
            ActivityShareSheet(items: [item.url])
        }
        .sheet(item: Binding(
            get: { articleShareImageURL.map { ExportShareItem(url: $0) } },
            set: { if $0 == nil { articleShareImageURL = nil } }
        )) { item in
            ActivityShareSheet(items: [item.url])
        }
        .alert("部分内容提示", isPresented: $showExportWarningAlert) {
            Button("仍然保存") {
                if let result = pendingExport {
                    shareURL = result.fileURL
                }
                pendingExport = nil
            }
            Button("取消", role: .cancel) {
                pendingExport = nil
            }
        } message: {
            Text((pendingExport?.warnings ?? []).joined(separator: "\n"))
        }
        .confirmationDialog("确定删除这条动态吗？", isPresented: $showDeleteFeedConfirmation, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                Task {
                    if await viewModel.deleteFeed(appState: appState) {
                        dismiss()
                    }
                }
            }
            Button("取消", role: .cancel) {}
        }
        .task(id: feedID) {
            await viewModel.loadAll(appState: appState)
        }
        .onChange(of: appState.feedRefreshTrigger) { _, _ in
            handleFeedRefreshTrigger()
        }
    }

    @ViewBuilder
    private var mainContent: some View {
        if let feed = viewModel.feed {
            if let match = appState.contentFilter.match(feed: feed), !viewModel.temporarilyRevealedFilter {
                ContentFilterGateView(
                    reason: match.reason,
                    onRevealTemporarily: {
                        viewModel.temporarilyRevealedFilter = true
                    },
                    onAllowAuthor: feed.uid.isEmpty ? nil : {
                        appState.contentFilter.allowAuthor(feed.uid)
                        appState.showToast("已始终允许该作者")
                    }
                )
            } else {
                detailScroll(feed)
            }
        } else if viewModel.isLoadingFeed {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if viewModel.isDeletedOrUnavailable {
            ContentUnavailableView {
                Label("动态已被删除或不存在", systemImage: "doc.text.magnifyingglass")
            } description: {
                Text(viewModel.errorMessage ?? "原动态可能已被作者删除或无法访问")
            } actions: {
                Button("返回") { dismiss() }
                    .buttonStyle(.borderedProminent)
            }
        } else {
            ContentUnavailableView {
                Label("加载失败", systemImage: "exclamationmark.triangle")
            } description: {
                Text(viewModel.errorMessage ?? "无法读取动态内容")
            } actions: {
                Button("重试") { Task { await viewModel.loadAll(appState: appState, forceRefreshDetail: true) } }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private func handleFeedRefreshTrigger() {
        guard !appState.deletedFeedIDs.contains(feedID) else { return }
        Task { await viewModel.loadAll(appState: appState, forceRefreshDetail: true) }
    }

    private func toolbarMoreMenu(_ feed: FeedItem) -> some View {
        Menu {
            Button {
                Task { await startExport(feed: feed, format: .markdown) }
            } label: {
                Label("保存为 Markdown", systemImage: "doc.text")
            }
            Button {
                Task { await startExport(feed: feed, format: .html) }
            } label: {
                Label("保存为离线 HTML", systemImage: "safari")
            }
            Divider()
            Button {
                let targetID = feed.effectiveFeedID
                if feed.isDeleted || targetID.isEmpty {
                    appState.showToast("该动态已被删除或不存在")
                } else {
                    appState.copyLinkToPasteboard("https://www.coolapk.com/feed/\(targetID)", toastMessage: "已复制动态链接")
                }
            } label: {
                Label("复制链接", systemImage: "link")
            }
            Button {
                engagementMode = .likes(feed.id)
            } label: {
                Label("点赞的人", systemImage: "hand.thumbsup")
            }
            Button {
                engagementMode = .forwards(feed.id)
            } label: {
                Label("转发列表", systemImage: "arrowshape.turn.up.right")
            }
            if feed.changeCount > 0 || feed.isModified {
                Button {
                    engagementMode = .history(feed.id)
                } label: {
                    Label("编辑记录", systemImage: "clock.arrow.circlepath")
                }
            }
            if feed.kind == .question {
                Button {
                    if appState.accounts.isLoggedIn {
                        let qid = feed.questionID.isEmpty ? feed.id : feed.questionID
                        let qTitle = feed.questionTitle.isEmpty ? feed.messageTitle : feed.questionTitle
                        appState.composeMode = .contextualFeed(
                            ComposeContextResolver.forQuestion(id: qid, title: qTitle)
                        )
                    } else {
                        appState.showLoginSheet = true
                    }
                } label: {
                    Label("回答此问题", systemImage: "square.and.pencil")
                }
            }
            if !feed.uid.isEmpty && feed.uid == appState.accounts.activeUID {
                Divider()
                Button(role: .destructive) {
                    showDeleteFeedConfirmation = true
                } label: {
                    Label("删除动态", systemImage: "trash")
                }
            }
        } label: {
            Label("更多操作", systemImage: "ellipsis")
        }
        .accessibilityLabel("更多操作")
    }

    private func detailScroll(_ feed: FeedItem) -> some View {
        ScrollViewReader { proxy in
            List {
                Section {
                    VStack(alignment: .leading, spacing: 14) {
                        authorBar(feed)

                        if !feed.subTabBadgeText.isEmpty {
                            FeedSubTabBadgeView(feed: feed)
                        }

                        if !feed.messageTitle.isEmpty {
                            EmojiBundleStore.richEmojiText(
                                feed.messageTitle,
                                emojiPointSize: 22 * appState.settings.fontScale,
                                showEmoji: appState.settings.showEmoji,
                                enableLinks: false
                            )
                            .font(.system(size: 20 * appState.settings.fontScale, weight: .bold))
                        }

                        if let ratingInfo = feed.ratingInfo {
                            FeedRatingCardView(info: ratingInfo, style: .detail)
                        }

                        if feed.hasInterleavedArticleContent {
                            articleContent(feed)
                        } else {
                            let displayBody = feed.resolvedNonInterleavedBodyMessage
                            let displayMedia = feed.resolvedNonInterleavedMediaItems
                            VStack(alignment: .leading, spacing: 12) {
                                if !displayBody.isEmpty {
                                    RichTextView(
                                        html: displayBody,
                                        fontSize: 16 * appState.settings.fontScale,
                                        showEmoji: appState.settings.showEmoji,
                                        onLinkTap: { link in
                                            appState.openRawLink(link, transitionID: "detail-bodylink-\(detailSeed)")
                                        }
                                    )
                                    .applyZoomSource(id: "detail-bodylink-\(detailSeed)", in: zoomNamespace)
                                }
                                if let videoInfo = feed.videoInfo {
                                    FeedVideoCardView(video: videoInfo)
                                }
                                if !displayMedia.isEmpty {
                                    MediaGridView(items: displayMedia)
                                }
                            }
                        }

                    if !feed.goodsListItems.isEmpty {
                        goodsListSection(feed)
                    }

                    if let vote = feed.vote {
                        voteSection(vote)
                    }

                    if feed.kind == .answer && !feed.questionID.isEmpty {
                        let questionSourceID = "detail-question-\(detailSeed)-\(feed.questionID)"
                        Button {
                            appState.push(.feed(id: feed.questionID, transitionID: questionSourceID))
                        } label: {
                            HStack(spacing: 10) {
                                Text("原问题")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.accentColor.opacity(0.14), in: Capsule())

                                EmojiBundleStore.richEmojiText(
                                    feed.questionTitle.isEmpty ? "查看原问题与全部回答" : feed.questionTitle,
                                    emojiPointSize: 17 * appState.settings.fontScale,
                                    showEmoji: appState.settings.showEmoji,
                                    enableLinks: false
                                )
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                                .lineLimit(3)

                                Spacer(minLength: 4)

                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(12)
                            .c001NestedSurface(cornerRadius: 14)
                            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .applyZoomSource(id: questionSourceID, in: zoomNamespace, cornerRadius: 14)
                        }
                        .buttonStyle(.plain)
                    }

                if let source = feed.sourceFeed {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("转发自 @\(source.username)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            if !source.message.isEmpty {
                                RichTextView(
                                    html: source.message,
                                    fontSize: 14.5 * appState.settings.fontScale,
                                    textColor: .secondaryLabel,
                                    showEmoji: appState.settings.showEmoji,
                                    onLinkTap: { link in
                                        appState.openRawLink(link, transitionID: "detail-quotelink-\(detailSeed)")
                                    }
                                )
                                .applyZoomSource(id: "detail-quotelink-\(detailSeed)", in: zoomNamespace)
                            }
                            if !source.mediaItems.isEmpty {
                                MediaGridView(items: source.mediaItems)
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .c001NestedSurface(cornerRadius: 16)
                        .applyZoomSource(id: "detail-quote-\(detailSeed)", in: zoomNamespace, cornerRadius: 16)
                        .onTapGesture {
                            if !source.isDeleted, !source.id.isEmpty, source.id != "0" {
                                appState.push(.feed(id: source.id, transitionID: "detail-quote-\(detailSeed)"))
                            } else {
                                appState.showToast("原动态已被删除或不存在")
                            }
                        }
                    }

                    if feed.hasPriceDisplay || !feed.resolvedExtraLinks.isEmpty {
                        SecondHandOrExtraCard(feed: feed)
                    }

                    if !feed.relationEntities.isEmpty {
                        FeedRelationEntitiesView(entities: feed.relationEntities, style: .detail)
                    }

                    metadataSummary(feed)
                }
                .padding(16)
                .c001CardStyle(cornerRadius: 22)
                .padding(.horizontal, 12)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity)
                .id("feed-detail-top")
                .listRowInsets(EdgeInsets(top: 10, leading: 0, bottom: 6, trailing: 0))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

                if feed.kind == .question {
                    let triggerAnswerID: String? = viewModel.answers.count >= 5
                        ? viewModel.answers[viewModel.answers.count - 2].id
                        : nil

                    HStack(spacing: 8) {
                        Text("全部回答")
                            .font(.headline)
                        Spacer()
                        Menu {
                            ForEach(FeedDetailViewModel.AnswerSortMode.allCases) { mode in
                                Button {
                                    viewModel.answerSortMode = mode
                                    Task { await viewModel.reloadAnswers(appState: appState) }
                                } label: {
                                    HStack {
                                        Text(mode.label)
                                        if viewModel.answerSortMode == mode { Image(systemName: "checkmark") }
                                    }
                                }
                            }
                        } label: {
                            Label(viewModel.answerSortMode.label, systemImage: "arrow.up.arrow.down")
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .glassEffect(.regular.interactive(), in: .capsule)
                                .foregroundStyle(.primary)
                        }
                    }
                    .padding(.horizontal, 16)
                    .frame(maxWidth: 760, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 4, trailing: 0))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)

                    if viewModel.isLoadingAnswers && viewModel.answers.isEmpty {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    } else if viewModel.answers.isEmpty {
                        Text("暂无回答")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 14)
                            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    } else {
                        ForEach(Array(viewModel.answers.enumerated()), id: \.element.id) { idx, row in
                            HomeRowRenderer(row: row)
                                .frame(maxWidth: 760, alignment: .leading)
                                .frame(maxWidth: .infinity)
                                .listRowInsets(EdgeInsets(top: 5, leading: 0, bottom: 5, trailing: 0))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                                .onAppear {
                                    ImagePipeline.shared.preheatRows(viewModel.answers, from: idx)
                                    if row.id == triggerAnswerID {
                                        Task { await viewModel.loadMoreAnswers(appState: appState) }
                                    }
                                }
                        }
                        if viewModel.isLoadingMoreAnswers {
                            ProgressView()
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        }
                    }
                }

                repliesHeader(feed)
                    .id("feed-detail-comments")
                    .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 2, trailing: 0))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }

                Section {
                    repliesSection(feed)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .listSectionSeparator(.hidden)
            .onScrollGeometryChange(for: CGFloat.self) { geo in
                geo.contentOffset.y + geo.contentInsets.top
            } action: { _, offset in
                if offset > 16, !viewModel.didCheckScrollDetail {
                    Task { await viewModel.checkDetailConsistencyOnScrollIfNeeded(appState: appState) }
                }
                if !showCollapsedNavToolbar && offset > 60 {
                    withAnimation(.snappy(duration: 0.22)) { showCollapsedNavToolbar = true }
                } else if showCollapsedNavToolbar && offset < 36 {
                    withAnimation(.snappy(duration: 0.22)) { showCollapsedNavToolbar = false }
                }
            }
            .onChange(of: scrollToTopTrigger) { _, _ in
                withAnimation(.snappy) {
                    proxy.scrollTo("feed-detail-top", anchor: .top)
                }
            }
            .onChange(of: scrollToCommentsTrigger) { _, _ in
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.snappy(duration: 0.32)) {
                    proxy.scrollTo("feed-detail-comments", anchor: .top)
                }
            }
            .task(id: viewModel.isResolvingInitialDetail) {
                guard scrollToComments,
                      !didScrollToInitialComments,
                      !viewModel.isResolvingInitialDetail else { return }
                try? await Task.sleep(for: .milliseconds(40))
                guard !Task.isCancelled, !didScrollToInitialComments else { return }
                didScrollToInitialComments = true
                withAnimation(.snappy(duration: 0.28)) {
                    proxy.scrollTo("feed-detail-comments", anchor: .top)
                }
            }
            .refreshable {
                await viewModel.loadAll(appState: appState, forceRefreshDetail: true)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
        }
        .overlay(alignment: .bottomTrailing) {
            floatingVerticalActionBar(for: feed)
                .padding(.trailing, 16)
                .padding(.bottom, 12)
        }
    }

    @ViewBuilder
    private func floatingVerticalActionBar(for feed: FeedItem) -> some View {
        let isBookmarked = appState.historyAndFav.isFavoritedAnywhere(feed)

        GlassEffectContainer(spacing: 10) {
            VStack(spacing: 10) {
                VStack(spacing: 2) {
                    Button {
                        Task { await viewModel.toggleLike(appState: appState) }
                    } label: {
                        Image(systemName: feed.isLiked ? "hand.thumbsup.fill" : "hand.thumbsup")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(feed.isLiked ? Color.pink : Color.primary)
                            .frame(width: 48, height: 42)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .sensoryFeedback(.impact(flexibility: .soft), trigger: feed.isLiked)
                    .accessibilityLabel("点赞")

                    Button {
                        Task { await viewModel.toggleCollect(appState: appState) }
                    } label: {
                        Image(systemName: isBookmarked ? "star.fill" : "star")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(isBookmarked ? Color.orange : Color.primary)
                            .frame(width: 48, height: 42)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("收藏")

                    Button {
                        if appState.accounts.isLoggedIn {
                            appState.composeMode = .forward(feed)
                        } else {
                            appState.showLoginSheet = true
                        }
                    } label: {
                        Image(systemName: "arrowshape.turn.up.right")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Color.primary)
                            .frame(width: 48, height: 42)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("转发")
                }
                .padding(.vertical, 6)
                .frame(width: 48)
                .glassEffect(.regular.interactive(), in: .capsule)

                Button {
                    guard Date().timeIntervalSince(lastCommentLongPressAt) > 0.6 else { return }
                    if appState.accounts.isLoggedIn {
                        appState.composeMode = .replyToFeed(feedID: feed.id, authorName: feed.username)
                    } else {
                        appState.showLoginSheet = true
                    }
                } label: {
                    Image(systemName: "bubble.right")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.primary)
                        .frame(width: 48, height: 48)
                        .contentShape(Circle())
                        .glassEffect(.regular.interactive(), in: .circle)
                }
                .buttonStyle(.plain)
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.35)
                        .onEnded { _ in
                            lastCommentLongPressAt = Date()
                            scrollToCommentsTrigger &+= 1
                        }
                )
                .accessibilityLabel("写评论")
                .accessibilityHint("长按跳转至评论区")
            }
        }
    }

    private func authorBar(_ feed: FeedItem) -> some View {
        HStack(spacing: 10) {
            Button {
                if !feed.uid.isEmpty {
                    appState.push(.user(
                        uid: feed.uid,
                        initialUsername: feed.username,
                        initialAvatar: feed.avatar,
                        transitionID: "detail-author-\(detailSeed)"
                    ))
                }
            } label: {
                AvatarView(url: feed.avatar, size: 42)
                    .applyZoomSource(id: "detail-author-\(detailSeed)", in: zoomNamespace, cornerRadius: 21)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(feed.username.isEmpty ? "匿名酷友" : feed.username)
                        .font(.headline)
                    if feed.isSelfOnly {
                        Label("仅自己可见", systemImage: "lock.fill")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.15), in: Capsule())
                            .foregroundStyle(Color.orange)
                    }
                }
                let meta = [Formatting.relativeTime(feed.dateline, fallback: feed.datelineText), feed.ipLocation, feed.deviceTitle]
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")
                Text(meta)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    @ViewBuilder
    private func articleContent(_ feed: FeedItem) -> some View {
        if !feed.cover.isEmpty {
            let coverPrefix = "cover-\(detailSeed)"
            let coverMedia = FeedMedia(sourceUrl: feed.cover, contentId: feed.id, contentType: .article)
            FeedArticleImageView(
                media: coverMedia,
                sourceID: "\(coverPrefix)-0",
                defaultRatio: 1.78,
                minRatio: 0.42,
                maxRatio: 3.2,
                onTap: {
                    appState.openMedia([coverMedia], at: 0, sourcePrefix: coverPrefix)
                },
                onShareFile: { articleShareImageURL = $0 }
            )
        }

        ForEach(feed.articleParts) { part in
            switch part.type {
            case "title":
                if !part.title.isEmpty {
                    EmojiBundleStore.richEmojiText(
                        part.title,
                        emojiPointSize: 20 * appState.settings.fontScale,
                        showEmoji: appState.settings.showEmoji,
                        enableLinks: false
                    )
                    .font(.system(size: 18 * appState.settings.fontScale, weight: .semibold))
                    .padding(.top, 4)
                }
            case "text":
                if !part.message.isEmpty {
                    RichTextView(
                        html: part.message,
                        fontSize: 16 * appState.settings.fontScale,
                        showEmoji: appState.settings.showEmoji,
                        onLinkTap: { link in
                            appState.openRawLink(link, transitionID: "artlink-\(detailSeed)-\(part.id)")
                        }
                    )
                    .applyZoomSource(id: "artlink-\(detailSeed)-\(part.id)", in: zoomNamespace)
                }
            case "image":
                if !part.url.isEmpty {
                    let partPrefix = "art-\(detailSeed)-\(part.id)"
                    let partMedia = FeedMedia(sourceUrl: part.url, contentId: feed.id, contentType: .article)
                    VStack(spacing: 5) {
                        FeedArticleImageView(
                            media: partMedia,
                            sourceID: "\(partPrefix)-0",
                            defaultRatio: 1.5,
                            minRatio: 0.22,
                            maxRatio: 3.4,
                            onTap: {
                                appState.openMedia([partMedia], at: 0, sourcePrefix: partPrefix)
                            },
                            onShareFile: { articleShareImageURL = $0 }
                        )
                        if !part.description.isEmpty {
                            Text(part.description)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            case "shareUrl":
                if !part.url.isEmpty {
                    let shareSourceID = "shareurl-\(detailSeed)-\(part.id)"
                    NativeLinkContextMenuContainer(
                        urlString: part.url,
                        cornerRadius: 14,
                        onTap: {
                            appState.openRawLink(part.url, title: part.title, transitionID: shareSourceID)
                        }
                    ) {
                        Label(part.title.isEmpty ? part.url : part.title, systemImage: "link")
                            .font(.subheadline)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .c001NestedSurface(cornerRadius: 14)
                            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .applyZoomSource(id: shareSourceID, in: zoomNamespace, cornerRadius: 14)
                    }
                }
            default:
                EmptyView()
            }
        }
    }

    private func voteSection(_ vote: VoteInfo) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(vote.title.isEmpty ? "投票" : vote.title)
                .font(.subheadline.weight(.semibold))
            ForEach(vote.options) { opt in
                let ratio = vote.totalVotes > 0 ? Double(opt.count) / Double(vote.totalVotes) : 0
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(opt.title).font(.subheadline)
                        Spacer()
                        Text("\(opt.count)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                    ProgressView(value: ratio)
                }
            }
            Text("共 \(vote.totalVotes) 人参与 \(vote.endTimeText)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .c001NestedSurface(cornerRadius: 16)
    }

    private func metadataSummary(_ feed: FeedItem) -> some View {
        HStack(spacing: 16) {
            Button {
                engagementMode = .likes(feed.id)
            } label: {
                Text("\(Formatting.count(feed.likeNum)) 赞")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)

            Text("\(Formatting.count(feed.replyNum)) 评论")
                .font(.footnote)
                .foregroundStyle(.secondary)

            Button {
                engagementMode = .forwards(feed.id)
            } label: {
                Text("\(Formatting.count(feed.forwardNum)) 转发")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)

            if feed.readNum > 0 {
                Text("\(Formatting.count(feed.readNum)) 浏览")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if feed.isModified || feed.changeCount > 0 {
                Button {
                    engagementMode = .history(feed.id)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "clock.arrow.circlepath")
                        Text("已编辑")
                    }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 4)
    }

    private func repliesHeader(_ feed: FeedItem) -> some View {
        HStack(spacing: 8) {
            Text("全部评论")
                .font(.headline)
            Spacer()
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        withAnimation(.snappy(duration: 0.22)) {
                            viewModel.authorOnly.toggle()
                        }
                        Task { await viewModel.reloadReplies(appState: appState) }
                    } label: {
                        Text("只看楼主")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .glassEffect(.regular.tint(viewModel.authorOnly ? Color.accentColor.opacity(0.24) : .clear).interactive(), in: .capsule)
                            .foregroundStyle(viewModel.authorOnly ? Color.accentColor : Color.primary)
                    }
                    .buttonStyle(.plain)

                    Menu {
                        ForEach(FeedDetailViewModel.ReplySortMode.allCases) { mode in
                            Button {
                                viewModel.sortMode = mode
                                Task { await viewModel.reloadReplies(appState: appState) }
                            } label: {
                                HStack {
                                    Text(mode.label)
                                    if viewModel.sortMode == mode { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    } label: {
                        Label(viewModel.sortMode.label, systemImage: "arrow.up.arrow.down")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .glassEffect(.regular.interactive(), in: .capsule)
                            .foregroundStyle(.primary)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 2)
        .frame(maxWidth: 760)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func repliesSection(_ feed: FeedItem) -> some View {
        let visibleReplies = orderedVisibleReplies(for: feed)
        let coinOnlyReplies = appState.settings.foldCoinReplies
            ? visibleReplies.filter { !$0.isTop && FeedHTMLParser.isCoinOnlyReply(message: $0.message, pics: $0.pics) }
            : []
        let coinIDs = Set(coinOnlyReplies.map(\.id))
        let normalReplies = visibleReplies.filter { !coinIDs.contains($0.id) }

        if !coinOnlyReplies.isEmpty {
            DisclosureGroup("已折叠 \(coinOnlyReplies.count) 条酷币表情评论", isExpanded: $viewModel.isCoinRepliesExpanded) {
                VStack(spacing: 10) {
                    ForEach(coinOnlyReplies) { reply in
                        replyRow(reply, feed: feed)
                    }
                }
                .padding(.top, 8)
            }
            .padding(14)
            .c001CardStyle(cornerRadius: 16)
            .padding(.horizontal, 12)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
            .listRowInsets(EdgeInsets(top: 5, leading: 0, bottom: 5, trailing: 0))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        }

        if viewModel.repliesDeferred && visibleReplies.isEmpty {
            deferredRepliesNotice
        } else if viewModel.isLoadingReplies && visibleReplies.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
                .listRowInsets(EdgeInsets(top: 5, leading: 0, bottom: 5, trailing: 0))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
        } else if normalReplies.isEmpty && coinOnlyReplies.isEmpty {
            ContentUnavailableView("暂无评论", systemImage: "bubble.right")
                .padding(.vertical, 24)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
                .listRowInsets(EdgeInsets(top: 5, leading: 0, bottom: 5, trailing: 0))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
        } else {
            if viewModel.isLoadingReplies {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
            ForEach(Array(normalReplies.enumerated()), id: \.element.id) { index, reply in
                replyRow(reply, feed: feed)
                    .frame(maxWidth: 760)
                    .frame(maxWidth: .infinity)
                    .listRowInsets(EdgeInsets(top: 5, leading: 0, bottom: 5, trailing: 0))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button {
                            UIPasteboard.general.string = FeedHTMLParser.plainText(reply.message)
                            appState.showToast("已复制评论")
                        } label: {
                            Label("复制", systemImage: "doc.on.doc")
                        }
                        .tint(.gray)

                        Button {
                            Task { await viewModel.toggleReplyLike(reply, appState: appState) }
                        } label: {
                            Label(reply.isLiked ? "取消赞" : "点赞", systemImage: reply.isLiked ? "hand.thumbsup.fill" : "hand.thumbsup")
                        }
                        .tint(.pink)

                        Button {
                            if appState.accounts.isLoggedIn {
                                appState.composeMode = .replyToComment(targetID: reply.id, replyToName: reply.username)
                            } else {
                                appState.showLoginSheet = true
                            }
                        } label: {
                            Label("回复", systemImage: "arrowshape.turn.up.left.fill")
                        }
                        .tint(.accentColor)
                    }
                    .onAppear {
                        ImagePipeline.shared.preheatReplies(normalReplies, from: index)
                        if normalReplies.count >= 6 && index >= normalReplies.count - 5 {
                            Task { await viewModel.loadMoreReplies(appState: appState) }
                        }
                    }
            }
            if viewModel.repliesDeferred && viewModel.replies.isEmpty {
                deferredRepliesNotice
            }
            if viewModel.isLoadingMoreReplies {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 16, trailing: 0))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
        }
    }

    private var deferredRepliesNotice: some View {
        ContentUnavailableView {
            Label("暂未加载评论", systemImage: "shield.lefthalf.filled")
        } description: {
            Text("尚未获取数盟设备标识，为避免自动弹出人机验证，已暂缓自动拉取评论。")
        } actions: {
            Button("加载评论") {
                Task { await viewModel.loadDeferredReplies(appState: appState) }
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(.vertical, 20)
        .frame(maxWidth: 760)
        .frame(maxWidth: .infinity)
        .listRowInsets(EdgeInsets(top: 5, leading: 0, bottom: 5, trailing: 0))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }

    @ViewBuilder
    private func goodsListSection(_ feed: FeedItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: feed.goodsListOpenVote ? "crown.fill" : "bag.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                Text(feed.goodsListTitle.isEmpty ? "好物清单" : feed.goodsListTitle)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("共 \(feed.goodsListItems.count) 件")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ForEach(feed.goodsListItems) { item in
                goodsListRow(item, feed: feed)
            }
        }
        .padding(12)
        .c001NestedSurface(cornerRadius: 16)
    }

    private func goodsListRow(_ item: FeedGoodsListItem, feed: FeedItem) -> some View {
        let goodsSourceID = "goodsitem-\(detailSeed)-\(item.id)"
        return HStack(spacing: 10) {
            ZStack(alignment: .topLeading) {
                if !item.cover.isEmpty {
                    RemoteImageView(url: item.cover, maxPixelSize: 180, contentMode: .fill)
                        .frame(width: 58, height: 58)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.accentColor.opacity(0.12))
                        .frame(width: 58, height: 58)
                        .overlay {
                            Image(systemName: "bag.fill")
                                .foregroundStyle(Color.accentColor)
                        }
                }
                if item.rank > 0 && (feed.goodsListOpenVote || item.rank <= 3) {
                    Text("\(item.rank)")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(item.rank == 1 ? Color.orange : Color.black.opacity(0.6), in: Capsule())
                        .padding(3)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                HStack(spacing: 6) {
                    if !item.priceText.isEmpty {
                        Text(item.priceText)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.accentColor)
                    }
                    if !item.mallName.isEmpty {
                        Text(item.mallName)
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(.tertiarySystemFill), in: Capsule())
                            .foregroundStyle(.secondary)
                    }
                }

                if !item.note.isEmpty {
                    Text(item.note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if feed.goodsListOpenVote {
                Button {
                    guard appState.accounts.isLoggedIn else {
                        appState.showLoginSheet = true
                        return
                    }
                    let listID = feed.goodsListID.isEmpty ? feed.id : feed.goodsListID
                    let nextVote = item.isVoted ? -1 : 1
                    Task {
                        do {
                            try await API.voteGoodsListItem(goodsListID: listID, itemID: item.itemID, vote: nextVote)
                            await viewModel.loadAll(appState: appState, forceRefreshDetail: true)
                        } catch {
                            _ = await appState.handleAPIError(error)
                        }
                    }
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: item.isVoted ? "hand.thumbsup.fill" : "hand.thumbsup")
                            .font(.caption.weight(.semibold))
                        Text("\(item.voteNum)")
                            .font(.caption2.monospacedDigit())
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .foregroundStyle(item.isVoted ? Color.accentColor : Color.secondary)
                    .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            } else if !item.buyURL.isEmpty {
                Image(systemName: "arrow.up.right.square")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .applyZoomSource(id: goodsSourceID, in: zoomNamespace, cornerRadius: 12)
        .onTapGesture {
            if !item.buyURL.isEmpty {
                appState.openRawLink(item.buyURL, title: item.title, transitionID: goodsSourceID)
            }
        }
    }

    private func replyRow(_ reply: ReplyItem, feed: FeedItem) -> some View {
        let replyAvatarID = "reply-avatar-\(detailSeed)-\(reply.id)"
        return Group {
            HStack(alignment: .top, spacing: 10) {
                Button {
                    if !reply.uid.isEmpty {
                        appState.push(.user(
                            uid: reply.uid,
                            initialUsername: reply.username,
                            initialAvatar: reply.avatar,
                            transitionID: replyAvatarID
                        ))
                    }
                } label: {
                    AvatarView(url: reply.avatar, size: 36)
                        .applyZoomSource(id: replyAvatarID, in: zoomNamespace, cornerRadius: 18)
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Text(reply.username)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if reply.uid == feed.uid || reply.isAuthor {
                            badgeLabel("楼主", color: Color.accentColor)
                        }
                        if reply.isTop {
                            badgeLabel("置顶", color: .orange)
                        }
                        Spacer()
                        HStack(spacing: 6) {
                            Button {
                                if appState.accounts.isLoggedIn {
                                    appState.composeMode = .replyToComment(targetID: reply.id, replyToName: reply.username)
                                } else {
                                    appState.showLoginSheet = true
                                }
                            } label: {
                                Image(systemName: "bubble.right")
                                    .font(.caption.weight(.medium))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                                    .contentShape(Capsule())
                                    .foregroundStyle(Color.secondary)
                            }
                            .buttonStyle(.plain)

                            Button {
                                Task { await viewModel.toggleReplyLike(reply, appState: appState) }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: reply.isLiked ? "hand.thumbsup.fill" : "hand.thumbsup")
                                        .contentTransition(.symbolEffect(.replace))
                                    if reply.likeNum > 0 {
                                        Text("\(reply.likeNum)")
                                            .monospacedDigit()
                                            .contentTransition(.numericText())
                                    }
                                }
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    (reply.isLiked ? Color.pink.opacity(0.12) : Color(uiColor: .tertiarySystemFill)),
                                    in: Capsule()
                                )
                                .contentShape(Capsule())
                                .foregroundStyle(reply.isLiked ? Color.pink : Color.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    RichTextView(
                        html: reply.message,
                        fontSize: 15 * appState.settings.fontScale,
                        showEmoji: appState.settings.showEmoji
                    ) { link in
                        appState.openRawLink(link)
                    }

                    if !reply.mediaItems.isEmpty {
                        MediaGridView(items: reply.mediaItems)
                    }

                    if !reply.nested.isEmpty || reply.replyNum > 0 {
                        nestedRepliesPreview(reply)
                    }

                    let meta = [Formatting.relativeTime(reply.dateline, fallback: reply.datelineText), reply.ipLocation]
                        .filter { !$0.isEmpty }
                        .joined(separator: " · ")
                    Text(meta)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(14)
            .c001CardStyle(cornerRadius: 20)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 20, style: .continuous))
            .onTapGesture {
                if appState.accounts.isLoggedIn {
                    appState.composeMode = .replyToComment(targetID: reply.id, replyToName: reply.username)
                } else {
                    appState.showLoginSheet = true
                }
            }
            .contextMenu {
                replyContextMenu(reply, feed: feed)
            }
        }
        .padding(.horizontal, 12)
    }

    @ViewBuilder
    private func replyContextMenu(_ reply: ReplyItem, feed: FeedItem) -> some View {
        Button {
            UIPasteboard.general.string = FeedHTMLParser.plainText(reply.message)
            appState.showToast("已复制评论")
        } label: {
            Label("复制评论", systemImage: "doc.on.doc")
        }
        if !feed.uid.isEmpty && feed.uid == appState.accounts.activeUID {
            Button {
                Task { await viewModel.togglePinReply(reply, appState: appState) }
            } label: {
                Label(reply.isTop ? "取消置顶" : "置顶评论", systemImage: reply.isTop ? "pin.slash" : "pin")
            }
        }
        if !reply.uid.isEmpty && reply.uid == appState.accounts.activeUID {
            Button(role: .destructive) {
                Task { await viewModel.deleteReply(reply, appState: appState) }
            } label: {
                Label("删除评论", systemImage: "trash")
            }
        }
    }

    private func nestedRepliesPreview(_ reply: ReplyItem) -> some View {
        Button {
            selectedReplyForThread = reply
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(reply.nested.prefix(3)) { sub in
                    let prefix: Text = Text("\(sub.username)：")
                        .font(.system(size: 13.5 * appState.settings.fontScale, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(0.85))
                    let message: Text = EmojiBundleStore.richEmojiText(
                        sub.message,
                        emojiPointSize: 16 * appState.settings.fontScale,
                        showEmoji: appState.settings.showEmoji,
                        enableLinks: false
                    )
                    .font(.system(size: 13.5 * appState.settings.fontScale))
                    .foregroundStyle(Color.secondary)

                    Text("\(prefix)\(message)")
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if reply.replyNum > reply.nested.count || reply.replyNum > 0 {
                    HStack(spacing: 4) {
                        Text("查看全部 \(reply.replyNum) 条回复")
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .c001NestedSurface(cornerRadius: 16)
        }
        .buttonStyle(.plain)
    }

    private func orderedVisibleReplies(for feed: FeedItem) -> [ReplyItem] {
        let passesFilter: (ReplyItem) -> Bool = { reply in
            reply.hasVisibleContent
                && !appState.blacklist.isUserBlocked(reply.uid)
                && appState.contentFilter.match(reply: reply) == nil
                && (!viewModel.authorOnly || reply.uid == feed.uid || reply.isAuthor)
        }

        let pinnedIDSet = Set(feed.topReplyRows.map(\.id))
        let filteredReplies = viewModel.replies.filter(passesFilter).map { item -> ReplyItem in
            guard pinnedIDSet.contains(item.id), !item.isTop else { return item }
            var copy = item
            copy.isTop = true
            return copy
        }

        guard viewModel.sortMode == .lastUpdateDesc else {
            return filteredReplies
        }

        let replyByID = Dictionary(filteredReplies.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var pinnedReplies: [ReplyItem] = []
        var seenPinnedIDs: Set<String> = []

        for topReply in feed.topReplyRows where passesFilter(topReply) {
            if seenPinnedIDs.insert(topReply.id).inserted {
                if var synced = replyByID[topReply.id] {
                    synced.isTop = true
                    pinnedReplies.append(synced)
                } else {
                    var pinned = topReply
                    pinned.isTop = true
                    pinnedReplies.append(pinned)
                }
            }
        }

        for reply in filteredReplies where reply.isTop {
            if seenPinnedIDs.insert(reply.id).inserted {
                pinnedReplies.append(reply)
            }
        }

        let remainingReplies = filteredReplies.filter { !seenPinnedIDs.contains($0.id) }
        return pinnedReplies + remainingReplies
    }

    private func badgeLabel(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
    }

    private func startExport(feed: FeedItem, format: ExportFormat) async {
        isExporting = true
        defer { isExporting = false }
        do {
            let result = try await ExportCoordinator.prepareExport(
                feed: feed,
                format: format,
                filterService: appState.contentFilter,
                blockedUIDs: appState.blacklist.blockedUserSet
            )
            if result.warnings.isEmpty {
                shareURL = result.fileURL
            } else {
                pendingExport = result
                showExportWarningAlert = true
            }
        } catch {
            appState.showToast("导出失败：\(error.localizedDescription)")
        }
    }
}

private struct FeedArticleImageView: View {
    let media: FeedMedia
    let sourceID: String
    let defaultRatio: CGFloat
    let minRatio: CGFloat
    let maxRatio: CGFloat
    let onTap: () -> Void
    let onShareFile: (URL) -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.zoomNamespace) private var zoomNamespace
    @State private var detectedRatio: CGFloat?

    private var initialAspectRatio: CGFloat {
        if let detectedRatio {
            return detectedRatio
        }
        if let cached = ImagePipeline.cachedAnyImageSync(urlString: media.sourceUrl)
            ?? ImagePipeline.cachedAnyImageSync(urlString: media.thumbnailUrl),
           cached.image.size.height > 0 {
            return cached.image.size.width / cached.image.size.height
        }
        return MediaGridView.inferredAspectRatio(from: media.sourceUrl)
            ?? MediaGridView.inferredAspectRatio(from: media.thumbnailUrl)
            ?? defaultRatio
    }

    var body: some View {
        let clampedRatio = max(minRatio, min(initialAspectRatio, maxRatio))
        Color(.secondarySystemFill)
            .aspectRatio(clampedRatio, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .overlay {
                RemoteImageView(
                    url: media.resolvedThumbnailURL(alwaysLoadOriginal: appState.settings.alwaysLoadOriginalImages),
                    maxPixelSize: 1400,
                    contentMode: .fill
                ) { size in
                    guard size.width > 0, size.height > 0 else { return }
                    let ratio = size.width / size.height
                    if abs((detectedRatio ?? 0) - ratio) > 0.01 {
                        var tx = Transaction(animation: nil)
                        tx.disablesAnimations = true
                        withTransaction(tx) {
                            detectedRatio = ratio
                        }
                    }
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
            }
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .applyZoomSource(id: sourceID, in: zoomNamespace, cornerRadius: 14)
            .overlay {
                NativeMediaContextMenuOverlay(
                    item: media,
                    disableHDR: appState.settings.disableHDR,
                    cornerRadius: 14,
                    onTap: onTap,
                    onShareFile: onShareFile
                )
            }
    }
}

private struct ExportShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

