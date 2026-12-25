import CoolapkKit
import SwiftUI
import UIKit

public struct ReplyThreadSheet: View {
    public let rootReply: ReplyItem
    public let feedAuthorUID: String
    public var onRootReplyUpdated: ((ReplyItem) -> Void)?
    public var onRequestDismissAndRun: ((@escaping @MainActor () -> Void) -> Void)?

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Namespace private var sheetZoomNamespace
    @State private var rootItem: ReplyItem
    @State private var mediaViewer: MediaViewerPresentation?
    @State private var items: [ReplyItem] = []
    @State private var isLoading = true
    @State private var hasLoaded = false
    @State private var isLoadingMore = false
    @State private var hasMore = true
    @State private var currentPage = 1
    @State private var inlineReplyTarget: ReplyItem?
    @State private var inlineReplyText = ""
    @State private var isSendingInlineReply = false
    @State private var isInlineReplyFocused = false
    @State private var inlineReplyEditorController = RichEmojiTextEditorController()
    @State private var sheetDetent: PresentationDetent = .medium
    @State private var composerTask: Task<Void, Never>?
    @State private var isDismissingForNavigation = false

    public init(
        rootReply: ReplyItem,
        feedAuthorUID: String,
        onRootReplyUpdated: ((ReplyItem) -> Void)? = nil,
        onRequestDismissAndRun: ((@escaping @MainActor () -> Void) -> Void)? = nil
    ) {
        self.rootReply = rootReply
        self.feedAuthorUID = feedAuthorUID
        self.onRootReplyUpdated = onRootReplyUpdated
        self.onRequestDismissAndRun = onRequestDismissAndRun
        self._rootItem = State(initialValue: rootReply)
    }

    public var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            List {
                Section {
                    sectionHeader("原评论")
                        .listRowInsets(EdgeInsets(top: 10, leading: 0, bottom: 4, trailing: 0))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    replyCard(rootItem, isRoot: true)
                        .padding(.horizontal, 12)
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    if inlineReplyTarget?.id == rootItem.id {
                        inlineReplyComposerCard(for: rootItem)
                            .padding(.horizontal, 12)
                            .id("inline-reply-\(rootItem.id)")
                            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                }

                Section {
                    sectionHeader("全部回复")
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 4, trailing: 0))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)

