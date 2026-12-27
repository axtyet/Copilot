import SwiftUI
import Combine

/// 「推荐」独立页面：全源搜索推荐 + 高清封面补全 + 沉浸式轮播。
/// 所有计算都在本机完成；未授权个性化时自动降级为全源热门推荐。
struct RecommendedBooksPage: View {
    @ObservedObject var viewModel: RecommendationFeedViewModel
    let onSelectBook: (SearchBookItem) -> Void
    /// 由抽屉/独立入口进入时提供返回动作，顶栏显示原生液态玻璃返回键；
    /// 作为底部 Dock 标签进入时为 nil，与其余标签行为一致不显示返回键。
    var onExit: (() -> Void)? = nil
    var bottomSafeAreaInset: CGFloat = 0
    var topContentInset: CGFloat = 0

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 用书籍 id 记住当前轮播项：结果重排 / 封面补全后不会因为下标错位而跳动。
    @State private var heroID: String?

    private let heroTimer = Timer.publish(every: 4.5, on: .main, in: .common).autoconnect()
    private var accent: Color { DiscoverAppearanceKind.active.accent }
    private var heroItems: [RecommendedBook] { Array(viewModel.feed.prefix(5)) }
    private var currentHero: RecommendedBook? {
        if let heroID, let matched = heroItems.first(where: { $0.id == heroID }) { return matched }
        return heroItems.first
    }
    private var currentHeroIndex: Int {
        guard let currentHero else { return 0 }
        return heroItems.firstIndex(where: { $0.id == currentHero.id }) ?? 0
    }

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            ZStack(alignment: .top) {
                pageBackground
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        header
                        if !viewModel.hasSeenConsent {
                            consentCard
                                .padding(.horizontal, 16)
                                .padding(.top, 12)
                        }
                        filterBar
                            .reservesHomeSwipe()
                            .padding(.horizontal, 16)
                            .padding(.top, 12)
                        content
                    }
                    .frame(width: width, alignment: .leading)
                    // 宿主原生标签页已给安全区，ScrollView 自身也会避开 safeArea；
                    // 这里再叠加 topContentInset 会造成约双倍顶部留白，故只保留底部避让。
                    .padding(.bottom, bottomSafeAreaInset + 104)
                }
                .frame(width: width, height: max(1, proxy.size.height))
            }
            .frame(width: width, height: max(1, proxy.size.height))
            .onAppear { viewModel.logViewport(width: width, height: proxy.size.height, topInset: topContentInset) }
            .onChangeCompat(of: width) { newWidth in
                viewModel.logViewport(width: newWidth, height: proxy.size.height, topInset: topContentInset)
            }
        }
        .accessibilityIdentifier("recommendations.page")
        .task { viewModel.onAppear() }
        .onReceive(heroTimer) { _ in advanceHeroIfNeeded() }
        .onChangeCompat(of: heroItems.first?.id) { _ in
            // 换一批 / 重新搜索后把轮播定位到新的第一本。
            if let current = heroID, heroItems.contains(where: { $0.id == current }) { return }
            heroID = heroItems.first?.id
        }
    }

    // MARK: - 背景（当前轮播封面的高清模糊延伸）

    private var pageBackground: some View {
        ZStack {
            Color(.systemGroupedBackground)
            if let cover = RecommendationCoverURL.upscale(currentHero?.item.cover), let url = URL(string: cover) {
                AsyncImage(url: url) { phase in
                    if case .success(let image) = phase {
                        image.resizable().scaledToFill()
                    } else {
                        Color.clear
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .blur(radius: 64)
                .opacity(colorScheme == .dark ? 0.55 : 0.30)
                .animation(.easeInOut(duration: 0.9), value: currentHero?.id)
            }
            LinearGradient(
                colors: [
                    Color.black.opacity(colorScheme == .dark ? 0.32 : 0.12),
                    Color.clear
                ],
                startPoint: .top,
                endPoint: .center
            )
        }
        .ignoresSafeArea()
    }

    // MARK: - 顶栏

    private var header: some View {
        HomeDockHeader(
            title: String(localized: "home.mode.recommend", defaultValue: "推荐"),
            subtitle: subtitleText,
            prioritizesSingleLineTitle: true,
            backAction: onExit,
            backAccessibilityIdentifier: "recommendations.back"
        ) {
            recommendationHeaderTrailing
        }
    }

    private var recommendationHeaderTrailing: some View {
        AppGlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                if viewModel.enabled {
                    Button {
                        viewModel.clearProfile()
                    } label: {
                        Label(String(localized: "清除画像"), systemImage: "trash.slash")
                            .appChromeFont(size: 12.5, weight: .medium)
                            .foregroundStyle(InkPaper.primaryText)
                            .lineLimit(1)
                            .padding(.horizontal, 12)
                            .frame(height: homeDockHeaderRowHeight)
                            .homeHeaderGlassCapsule(interactive: true)
                            .appControlTarget()
                    }
                    .buttonStyle(AppPressableButtonStyle())
                    .accessibilityIdentifier("recommendations.clearProfile")
                } else if viewModel.hasSeenConsent {
                    Button {
                        viewModel.enablePersonalization()
                    } label: {
                        Text(String(localized: "开启个性化"))
                            .appChromeFont(size: 12.5, weight: .medium)
                            .foregroundStyle(InkPaper.primaryText)
                            .lineLimit(1)
                            .padding(.horizontal, 12)
                            .frame(height: homeDockHeaderRowHeight)
                            .homeHeaderGlassCapsule(interactive: true)
                            .appControlTarget()
                    }
                    .buttonStyle(AppPressableButtonStyle())
                }
                Button {
                    AppHaptics.selection()
                    viewModel.nextBatch()
                } label: {
                    HomeDockHeaderCircleIcon(
                        systemImage: "arrow.clockwise",
                        fontSize: 15,
                        weight: .semibold
                    )
                }
                .buttonStyle(AppPressableButtonStyle())
                .accessibilityLabel(Text(String(localized: "换一批")))
                .accessibilityIdentifier("recommendations.shuffle")
            }
        }
        .reservesHomeSwipe()
    }

    private var subtitleText: String {
        if viewModel.enabled, viewModel.profile != nil {
            return String(localized: "全源搜索 · 基于本机阅读画像 · 不上传记录")
        }
        return String(localized: "全源搜索 · 热门推荐 · 不上传记录")
    }

    // MARK: - 首次明示授权

    private var consentCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(String(localized: "个性化推荐 · 隐私说明"), systemImage: "hand.raised.fill")
                .font(.headline)
            Text("开启后，仅在本机根据阅读、听书与漫画时长生成题材偏好，作为关键词在你的全部书源中搜索推荐，不上传书名、阅读记录或任何正文。可随时关闭并一键清除画像；关闭后展示全源热门推荐。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button(String(localized: "开启个性化推荐")) {
                    AppHaptics.selection()
                    viewModel.enablePersonalization()
                }
                .buttonStyle(.borderedProminent)

                Button(String(localized: "暂不开启")) {
                    viewModel.declinePersonalization()
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - 类别筛选（常驻：任何类别下都能随时切换）

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(RecommendationMediaFilter.allCases) { filter in
                    Button {
                        AppHaptics.selection()
                        viewModel.mediaFilter = filter
                    } label: {
                        Text(filter.rawValue)
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 13)
                            .padding(.vertical, 6)
                            .background(
                                Capsule().fill(viewModel.mediaFilter == filter
                                    ? accent.opacity(0.20)
                                    : Color(.secondarySystemBackground))
                            )
                            .foregroundStyle(viewModel.mediaFilter == filter ? accent : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("recommendations.filter.\(filter.rawValue)")
                }
            }
        }
    }

    // MARK: - 主体内容

    @ViewBuilder
    private var content: some View {
        if viewModel.feed.isEmpty {
            if viewModel.isWorking {
                loadingSkeleton.padding(.top, 14)
            } else {
                emptyState.padding(.top, 40)
            }
        } else {
            heroSection
                .reservesHomeSwipe()
            heroDots.padding(.top, 8)
            if !viewModel.activeKeywords.isEmpty {
                keywordRow.padding(.horizontal, 16).padding(.top, 10)
            }
            if let error = viewModel.lastError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
            }
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(viewModel.feed) { entry in
                    recommendationRow(entry)
                }
            }
            .padding(.top, 6)
        }
    }

    private var keywordRow: some View {
        HStack(spacing: 6) {
            ForEach(Array(viewModel.activeKeywords.prefix(3).enumerated()), id: \.offset) { _, keyword in
                Text("「\(keyword)」")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    // MARK: - 轮播（固定尺寸卡片 + 按 id 定位，封面补全 / 重排都不会错位）

    @ViewBuilder
    private var heroSection: some View {
        ZStack {
            if let entry = currentHero {
                heroCard(entry)
                    .id(entry.id)
                    .transition(.asymmetric(
                        insertion: .move(edge: .trailing).combined(with: .opacity),
                        removal: .move(edge: .leading).combined(with: .opacity)
                    ))
            }
        }
        .frame(height: 312)
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    if value.translation.width < -36 {
                        stepHero(by: 1)
                    } else if value.translation.width > 36 {
                        stepHero(by: -1)
                    }
                }
        )
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.42), value: currentHero?.id)
    }

    private func heroCard(_ entry: RecommendedBook) -> some View {
        let pending = isCoverPending(entry)
        return HStack(alignment: .center, spacing: 16) {
            ScrapeCoverView(
                urlString: entry.item.cover,
                width: 132,
                height: 188,
                cornerRadius: 16,
                isScraping: pending,
                accent: accent
            )
            .shadow(color: .black.opacity(0.35), radius: 16, x: 0, y: 10)

            VStack(alignment: .leading, spacing: 7) {
                mediaBadge(entry.mediaKind)
                Text(entry.item.bookName)
                    .font(.title3.bold())
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                    .foregroundStyle(Color.white)
                if let author = entry.item.author, !author.isEmpty {
                    Text(author)
                        .font(.subheadline)
                        .foregroundStyle(Color.white.opacity(0.86))
                        .lineLimit(1)
                }
                Label(entry.reason, systemImage: "sparkles")
                    .font(.caption)
                    .foregroundStyle(Color(red: 1.0, green: 0.89, blue: 0.72))
                    .lineLimit(2)
                if let category = entry.item.category, !category.isEmpty {
                    Text(category)
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.72))
                        .lineLimit(1)
                }
                if let desc = entry.item.desc, !desc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(desc)
                        .font(.caption)
                        .foregroundStyle(Color.white.opacity(0.84))
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Spacer(minLength: 4)
                HStack(spacing: 8) {
                    Button {
                        AppHaptics.selection()
                        onSelectBook(entry.item)
                    } label: {
                        Label(String(localized: "查看详情"), systemImage: "book")
                            .font(.footnote.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(accent))
                            .foregroundStyle(Color.white)
                    }
                    .buttonStyle(.plain)

                    if !pending {
                        Text(String(localized: "高清封面"))
                            .font(.caption2)
                            .foregroundStyle(Color.white.opacity(0.78))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 300)
    }

    private var heroDots: some View {
        HStack(spacing: 6) {
            ForEach(Array(heroItems.enumerated()), id: \.element.id) { index, entry in
                Capsule()
                    .fill(index == currentHeroIndex ? accent : Color.secondary.opacity(0.35))
                    .frame(width: index == currentHeroIndex ? 18 : 6, height: 6)
                    .animation(.easeInOut(duration: 0.25), value: currentHeroIndex)
                    .onTapGesture {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.42)) {
                            heroID = entry.id
                        }
                    }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func isCoverPending(_ entry: RecommendedBook) -> Bool {
        viewModel.isWorking && !viewModel.scrapedIDs.contains(entry.id)
    }

    private func advanceHeroIfNeeded() {
        guard !reduceMotion, heroItems.count > 1 else { return }
        stepHero(by: 1)
    }

    private func stepHero(by delta: Int) {
        guard heroItems.count > 1 else { return }
        let next = (currentHeroIndex + delta + heroItems.count) % heroItems.count
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.42)) {
            heroID = heroItems[next].id
        }
    }

    // MARK: - 列表行

    private func recommendationRow(_ entry: RecommendedBook) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                AppHaptics.selection()
                onSelectBook(entry.item)
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    ScrapeCoverView(
                        urlString: entry.item.cover,
                        width: 56,
                        height: 78,
                        cornerRadius: 8,
                        isScraping: isCoverPending(entry),
                        accent: accent
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(entry.item.bookName)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                            mediaBadge(entry.mediaKind)
                        }
                        if let author = entry.item.author, !author.isEmpty {
                            Text(author)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Label(entry.reason, systemImage: "sparkles")
                            .font(.caption)
                            .foregroundStyle(accent)
                            .lineLimit(1)
                        if let desc = entry.item.desc, !desc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(desc)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Text(entry.item.sourceName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button {
                    viewModel.dismiss(entry)
                } label: {
                    Label(String(localized: "不感兴趣"), systemImage: "xmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("recommendations.dismiss")
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
        }
    }

    private func mediaBadge(_ kind: RecommendationMediaKind) -> some View {
        Label(RecommendationMediaResolver.label(kind), systemImage: RecommendationMediaResolver.symbol(kind))
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(accent.opacity(0.16)))
            .foregroundStyle(accent)
    }

    // MARK: - 加载骨架 / 空态

    private var loadingSkeleton: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: 16) {
                RecommendationShimmerBlock(cornerRadius: 16)
                    .frame(width: 132, height: 188)
                VStack(alignment: .leading, spacing: 10) {
                    RecommendationShimmerBlock(cornerRadius: 6).frame(width: 60, height: 18)
                    RecommendationShimmerBlock(cornerRadius: 6).frame(height: 22)
                    RecommendationShimmerBlock(cornerRadius: 6).frame(width: 120, height: 14)
                    RecommendationShimmerBlock(cornerRadius: 6).frame(height: 14)
                    RecommendationShimmerBlock(cornerRadius: 14).frame(width: 108, height: 32)
                }
            }
            .padding(.horizontal, 16)
            if !viewModel.statusText.isEmpty {
                Text(viewModel.statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
            }
            ForEach(0..<4, id: \.self) { _ in
                HStack(alignment: .top, spacing: 12) {
                    RecommendationShimmerBlock(cornerRadius: 8).frame(width: 56, height: 78)
                    VStack(alignment: .leading, spacing: 8) {
                        RecommendationShimmerBlock(cornerRadius: 6).frame(height: 16)
                        RecommendationShimmerBlock(cornerRadius: 6).frame(width: 100, height: 12)
                        RecommendationShimmerBlock(cornerRadius: 6).frame(width: 160, height: 12)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: viewModel.mediaFilter == .all ? "sparkles" : "line.3.horizontal.decrease.circle")
                .font(.system(size: 34))
                .foregroundStyle(accent)
            Text(emptyTitle)
                .font(.headline)
            Text(emptySubtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            HStack(spacing: 10) {
                if viewModel.mediaFilter != .all {
                    Button(String(localized: "查看全部推荐")) {
                        viewModel.mediaFilter = .all
                    }
                    .buttonStyle(.borderedProminent)
                }
                if viewModel.mediaFilter == .all {
                    Button(String(localized: "重新搜索")) {
                        viewModel.refresh()
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button(String(localized: "重新搜索")) {
                        viewModel.refresh()
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var emptyTitle: String {
        if viewModel.mediaFilter != .all {
            return String(localized: "「\(viewModel.mediaFilter.rawValue)」暂时没有推荐")
        }
        return String(localized: "还没有可推荐的书籍")
    }

    private var emptySubtitle: String {
        if viewModel.mediaFilter != .all {
            return String(localized: "可以点上方其他类别切换，或查看全部推荐。")
        }
        return String(localized: "请先导入并启用书源，推荐会在全部书源中搜索候选。")
    }
}

/// 封面视图：高清封面未到位时显示主题渐变占位；到位后淡入落定并显示 HD 角标。
private struct ScrapeCoverView: View {
    let urlString: String?
    let width: CGFloat
    let height: CGFloat
    let cornerRadius: CGFloat
    let isScraping: Bool
    let accent: Color

    var body: some View {
        let resolved = RecommendationCoverURL.upscale(urlString)
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [accent.opacity(0.38), accent.opacity(0.12)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            if let resolved, let url = URL(string: resolved) {
                AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.55))) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFill()
                            .transition(.opacity.combined(with: .scale(scale: 1.04)))
                    default:
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(alignment: .topTrailing) {
            if !isScraping, resolved != nil {
                Text("HD")
                    .font(.system(size: 8, weight: .heavy))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.black.opacity(0.45)))
                    .foregroundStyle(Color(red: 1.0, green: 0.91, blue: 0.76))
                    .padding(5)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if isScraping {
                Image(systemName: "sparkles")
                    .font(.system(size: 9, weight: .semibold))
                    .padding(5)
                    .background(Circle().fill(.ultraThinMaterial))
                    .padding(4)
            }
        }
    }

    private var placeholder: some View {
        ZStack {
            if isScraping {
                RecommendationShimmerBlock(cornerRadius: 0)
            }
            Image(systemName: "book.closed.fill")
                .font(.system(size: min(width, height) * 0.28))
                .foregroundStyle(.white.opacity(0.5))
        }
    }
}

/// 简单呼吸微光占位块：加载与封面补全中的统一视觉。
private struct RecommendationShimmerBlock: View {
    var cornerRadius: CGFloat = 8
    @State private var dim = false

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color.secondary.opacity(dim ? 0.16 : 0.30))
            .onAppear {
                withAnimation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true)) {
                    dim = true
                }
            }
    }
}
