import CoolapkKit
import CoreLocation
import PhotosUI
import SwiftUI
import UIKit

@MainActor
private func resignComposeKeyboardImmediately() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

public struct ComposeFloatingOverlayHost: View {
    @Binding public var composeMode: ComposeMode?

    public init(composeMode: Binding<ComposeMode?>) {
        self._composeMode = composeMode
    }

    private func dismissWithSlide() {
        resignComposeKeyboardImmediately()
        withAnimation(.snappy(duration: 0.24, extraBounce: 0)) {
            composeMode = nil
        }
    }

    public var body: some View {
        ZStack(alignment: .bottom) {
            if let mode = composeMode {
                Color.black.opacity(0.001)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        dismissWithSlide()
                    }
                    .ignoresSafeArea(.all)
                    .transition(.opacity)

                ComposeSheet(mode: mode) {
                    dismissWithSlide()
                }
                .contentShape(Rectangle())
                .transition(
                    .asymmetric(
                        insertion: .move(edge: .bottom).combined(with: .opacity),
                        removal: .offset(y: 42).combined(with: .opacity)
                    )
                )
                .zIndex(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .scrollEdgeEffectHidden(true)
        .animation(.snappy(duration: 0.24, extraBounce: 0), value: composeMode?.id)
    }
}

public struct ComposeSheet: View {
    public let mode: ComposeMode
    public var onDismiss: (() -> Void)?

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var envDismiss
    @State private var viewModel = ComposeViewModel()
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var articleCoverItem: PhotosPickerItem?
    @State private var articleBlockImageItems: [PhotosPickerItem] = []
    @State private var showEmojiPanel = false
    @State private var showMentionUserPopover = false
    @State private var showMentionTopicPopover = false
    @State private var showTargetPickerPopover = false
    @State private var showGoodsPickerPopover = false
    @State private var showDyhPickerPopover = false
    @State private var showErshouPickerPopover = false
    @State private var showErshouLocationPopover = false
    @State private var keyboardOverlapHeight: CGFloat = 0
    @State private var isInputFocused = false
    @FocusState private var isArticleTitleFocused: Bool
    @State private var activeArticleBlockID: UUID?
    @State private var measuredScrollContentHeight: CGFloat = 104
    @State private var editorController = RichEmojiTextEditorController()
    @State private var targetAnchorRect: CGRect = .zero
    @State private var ershouPickerAnchorRect: CGRect = .zero
    @State private var ershouLocationAnchorRect: CGRect = .zero
    @State private var mentionUserAnchorRect: CGRect = .zero
    @State private var mentionTopicAnchorRect: CGRect = .zero
    @State private var moreMenuAnchorRect: CGRect = .zero

    private let fixedFeedContentHeight: CGFloat = 148

    private var themeColor: Color {
        appState.settings.accentColor
    }

    public init(mode: ComposeMode, onDismiss: (() -> Void)? = nil) {
        self.mode = mode
        self.onDismiss = onDismiss
    }

    private func closeSheet() {
        showEmojiPanel = false
        showMentionUserPopover = false
        showMentionTopicPopover = false
        showTargetPickerPopover = false
        showGoodsPickerPopover = false
        showDyhPickerPopover = false
        showErshouPickerPopover = false
        isInputFocused = false
        isArticleTitleFocused = false
        editorController.resignFocus()
        for block in viewModel.articleBlocks {
            block.controller.resignFocus()
        }
        resignComposeKeyboardImmediately()
        if let onDismiss {
            onDismiss()
        } else {
            envDismiss()
        }
    }

    private var titleText: String {
        switch mode {
        case .newFeed, .contextualFeed:
            switch viewModel.publishKind {
            case .article: return "发布图文"
            case .rating: return "发布点评"
            case .ershou: return "发布二手"
            case .answer: return "发布回答"
            case .comment: return "发布应用评价"
            case .feed: return "发布动态"
            }
        case .forward: return "转发动态"
        case let .replyToFeed(_, author): return "评论 @\(author)"
        case let .replyToComment(_, name): return "回复 @\(name)"
        }
    }

    private var placeholderText: String {
        switch mode {
        case .newFeed, .contextualFeed:
            switch viewModel.publishKind {
            case .article: return "开始写图文正文，可随时在下方插入图片段落…"
            case .rating: return "写下你的真实使用评价…"
            case .ershou: return "描述成色、箱说配件、瑕疵或交易说明…"
            case .answer: return "写下你的回答…"
            case .comment: return "分享这款应用的使用体验…"
            default: return "分享数码新鲜事、玩法或点评…"
            }
        case .forward: return "写下转发感想（可选）…"
        case let .replyToFeed(_, author): return "写下给 @\(author) 的评论…"
        case let .replyToComment(_, name): return "回复 @\(name)…"
        }
    }

    private var isQuickReply: Bool {
        !mode.isNewFeed
    }

    private var allowsImages: Bool {
        if case .forward = mode { return false }
        return true
    }

    public var body: some View {
        composeRootContainer
            .tint(themeColor)
            .onAppear {
                viewModel.applyInitialContext(from: mode)
                activeArticleBlockID = nil
                isArticleTitleFocused = false
                isInputFocused = true
            }
            .onChange(of: viewModel.publishKind) { _, nextKind in
                guard !isQuickReply else { return }
                activeArticleBlockID = nil
                if isArticleTitleFocused {
                    isArticleTitleFocused = false
                }
                isInputFocused = true
                editorController.focus()
                if nextKind == .ershou {
                    Task { await viewModel.loadErshouDetailsIfNeeded() }
                }
            }
            .task {
                await viewModel.loadRecommendTagsIfNeeded()
                if viewModel.targetKind == .product && viewModel.subTabOption == .daoshoujia {
                    await viewModel.loadProductVersionsIfNeeded()
                }
                if viewModel.publishKind == .ershou {
                    await viewModel.loadErshouDetailsIfNeeded()
                }
            }
            .onChange(of: viewModel.subTabOption) { _, next in
                if next == .daoshoujia && viewModel.targetKind == .product {
                    Task { await viewModel.loadProductVersionsIfNeeded() }
                }
            }
            .onChange(of: isInputFocused) { _, focused in
                if focused {
                    dismissAuxiliaryPopovers()
                }
            }
            .onChange(of: isArticleTitleFocused) { _, focused in
                if focused {
                    dismissAuxiliaryPopovers()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
                updateKeyboardOverlap(from: note)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
                updateKeyboardOverlap(from: note)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { note in
                updateKeyboardOverlap(from: note, hiding: true)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
                if keyboardOverlapHeight != 0 {
                    keyboardOverlapHeight = 0
                }
            }
            .onChange(of: photoItems) { _, items in
                handleSelectedPhotoItems(items)
            }
            .onChange(of: articleCoverItem) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self) {
                        viewModel.setArticleCoverData(data)
                    }
                    articleCoverItem = nil
                }
            }
            .onChange(of: articleBlockImageItems) { _, items in
                guard !items.isEmpty else { return }
                Task {
                    for item in items {
                        if let data = try? await item.loadTransferable(type: Data.self) {
                            viewModel.appendArticleImageData(data)
                        }
                    }
                    articleBlockImageItems.removeAll()
                }
            }
            .sheet(isPresented: $viewModel.showErshouAgreementPrompt) {
                ComposeErshouAgreementSheet(
                    info: viewModel.ershouAgreementInfo ?? SecondHandAgreementInfo(),
                    accentColor: themeColor,
                    isSubmitting: viewModel.isAcceptingErshouAgreement || viewModel.isSubmitting,
                    onCancel: {
                        viewModel.showErshouAgreementPrompt = false
                    },
                    onAgreeAndContinue: {
                        Task {
                            if await viewModel.confirmErshouAgreementAndSubmit(mode: mode, appState: appState) {
                                closeSheet()
                            }
                        }
                    }
                )
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
            }
    }

    private func dismissAuxiliaryPopovers() {
        if showEmojiPanel || showMentionUserPopover || showMentionTopicPopover {
            withAnimation(.snappy(duration: 0.22, extraBounce: 0)) {
                showEmojiPanel = false
                showMentionUserPopover = false
                showMentionTopicPopover = false
            }
        }
    }

    private var composeRootContainer: some View {
        let baseBottomPadding: CGFloat = currentBottomSafeAreaInset() > 0 ? 8 : 10
        return composeMainGlassCard
            .padding(.bottom, keyboardOverlapHeight + baseBottomPadding)
    }

    private var composeMainGlassCard: some View {
        let replyHeight = min(max(measuredScrollContentHeight, 104), 192)
        return VStack(spacing: 10) {
            cardHeader
            if !isQuickReply {
                composeContextHeaderRow
            }
            Group {
                if isQuickReply {
                    ScrollView {
                        composeScrollableFields
                            .onGeometryChange(for: CGFloat.self) { geo in
                                geo.size.height
                            } action: { _, newHeight in
                                if newHeight > 1, abs(measuredScrollContentHeight - newHeight) > 0.5 {
                                    measuredScrollContentHeight = newHeight
                                }
                            }
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .scrollEdgeEffectHidden(true)
                    .frame(height: replyHeight)
                } else {
                    ScrollView {
                        composeScrollableFields
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .scrollEdgeEffectHidden(true)
                    .frame(height: fixedFeedContentHeight)
                }
            }
            .frame(maxWidth: .infinity, alignment: .top)
            if !isQuickReply {
                recommendedTopicBar
            }
            toolbarStrip
        }
        .padding(14)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .padding(.horizontal, 12)
    }

    private func handleSelectedPhotoItems(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        Task {
            for item in items {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    if !isQuickReply && viewModel.publishKind == .article {
                        viewModel.appendArticleImageData(data)
                    } else {
                        viewModel.addImageData(data)
                    }
                }
            }
            photoItems.removeAll()
        }
    }

    private func activeKeyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            if let keyWindow = scene.windows.first(where: { $0.isKeyWindow }) {
                return keyWindow
            }
        }
        return scenes.first?.windows.first
    }

    private func currentBottomSafeAreaInset() -> CGFloat {
        activeKeyWindow()?.safeAreaInsets.bottom ?? 0
    }

    private func currentTopSafeAreaInset() -> CGFloat {
        activeKeyWindow()?.safeAreaInsets.top ?? 0
    }

    private struct ComposePopoverPlacement {
        let arrowEdge: Edge
        let maxHeight: CGFloat
        var hasTopArrow: Bool { arrowEdge == .top }
    }

    private func currentTargetPopoverHeight() -> CGFloat {
        let windowHeight = activeKeyWindow()?.bounds.height ?? 844
        return min(296, max(200, windowHeight * 0.34))
    }

    private func popoverPlacement(for anchorGlobalRect: CGRect, preferredArrowEdge: Edge = .bottom) -> ComposePopoverPlacement {
        let window = activeKeyWindow()
        let screenBounds = window?.bounds ?? CGRect(x: 0, y: 0, width: 393, height: 852)
        let topSafe = window?.safeAreaInsets.top ?? 54
        let bottomSafe = window?.safeAreaInsets.bottom ?? 20
        let effectiveBottomLimit = screenBounds.maxY - max(bottomSafe + 8, keyboardOverlapHeight + 12)
        let effectiveTopLimit = topSafe + 8

        let spaceAbove = anchorGlobalRect.height > 0 ? max(0, anchorGlobalRect.minY - effectiveTopLimit) : 0
        let spaceBelow = anchorGlobalRect.height > 0 ? max(0, effectiveBottomLimit - anchorGlobalRect.maxY) : 0

        let arrowEdge: Edge
        let availableRoom: CGFloat
        if preferredArrowEdge == .top {
            if spaceBelow >= 190 || spaceBelow >= spaceAbove {
                arrowEdge = .top
                availableRoom = spaceBelow
            } else {
                arrowEdge = .bottom
                availableRoom = spaceAbove
            }
        } else {
            if spaceAbove >= 220 || spaceAbove >= spaceBelow {
                arrowEdge = .bottom
                availableRoom = spaceAbove
            } else {
                arrowEdge = .top
                availableRoom = spaceBelow
            }
        }

        let clampedHeight: CGFloat
        if anchorGlobalRect.height <= 0 {
            clampedHeight = currentTargetPopoverHeight()
        } else {
            clampedHeight = min(304, max(168, availableRoom - 22))
        }
        return ComposePopoverPlacement(arrowEdge: arrowEdge, maxHeight: clampedHeight)
    }