                    if (!hasLoaded || isLoading) && items.isEmpty {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 28)
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    } else if items.isEmpty {
                        ContentUnavailableView("暂无楼中楼回复", systemImage: "bubble.right")
                            .frame(maxWidth: .infinity, minHeight: 160)
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    } else {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            replyCard(item, isRoot: false)
                                .padding(.horizontal, 12)
                                .listRowInsets(EdgeInsets(top: 5, leading: 0, bottom: 5, trailing: 0))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button {
                                        UIPasteboard.general.string = FeedHTMLParser.plainText(item.message)
                                        appState.showToast("已复制评论")
                                    } label: {
                                        Label("复制", systemImage: "doc.on.doc")
                                    }
                                    .tint(.gray)

                                    Button {
                                        Task { await toggleReplyLike(item) }
                                    } label: {
                                        Label(item.isLiked ? "取消赞" : "点赞", systemImage: item.isLiked ? "hand.thumbsup.fill" : "hand.thumbsup")
                                    }
                                    .tint(.pink)

                                    Button {
                                        openReplyComposer(for: item)
                                    } label: {
                                        Label("回复", systemImage: "arrowshape.turn.up.left.fill")
                                    }
                                    .tint(.accentColor)
                                }
                                .onAppear {
                                    ImagePipeline.shared.preheatReplies(items, from: index)
                                    if items.count >= 6 && index >= items.count - 4 {
                                        Task { await loadMore() }
                                    }
                                }

                            if inlineReplyTarget?.id == item.id {
                                inlineReplyComposerCard(for: item)
                                    .padding(.horizontal, 12)
                                    .id("inline-reply-\(item.id)")
                                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))
                                    .listRowSeparator(.hidden)
                                    .listRowBackground(Color.clear)
                            }
                        }
                        if isLoadingMore {
                            ProgressView()
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .listRowInsets(EdgeInsets())
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .listSectionSeparator(.hidden)
            .refreshable {
                await loadInitial()
            }
            .c001NativeTopBar()
            .navigationTitle("评论详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        openReplyComposer(for: rootItem)
                    } label: {
                        Label("回复", systemImage: "square.and.pencil")
                    }
                }
            }
            .task {
                await loadInitial()
            }
            .onChange(of: appState.feedRefreshTrigger) { _, _ in
                Task { await loadInitial() }
            }
            .onChange(of: isInlineReplyFocused) { _, focused in
                guard focused, let targetID = inlineReplyTarget?.id else { return }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(280))
                    guard !Task.isCancelled, inlineReplyTarget?.id == targetID else { return }
                    withAnimation(.snappy(duration: 0.22)) {
                        proxy.scrollTo("inline-reply-\(targetID)", anchor: .bottom)
                    }
                }
            }
            .onDisappear {
                composerTask?.cancel()
                composerTask = nil
            }
            }
        }
        .environment(\.zoomNamespace, sheetZoomNamespace)
        .environment(\.mediaOpenAction) { items, index, sourcePrefix in
            mediaViewer = MediaViewerPresentation(items: items, initialIndex: index, sourcePrefix: sourcePrefix)
        }
        .fullScreenCover(item: $mediaViewer) { presentation in
            MediaViewerView(presentation: presentation)
                .environment(\.zoomNamespace, sheetZoomNamespace)
        }
        .presentationDetents([.medium, .large], selection: $sheetDetent)
        .presentationDragIndicator(.visible)
        .presentationContentInteraction(.scrolls)
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.top, 4)
    }

    private func closeReplyComposer() {
        composerTask?.cancel()
        composerTask = nil
        isInlineReplyFocused = false
        inlineReplyEditorController.resignFocus()
        withAnimation(.easeOut(duration: 0.18)) {
            inlineReplyTarget = nil
            inlineReplyText = ""
        }
    }

    private func openReplyComposer(for target: ReplyItem) {
        guard appState.accounts.isLoggedIn else {
            appState.showLoginSheet = true
            return
        }
        if inlineReplyTarget?.id == target.id {
            closeReplyComposer()
            return
        }
        composerTask?.cancel()
        composerTask = Task { @MainActor in
            if sheetDetent != .large {
                withAnimation(.snappy(duration: 0.28)) {
                    sheetDetent = .large
                }
                try? await Task.sleep(for: .milliseconds(280))
                guard !Task.isCancelled else { return }
            }
            inlineReplyText = ""
            withAnimation(.snappy(duration: 0.22)) {
                inlineReplyTarget = target
            }
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            isInlineReplyFocused = true
        }
    }

    private func inlineReplyComposerCard(for target: ReplyItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("回复 @\(target.username)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                Spacer()
                Button("取消") {
                    closeReplyComposer()
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .buttonStyle(.plain)
            }

            HStack(alignment: .bottom, spacing: 8) {
                RichEmojiTextEditor(
                    "写下回复…",
                    text: $inlineReplyText,
                    isFocused: $isInlineReplyFocused,
                    controller: inlineReplyEditorController,
                    textStyle: .subheadline,
                    minLines: 1,
                    maxLines: 5
                )
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .onTapGesture {
                    inlineReplyEditorController.focus()
                }

                Button {
                    Task { await sendInlineReply(to: target) }
                } label: {
                    Group {
                        if isSendingInlineReply {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.up")
                                .font(.subheadline.weight(.bold))
                        }
                    }
                    .frame(width: 34, height: 34)
                    .foregroundStyle(.white)
                    .background(
                        inlineReplyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSendingInlineReply
                            ? Color.secondary.opacity(0.35)
                            : Color.accentColor,
                        in: Circle()
                    )
                }
                .buttonStyle(.plain)
                .disabled(inlineReplyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSendingInlineReply)
            }
        }
        .padding(12)
        .c001CardStyle(cornerRadius: 18)
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.28), lineWidth: 1)
        }
        .transition(.opacity)
    }

    private func sendInlineReply(to target: ReplyItem) async {
        let trimmed = inlineReplyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSendingInlineReply else { return }
        isSendingInlineReply = true
        defer { isSendingInlineReply = false }
        do {
            _ = try await API.postReply(targetID: target.id, message: trimmed, isReply: true)
            closeReplyComposer()
            appState.showToast("回复已发送")
            await loadInitial()
            appState.feedRefreshTrigger += 1
        } catch {
            _ = await appState.handleAPIError(error)
        }
    }

    private func dismissAndNavigate(_ action: @escaping @MainActor () -> Void) {
        guard !isDismissingForNavigation else { return }
        isDismissingForNavigation = true
        closeReplyComposer()
        if let onRequestDismissAndRun {
            onRequestDismissAndRun(action)
        } else {
            dismiss()
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(380))
                action()
            }
        }
    }

    private func replyCard(_ reply: ReplyItem, isRoot: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                if !reply.uid.isEmpty {
                    dismissAndNavigate {
                        appState.push(.user(uid: reply.uid, initialUsername: reply.username, initialAvatar: reply.avatar))
                    }
                }
            } label: {
                AvatarView(url: reply.avatar, size: isRoot ? 38 : 34)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(reply.username)
                        .font(.subheadline.weight(.semibold))
                    if reply.uid == feedAuthorUID || reply.isAuthor {
                        Text("楼主")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                            .foregroundStyle(Color.accentColor)
                    }
                    Spacer()
                    Text(Formatting.relativeTime(reply.dateline, fallback: reply.datelineText))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                let prefix = (!isRoot && !reply.replyToName.isEmpty) ? "回复 @\(reply.replyToName)：" : ""
                RichTextView(
                    html: prefix + reply.message,
                    fontSize: 15 * appState.settings.fontScale,
                    showEmoji: appState.settings.showEmoji
                ) { link in
                    dismissAndNavigate {
                        appState.openRawLink(link)
                    }
                }

                if !reply.mediaItems.isEmpty {
                    MediaGridView(items: reply.mediaItems)
                }

                HStack(spacing: 6) {
                    Button {
                        Task { await toggleReplyLike(reply) }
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

                    Button {
                        openReplyComposer(for: reply)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "bubble.right")
                            Text("回复")
                        }
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                        .contentShape(Capsule())
                        .foregroundStyle(Color.secondary)
                    }
                    .buttonStyle(.plain)

                    Spacer()
                }
                .padding(.top, 2)
            }
        }
        .padding(14)
        .c001CardStyle(cornerRadius: 20)
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contextMenu {
            Button {
                UIPasteboard.general.string = FeedHTMLParser.plainText(reply.message)
                appState.showToast("已复制评论")
            } label: {
                Label("复制评论", systemImage: "doc.on.doc")
            }
            if !reply.uid.isEmpty && reply.uid == appState.accounts.activeUID {
                Button(role: .destructive) {
                    Task { await deleteReply(reply, isRoot: isRoot) }
                } label: {
                    Label("删除评论", systemImage: "trash")
                }
            }
        }
        .onTapGesture {
            if !isRoot {
                openReplyComposer(for: reply)
            }
        }
    }

    private func deleteReply(_ target: ReplyItem, isRoot: Bool) async {
        do {
            try await API.deleteReply(id: target.id)
            if isRoot {
                appState.feedRefreshTrigger += 1
                appState.showToast("已删除评论")
                dismiss()
            } else {
                withAnimation(.snappy(duration: 0.22)) {
                    items.removeAll { $0.id == target.id }
                    rootItem.replyNum = max(0, rootItem.replyNum - 1)
                    rootItem.nested.removeAll { $0.id == target.id }
                }
                onRootReplyUpdated?(rootItem)
                appState.showToast("已删除评论")
            }
        } catch {
            _ = await appState.handleAPIError(error)
        }
    }

    private func toggleReplyLike(_ target: ReplyItem) async {
        guard appState.accounts.isLoggedIn else {
            appState.showLoginSheet = true
            return
        }
        let isRootTarget = (target.id == rootItem.id)
        let currentLiked: Bool
        if isRootTarget {
            currentLiked = rootItem.isLiked
        } else if let idx = items.firstIndex(where: { $0.id == target.id }) {
            currentLiked = items[idx].isLiked
        } else {
            currentLiked = target.isLiked
        }
        let nextLiked = !currentLiked

        // Optimistic UI update on frame 0 so sub-reply liking feels just as instantaneous as main comments.
        if isRootTarget {
            rootItem.isLiked = nextLiked
            rootItem.likeNum = max(0, rootItem.likeNum + (nextLiked ? 1 : -1))
            onRootReplyUpdated?(rootItem)
        }
        if let idx = items.firstIndex(where: { $0.id == target.id }) {
            items[idx].isLiked = nextLiked
            items[idx].likeNum = max(0, items[idx].likeNum + (nextLiked ? 1 : -1))
        }

        do {
            try await API.likeReply(id: target.id, liked: nextLiked)
        } catch {
            if isRootTarget {
                rootItem.isLiked = currentLiked
                rootItem.likeNum = max(0, rootItem.likeNum + (nextLiked ? -1 : 1))
                onRootReplyUpdated?(rootItem)
            }
            if let idx = items.firstIndex(where: { $0.id == target.id }) {
                items[idx].isLiked = currentLiked
                items[idx].likeNum = max(0, items[idx].likeNum + (nextLiked ? -1 : 1))
            }
            _ = await appState.handleAPIError(error)
        }
    }

    private func loadInitial() async {
        isLoading = true
        defer {
            isLoading = false
            hasLoaded = true
        }
        currentPage = 1
        do {
            let loaded = try await API.subReplies(replyID: rootReply.id, page: 1)
            if !loaded.isEmpty {
                ImagePipeline.shared.preheatReplies(loaded, from: -1)
            }
            withAnimation(.smooth(duration: 0.22)) {
                items = loaded
            }
            hasMore = !items.isEmpty
        } catch {
            _ = await appState.handleAPIError(error)
        }
    }

    private func loadMore() async {
        guard !isLoading, !isLoadingMore, hasMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let next = try await API.subReplies(replyID: rootReply.id, page: currentPage + 1)
            if !next.isEmpty {
                ImagePipeline.shared.preheatReplies(next, from: -1)
            }
            var seen = Set(items.map(\.id))
            let unique = next.filter { seen.insert($0.id).inserted }
            items.append(contentsOf: unique)
            if unique.isEmpty { hasMore = false } else { currentPage += 1 }
        } catch {
            _ = await appState.handleAPIError(error)
        }
    }
}