    private func updateKeyboardOverlap(from notification: Notification, hiding: Bool = false) {
        let duration = (notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
        let curveRaw = (notification.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? Int) ?? 7
        let targetOverlap: CGFloat
        if hiding {
            targetOverlap = 0
        } else if let endFrame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
                  let window = activeKeyWindow() {
            let localFrame = window.convert(endFrame, from: nil)
            if localFrame.maxY >= window.bounds.maxY - 12 {
                let coveredFromBottom = max(0, window.bounds.maxY - localFrame.minY)
                targetOverlap = max(0, coveredFromBottom - window.safeAreaInsets.bottom)
            } else {
                targetOverlap = 0
            }
        } else {
            targetOverlap = keyboardOverlapHeight
        }
        if duration <= 0.01 {
            keyboardOverlapHeight = targetOverlap
        } else if hiding || curveRaw == 7 {
            let snappyDuration = hiding ? min(0.20, max(0.16, duration)) : min(0.24, max(0.18, duration))
            withAnimation(.snappy(duration: snappyDuration, extraBounce: 0)) {
                keyboardOverlapHeight = targetOverlap
            }
        } else {
            withAnimation(.easeOut(duration: max(0.16, duration))) {
                keyboardOverlapHeight = targetOverlap
            }
        }
    }

    private var cardHeader: some View {
        HStack(spacing: 8) {
            Button {
                closeSheet()
            } label: {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 38, height: 38)
                    .contentShape(Circle())
                    .glassEffect(.regular.interactive(), in: .circle)
                    .foregroundStyle(.primary)
            }
            .buttonStyle(.plain)
            .contentShape(Circle())
            .disabled(viewModel.isSubmitting)

            Spacer(minLength: 4)

            Text(titleText)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)

            Spacer(minLength: 4)

            if viewModel.isSubmitting {
                ProgressView()
                    .frame(width: 62, height: 38)
            } else {
                Button {
                    Task {
                        if await viewModel.submit(mode: mode, appState: appState) {
                            closeSheet()
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up")
                            .font(.caption.weight(.bold))
                        Text("发送")
                            .font(.subheadline.weight(.semibold))
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 38)
                    .contentShape(Capsule())
                    .background(themeColor.opacity(0.18), in: Capsule())
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .foregroundStyle(themeColor)
                }
                .buttonStyle(.plain)
                .contentShape(Capsule())
            }
        }
    }

    private var composeContextHeaderRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        let targetPlacement = popoverPlacement(for: targetAnchorRect, preferredArrowEdge: .top)
                        Button {
                            showTargetPickerPopover.toggle()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: targetIconName)
                                    .font(.caption.weight(.semibold))
                                Text(targetButtonTitle)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                            .contentShape(Capsule())
                            .glassEffect(.regular.interactive(), in: .capsule)
                            .foregroundStyle(viewModel.targetKind == nil ? Color.secondary : themeColor)
                        }
                        .buttonStyle(.plain)
                        .onGeometryChange(for: CGRect.self) { geo in
                            geo.frame(in: .global)
                        } action: { _, newRect in
                            targetAnchorRect = newRect
                        }
                        .popover(isPresented: $showTargetPickerPopover, attachmentAnchor: .rect(.bounds), arrowEdge: targetPlacement.arrowEdge) {
                            ComposeTargetPickerPopover(
                                currentKind: viewModel.targetKind,
                                currentTargetID: viewModel.targetID,
                                accentColor: themeColor,
                                hasTopArrow: targetPlacement.hasTopArrow,
                                maxHeight: targetPlacement.maxHeight,
                                onSelect: { kind, id, title, logo, subTabs, allowRate in
                                    viewModel.applyTargetSelection(
                                        kind: kind,
                                        id: id,
                                        title: title,
                                        logo: logo,
                                        allowRating: allowRate,
                                        subTabs: subTabs
                                    )
                                    showTargetPickerPopover = false
                                },
                                onClear: {
                                    viewModel.clearTargetSelection()
                                    showTargetPickerPopover = false
                                }
                            )
                            .presentationCompactAdaptation(.popover)
                        }

                        if viewModel.targetKind != nil {
                            Button {
                                withAnimation(.snappy(duration: 0.2)) {
                                    viewModel.clearTargetSelection()
                                }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("清除关联板块")
                        }
                    }

                    let kinds = viewModel.availablePublishKinds
                    if kinds.count > 1 {
                        ForEach(kinds, id: \.self) { kind in
                            let isSelected = viewModel.publishKind == kind
                            Button {
                                withAnimation(.snappy(duration: 0.22)) {
                                    viewModel.publishKind = kind
                                }
                            } label: {
                                Text(publishKindTitle(kind))
                                    .font(.caption.weight(isSelected ? .semibold : .medium))
                                    .padding(.horizontal, 10)
                                    .frame(height: 32)
                                    .background(
                                        isSelected ? themeColor.opacity(0.18) : Color(.tertiarySystemFill),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(isSelected ? themeColor : Color.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if !viewModel.selectedDyhTitle.isEmpty || !viewModel.selectedDyhID.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "newspaper")
                                .font(.caption2.weight(.semibold))
                            Text(viewModel.selectedDyhTitle.isEmpty ? "看看号" : viewModel.selectedDyhTitle)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                            Button {
                                viewModel.selectedDyhID = ""
                                viewModel.selectedDyhTitle = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption2)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .background(themeColor.opacity(0.14), in: Capsule())
                        .foregroundStyle(themeColor)
                    }

                    if !viewModel.selectedGoodsTitle.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "bag")
                                .font(.caption2.weight(.semibold))
                            Text(viewModel.selectedGoodsTitle)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                                .frame(maxWidth: 140)
                            Button {
                                viewModel.selectedGoodsURL = ""
                                viewModel.selectedGoodsTitle = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption2)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .background(themeColor.opacity(0.14), in: Capsule())
                        .foregroundStyle(themeColor)
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 7)
            }
        }
        .scrollEdgeEffectHidden(true)
    }

    private var targetIconName: String {
        switch viewModel.targetKind {
        case .tag: return "number"
        case .product: return "iphone"
        case .apk: return "app.badge"
        case .question: return "questionmark.circle"
        case .dyh: return "newspaper"
        case nil: return "plus.circle"
        }
    }

    private var targetButtonTitle: String {
        guard let kind = viewModel.targetKind, !viewModel.targetTitle.isEmpty else {
            return "关联板块"
        }
        if kind == .tag {
            return "#\(viewModel.targetTitle)#"
        }
        return viewModel.targetTitle
    }

    private func publishKindTitle(_ kind: FeedPublishKind) -> String {
        switch kind {
        case .feed: return "动态"
        case .comment: return "评价"
        case .article: return "图文"
        case .rating: return "点评"
        case .ershou: return "二手"
        case .answer: return "回答"
        }
    }

    @ViewBuilder
    private var composeScrollableFields: some View {
        VStack(spacing: 10) {
            if !isQuickReply && viewModel.publishKind == .article {
                articleHeaderSection
            } else if !isQuickReply && viewModel.publishKind == .answer && !viewModel.questionTitle.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "questionmark.bubble")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(themeColor)
                    Text(viewModel.questionTitle)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(10)
                .background(Color(.secondarySystemGroupedBackground).opacity(0.68), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else if !isQuickReply && viewModel.publishKind == .rating {
                ratingComposerHeader
            } else if !isQuickReply && viewModel.publishKind == .ershou {
                ershouComposerSection
            }

            mainTextEditorCard

            if !isQuickReply && viewModel.publishKind == .article {
                articleContinuationSection
            } else {
                if !viewModel.pickedImages.isEmpty {
                    pickedImagesStrip
                }

                if !isQuickReply && viewModel.publishKind == .rating {
                    ratingExtraFieldsSection
                }

                if !isQuickReply && viewModel.publishKind == .feed && viewModel.targetKind == .product && viewModel.subTabOption != .none {
                    productSubTabInputRow
                }
            }
        }
    }

    private var mainTextEditorCard: some View {
        let hasCompactHeader = !isQuickReply && (
            viewModel.publishKind == .article
                || viewModel.publishKind == .rating
                || viewModel.publishKind == .ershou
                || (viewModel.publishKind == .feed && viewModel.targetKind == .product && viewModel.subTabOption != .none)
        )
        let minHeight: CGFloat = isQuickReply ? 104 : (hasCompactHeader ? 88 : 136)
        let minLines = isQuickReply ? 4 : (hasCompactHeader ? 3 : 5)
        let maxLines = isQuickReply ? 7 : 18

        let primaryFocusBinding = Binding<Bool>(
            get: { activeArticleBlockID == nil && isInputFocused },
            set: { focused in
                if focused {
                    activeArticleBlockID = nil
                    isArticleTitleFocused = false
                    isInputFocused = true
                } else if activeArticleBlockID == nil {
                    isInputFocused = false
                }
            }
        )

        return RichEmojiTextEditor(
            placeholderText,
            text: $viewModel.text,
            isFocused: primaryFocusBinding,
            controller: editorController,
            textStyle: .body,
            minLines: minLines,
            maxLines: maxLines
        )
        .padding(12)
        .frame(minHeight: minHeight, alignment: .topLeading)
        .background(
            Color(.secondarySystemGroupedBackground).opacity(0.68),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onTapGesture {
            activeArticleBlockID = nil
            isArticleTitleFocused = false
            isInputFocused = true
            editorController.focus()
        }
    }

    private var pickedImagesStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !isQuickReply
                && viewModel.publishKind == .feed
                && viewModel.subTabOption != .handsOn
                && viewModel.subTabOption != .samples {
                HStack(spacing: 8) {
                    Button {
                        withAnimation(.snappy(duration: 0.18)) {
                            viewModel.largeCover.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: viewModel.largeCover ? "rectangle.inset.filled" : "square.grid.2x2")
                                .font(.caption2.weight(.semibold))
                            Text(viewModel.largeCover ? "大图封面展示" : "九宫格展示")
                                .font(.caption.weight(.medium))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            viewModel.largeCover ? themeColor.opacity(0.18) : Color(.tertiarySystemFill),
                            in: Capsule()
                        )
                        .foregroundStyle(viewModel.largeCover ? themeColor : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(viewModel.pickedImages) { item in
                        ZStack(alignment: .topTrailing) {
                            Image(uiImage: item.image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 68, height: 68)
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                            Button {
                                viewModel.removeImage(id: item.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.white, .black.opacity(0.65))
                            }
                            .padding(3)
                        }
                    }
                }
            }
            .scrollEdgeEffectHidden(true)
        }
    }

    private var articleHeaderSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("请输入图文标题（必填）", text: $viewModel.articleTitle)
                .font(.subheadline.weight(.semibold))
                .focused($isArticleTitleFocused)
                .padding(.horizontal, 12)
                .frame(height: 40)
                .background(Color(.secondarySystemGroupedBackground).opacity(0.68), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            HStack(spacing: 10) {
                let hasCover = viewModel.articleCover != nil
                PhotosPicker(selection: $articleCoverItem, matching: .images) {
                    HStack(spacing: 6) {
                        Image(systemName: "photo.artframe")
                            .font(.caption.weight(.semibold))
                        Text(hasCover ? "更换封面" : "添加题图封面（可选）")
                            .font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color(.tertiarySystemFill), in: Capsule())
                    .foregroundStyle(Color.primary)
                }

                if let cover = viewModel.articleCover {
                    Image(uiImage: cover.image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 44, height: 28)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    Button {
                        viewModel.articleCover = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var articleContinuationSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach($viewModel.articleBlocks) { $block in
                if block.isImage, let img = block.image {
                    VStack(alignment: .leading, spacing: 6) {
                        ZStack(alignment: .topTrailing) {
                            Image(uiImage: img.image)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: .infinity, maxHeight: 180)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            Button {
                                viewModel.removeArticleBlock(id: block.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(.white, .black.opacity(0.65))
                            }
                            .padding(6)
                        }
                        TextField("图片注释（可选）", text: $block.description)
                            .composeSubInputStyle()
                    }
                } else {
                    let blockID = block.id
                    let blockController = block.controller
                    let blockFocus = Binding<Bool>(
                        get: { activeArticleBlockID == blockID && isInputFocused },
                        set: { focused in
                            if focused {
                                activeArticleBlockID = blockID
                                isArticleTitleFocused = false
                                isInputFocused = true
                            } else if activeArticleBlockID == blockID {
                                isInputFocused = false
                            }
                        }
                    )
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text("补充文字段落")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                            Button {
                                if activeArticleBlockID == blockID {
                                    activeArticleBlockID = nil
                                }
                                viewModel.removeArticleBlock(id: blockID)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 32, height: 28)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("删除文字段落")
                        }
                        RichEmojiTextEditor(
                            "继续编辑文字段落…",
                            text: $block.text,
                            isFocused: blockFocus,
                            controller: blockController,
                            textStyle: .body,
                            minLines: 3,
                            maxLines: 10
                        )
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .padding(.bottom, 12)
                    .background(
                        Color(.secondarySystemGroupedBackground).opacity(0.68),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .onTapGesture {
                        activeArticleBlockID = blockID
                        isArticleTitleFocused = false
                        isInputFocused = true
                        blockController.focus()
                    }
                }
            }

            HStack(spacing: 10) {
                Button {
                    viewModel.appendArticleTextBlock()
                } label: {
                    Label("文字段落", systemImage: "text.badge.plus")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                        .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)

                let pillTint = themeColor
                PhotosPicker(selection: $articleBlockImageItems, maxSelectionCount: 9, matching: .images) {
                    Label("插入图片段落", systemImage: "photo.badge.plus")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(pillTint.opacity(0.14), in: Capsule())
                        .foregroundStyle(pillTint)
                }

                Spacer(minLength: 0)
            }
        }
    }

    private var ratingComposerHeader: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                ForEach(1...5, id: \.self) { star in
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        viewModel.ratingScore = star
                    } label: {
                        Image(systemName: star <= viewModel.ratingScore ? "star.fill" : "star")
                            .font(.subheadline)
                            .foregroundStyle(star <= viewModel.ratingScore ? Color.orange : Color.secondary.opacity(0.5))
                    }
                    .buttonStyle(.plain)
                }
            }
            Text("\(viewModel.ratingScore) 星")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.orange)

            Spacer(minLength: 4)

            Button {
                viewModel.ratingBuyStatus.toggle()
            } label: {
                Text(viewModel.ratingBuyStatus ? "已购买/拥有" : "暂未拥有")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        viewModel.ratingBuyStatus ? themeColor.opacity(0.16) : Color(.tertiarySystemFill),
                        in: Capsule()
                    )
                    .foregroundStyle(viewModel.ratingBuyStatus ? themeColor : Color.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemGroupedBackground).opacity(0.68), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var ratingExtraFieldsSection: some View {
        VStack(spacing: 8) {
            TextField("优点 / 亮点（可选）", text: $viewModel.ratingGood)
                .composeSubInputStyle()
            TextField("缺点 / 不足（可选）", text: $viewModel.ratingBad)
                .composeSubInputStyle()
        }
    }

    private var ershouComposerSection: some View {
        let ershouPickerPlacement = popoverPlacement(for: ershouPickerAnchorRect, preferredArrowEdge: .top)
        let ershouLocationPlacement = popoverPlacement(for: ershouLocationAnchorRect, preferredArrowEdge: .top)
        let hasErshouSelection = !viewModel.ershouTypeID.isEmpty || !viewModel.ershouProductID.isEmpty

        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                TextField("二手物品名称（必填）", text: $viewModel.ershouProductTitle)
                    .composeSubInputStyle()

                Button {
                    showErshouPickerPopover.toggle()
                    Task { await viewModel.loadSecondHandBrandsIfNeeded() }
                } label: {
                    Image(systemName: hasErshouSelection ? "tag.fill" : "tag.square")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 38, height: 38)
                        .background(
                            hasErshouSelection ? themeColor.opacity(0.16) : Color(.secondarySystemGroupedBackground).opacity(0.68),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .foregroundStyle(themeColor)
                }
                .buttonStyle(.plain)
                .onGeometryChange(for: CGRect.self) { geo in
                    geo.frame(in: .global)
                } action: { _, newRect in
                    ershouPickerAnchorRect = newRect
                }
                .popover(isPresented: $showErshouPickerPopover, attachmentAnchor: .rect(.bounds), arrowEdge: ershouPickerPlacement.arrowEdge) {
                    ComposeErshouPickerPopover(
                        viewModel: viewModel,
                        accentColor: themeColor,
                        hasTopArrow: ershouPickerPlacement.hasTopArrow,
                        maxHeight: ershouPickerPlacement.maxHeight
                    ) {
                        showErshouPickerPopover = false
                    }
                    .presentationCompactAdaptation(.popover)
                }
            }

            HStack(spacing: 8) {
                TextField("价格（元）", text: $viewModel.ershouPrice)
                    .keyboardType(.decimalPad)
                    .composeSubInputStyle()

                Button {
                    viewModel.ershouIsFaceDeal.toggle()
                } label: {
                    Text(viewModel.ershouIsFaceDeal ? "支持面交" : "平台担保")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .frame(height: 38)
                        .background(
                            viewModel.ershouIsFaceDeal ? Color.orange.opacity(0.16) : Color(.secondarySystemGroupedBackground).opacity(0.68),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .foregroundStyle(viewModel.ershouIsFaceDeal ? Color.orange : Color.secondary)
                }
                .buttonStyle(.plain)

                let hasLocation = !viewModel.ershouCity.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || !viewModel.ershouLocation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let locationLabel = !viewModel.ershouCity.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? viewModel.ershouCity
                    : (viewModel.ershouLocation.isEmpty ? "选择位置" : viewModel.ershouLocation)
                Button {
                    showErshouLocationPopover.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: hasLocation ? "location.fill" : "location")
                            .font(.caption.weight(.semibold))
                        Text(locationLabel)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 12)
                    .frame(minWidth: 92, maxWidth: 124)
                    .frame(height: 38)
                    .background(
                        hasLocation ? themeColor.opacity(0.16) : Color(.secondarySystemGroupedBackground).opacity(0.68),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                    .foregroundStyle(hasLocation ? themeColor : Color.secondary)
                }
                .buttonStyle(.plain)
                .onGeometryChange(for: CGRect.self) { geo in
                    geo.frame(in: .global)
                } action: { _, newRect in
                    ershouLocationAnchorRect = newRect
                }
                .popover(isPresented: $showErshouLocationPopover, attachmentAnchor: .rect(.bounds), arrowEdge: ershouLocationPlacement.arrowEdge) {
                    ComposeErshouLocationPopover(
                        viewModel: viewModel,
                        appState: appState,
                        accentColor: themeColor,
                        hasTopArrow: ershouLocationPlacement.hasTopArrow,
                        maxHeight: ershouLocationPlacement.maxHeight
                    ) {
                        showErshouLocationPopover = false
                    }
                    .presentationCompactAdaptation(.popover)
                }
            }

            HStack(spacing: 8) {
                TextField("闲鱼/交易猫链接（必填，可粘贴分享口令）", text: $viewModel.ershouLinkURL)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .composeSubInputStyle()

                if viewModel.isLoadingErshouDetails || !viewModel.ershouVersionOptions.isEmpty || !viewModel.ershouTypeConfigGroups.isEmpty {
                    ershouConfigMenuButton
                }
            }
        }
    }

    @ViewBuilder
    private var ershouConfigMenuButton: some View {
        let activeSummary: String = {
            if !viewModel.ershouSelectedVersionTitle.isEmpty {
                return viewModel.ershouSelectedVersionTitle
            }
            var parts: [String] = []
            if !viewModel.ershouSelectedPurity.isEmpty {
                parts.append(viewModel.ershouSelectedPurity)
            }
            if !viewModel.ershouSelectedExtras.isEmpty {
                parts.append(viewModel.ershouSelectedExtras.joined(separator: "·"))
            }
            if !parts.isEmpty {
                return parts.joined(separator: " ")
            }
            if viewModel.isLoadingErshouDetails {
                return "读取配置…"
            }
            return !viewModel.ershouVersionOptions.isEmpty ? "选择版本" : "成色/标签"
        }()
        let hasActiveConfig = !viewModel.ershouSelectedVersionID.isEmpty
            || !viewModel.ershouSelectedPurity.isEmpty
            || !viewModel.ershouSelectedExtras.isEmpty

        Menu {
            if !viewModel.ershouVersionOptions.isEmpty {
                Button {
                    viewModel.selectErshouVersion(nil)
                } label: {
                    HStack {
                        Text("不指定版本")
                        if viewModel.ershouSelectedVersionID.isEmpty {
                            Image(systemName: "checkmark")
                        }
                    }
                }
                ForEach(viewModel.ershouVersionOptions) { ver in
                    Button {
                        viewModel.selectErshouVersion(ver)
                    } label: {
                        HStack {
                            Text(ver.priceText.isEmpty ? ver.title : "\(ver.title) (\(ver.priceText))")
                            if viewModel.ershouSelectedVersionID == ver.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }

            if !viewModel.ershouTypeConfigGroups.isEmpty {
                ForEach(viewModel.ershouTypeConfigGroups) { group in
                    Section(group.title) {
                        ForEach(group.options, id: \.self) { opt in
                            let isSelected = group.isSingleSelect
                                ? (viewModel.ershouSelectedPurity == opt)
                                : viewModel.ershouSelectedExtras.contains(opt)
                            Button {
                                if group.isSingleSelect {
                                    viewModel.selectErshouPurity(opt)
                                } else {
                                    viewModel.toggleErshouExtra(opt)
                                }
                            } label: {
                                HStack {
                                    Text(opt)
                                    if isSelected {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(activeSummary)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: 132)
            .frame(height: 38)
            .background(
                hasActiveConfig ? themeColor.opacity(0.16) : Color(.secondarySystemGroupedBackground).opacity(0.68),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .foregroundStyle(hasActiveConfig ? themeColor : Color.secondary)
        }
    }

    @ViewBuilder
    private var productSubTabInputRow: some View {
        let rule = viewModel.subTabMetadata(for: viewModel.subTabOption)?.rule
        switch viewModel.subTabOption {
        case .none:
            EmptyView()
        case .handsOn, .samples:
            HStack(spacing: 6) {
                Image(systemName: viewModel.pickedImages.isEmpty ? "photo.badge.exclamationmark" : "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(viewModel.pickedImages.isEmpty ? Color.orange : Color.green)
                Text(viewModel.pickedImages.isEmpty ? "\(viewModel.subTabTitle(for: viewModel.subTabOption))需要至少附上 1 张图片" : "已添加 \(viewModel.pickedImages.count) 张图片")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(Color(.secondarySystemGroupedBackground).opacity(0.68), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        case .daoshoujia:
            HStack(spacing: 8) {
                TextField("到手价（如 4999）", text: $viewModel.finalPriceInput)
                    .keyboardType(.decimalPad)
                    .composeSubInputStyle()

                if !viewModel.productVersions.isEmpty {
                    Menu {
                        ForEach(viewModel.productVersions) { ver in
                            Button {
                                viewModel.selectedVersionID = ver.id
                                viewModel.configNameInput = ver.title
                            } label: {
                                HStack {
                                    Text(ver.title)
                                    if viewModel.selectedVersionID == ver.id {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(viewModel.configNameInput.isEmpty ? "选择版本配置" : viewModel.configNameInput)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2)
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 38)
                        .background(Color(.secondarySystemGroupedBackground).opacity(0.68), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(viewModel.configNameInput.isEmpty ? Color.secondary : themeColor)
                    }
                } else {
                    TextField(viewModel.isLoadingVersions ? "读取配置中…" : "版本配置（如 16GB+512GB）", text: $viewModel.configNameInput)
                        .composeSubInputStyle()
                }
            }
        case .battery:
            let minStr = rule?.min.isEmpty == false ? rule!.min : "2"
            let maxStr = rule?.max.isEmpty == false ? rule!.max : "17"
            TextField("亮屏续航时长（\(minStr)~\(maxStr) 小时）", text: $viewModel.batteryHoursInput)
                .keyboardType(.decimalPad)
                .composeSubInputStyle()
        case .benchmark:
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    TextField("安兔兔", text: $viewModel.antutuScoreInput)
                        .keyboardType(.numberPad)
                        .composeSubInputStyle()
                    TextField("GeekBench 单核", text: $viewModel.geekBenchSingleInput)
                        .keyboardType(.numberPad)
                        .composeSubInputStyle()
                }
                HStack(spacing: 8) {
                    TextField("GeekBench 多核", text: $viewModel.geekBenchMultiInput)
                        .keyboardType(.numberPad)
                        .composeSubInputStyle()
                    TextField("3DMark WildLife Extreme", text: $viewModel.threeDMarkScoreInput)
                        .keyboardType(.numberPad)
                        .composeSubInputStyle()
                }
            }
        case .feedback:
            HStack(spacing: 6) {
                Text("严重程度：")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                ForEach([("1", "较低"), ("2", "一般"), ("3", "次要"), ("4", "严重"), ("5", "致命")], id: \.0) { code, label in
                    let isSel = viewModel.feedbackLevel == code
                    Button {
                        viewModel.feedbackLevel = code
                    } label: {
                        Text(label)
                            .font(.caption.weight(isSel ? .semibold : .regular))
                            .padding(.horizontal, 9)
                            .frame(height: 30)
                            .background(isSel ? themeColor.opacity(0.18) : Color(.tertiarySystemFill), in: Capsule())
                            .foregroundStyle(isSel ? themeColor : Color.secondary)
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
            .frame(height: 38)
        }
    }

    @ViewBuilder
    private var recommendedTopicBar: some View {
        let activeBlockComposing = viewModel.publishKind == .article
            && viewModel.articleBlocks.first(where: { $0.id == activeArticleBlockID && !$0.isImage })?.controller.isComposing == true
        let topics = viewModel.recommendedTopicSuggestions(isComposing: editorController.isComposing || activeBlockComposing)
        if !topics.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                GlassEffectContainer(spacing: 6) {
                    HStack(spacing: 6) {
                        ForEach(topics, id: \.self) { tag in
                            Button {
                                insertIntoActiveEditor(" #\(tag)# ")
                            } label: {
                                Text("#\(tag)#")
                                    .font(.caption.weight(.medium))
                                    .padding(.horizontal, 10)
                                    .frame(height: 28)
                                    .contentShape(Capsule())
                                    .glassEffect(.regular.interactive(), in: .capsule)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .contentShape(Capsule())
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 6)
                }
            }
            .scrollEdgeEffectHidden(true)
            .frame(height: 40)
        }
    }

    private var isAnyKeyboardEditorFocused: Bool {
        keyboardOverlapHeight > 1 || isInputFocused || isArticleTitleFocused
    }

    private func toggleKeyboardFocus() {
        dismissAuxiliaryPopovers()
        if isAnyKeyboardEditorFocused {
            isInputFocused = false
            isArticleTitleFocused = false
            editorController.resignFocus()
            for block in viewModel.articleBlocks {
                block.controller.resignFocus()
            }
            resignComposeKeyboardImmediately()
        } else if !isQuickReply && viewModel.publishKind == .article,
                  let blockID = activeArticleBlockID,
                  let block = viewModel.articleBlocks.first(where: { $0.id == blockID && !$0.isImage }) {
            isInputFocused = true
            block.controller.focus()
        } else {
            activeArticleBlockID = nil
            isArticleTitleFocused = false
            isInputFocused = true
            editorController.focus()
        }
    }

    private func insertIntoActiveEditor(_ text: String) {
        if !isQuickReply && viewModel.publishKind == .article,
           let blockID = activeArticleBlockID,
           let targetBlock = viewModel.articleBlocks.first(where: { $0.id == blockID && !$0.isImage }) {
            if targetBlock.controller.coordinator != nil || targetBlock.controller.textView != nil {
                targetBlock.controller.insert(text)
            } else if let idx = viewModel.articleBlocks.firstIndex(where: { $0.id == targetBlock.id }) {
                viewModel.articleBlocks[idx].text += text
            }
        } else {
            if editorController.coordinator != nil || editorController.textView != nil {
                editorController.insert(text)
            } else {
                viewModel.text += text
            }
        }
    }

    private var toolbarStrip: some View {
        let keyboardActive = isAnyKeyboardEditorFocused
        let moreTint = themeColor
        return GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    toggleKeyboardFocus()
                } label: {
                    Image(systemName: keyboardActive ? "keyboard.chevron.compact.down" : "keyboard")
                        .font(.body.weight(.semibold))
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                        .glassEffect(.regular.interactive(), in: .circle)
                        .foregroundStyle(keyboardActive ? moreTint : Color.primary)
                }
                .buttonStyle(.plain)
                .contentShape(Circle())
                .accessibilityLabel(keyboardActive ? "收起键盘" : "展开键盘")

                if allowsImages {
                    PhotosPicker(selection: $photoItems, maxSelectionCount: 9, matching: .images) {
                        Image(systemName: "photo")
                            .font(.body.weight(.semibold))
                            .frame(width: 40, height: 40)
                            .contentShape(Circle())
                            .glassEffect(.regular.interactive(), in: .circle)
                            .foregroundStyle(.primary)
                    }
                    .contentShape(Circle())
                }

                Button {
                    showMentionUserPopover = false
                    showMentionTopicPopover = false
                    showEmojiPanel.toggle()
                } label: {
                    Image(systemName: "face.smiling")
                        .font(.body.weight(.semibold))
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                        .glassEffect(.regular.interactive(), in: .circle)
                        .foregroundStyle(showEmojiPanel ? themeColor : Color.primary)
                }
                .buttonStyle(.plain)
                .contentShape(Circle())
                .accessibilityLabel("选择表情")
                .popover(isPresented: $showEmojiPanel, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
                    EmojiPickerView(width: 316, height: 276, accentColor: themeColor) { name in
                        insertIntoActiveEditor(name)
                    }
                    .presentationCompactAdaptation(.popover)
                }

                let mentionUserPlacement = popoverPlacement(for: mentionUserAnchorRect, preferredArrowEdge: .bottom)
                Button {
                    showEmojiPanel = false
                    showMentionTopicPopover = false
                    showMentionUserPopover.toggle()
                } label: {
                    Image(systemName: "at")
                        .font(.body.weight(.semibold))
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                        .glassEffect(.regular.interactive(), in: .circle)
                        .foregroundStyle(showMentionUserPopover ? themeColor : Color.primary)
                }
                .buttonStyle(.plain)
                .contentShape(Circle())
                .accessibilityLabel("提及用户")
                .onGeometryChange(for: CGRect.self) { geo in
                    geo.frame(in: .global)
                } action: { _, newRect in
                    mentionUserAnchorRect = newRect
                }
                .popover(isPresented: $showMentionUserPopover, attachmentAnchor: .rect(.bounds), arrowEdge: mentionUserPlacement.arrowEdge) {
                    ComposeMentionPickerPopover(
                        kind: .user,
                        accentColor: themeColor,
                        hasTopArrow: mentionUserPlacement.hasTopArrow,
                        maxHeight: mentionUserPlacement.maxHeight
                    ) { insertion in
                        insertIntoActiveEditor(insertion)
                        showMentionUserPopover = false
                    }
                    .presentationCompactAdaptation(.popover)
                }

                let mentionTopicPlacement = popoverPlacement(for: mentionTopicAnchorRect, preferredArrowEdge: .bottom)
                Button {
                    showEmojiPanel = false
                    showMentionUserPopover = false
                    showMentionTopicPopover.toggle()
                } label: {
                    Image(systemName: "number")
                        .font(.body.weight(.semibold))
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                        .glassEffect(.regular.interactive(), in: .circle)
                        .foregroundStyle(showMentionTopicPopover ? themeColor : Color.primary)
                }
                .buttonStyle(.plain)
                .contentShape(Circle())
                .accessibilityLabel("插入话题")
                .onGeometryChange(for: CGRect.self) { geo in
                    geo.frame(in: .global)
                } action: { _, newRect in
                    mentionTopicAnchorRect = newRect
                }
                .popover(isPresented: $showMentionTopicPopover, attachmentAnchor: .rect(.bounds), arrowEdge: mentionTopicPlacement.arrowEdge) {
                    ComposeMentionPickerPopover(
                        kind: .topic,
                        accentColor: themeColor,
                        hasTopArrow: mentionTopicPlacement.hasTopArrow,
                        maxHeight: mentionTopicPlacement.maxHeight
                    ) { insertion in
                        insertIntoActiveEditor(insertion)
                        showMentionTopicPopover = false
                    }
                    .presentationCompactAdaptation(.popover)
                }

                Spacer(minLength: 4)

                if !isQuickReply {
                    if viewModel.targetKind == .product && viewModel.publishKind == .feed {
                        let subOptions = viewModel.availableProductSubTabOptions
                        Menu {
                            ForEach(subOptions) { opt in
                                Button {
                                    withAnimation(.snappy(duration: 0.2)) {
                                        viewModel.subTabOption = opt
                                    }
                                } label: {
                                    HStack {
                                        Text(viewModel.subTabTitle(for: opt))
                                        if viewModel.subTabOption == opt {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            Image(systemName: "tag")
                                .font(.body.weight(.semibold))
                                .frame(width: 40, height: 40)
                                .contentShape(Circle())
                                .glassEffect(.regular.interactive(), in: .circle)
                                .foregroundStyle(viewModel.subTabOption == .none ? Color.primary : moreTint)
                        }
                        .buttonStyle(.plain)
                        .contentShape(Circle())
                        .accessibilityLabel("动态类型：\(viewModel.subTabTitle(for: viewModel.subTabOption))")
                    }

                    let hasActiveMoreOption = viewModel.isSelfOnly
                        || viewModel.originalType > 0
                        || !viewModel.selectedGoodsURL.isEmpty
                        || !viewModel.selectedDyhID.isEmpty
                    let morePlacement = popoverPlacement(for: moreMenuAnchorRect, preferredArrowEdge: .bottom)
                    Menu {
                        Section("可见范围") {
                            Button {
                                viewModel.isSelfOnly = false
                            } label: {
                                HStack {
                                    Text("所有人可见")
                                    if !viewModel.isSelfOnly { Image(systemName: "checkmark") }
                                }
                            }
                            Button {
                                viewModel.isSelfOnly = true
                            } label: {
                                HStack {
                                    Text("仅自己可见")
                                    if viewModel.isSelfOnly { Image(systemName: "checkmark") }
                                }
                            }
                        }

                        Section("内容声明") {
                            ForEach([(0, "无需声明"), (1, "内容原创"), (2, "原创，禁止转载"), (3, "内容转载")], id: \.0) { code, label in
                                Button {
                                    viewModel.originalType = code
                                } label: {
                                    HStack {
                                        Text(label)
                                        if viewModel.originalType == code { Image(systemName: "checkmark") }
                                    }
                                }
                            }
                        }

                        Section("附加内容") {
                            Button {
                                showGoodsPickerPopover = true
                            } label: {
                                Label(viewModel.selectedGoodsURL.isEmpty ? "附加好物商品" : "更换好物商品", systemImage: "bag")
                            }
                            Button {
                                showDyhPickerPopover = true
                                Task { await viewModel.loadEditableDyhsIfNeeded() }
                            } label: {
                                Label(viewModel.selectedDyhID.isEmpty ? "发布到看看号" : "更换看看号", systemImage: "newspaper")
                            }
                        }
                    } label: {
                        Image(systemName: viewModel.isSelfOnly ? "lock.fill" : "slider.horizontal.3")
                            .font(.body.weight(.semibold))
                            .frame(width: 40, height: 40)
                            .contentShape(Circle())
                            .glassEffect(.regular.interactive(), in: .circle)
                            .foregroundStyle(hasActiveMoreOption ? moreTint : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .contentShape(Circle())
                    .accessibilityLabel("更多选项")
                    .onGeometryChange(for: CGRect.self) { geo in
                        geo.frame(in: .global)
                    } action: { _, newRect in
                        moreMenuAnchorRect = newRect
                    }
                    .popover(isPresented: $showGoodsPickerPopover, attachmentAnchor: .rect(.bounds), arrowEdge: morePlacement.arrowEdge) {
                        ComposeGoodsPickerPopover(
                            appState: appState,
                            selectedGoodsURL: viewModel.selectedGoodsURL,
                            accentColor: moreTint,
                            hasTopArrow: morePlacement.hasTopArrow,
                            maxHeight: morePlacement.maxHeight
                        ) { title, url in
                            viewModel.selectedGoodsTitle = title
                            viewModel.selectedGoodsURL = url
                            showGoodsPickerPopover = false
                        }
                        .presentationCompactAdaptation(.popover)
                    }
                    .popover(isPresented: $showDyhPickerPopover, attachmentAnchor: .rect(.bounds), arrowEdge: morePlacement.arrowEdge) {
                        ComposeDyhPickerPopover(
                            viewModel: viewModel,
                            accentColor: moreTint,
                            hasTopArrow: morePlacement.hasTopArrow,
                            maxHeight: morePlacement.maxHeight
                        ) { id, title in
                            viewModel.selectedDyhID = id
                            viewModel.selectedDyhTitle = title
                            showDyhPickerPopover = false
                        }
                        .presentationCompactAdaptation(.popover)
                    }
                }
            }
        }
    }
}

private extension View {
    func composeSubInputStyle() -> some View {
        self
            .font(.subheadline)
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(
                Color(.secondarySystemGroupedBackground).opacity(0.68),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
    }
}

private struct ComposePopoverSearchField: View {
    let prompt: String
    @Binding var text: String
    let accentColor: Color
    var topPadding: CGFloat = 12
    var onClear: (() -> Void)? = nil

    private var hasQuery: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline)
                .foregroundStyle(hasQuery ? accentColor : Color.secondary)
            TextField(prompt, text: $text)
                .font(.subheadline)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if !text.isEmpty {
                Button {
                    text = ""
                    onClear?()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color(.tertiarySystemFill), in: Capsule())
        .padding(.horizontal, 12)
        .padding(.top, topPadding)
        .padding(.bottom, 8)
    }
}

private struct ComposeMentionPickerPopover: View {
    enum Kind {
        case user
        case topic
    }

    let kind: Kind
    let accentColor: Color
    var hasTopArrow: Bool = false
    var maxHeight: CGFloat = 276
    let onSelect: (String) -> Void

    @State private var keyword = ""
    @State private var users: [UserBrief] = []
    @State private var topics: [TopicItem] = []
    @State private var isSearching = false

    private var searchPrompt: String {
        kind == .user ? "搜索用户名…" : "搜索话题标签…"
    }

    var body: some View {
        VStack(spacing: 0) {
            ComposePopoverSearchField(
                prompt: searchPrompt,
                text: $keyword,
                accentColor: accentColor,
                topPadding: hasTopArrow ? 18 : 12
            ) {
                users = []
                topics = []
            }

            ScrollView {
                LazyVStack(spacing: 6) {
                    if isSearching {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 32)
                    } else if kind == .user {
                        if users.isEmpty {
                            Text(keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "输入用户名搜索" : "未找到匹配用户")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 32)
                        } else {
                            ForEach(users) { user in
                                Button {
                                    onSelect(" @\(user.username) ")
                                } label: {
                                    HStack(spacing: 10) {
                                        AvatarView(url: user.avatar, size: 32)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(user.username)
                                                .font(.subheadline.weight(.medium))
                                                .foregroundStyle(.primary)
                                            if user.level > 0 {
                                                Text("Lv.\(user.level)")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 8)
                                    .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    } else {
                        if topics.isEmpty {
                            Text(keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "输入话题名称搜索" : "未找到相关话题")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 32)
                        } else {
                            ForEach(topics) { topic in
                                Button {
                                    onSelect(" #\(topic.title)# ")
                                } label: {
                                    HStack(spacing: 8) {
                                        Text("#\(topic.title)#")
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(accentColor)
                                            .lineLimit(1)
                                        Spacer(minLength: 0)
                                        Text("\(Formatting.count(topic.feedNum)) 动态")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 10)
                                    .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 2)
                .padding(.bottom, 12)
            }
            .scrollEdgeEffectHidden(true)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 316, height: maxHeight, alignment: .top)
        .tint(accentColor)
        .task(id: keyword) {
            let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                users = []
                topics = []
                isSearching = false
                return
            }
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            isSearching = true
            switch kind {
            case .user:
                users = (try? await API.searchUsers(keyword: trimmed)) ?? []
            case .topic:
                topics = (try? await API.searchTags(keyword: trimmed)) ?? []
            }
            if !Task.isCancelled {
                isSearching = false
            }
        }
    }
}

private struct ComposeTargetPickerPopover: View {
    enum Tab: String, CaseIterable, Identifiable {
        case tag = "话题"
        case product = "数码"
        case apk = "应用"

        var id: String { rawValue }
    }

    let currentKind: ComposeTargetKind?
    let currentTargetID: String
    let accentColor: Color
    var hasTopArrow: Bool = false
    var maxHeight: CGFloat = 276
    let onSelect: (ComposeTargetKind, String, String, String, [ProductSubTabMetadata], Bool) -> Void
    let onClear: () -> Void

    @State private var selectedTab: Tab = .tag
    @State private var keyword = ""
    @State private var topics: [TopicItem] = []
    @State private var products: [ProductItem] = []
    @State private var apps: [AppItem] = []
    @State private var isSearching = false
    @State private var isResolvingSelection = false

    var body: some View {
        VStack(spacing: 0) {
            ComposePopoverSearchField(
                prompt: "搜索\(selectedTab.rawValue)…",
                text: $keyword,
                accentColor: accentColor,
                topPadding: hasTopArrow ? 18 : 12
            ) {
                topics = []
                products = []
                apps = []
            }

            HStack(spacing: 6) {
                ForEach(Tab.allCases) { tab in
                    let isSelected = selectedTab == tab
                    Button {
                        withAnimation(.snappy(duration: 0.18)) {
                            selectedTab = tab
                        }
                    } label: {
                        Text(tab.rawValue)
                            .font(.caption.weight(isSelected ? .semibold : .medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(
                                isSelected ? accentColor.opacity(0.18) : Color(.tertiarySystemFill),
                                in: Capsule()
                            )
                            .foregroundStyle(isSelected ? accentColor : Color.secondary)
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 4)

                if currentKind != nil {
                    Button {
                        onClear()
                    } label: {
                        Text("不关联")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(accentColor.opacity(0.14), in: Capsule())
                            .foregroundStyle(accentColor)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 6)

            ScrollView {
                LazyVStack(spacing: 6) {
                    if isSearching || isResolvingSelection {
                        ProgressView().padding(.vertical, 28)
                    } else if keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("输入名称搜索\(selectedTab.rawValue)板块")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 28)
                    } else {
                        switch selectedTab {
                        case .tag:
                            ForEach(topics) { item in
                                let resolvedTagID = (!item.id.hasPrefix("topic-") && item.id.allSatisfy(\.isNumber)) ? item.id : item.title
                                let isPicked = (currentKind == .tag && (currentTargetID == item.id || currentTargetID == item.title))
                                Button {
                                    onSelect(.tag, resolvedTagID, item.title, item.logo, [], item.allowRate || item.openRate)
                                } label: {
                                    HStack {
                                        Text("#\(item.title)#")
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(isPicked ? accentColor : Color.primary)
                                        Spacer()
                                        Text("\(Formatting.count(item.feedNum)) 动态")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        if isPicked {
                                            Image(systemName: "checkmark")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(accentColor)
                                        }
                                    }
                                    .padding(10)
                                    .background(
                                        isPicked ? accentColor.opacity(0.16) : Color(.tertiarySystemFill),
                                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        case .product:
                            ForEach(products) { item in
                                let isPicked = (currentKind == .product && currentTargetID == item.id)
                                Button {
                                    Task {
                                        isResolvingSelection = true
                                        defer { isResolvingSelection = false }
                                        let detail = try? await API.productDetail(id: item.id)
                                        let resolvedID = (detail?.id.isEmpty == false && detail?.id != "0") ? detail!.id : item.id
                                        let resolvedTitle = (detail?.title.isEmpty == false) ? detail!.title : item.title
                                        let resolvedLogo = (detail?.logo.isEmpty == false) ? detail!.logo : item.logo
                                        let resolvedSubTabs = (detail?.subTabs.isEmpty == false) ? detail!.subTabs : item.subTabs
                                        let resolvedAllowRate = detail?.allowRate ?? item.allowRate
                                        onSelect(.product, resolvedID, resolvedTitle, resolvedLogo, resolvedSubTabs, resolvedAllowRate)
                                    }
                                } label: {
                                    HStack {
                                        Text(item.title)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(isPicked ? accentColor : Color.primary)
                                        Spacer()
                                        if !item.priceText.isEmpty {
                                            Text(item.priceText)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        if isPicked {
                                            Image(systemName: "checkmark")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(accentColor)
                                        }
                                    }
                                    .padding(10)
                                    .background(
                                        isPicked ? accentColor.opacity(0.16) : Color(.tertiarySystemFill),
                                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        case .apk:
                            ForEach(apps) { item in
                                let isPicked = (currentKind == .apk && currentTargetID == item.id)
                                Button {
                                    onSelect(.apk, item.id, item.title, item.logo, [], item.allowRating)
                                } label: {
                                    HStack {
                                        Text(item.title)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(isPicked ? accentColor : Color.primary)
                                        Spacer()
                                        if !item.score.isEmpty {
                                            Text("\(item.score)分")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        if isPicked {
                                            Image(systemName: "checkmark")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(accentColor)
                                        }
                                    }
                                    .padding(10)
                                    .background(
                                        isPicked ? accentColor.opacity(0.16) : Color(.tertiarySystemFill),
                                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 4)
                .padding(.bottom, 12)
            }
            .scrollEdgeEffectHidden(true)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 316, height: maxHeight, alignment: .top)
        .tint(accentColor)
        .onAppear {
            switch currentKind {
            case .product: selectedTab = .product
            case .apk: selectedTab = .apk
            default: selectedTab = .tag
            }
        }
        .task(id: "\(selectedTab.rawValue)|\(keyword)") {
            let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                topics = []; products = []; apps = []; isSearching = false
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            isSearching = true
            switch selectedTab {
            case .tag:
                topics = (try? await API.searchTags(keyword: trimmed)) ?? []
            case .product:
                let raw = (try? await API.search(keyword: trimmed, type: "product", page: 1)) ?? []
                products = raw.map { ProductItem(json: $0) }.filter { !$0.id.isEmpty && !$0.title.isEmpty }
            case .apk:
                let raw = (try? await API.search(keyword: trimmed, type: "apk", page: 1)) ?? []
                apps = raw.map { AppItem(json: $0) }.filter { !$0.id.isEmpty && !$0.title.isEmpty }
            }
            if !Task.isCancelled { isSearching = false }
        }
    }
}

private struct ComposeGoodsPickerPopover: View {
    let appState: AppState
    let selectedGoodsURL: String
    let accentColor: Color
    var hasTopArrow: Bool = false
    var maxHeight: CGFloat = 280
    let onPick: (String, String) -> Void

    @State private var keyword = ""
    @State private var items: [FeedGoodsPreparedItem] = []
    @State private var isSearching = false
    @State private var isPreparing = false

    private var looksLikeDirectURL: Bool {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return false }
        let lower = trimmed.lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.contains(".jd.com") || lower.contains(".tmall.com") || lower.contains(".taobao.com") || lower.contains(".coolapk.com") || lower.contains(".")
    }

    var body: some View {
        VStack(spacing: 0) {
            ComposePopoverSearchField(
                prompt: "搜索商品名称或粘贴商品链接…",
                text: $keyword,
                accentColor: accentColor,
                topPadding: hasTopArrow ? 18 : 12
            ) {
                items = []
            }

            ScrollView {
                LazyVStack(spacing: 6) {
                    if isSearching || isPreparing {
                        ProgressView().padding(.vertical, 28)
                    } else if items.isEmpty {
                        if looksLikeDirectURL {
                            Button {
                                Task { await prepareDirectURL(keyword) }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "link.badge.plus")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(accentColor)
                                    Text("直接解析并附加该商品链接")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(accentColor)
                                    Spacer(minLength: 0)
                                }
                                .padding(10)
                                .background(accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text(keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "输入好物名称搜索或粘贴链接" : "未找到匹配商品")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 28)
                        }
                    } else {
                        ForEach(items) { item in
                            let isPicked = !selectedGoodsURL.isEmpty && (selectedGoodsURL == item.url || selectedGoodsURL == item.mallURL)
                            Button {
                                Task { await choose(item) }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(isPicked ? accentColor : Color.primary)
                                            .lineLimit(1)
                                        let meta = [item.mallTitle, item.price.isEmpty ? "" : "¥\(item.price)"].filter { !$0.isEmpty }.joined(separator: " · ")
                                        if !meta.isEmpty {
                                            Text(meta)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                    if isPicked {
                                        Image(systemName: "checkmark")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(accentColor)
                                    }
                                }
                                .padding(10)
                                .background(
                                    isPicked ? accentColor.opacity(0.16) : Color(.tertiarySystemFill),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 2)
                .padding(.bottom, 12)
            }
            .scrollEdgeEffectHidden(true)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 316, height: maxHeight, alignment: .top)
        .tint(accentColor)
        .task(id: keyword) {
            let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                items = []; isSearching = false
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            isSearching = true
            items = (try? await API.searchGoods(keyword: trimmed)) ?? []
            if !Task.isCancelled { isSearching = false }
        }
    }

    private func prepareDirectURL(_ rawURL: String) async {
        guard !isPreparing else { return }
        isPreparing = true
        defer { isPreparing = false }
        do {
            let prepared = try await API.prepareGoods(url: rawURL)
            let resolvedTitle = prepared.title.isEmpty ? "好物商品" : prepared.title
            onPick(resolvedTitle, prepared.url)
        } catch {
            appState.showToast(error.localizedDescription)
        }
    }

    private func choose(_ item: FeedGoodsPreparedItem) async {
        guard !isPreparing else { return }
        isPreparing = true
        defer { isPreparing = false }
        do {
            if item.isMallGoods {
                var sourceURL = item.mallURL.isEmpty ? item.url : item.mallURL
                if sourceURL.isEmpty, !item.id.isEmpty {
                    let detail = try await API.goodsDetail(id: item.id)
                    sourceURL = detail.mallURL.isEmpty ? detail.url : detail.mallURL
                }
                let prepared = try await API.prepareGoods(url: sourceURL)
                let resolvedTitle = prepared.title.isEmpty ? item.title : prepared.title
                onPick(resolvedTitle, prepared.url)
            } else {
                var directURL = item.url
                if directURL.isEmpty, !item.id.isEmpty {
                    let detail = try await API.goodsDetail(id: item.id)
                    directURL = detail.url
                }
                onPick(item.title, directURL)
            }
        } catch {
            appState.showToast(error.localizedDescription)
        }
    }
}

private struct ComposeDyhPickerPopover: View {
    @Bindable var viewModel: ComposeViewModel
    let accentColor: Color
    var hasTopArrow: Bool = false
    var maxHeight: CGFloat = 240
    let onSelect: (String, String) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                let isNoneSelected = viewModel.selectedDyhID.isEmpty
                Button {
                    onSelect("", "")
                } label: {
                    HStack {
                        Text("不发布到看看号")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(isNoneSelected ? accentColor : Color.primary)
                        Spacer()
                        if isNoneSelected {
                            Image(systemName: "checkmark")
                                .foregroundStyle(accentColor)
                        }
                    }
                    .padding(10)
                    .background(
                        isNoneSelected ? accentColor.opacity(0.16) : Color(.tertiarySystemFill),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                }
                .buttonStyle(.plain)

                if !viewModel.selectedDyhID.isEmpty,
                   !viewModel.editableDyhs.contains(where: { $0.id == viewModel.selectedDyhID }) {
                    let activeTitle = viewModel.selectedDyhTitle.isEmpty ? "当前看看号" : viewModel.selectedDyhTitle
                    Button {
                        onSelect(viewModel.selectedDyhID, activeTitle)
                    } label: {
                        HStack {
                            Text(activeTitle)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(accentColor)
                            Spacer()
                            Image(systemName: "checkmark")
                                .foregroundStyle(accentColor)
                        }
                        .padding(10)
                        .background(
                            accentColor.opacity(0.16),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                }

                if viewModel.isLoadingDyhs {
                    ProgressView().padding(.vertical, 20)
                } else if viewModel.editableDyhs.isEmpty {
                    Text("暂无其他可投稿看看号")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                } else {
                    ForEach(viewModel.editableDyhs) { dyh in
                        let isSelected = viewModel.selectedDyhID == dyh.id
                        Button {
                            onSelect(dyh.id, dyh.title)
                        } label: {
                            HStack {
                                Text(dyh.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(isSelected ? accentColor : Color.primary)
                                Spacer()
                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(accentColor)
                                }
                            }
                            .padding(10)
                            .background(
                                isSelected ? accentColor.opacity(0.16) : Color(.tertiarySystemFill),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, hasTopArrow ? 18 : 12)
            .padding(.bottom, 12)
        }
        .scrollEdgeEffectHidden(true)
        .frame(width: 280, height: maxHeight, alignment: .top)
        .tint(accentColor)
    }
}

private enum ErshouPickerRoute: Hashable {
    case digitalCategory(SecondHandDigitalCategory)
    case digitalCategoryDetail(title: String, categoryID: String, isSecondCategory: Bool, brandID: String, customURL: String)
    case ershouBrand(SecondHandCategoryItem)
    case postSelectConfig(title: String)
}

private struct ComposeErshouPickerPopover: View {
    @Bindable var viewModel: ComposeViewModel
    let accentColor: Color
    var hasTopArrow: Bool = false
    var maxHeight: CGFloat = 280
    let onDone: () -> Void

    @State private var searchText = ""
    @State private var searchResults: [SecondHandCategoryItem] = []
    @State private var isSearching = false
    @State private var searchTask: Task<Void, Never>?

    @State private var routeStack: [ErshouPickerRoute] = []
    @State private var routeResults: [ErshouPickerRoute: SecondHandCategoryDetailResult] = [:]
    @State private var brandResults: [String: [SecondHandCategoryItem]] = [:]
    @State private var routePages: [ErshouPickerRoute: Int] = [:]
    @State private var routeHasMore: [ErshouPickerRoute: Bool] = [:]
    @State private var loadingRoutes: Set<ErshouPickerRoute> = []
    @State private var routeTask: Task<Void, Never>?
    @State private var isResolvingPick = false

    private var currentRoute: ErshouPickerRoute? {
        routeStack.last
    }

    private var cleanSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var ershouTypeGroupItems: [SecondHandCategoryItem] {
        viewModel.secondHandBrands.first(where: { $0.isCategoryType && !$0.children.isEmpty })?.children ?? []
    }

    private var regularBrandItems: [SecondHandCategoryItem] {
        viewModel.secondHandBrands.filter { !$0.isCategoryType }
    }

    var body: some View {
        VStack(spacing: 8) {
            if case .postSelectConfig = currentRoute {
                postSelectConfigHeader
            } else {
                ComposePopoverSearchField(
                    prompt: "搜索型号/数码产品",
                    text: $searchText,
                    accentColor: accentColor,
                    topPadding: hasTopArrow ? 18 : 12
                ) {
                    searchTask?.cancel()
                    searchResults = []
                    isSearching = false
                }
            }

            Group {
                if isResolvingPick {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if !cleanSearch.isEmpty {
                    pageScrollContainer(id: "search") {
                        searchResultsContent
                    }
                } else if let route = currentRoute {
                    pageScrollContainer(id: route) {
                        routeContent(route)
                    }
                } else {
                    pageScrollContainer(id: "root") {
                        rootCatalogContent
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .clipped()
        }
        .frame(width: 300, height: maxHeight, alignment: .top)
        .tint(accentColor)
        .onChange(of: searchText) { _, next in
            triggerProductSearch(next)
        }
        .onDisappear {
            searchTask?.cancel()
            routeTask?.cancel()
            loadingRoutes.removeAll()
            routeStack = []
            searchText = ""
        }
    }

    private func pageScrollContainer<ID: Hashable, Content: View>(
        id: ID,
        @ViewBuilder content: () -> Content
    ) -> some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                content()
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
        .scrollEdgeEffectHidden(true)
        .id(id)
    }

    private var postSelectConfigHeader: some View {
        HStack {
            Text("已选：\(viewModel.ershouProductTitle)")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Spacer()
            Button("完成") {
                onDone()
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(accentColor)
        }
        .padding(.horizontal, 14)
        .padding(.top, hasTopArrow ? 18 : 12)
    }

    @ViewBuilder
    private var searchResultsContent: some View {
        if isSearching {
            ProgressView().padding(.vertical, 24)
        } else if searchResults.isEmpty {
            Text("未找到匹配的数码产品")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
        } else {
            ForEach(searchResults) { item in
                selectableItemRow(item, fallbackCategoryID: item.categoryID)
            }
        }
    }

    @ViewBuilder
    private var rootCatalogContent: some View {
        if viewModel.isLoadingSecondHand && viewModel.secondHandBrands.isEmpty && viewModel.secondHandDigitalCategories.isEmpty {
            ProgressView().padding(.vertical, 24)
        } else if viewModel.secondHandBrands.isEmpty && viewModel.secondHandDigitalCategories.isEmpty {
            Text("暂无闲置品牌分类")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
        } else {
            if !ershouTypeGroupItems.isEmpty {
                sectionHeader("商品类型")
                ForEach(ershouTypeGroupItems) { item in
                    selectableItemRow(item, fallbackCategoryID: item.typeID.isEmpty ? item.id : item.typeID)
                }
            }

            if !viewModel.secondHandDigitalCategories.isEmpty {
                sectionHeader("数码分类库（全部分类）")
                ForEach(viewModel.secondHandDigitalCategories) { cat in
                    Button {
                        pushRoute(.digitalCategory(cat))
                    } label: {
                        navigationRowLabel(
                            title: cat.title,
                            subtitle: cat.subCategories.isEmpty ? "" : "\(cat.subCategories.count) 个子分类",
                            isHighlighted: false
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            if !regularBrandItems.isEmpty {
                sectionHeader("热门闲置品牌")
                ForEach(regularBrandItems) { brand in
                    let isPicked = viewModel.selectedSecondHandBrandID == brand.id
                    Button {
                        pushRoute(.ershouBrand(brand))
                    } label: {
                        navigationRowLabel(title: brand.title, subtitle: "", isHighlighted: isPicked)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private func routeContent(_ route: ErshouPickerRoute) -> some View {
        switch route {
        case .digitalCategory(let cat):
            backRowButton(title: "← 返回分类总览")
            if !cat.subCategories.isEmpty {
                sectionHeader("子分类")
                ForEach(cat.subCategories) { sub in
                    Button {
                        pushRoute(.digitalCategoryDetail(
                            title: sub.title,
                            categoryID: sub.categoryID,
                            isSecondCategory: sub.isSecondCategory,
                            brandID: "",
                            customURL: sub.url
                        ))
                    } label: {
                        navigationRowLabel(title: sub.title, subtitle: "", isHighlighted: false)
                    }
                    .buttonStyle(.plain)
                }
            }
            categoryDetailBody(for: route, fallbackCategoryID: cat.categoryID)

        case .digitalCategoryDetail(_, let categoryID, _, _, _):
            backRowButton(title: "← 返回上一级")
            categoryDetailBody(for: route, fallbackCategoryID: categoryID)

        case .ershouBrand(let brand):
            let products = brandResults[brand.id] ?? []
            let isLoading = loadingRoutes.contains(route)
            backRowButton(title: "← 返回上一级")
            if isLoading && products.isEmpty {
                ProgressView().padding(.vertical, 24)
            } else if products.isEmpty {
                Text("该品牌下暂无可选机型")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            } else {
                ForEach(products) { item in
                    selectableItemRow(item, fallbackCategoryID: brand.typeID)
                }
                if routeHasMore[route] == true {
                    loadMoreButton(for: route)
                }
            }

        case .postSelectConfig:
            if !viewModel.ershouVersionOptions.isEmpty {
                sectionHeader("选择版本配置（可选）")
                ForEach(viewModel.ershouVersionOptions) { ver in
                    let isSelected = viewModel.ershouSelectedVersionID == ver.id
                    Button {
                        viewModel.selectErshouVersion(ver)
                        onDone()
                    } label: {
                        HStack {
                            Text(ver.title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(isSelected ? accentColor : Color.primary)
                            Spacer()
                            if !ver.priceText.isEmpty {
                                Text(ver.priceText)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                            }
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(accentColor)
                            }
                        }
                        .padding(10)
                        .background(
                            isSelected ? accentColor.opacity(0.16) : Color(.tertiarySystemFill),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            if !viewModel.ershouTypeConfigGroups.isEmpty {
                ForEach(viewModel.ershouTypeConfigGroups) { group in
                    sectionHeader(group.isSingleSelect ? "\(group.title)（单选）" : "\(group.title)（多选）")
                    ForEach(group.options, id: \.self) { opt in
                        let isSelected = group.isSingleSelect
                            ? (viewModel.ershouSelectedPurity == opt)
                            : viewModel.ershouSelectedExtras.contains(opt)
                        Button {
                            if group.isSingleSelect {
                                viewModel.selectErshouPurity(opt)
                            } else {
                                viewModel.toggleErshouExtra(opt)
                            }
                        } label: {
                            HStack {
                                Text(opt)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(isSelected ? accentColor : Color.primary)
                                Spacer()
                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(accentColor)
                                }
                            }
                            .padding(10)
                            .background(
                                isSelected ? accentColor.opacity(0.16) : Color(.tertiarySystemFill),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Button {
                onDone()
            } label: {
                Text("确认并收起")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(accentColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
    }

    @ViewBuilder
    private func categoryDetailBody(for route: ErshouPickerRoute, fallbackCategoryID: String) -> some View {
        let cached = routeResults[route]
        let brands = cached?.brands ?? []
        let series = cached?.series ?? []
        let products = cached?.products ?? []
        let isLoading = loadingRoutes.contains(route)

        if isLoading && brands.isEmpty && series.isEmpty && products.isEmpty {
            ProgressView().padding(.vertical, 24)
        } else {
            if !brands.isEmpty {
                sectionHeader("品牌筛选")
                ForEach(brands) { brand in
                    Button {
                        pushRoute(.digitalCategoryDetail(
                            title: brand.title,
                            categoryID: brand.categoryID.isEmpty ? fallbackCategoryID : brand.categoryID,
                            isSecondCategory: false,
                            brandID: brand.id,
                            customURL: brand.url
                        ))
                    } label: {
                        navigationRowLabel(title: brand.title, subtitle: "", isHighlighted: false)
                    }
                    .buttonStyle(.plain)
                }
            }

            if !series.isEmpty {
                sectionHeader("系列筛选")
                ForEach(series) { ser in
                    Button {
                        pushRoute(.digitalCategoryDetail(
                            title: ser.title,
                            categoryID: ser.categoryID.isEmpty ? fallbackCategoryID : ser.categoryID,
                            isSecondCategory: false,
                            brandID: ser.id,
                            customURL: ser.url
                        ))
                    } label: {
                        navigationRowLabel(title: ser.title, subtitle: "", isHighlighted: false)
                    }
                    .buttonStyle(.plain)
                }
            }

            if !products.isEmpty {
                sectionHeader("型号列表")
                ForEach(products) { item in
                    selectableItemRow(item, fallbackCategoryID: fallbackCategoryID)
                }
                if routeHasMore[route] == true {
                    loadMoreButton(for: route)
                }
            } else if !isLoading && brands.isEmpty && series.isEmpty {
                Text("该分类下暂无可选机型")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
            }
        }
    }

    private func loadMoreButton(for route: ErshouPickerRoute) -> some View {
        let isLoading = loadingRoutes.contains(route)
        return Button {
            loadNextRoutePage(for: route)
        } label: {
            HStack(spacing: 6) {
                if isLoading {
                    ProgressView().controlSize(.small)
                }
                Text(isLoading ? "加载中…" : "加载更多机型")
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(accentColor)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
    }

    private func backRowButton(title: String) -> some View {
        Button(title) {
            popRoute()
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(accentColor)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 4)
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
            .padding(.bottom, 2)
    }

    private func navigationRowLabel(title: String, subtitle: String, isHighlighted: Bool) -> some View {
        HStack {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(isHighlighted ? accentColor : Color.primary)
            Spacer()
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(isHighlighted ? accentColor : Color.secondary)
        }
        .padding(10)
        .background(
            isHighlighted ? accentColor.opacity(0.16) : Color(.tertiarySystemFill),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    private func selectableItemRow(_ item: SecondHandCategoryItem, fallbackCategoryID: String) -> some View {
        let isPicked = item.isCategoryType
            ? (viewModel.ershouProductID.isEmpty && !viewModel.ershouTypeID.isEmpty && viewModel.ershouTypeID == (item.typeID.isEmpty ? item.id : item.typeID))
            : (!viewModel.ershouProductID.isEmpty && viewModel.ershouProductID == (item.productID.isEmpty ? item.id : item.productID))

        return Button {
            Task {
                guard !isResolvingPick else { return }
                isResolvingPick = true
                await viewModel.resolveErshouSelection(item: item, fallbackCategoryID: fallbackCategoryID)
                isResolvingPick = false
                if !viewModel.ershouVersionOptions.isEmpty || !viewModel.ershouTypeConfigGroups.isEmpty {
                    searchText = ""
                    withAnimation(.easeInOut(duration: 0.2)) {
                        routeStack.append(.postSelectConfig(title: viewModel.ershouProductTitle))
                    }
                } else {
                    onDone()
                }
            }
        } label: {
            HStack {
                Text(item.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(isPicked ? accentColor : Color.primary)
                Spacer()
                if isPicked {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accentColor)
                }
            }
            .padding(10)
            .background(
                isPicked ? accentColor.opacity(0.16) : Color(.tertiarySystemFill),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
        }
        .buttonStyle(.plain)
    }

    private func pushRoute(_ route: ErshouPickerRoute) {
        routeTask?.cancel()
        routeStack.append(route)
        if !hasCachedData(for: route) {
            loadRouteData(route, page: 1)
        }
    }

    private func popRoute() {
        guard !routeStack.isEmpty else { return }
        routeTask?.cancel()
        _ = routeStack.popLast()
        if let top = routeStack.last, !hasCachedData(for: top) {
            loadRouteData(top, page: 1)
        }
    }

    private func hasCachedData(for route: ErshouPickerRoute) -> Bool {
        switch route {
        case .digitalCategory, .digitalCategoryDetail:
            return routeResults[route] != nil
        case .ershouBrand(let brand):
            return brandResults[brand.id] != nil
        case .postSelectConfig:
            return true
        }
    }

    private func loadRouteData(_ route: ErshouPickerRoute, page: Int) {
        if case .postSelectConfig = route { return }
        routeTask?.cancel()
        loadingRoutes.insert(route)
        routeTask = Task {
            defer { loadingRoutes.remove(route) }
            switch route {
            case .digitalCategory(let cat):
                let res = try? await API.secondHandCategoryDetail(
                    categoryID: cat.categoryID,
                    isSecondCategory: cat.isSecondCategory,
                    customURL: cat.url,
                    currentTitle: cat.title,
                    page: page
                )
                guard !Task.isCancelled else { return }
                let incoming = res ?? SecondHandCategoryDetailResult()
                withAnimation(.easeOut(duration: 0.14)) {
                    if page == 1 || routeResults[route] == nil {
                        routeResults[route] = incoming
                    } else if var existing = routeResults[route] {
                        var seen = Set(existing.products.map(\.productID))
                        for item in incoming.products where seen.insert(item.productID).inserted {
                            existing.products.append(item)
                        }
                        routeResults[route] = existing
                    }
                    routePages[route] = page
                    routeHasMore[route] = !incoming.products.isEmpty
                }

            case .digitalCategoryDetail(let title, let categoryID, let isSecondCategory, let brandID, let customURL):
                let res = try? await API.secondHandCategoryDetail(
                    categoryID: categoryID,
                    isSecondCategory: isSecondCategory,
                    brandID: brandID,
                    customURL: customURL,
                    currentTitle: title,
                    page: page
                )
                guard !Task.isCancelled else { return }
                let incoming = res ?? SecondHandCategoryDetailResult()
                withAnimation(.easeOut(duration: 0.14)) {
                    if page == 1 || routeResults[route] == nil {
                        routeResults[route] = incoming
                    } else if var existing = routeResults[route] {
                        var seen = Set(existing.products.map(\.productID))
                        for item in incoming.products where seen.insert(item.productID).inserted {
                            existing.products.append(item)
                        }
                        routeResults[route] = existing
                    }
                    routePages[route] = page
                    routeHasMore[route] = !incoming.products.isEmpty
                }

            case .ershouBrand(let brand):
                let lookupID = brand.productID.isEmpty ? brand.id : brand.productID
                let items: [SecondHandCategoryItem]
                if !brand.children.isEmpty && page == 1 {
                    items = brand.children
                } else {
                    items = (try? await API.secondHandProducts(brandID: lookupID, listType: "recommend", page: page)) ?? []
                }
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.14)) {
                    if page == 1 || brandResults[brand.id] == nil {
                        brandResults[brand.id] = items
                    } else {
                        var existing = brandResults[brand.id] ?? []
                        var seen = Set(existing.map(\.id))
                        for item in items where seen.insert(item.id).inserted {
                            existing.append(item)
                        }
                        brandResults[brand.id] = existing
                    }
                    routePages[route] = page
                    routeHasMore[route] = brand.children.isEmpty && !items.isEmpty
                }

            case .postSelectConfig:
                break
            }
        }
    }

    private func loadNextRoutePage(for route: ErshouPickerRoute) {
        guard !loadingRoutes.contains(route) else { return }
        let nextPage = (routePages[route] ?? 1) + 1
        loadRouteData(route, page: nextPage)
    }

    private func triggerProductSearch(_ query: String) {
        searchTask?.cancel()
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            searchResults = []
            isSearching = false
            return
        }
        isSearching = true
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled else { return }
            let raw = (try? await API.search(keyword: clean, type: "product", page: 1)) ?? []
            guard !Task.isCancelled else { return }
            searchResults = API.parseSecondHandProducts(from: raw)
            isSearching = false
        }
    }
}

private struct ComposeLocationCityEntry: Identifiable, Hashable {
    let province: String
    let city: String
    let displayLocation: String

    var id: String { "\(province)-\(city)" }
}

private struct ComposeLocationProvinceGroup: Identifiable, Hashable {
    let province: String
    let cities: [ComposeLocationCityEntry]

    var id: String { province }

    static let allProvinces: [ComposeLocationProvinceGroup] = {
        let raw: [(String, [String])] = [
            ("北京", ["北京"]),
            ("上海", ["上海"]),
            ("天津", ["天津"]),
            ("重庆", ["重庆"]),
            ("广东", ["广州", "深圳", "珠海", "汕头", "佛山", "韶关", "湛江", "肇庆", "江门", "茂名", "惠州", "梅州", "汕尾", "河源", "阳江", "清远", "东莞", "中山", "潮州", "揭阳", "云浮"]),
            ("江苏", ["南京", "无锡", "徐州", "常州", "苏州", "南通", "连云港", "淮安", "盐城", "扬州", "镇江", "泰州", "宿迁"]),
            ("浙江", ["杭州", "宁波", "温州", "嘉兴", "湖州", "绍兴", "金华", "衢州", "舟山", "台州", "丽水"]),
            ("四川", ["成都", "自贡", "攀枝花", "泸州", "德阳", "绵阳", "广元", "遂宁", "内江", "乐山", "南充", "眉山", "宜宾", "广安", "达州", "雅安", "巴中", "资阳"]),
            ("湖北", ["武汉", "黄石", "十堰", "宜昌", "襄阳", "鄂州", "荆门", "孝感", "荆州", "黄冈", "咸宁", "随州"]),
            ("湖南", ["长沙", "株洲", "湘潭", "衡阳", "邵阳", "岳阳", "常德", "张家界", "益阳", "郴州", "永州", "怀化", "娄底"]),
            ("山东", ["济南", "青岛", "淄博", "枣庄", "东营", "烟台", "潍坊", "济宁", "泰安", "威海", "日照", "临沂", "德州", "聊城", "滨州", "菏泽"]),
            ("福建", ["福州", "厦门", "莆田", "三明", "泉州", "漳州", "南平", "龙岩", "宁德"]),
            ("安徽", ["合肥", "芜湖", "蚌埠", "淮南", "马鞍山", "淮北", "铜陵", "安庆", "黄山", "滁州", "阜阳", "宿州", "六安", "亳州", "池州", "宣城"]),
            ("河南", ["郑州", "开封", "洛阳", "平顶山", "安阳", "鹤壁", "新乡", "焦作", "濮阳", "许昌", "漯河", "三门峡", "南阳", "商丘", "信阳", "周口", "驻马店"]),
            ("河北", ["石家庄", "唐山", "秦皇岛", "邯郸", "邢台", "保定", "张家口", "承德", "沧州", "廊坊", "衡水"]),
            ("陕西", ["西安", "铜川", "宝鸡", "咸阳", "渭南", "延安", "汉中", "榆林", "安康", "商洛"]),
            ("江西", ["南昌", "景德镇", "萍乡", "九江", "新余", "鹰潭", "赣州", "吉安", "宜春", "抚州", "上饶"]),
            ("辽宁", ["沈阳", "大连", "鞍山", "抚顺", "本溪", "丹东", "锦州", "营口", "阜新", "辽阳", "盘锦", "铁岭", "朝阳", "葫芦岛"]),
            ("吉林", ["长春", "吉林", "四平", "辽源", "通化", "白山", "松原", "白城"]),
            ("黑龙江", ["哈尔滨", "齐齐哈尔", "鸡西", "鹤岗", "双鸭山", "大庆", "伊春", "佳木斯", "七台河", "牡丹江", "黑河", "绥化"]),
            ("山西", ["太原", "大同", "阳泉", "长治", "晋城", "朔州", "晋中", "运城", "忻州", "临汾", "吕梁"]),
            ("云南", ["昆明", "曲靖", "玉溪", "保山", "昭通", "丽江", "普洱", "临沧"]),
            ("贵州", ["贵阳", "六盘水", "遵义", "安顺", "毕节", "铜仁"]),
            ("广西", ["南宁", "柳州", "桂林", "梧州", "北海", "防城港", "钦州", "贵港", "玉林", "百色", "贺州", "河池", "来宾", "崇左"]),
            ("甘肃", ["兰州", "嘉峪关", "金昌", "白银", "天水", "武威", "张掖", "平凉", "酒泉", "庆阳", "定西", "陇南"]),
            ("海南", ["海口", "三亚", "三沙", "儋州"]),
            ("内蒙古", ["呼和浩特", "包头", "乌海", "赤峰", "通辽", "鄂尔多斯", "呼伦贝尔", "巴彦淖尔", "乌兰察布"]),
            ("新疆", ["乌鲁木齐", "克拉玛依", "吐鲁番", "哈密"]),
            ("宁夏", ["银川", "石嘴山", "吴忠", "固原", "中卫"]),
            ("青海", ["西宁", "海东"]),
            ("西藏", ["拉萨", "日喀则", "昌都", "林芝", "山南", "那曲"]),
            ("香港", ["香港"]),
            ("澳门", ["澳门"]),
            ("台湾", ["台北", "新北", "桃园", "台中", "台南", "高雄"])
        ]
        return raw.map { province, cityNames in
            let entries = cityNames.map { city in
                let suffixed = ["香港", "澳门", "台北", "新北", "桃园", "台中", "台南", "高雄"].contains(city)
                    ? city
                    : "\(city)市"
                return ComposeLocationCityEntry(province: province, city: city, displayLocation: suffixed)
            }
            return ComposeLocationProvinceGroup(province: province, cities: entries)
        }
    }()

    static let allCities: [ComposeLocationCityEntry] = allProvinces.flatMap(\.cities)
}

@MainActor
private final class ComposeErshouLocationFetcher: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<(Double, Double), Error>?
    private var timeoutTask: Task<Void, Never>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func fetchCurrentLocation() async throws -> (
        province: String,
        city: String,
        location: String,
        longLocation: String,
        country: String,
        lat: String,
        lon: String
    ) {
        let status = manager.authorizationStatus
        if status == .denied || status == .restricted {
            throw APIError.message("请在系统设置中开启定位权限，或直接在下方选择城市")
        }

        let (lat, lon): (Double, Double) = try await withCheckedThrowingContinuation { cont in
            self.continuation = cont
            self.timeoutTask?.cancel()
            self.timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(10))
                guard let self, let pending = self.continuation else { return }
                self.continuation = nil
                self.manager.stopUpdatingLocation()
                pending.resume(throwing: APIError.message("获取定位超时，请手动选择城市"))
            }
            if status == .notDetermined {
                self.manager.requestWhenInUseAuthorization()
            } else {
                self.manager.requestLocation()
            }
        }
        timeoutTask?.cancel()
        timeoutTask = nil

        let coordinateLocation = CLLocation(latitude: lat, longitude: lon)
        let geocoder = CLGeocoder()
        let placemarks = try await geocoder.reverseGeocodeLocation(
            coordinateLocation,
            preferredLocale: Locale(identifier: "zh_CN")
        )
        guard let mark = placemarks.first else {
            throw APIError.message("未能解析当前城市，请手动选择")
        }

        let rawCountry = (mark.country?.isEmpty == false) ? mark.country! : "中国"
        let rawProvince = Self.normalizeProvince(mark.administrativeArea ?? "")
        let rawLocality = (mark.locality?.isEmpty == false) ? mark.locality! : (mark.administrativeArea ?? "")
        let shortCity = Self.stripCitySuffix(rawLocality)
        let displayLocation = rawLocality.isEmpty ? shortCity : rawLocality

        var longParts: [String] = [rawCountry]
        if !rawLocality.isEmpty { longParts.append(rawLocality) }
        if let sub = mark.subLocality, !sub.isEmpty { longParts.append(sub) }
        if let street = mark.thoroughfare, !street.isEmpty { longParts.append(street) }

        return (
            province: rawProvince,
            city: shortCity,
            location: displayLocation,
            longLocation: longParts.joined(separator: " +"),
            country: rawCountry,
            lat: String(format: "%.6f", lat),
            lon: String(format: "%.6f", lon)
        )
    }

    private static func normalizeProvince(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in ["壮族自治区", "回族自治区", "维吾尔自治区", "特别行政区", "自治区", "省", "市"] {
            if s.hasSuffix(suffix), s.count > suffix.count {
                s = String(s.dropLast(suffix.count))
                break
            }
        }
        return s
    }

    private static func stripCitySuffix(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasSuffix("市"), s.count > 2 {
            return String(s.dropLast())
        }
        return s
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor [weak self] in
            guard let self, self.continuation != nil else { return }
            switch status {
            case .authorizedWhenInUse, .authorizedAlways:
                self.manager.requestLocation()
            case .denied, .restricted:
                if let pending = self.continuation {
                    self.continuation = nil
                    self.timeoutTask?.cancel()
                    pending.resume(throwing: APIError.message("未获得定位权限，请直接在下方选择城市"))
                }
            default:
                break
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        let lat = latest.coordinate.latitude
        let lon = latest.coordinate.longitude
        Task { @MainActor [weak self] in
            guard let self, let pending = self.continuation else { return }
            self.continuation = nil
            self.timeoutTask?.cancel()
            pending.resume(returning: (lat, lon))
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        let desc = error.localizedDescription
        Task { @MainActor [weak self] in
            guard let self, let pending = self.continuation else { return }
            self.continuation = nil
            self.timeoutTask?.cancel()
            pending.resume(throwing: APIError.message("定位失败（\(desc)），请手动选择城市"))
        }
    }
}

private struct ComposeErshouLocationPopover: View {
    @Bindable var viewModel: ComposeViewModel
    let appState: AppState
    let accentColor: Color
    var hasTopArrow: Bool = false
    var maxHeight: CGFloat = 276
    let onPicked: () -> Void

    @State private var keyword = ""
    @State private var selectedProvince: ComposeLocationProvinceGroup?
    @State private var isLocating = false
    @State private var locateError = ""
    @State private var locationFetcher = ComposeErshouLocationFetcher()

    private var trimmedKeyword: String {
        keyword.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredCities: [ComposeLocationCityEntry] {
        guard !trimmedKeyword.isEmpty else { return [] }
        let q = trimmedKeyword.lowercased()
        return ComposeLocationProvinceGroup.allCities.filter {
            $0.city.lowercased().contains(q)
                || $0.province.lowercased().contains(q)
                || $0.displayLocation.lowercased().contains(q)
        }
    }

    private func applyCity(_ entry: ComposeLocationCityEntry) {
        viewModel.ershouProvince = entry.province
        viewModel.ershouCity = entry.city
        viewModel.ershouLocation = entry.displayLocation
        viewModel.ershouLocationCity = entry.displayLocation
        viewModel.ershouLocationCountry = "中国"
        if entry.province == entry.city {
            viewModel.ershouLongLocation = "中国 +\(entry.displayLocation)"
        } else {
            viewModel.ershouLongLocation = "中国 +\(entry.province) +\(entry.displayLocation)"
        }
        viewModel.ershouLatitude = "0.0"
        viewModel.ershouLongitude = "0.0"
        onPicked()
    }

    private func locateNow() async {
        guard !isLocating else { return }
        isLocating = true
        locateError = ""
        defer { isLocating = false }
        do {
            let result = try await locationFetcher.fetchCurrentLocation()
            viewModel.ershouProvince = result.province
            viewModel.ershouCity = result.city
            viewModel.ershouLocation = result.location
            viewModel.ershouLocationCity = result.location
            viewModel.ershouLongLocation = result.longLocation
            viewModel.ershouLocationCountry = result.country
            viewModel.ershouLatitude = result.lat
            viewModel.ershouLongitude = result.lon
            onPicked()
        } catch {
            let msg = error.localizedDescription
            locateError = msg
            appState.showToast(msg)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ComposePopoverSearchField(
                prompt: "搜索省份或城市…",
                text: $keyword,
                accentColor: accentColor,
                topPadding: hasTopArrow ? 18 : 12
            )

            ScrollView {
                LazyVStack(spacing: 6) {
                    Button {
                        Task { await locateNow() }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "location.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(accentColor)
                            Text(isLocating ? "正在获取当前定位…" : "使用当前定位")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(accentColor)
                            Spacer()
                            if isLocating {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                        .padding(10)
                        .background(accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(isLocating)

                    if !locateError.isEmpty {
                        Text(locateError)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                    }

                    if !trimmedKeyword.isEmpty {
                        if filteredCities.isEmpty {
                            Text("未找到匹配城市")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 24)
                        } else {
                            ForEach(filteredCities) { entry in
                                let isPicked = viewModel.ershouCity == entry.city && viewModel.ershouProvince == entry.province
                                Button {
                                    applyCity(entry)
                                } label: {
                                    HStack {
                                        Text(entry.province == entry.city ? entry.displayLocation : "\(entry.province) · \(entry.displayLocation)")
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(isPicked ? accentColor : Color.primary)
                                        Spacer()
                                        if isPicked {
                                            Image(systemName: "checkmark")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(accentColor)
                                        }
                                    }
                                    .padding(10)
                                    .background(
                                        isPicked ? accentColor.opacity(0.16) : Color(.tertiarySystemFill),
                                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    } else if let province = selectedProvince {
                        Button("← 返回省份列表") {
                            withAnimation(.snappy(duration: 0.18)) {
                                selectedProvince = nil
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accentColor)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)

                        ForEach(province.cities) { entry in
                            let isPicked = viewModel.ershouCity == entry.city && viewModel.ershouProvince == entry.province
                            Button {
                                applyCity(entry)
                            } label: {
                                HStack {
                                    Text(entry.displayLocation)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(isPicked ? accentColor : Color.primary)
                                    Spacer()
                                    if isPicked {
                                        Image(systemName: "checkmark")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(accentColor)
                                    }
                                }
                                .padding(10)
                                .background(
                                    isPicked ? accentColor.opacity(0.16) : Color(.tertiarySystemFill),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    } else {
                        ForEach(ComposeLocationProvinceGroup.allProvinces) { group in
                            let isCurrentProvince = viewModel.ershouProvince == group.province
                            Button {
                                if group.cities.count == 1, let only = group.cities.first {
                                    applyCity(only)
                                } else {
                                    withAnimation(.snappy(duration: 0.18)) {
                                        selectedProvince = group
                                    }
                                }
                            } label: {
                                HStack {
                                    Text(group.province)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(isCurrentProvince ? accentColor : Color.primary)
                                    Spacer()
                                    if group.cities.count > 1 {
                                        Image(systemName: "chevron.right")
                                            .font(.caption)
                                            .foregroundStyle(isCurrentProvince ? accentColor : Color.secondary)
                                    } else if isCurrentProvince {
                                        Image(systemName: "checkmark")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(accentColor)
                                    }
                                }
                                .padding(10)
                                .background(
                                    isCurrentProvince ? accentColor.opacity(0.16) : Color(.tertiarySystemFill),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
            .scrollEdgeEffectHidden(true)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 300, height: maxHeight, alignment: .top)
        .tint(accentColor)
    }
}

private struct ComposeErshouAgreementSheet: View {
    let info: SecondHandAgreementInfo
    let accentColor: Color
    let isSubmitting: Bool
    let onCancel: () -> Void
    let onAgreeAndContinue: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(info.content)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .lineSpacing(4)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if let dest = URL(string: info.url),
                       !info.url.isEmpty,
                       info.url != "https://www.coolapk.com" {
                        Link(destination: dest) {
                            Label("查看协议原文", systemImage: "safari")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(accentColor)
                        }
                    }
                }
                .padding(16)
            }
            .navigationTitle(info.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onCancel)
                        .disabled(isSubmitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        onAgreeAndContinue()
                    } label: {
                        if isSubmitting {
                            ProgressView()
                        } else {
                            Text("同意并发布")
                                .fontWeight(.semibold)
                        }
                    }
                    .disabled(isSubmitting)
                }
            }
        }
        .tint(accentColor)
    }
}
