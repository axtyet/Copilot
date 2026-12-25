import CoolapkKit
import SwiftUI
import UIKit

public enum PartitionWidgetSize: String, CaseIterable, Codable, Identifiable, Sendable {
    case s1x1 = "1x1"
    case s2x1 = "2x1"
    case s2x2 = "2x2"
    case s4x2 = "4x2"

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        switch raw {
        case "1x1": self = .s1x1
        case "2x1": self = .s2x1
        case "2x2", "1x2": self = .s2x2
        case "4x2": self = .s4x2
        default: self = .s2x1
        }
    }

    public var columnSpan: Int {
        switch self {
        case .s1x1: return 1
        case .s2x1, .s2x2: return 2
        case .s4x2: return 4
        }
    }

    public var rowSpan: Int {
        switch self {
        case .s1x1, .s2x1: return 1
        case .s2x2, .s4x2: return 2
        }
    }

    public var displayName: String {
        switch self {
        case .s1x1: return "1×1 圆形图标"
        case .s2x1: return "2×1 胶囊"
        case .s2x2: return "2×2 方形"
        case .s4x2: return "4×2 宽卡片"
        }
    }
}

private struct PlacedPartitionWidget: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var size: PartitionWidgetSize
}

private enum PartitionWidgetCategory: String, CaseIterable, Identifiable {
    case partitions = "分区与发现"
    case homeChannels = "首页与云端频道"
    case myContent = "我的内容"

    var id: String { rawValue }
}

private enum PartitionWidgetAction: Sendable {
    case route(@Sendable (String) -> AppRoute)
    case rawLink(String, String)
    case homeTab(HomeDisplayTab)
}

private struct PartitionWidgetDefinition: Identifiable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let systemImage: String
    let category: PartitionWidgetCategory
    let defaultSize: PartitionWidgetSize
    let action: PartitionWidgetAction
}

public struct PartitionHubView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.zoomNamespace) private var zoomNamespace

    @State private var placedWidgets: [PlacedPartitionWidget] = Self.loadSavedWidgets()
    @State private var isEditing = false
    @State private var showAddWidgetSheet = false
    @State private var lastLongPressEditAt: Date = .distantPast

    // Fixed-coordinate-space long-press + drag reorder state
    @State private var draggingWidgetID: String?
    @State private var dragOriginFrame: CGRect?
    @State private var dragTranslation: CGSize = .zero
    @State private var lastSwapTime: Date = .distantPast

    // Fixed-coordinate-space continuous drag resize state
    @State private var resizingWidgetID: String?
    @State private var resizeOriginSize: CGSize?
    @State private var liveResizeSize: CGSize?
    @State private var lastResizeSnapTime: Date = .distantPast

    @State private var gridWidth: CGFloat = 0
    @State private var isGridReady = false

    private static let storageKey = "c001apk.partitionWidgets.v2"
    private static let gridSpaceName = "partitionGridCoordinateSpace"

    public init() {}

    private static let defaultWidgets: [PlacedPartitionWidget] = [
        PlacedPartitionWidget(id: "dig-lib", size: .s2x2),
        PlacedPartitionWidget(id: "com-headline", size: .s1x1),
        PlacedPartitionWidget(id: "com-rank", size: .s1x1),
        PlacedPartitionWidget(id: "com-coolpic", size: .s2x1),
        PlacedPartitionWidget(id: "dig-home", size: .s2x1),
        PlacedPartitionWidget(id: "dig-review", size: .s2x1),
        PlacedPartitionWidget(id: "com-topic", size: .s4x2),
        PlacedPartitionWidget(id: "act-apps", size: .s1x1),
        PlacedPartitionWidget(id: "act-games", size: .s1x1),
        PlacedPartitionWidget(id: "my-favorites", size: .s1x1),
        PlacedPartitionWidget(id: "my-history", size: .s1x1)
    ]

    private static func loadSavedWidgets() -> [PlacedPartitionWidget] {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([PlacedPartitionWidget].self, from: data),
              !decoded.isEmpty else {
            return defaultWidgets
        }
        return decoded
    }

    private func persistWidgets(_ items: [PlacedPartitionWidget]) {
        guard let data = try? JSONEncoder().encode(items) else { return }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }

    private var catalog: [PartitionWidgetDefinition] {
        var items: [PartitionWidgetDefinition] = [
            // 原分区入口
            PartitionWidgetDefinition(id: "dig-lib", title: "数码分类库", subtitle: "品牌与机型大全", systemImage: "cpu", category: .partitions, defaultSize: .s2x2, action: .route { .productCategoryBrowser(transitionID: $0) }),
            PartitionWidgetDefinition(id: "dig-home", title: "数码广场", subtitle: "热门新机与到手价", systemImage: "iphone.gen3", category: .partitions, defaultSize: .s2x1, action: .rawLink("#/page?url=V10_DIGITAL_HOME&title=数码", "数码广场")),
            PartitionWidgetDefinition(id: "dig-review", title: "评测专区", subtitle: "深度开箱与横评", systemImage: "checkmark.seal", category: .partitions, defaultSize: .s2x1, action: .rawLink("#/board/数码测评", "评测专区")),
            PartitionWidgetDefinition(id: "dig-ershou", title: "好物推荐", subtitle: "精选好物与闲置", systemImage: "tag", category: .partitions, defaultSize: .s2x1, action: .rawLink("#/page?url=V11_FIND_GOOD_GOODS_HOME&title=好物推荐", "好物推荐")),
            PartitionWidgetDefinition(id: "com-headline", title: "头条快讯", subtitle: "每日科技资讯", systemImage: "newspaper", category: .partitions, defaultSize: .s1x1, action: .rawLink("/main/headline", "头条快讯")),
            PartitionWidgetDefinition(id: "com-rank", title: "酷安热榜", subtitle: "全站高能风向标", systemImage: "flame", category: .partitions, defaultSize: .s1x1, action: .rawLink("#/page?url=V9_HOME_TAB_RANKING&title=热榜", "酷安热榜")),
            PartitionWidgetDefinition(id: "com-dyh", title: "看看号", subtitle: "图文专栏与订阅", systemImage: "doc.richtext", category: .partitions, defaultSize: .s1x1, action: .rawLink("/user/dyhSubscribe", "看看号")),
            PartitionWidgetDefinition(id: "com-qa", title: "问答社区", subtitle: "购机求助互助", systemImage: "questionmark.bubble", category: .partitions, defaultSize: .s1x1, action: .rawLink("#/page?url=V9_HOME_TAB_WENDA&title=问答", "问答社区")),
            PartitionWidgetDefinition(id: "com-coolpic", title: "酷图精选", subtitle: "壁纸与摄影作品", systemImage: "photo.on.rectangle.angled", category: .partitions, defaultSize: .s2x1, action: .route { .coolpic(tag: "全部", transitionID: $0) }),
            PartitionWidgetDefinition(id: "com-topic", title: "话题广场", subtitle: "全站兴趣圈子与讨论", systemImage: "number.circle", category: .partitions, defaultSize: .s4x2, action: .rawLink("#/page?url=V11_VERTICAL_TOPIC&title=话题广场", "话题广场")),
            PartitionWidgetDefinition(id: "act-goods", title: "好物榜单", subtitle: "真实买点推荐", systemImage: "bag", category: .partitions, defaultSize: .s1x1, action: .rawLink("#/page?url=V11_FIND_GOODS&title=好物", "好物")),
            PartitionWidgetDefinition(id: "act-events", title: "酷友圈活动", subtitle: "众测与有奖话题", systemImage: "flag.2.crossed", category: .partitions, defaultSize: .s1x1, action: .rawLink("/v6/event/list", "酷友圈活动")),
            PartitionWidgetDefinition(id: "act-apps", title: "应用中心", subtitle: "精品应用排行", systemImage: "app.badge.checkmark", category: .partitions, defaultSize: .s1x1, action: .rawLink("/v6/apk/index?apkType=1", "应用中心")),
            PartitionWidgetDefinition(id: "act-albums", title: "应用集", subtitle: "酷友精选合集", systemImage: "square.stack.3d.down.right", category: .partitions, defaultSize: .s1x1, action: .rawLink("/v6/album/list", "应用集")),
            PartitionWidgetDefinition(id: "act-games", title: "游戏中心", subtitle: "热门新游与独立游", systemImage: "gamecontroller", category: .partitions, defaultSize: .s1x1, action: .rawLink("/v6/apk/index?apkType=2", "游戏中心")),
            PartitionWidgetDefinition(id: "tool-filter", title: "内容与关键词过滤", subtitle: "屏蔽词与黑名单", systemImage: "line.3.horizontal.decrease.circle", category: .partitions, defaultSize: .s2x1, action: .route { .contentFilterSettings(transitionID: $0) }),

            // 我的内容全部入口
            PartitionWidgetDefinition(id: "my-follow", title: "我的关注", subtitle: "动态与板块", systemImage: "person.2", category: .myContent, defaultSize: .s2x1, action: .route { .followFeed(transitionID: $0) }),
            PartitionWidgetDefinition(id: "my-favorites", title: "我的收藏", subtitle: "本地与云端收藏夹", systemImage: "star", category: .myContent, defaultSize: .s1x1, action: .route { .favorites(transitionID: $0) }),
            PartitionWidgetDefinition(id: "my-history", title: "浏览历史", subtitle: "跨设备浏览足迹", systemImage: "clock", category: .myContent, defaultSize: .s1x1, action: .route { .history(transitionID: $0) }),
            PartitionWidgetDefinition(id: "my-localfollow", title: appState.accounts.isLoggedIn ? "悄悄关注" : "本机关注", subtitle: "\(appState.localFollow.users.count) 位关注对象", systemImage: "person.badge.shield.checkmark", category: .myContent, defaultSize: .s2x1, action: .route { .localFollowList(transitionID: $0) }),
            PartitionWidgetDefinition(id: "my-visits", title: "我的常去", subtitle: "最近常逛板块", systemImage: "location", category: .myContent, defaultSize: .s1x1, action: .route { .myRecentVisits(transitionID: $0) }),
            PartitionWidgetDefinition(id: "my-likes", title: "我的赞", subtitle: "赞过的动态", systemImage: "hand.thumbsup", category: .myContent, defaultSize: .s1x1, action: .route { .myLikes(transitionID: $0) }),
            PartitionWidgetDefinition(id: "my-replies", title: "我的回复", subtitle: "评论与互动", systemImage: "bubble.left.and.bubble.right", category: .myContent, defaultSize: .s1x1, action: .route { .myReplies(transitionID: $0) })
        ]

        // 首页全部频道（含云端同步频道）
        for dTab in appState.settings.homeTabConfig.allDisplayTabs {
            switch dTab {
            case let .builtin(tab):
                let id = "home-tab-\(tab.rawValue)"
                items.append(PartitionWidgetDefinition(
                    id: id,
                    title: tab.label,
                    subtitle: "首页频道",
                    systemImage: Self.icon(for: tab),
                    category: .homeChannels,
                    defaultSize: .s1x1,
                    action: Self.action(for: tab, displayTab: dTab)
                ))
            case let .server(sTab):
                let id = "home-srv-\(sTab.id)"
                items.append(PartitionWidgetDefinition(
                    id: id,
                    title: sTab.title,
                    subtitle: "云端频道",
                    systemImage: "sparkles",
                    category: .homeChannels,
                    defaultSize: .s2x1,
                    action: .rawLink(sTab.url, sTab.title)
                ))
            }
        }

        return items
    }

    private var catalogByID: [String: PartitionWidgetDefinition] {
        Dictionary(uniqueKeysWithValues: catalog.map { ($0.id, $0) })
    }

    public var body: some View {
        let map = catalogByID
        let visiblePlaced = placedWidgets.filter { map[$0.id] != nil }

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if visiblePlaced.isEmpty {
                    ContentUnavailableView {
                        Label("暂无小组件", systemImage: "square.grid.2x2")
                    } description: {
                        Text("点击右上角“添加”可自由添加分区、首页频道或我的内容小组件。")
                    } actions: {
                        Button("恢复默认布局") {
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                                placedWidgets = Self.defaultWidgets
                                persistWidgets(placedWidgets)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(.top, 80)
                } else {
                    widgetGrid(placed: visiblePlaced, catalogByID: map)
                        .padding(.horizontal, 22)
                        .padding(.top, 16)
                        .padding(.bottom, 28)
                }
            }
        }
        .scrollDisabled(draggingWidgetID != nil || resizingWidgetID != nil)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .c001PageBackground()
        .navigationTitle("分区")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showAddWidgetSheet = true
                } label: {
                    Label("添加小组件", systemImage: "plus")
                }
                .accessibilityLabel("添加小组件")

                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        isEditing.toggle()
                        if !isEditing {
                            resetInteractionState()
                        }
                    }
                } label: {
                    if isEditing {
                        Label("完成", systemImage: "checkmark")
                    } else {
                        Label("编辑", systemImage: "slider.horizontal.3")
                    }
                }
                .accessibilityLabel(isEditing ? "完成编辑" : "编辑小组件")
            }
        }
        .sheet(isPresented: $showAddWidgetSheet) {
            PartitionWidgetPickerSheet(
                catalog: catalog,
                placedIDs: Set(placedWidgets.map(\.id)),
                onAdd: { def in
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                        if !placedWidgets.contains(where: { $0.id == def.id }) {
                            placedWidgets.append(PlacedPartitionWidget(id: def.id, size: def.defaultSize))
                            persistWidgets(placedWidgets)
                        }
                    }
                },
                onRemove: { id in
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        placedWidgets.removeAll { $0.id == id }
                        persistWidgets(placedWidgets)
                    }
                },
                onResetDefault: {
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                        placedWidgets = Self.defaultWidgets
                        persistWidgets(placedWidgets)
                    }
                }
            )
        }
    }

    private func resetInteractionState() {
        draggingWidgetID = nil
        dragOriginFrame = nil
        dragTranslation = .zero
        resizingWidgetID = nil
        resizeOriginSize = nil
        liveResizeSize = nil
    }

    @ViewBuilder
    private func widgetGrid(
        placed: [PlacedPartitionWidget],
        catalogByID: [String: PartitionWidgetDefinition]
    ) -> some View {
        let spacing: CGFloat = 18
        let effectiveWidth = max(260, gridWidth)
        let layout = Self.computeGridLayout(
            items: placed,
            totalWidth: effectiveWidth,
            spacing: spacing
        )

        ZStack(alignment: .topLeading) {
            if gridWidth > 0 {
            ForEach(placed) { item in
                if let def = catalogByID[item.id], let frame = layout.frames[item.id] {
                    let isDragging = (draggingWidgetID == item.id)
                    let isResizing = (resizingWidgetID == item.id)
                    let activeOrigin = isDragging ? (dragOriginFrame ?? frame) : frame
                    let activeSize = (isResizing ? liveResizeSize : nil) ?? frame.size
                    let displayMode = isResizing
                        ? Self.snappedSize(for: activeSize, unitSize: layout.unitSize, spacing: spacing)
                        : item.size
                    let posX = activeOrigin.minX + (isDragging ? dragTranslation.width : 0)
                    let posY = activeOrigin.minY + (isDragging ? dragTranslation.height : 0)

                    widgetCard(
                        item: item,
                        displayMode: displayMode,
                        definition: def,
                        frameSize: activeSize,
                        isDragging: isDragging,
                        isResizing: isResizing,
                        totalWidth: effectiveWidth,
                        unitSize: layout.unitSize,
                        spacing: spacing
                    )
                    .frame(width: activeSize.width, height: activeSize.height)
                    .offset(x: posX, y: posY)
                    .scaleEffect(isDragging ? 1.05 : 1.0)
                    .shadow(
                        color: .black.opacity(isDragging ? 0.16 : 0.04),
                        radius: isDragging ? 18 : 6,
                        x: 0,
                        y: isDragging ? 10 : 2
                    )
                    .zIndex(isDragging ? 100 : (isResizing ? 90 : 1))
                    .animation(
                        (!isGridReady || isDragging || isResizing) ? nil : .spring(response: 0.34, dampingFraction: 0.82),
                        value: frame
                    )
                    .animation(.spring(response: 0.25, dampingFraction: 0.82), value: isDragging)
                }
            }

            }
            if gridWidth > 0 && isEditing && resizingWidgetID == nil {
                PartitionGridLongPressOverlay(
                    isEditing: isEditing,
                    frames: layout.frames,
                    onBegan: { id, origin in
                        if !isEditing {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                                isEditing = true
                            }
                        }
                        var noAnim = Transaction()
                        noAnim.animation = nil
                        withTransaction(noAnim) {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            draggingWidgetID = id
                            dragOriginFrame = origin
                            dragTranslation = .zero
                        }
                    },
                    onChanged: { id, translation in
                        var noAnim = Transaction()
                        noAnim.animation = nil
                        withTransaction(noAnim) {
                            dragTranslation = translation
                        }
                        guard let origin = dragOriginFrame else { return }
                        let draggedCenter = CGPoint(
                            x: origin.midX + translation.width,
                            y: origin.midY + translation.height
                        )
                        let now = Date()
                        guard now.timeIntervalSince(lastSwapTime) >= 0.14 else { return }
                        if let targetID = Self.nearestSwapTarget(
                            draggedID: id,
                            draggedCenter: draggedCenter,
                            frames: layout.frames,
                            unitSize: layout.unitSize
                        ),
                           let fromIdx = placedWidgets.firstIndex(where: { $0.id == id }),
                           let toIdx = placedWidgets.firstIndex(where: { $0.id == targetID }),
                           fromIdx != toIdx {
                            lastSwapTime = now
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                                let moved = placedWidgets.remove(at: fromIdx)
                                placedWidgets.insert(moved, at: toIdx)
                            }
                        }
                    },
                    onEnded: {
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                            draggingWidgetID = nil
                            dragOriginFrame = nil
                            dragTranslation = .zero
                        }
                        persistWidgets(placedWidgets)
                    }
                )
                .frame(maxWidth: .infinity, minHeight: layout.totalHeight, maxHeight: layout.totalHeight)
                .zIndex(50)
            }
        }
        .coordinateSpace(name: Self.gridSpaceName)
        .frame(maxWidth: .infinity, minHeight: layout.totalHeight, maxHeight: layout.totalHeight, alignment: .topLeading)
        .animation(.spring(response: 0.34, dampingFraction: 0.82), value: layout.totalHeight)
        .onGeometryChange(for: CGFloat.self) { geo in
            geo.size.width
        } action: { _, newWidth in
            var noAnim = Transaction()
            noAnim.animation = nil
            withTransaction(noAnim) {
                if abs(newWidth - gridWidth) > 0.5 {
                    gridWidth = newWidth
                }
                if !isGridReady && newWidth > 0 {
                    isGridReady = true
                }
            }
        }
    }

    @ViewBuilder
    private func widgetCard(
        item: PlacedPartitionWidget,
        displayMode: PartitionWidgetSize,
        definition: PartitionWidgetDefinition,
        frameSize: CGSize,
        isDragging: Bool,
        isResizing: Bool,
        totalWidth: CGFloat,
        unitSize: CGFloat,
        spacing: CGFloat
    ) -> some View {
        // Unified continuous corner radius across 1x1, 2x1, 2x2, 4x2 and during live resize:
        // unitSize / 2 makes 1x1 a circle, 2x1 a capsule, and 2x2 / 4x2 match the exact same curvature.
        let cornerRadius = min(unitSize * 0.5, min(frameSize.width, frameSize.height) * 0.5)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        Button {
            guard !isEditing, Date().timeIntervalSince(lastLongPressEditAt) > 0.6 else { return }
            trigger(definition, transitionID: "partition-widget-\(item.id)")
        } label: {
            widgetCardInterior(
                size: displayMode,
                definition: definition,
                unitSize: unitSize,
                frameSize: frameSize
            )
            .frame(width: frameSize.width, height: frameSize.height, alignment: .topLeading)
            .c001CardStyle(cornerRadius: cornerRadius)
            .contentShape(shape)
            .applyZoomSource(id: "partition-widget-\(item.id)", in: zoomNamespace, cornerRadius: cornerRadius)
        }
        .buttonStyle(.plain)
        .allowsHitTesting(!isEditing)
        .simultaneousGesture(
            !isEditing
            ? LongPressGesture(minimumDuration: 0.34)
                .onEnded { _ in
                    lastLongPressEditAt = Date()
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        isEditing = true
                    }
                }
            : nil
        )
        .overlay(alignment: .topLeading) {
            if isEditing && !isDragging {
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.84)) {
                        placedWidgets.removeAll { $0.id == item.id }
                        persistWidgets(placedWidgets)
                    }
                } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.primary)
                        .frame(width: 26, height: 26)
                        .contentShape(Circle())
                        .glassEffect(.regular.interactive(), in: .circle)
                }
                .buttonStyle(.plain)
                .offset(x: displayMode == .s1x1 ? -2 : -4, y: displayMode == .s1x1 ? -2 : -4)
                .accessibilityLabel("移除\(definition.title)")
                .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if isEditing && !isDragging {
                let cardEdgeInset = 0.2929 * cornerRadius
                let gripMidpointFromBoxCorner: CGFloat = 14.44
                let gripOffset = gripMidpointFromBoxCorner - cardEdgeInset
                ControlCenterResizeGrip()
                    .offset(x: gripOffset, y: gripOffset)
                    .contentShape(
                        Path { p in
                            p.addRect(CGRect(x: 6, y: 6, width: 30, height: 30))
                        }
                    )
                    .gesture(
                        DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.gridSpaceName))
                            .onChanged { value in
                                var noAnim = Transaction()
                                noAnim.animation = nil
                                withTransaction(noAnim) {
                                    if resizingWidgetID != item.id {
                                        resizingWidgetID = item.id
                                        resizeOriginSize = frameSize
                                    }
                                    guard let baseSize = resizeOriginSize else { return }
                                    let maxW = totalWidth
                                    let maxH = unitSize * 2.0 + spacing
                                    let w = max(unitSize, min(maxW, baseSize.width + value.translation.width))
                                    let h = max(unitSize, min(maxH, baseSize.height + value.translation.height))
                                    liveResizeSize = CGSize(width: w, height: h)
                                }

                                if let liveSize = liveResizeSize {
                                    let targetMode = Self.snappedSize(for: liveSize, unitSize: unitSize, spacing: spacing)
                                    let now = Date()
                                    if let idx = placedWidgets.firstIndex(where: { $0.id == item.id }),
                                       placedWidgets[idx].size != targetMode,
                                       now.timeIntervalSince(lastResizeSnapTime) >= 0.12 {
                                        lastResizeSnapTime = now
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                                            placedWidgets[idx].size = targetMode
                                        }
                                    }
                                }
                            }
                            .onEnded { _ in
                                let finalSize = liveResizeSize ?? frameSize
                                let snapped = Self.snappedSize(for: finalSize, unitSize: unitSize, spacing: spacing)
                                withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                                    if let idx = placedWidgets.firstIndex(where: { $0.id == item.id }) {
                                        placedWidgets[idx].size = snapped
                                    }
                                    resizingWidgetID = nil
                                    resizeOriginSize = nil
                                    liveResizeSize = nil
                                }
                                persistWidgets(placedWidgets)
                            }
                    )
                    .transition(.opacity)
            }
        }
    }

    @ViewBuilder
    private func widgetCardInterior(
        size: PartitionWidgetSize,
        definition: PartitionWidgetDefinition,
        unitSize: CGFloat,
        frameSize: CGSize
    ) -> some View {
        let iconInset = max(10, (unitSize - 34.0) / 2.0)

        ZStack(alignment: .topLeading) {
            Image(systemName: definition.systemImage)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 34, height: 34)
                .offset(x: iconInset, y: iconInset)
                .accessibilityLabel(definition.title)

            if size == .s2x1 {
                Text(definition.title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .frame(height: unitSize, alignment: .center)
                    .padding(.leading, iconInset + 34 + iconInset)
                    .padding(.trailing, 16)
                    .transition(.opacity)
            } else if size == .s2x2 || size == .s4x2 {
                VStack(alignment: .leading, spacing: 4) {
                    Spacer(minLength: 0)
                    Text(definition.title)
                        .font(.system(size: 16.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !definition.subtitle.isEmpty {
                        Text(definition.subtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .padding(.horizontal, iconInset)
                .padding(.bottom, min(iconInset, max(12, frameSize.height * 0.12)))
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(.easeInOut(duration: 0.16), value: size)
    }

    private static func snappedSize(for size: CGSize, unitSize: CGFloat, spacing: CGFloat) -> PartitionWidgetSize {
        let twoColW = unitSize * 2.0 + spacing
        let fourColW = unitSize * 4.0 + spacing * 3.0
        let twoRowH = unitSize * 2.0 + spacing

        let isTall = size.height >= (unitSize + twoRowH) * 0.5
        if isTall {
            return size.width >= (twoColW + fourColW) * 0.5 ? .s4x2 : .s2x2
        } else {
            return size.width >= (unitSize + twoColW) * 0.5 ? .s2x1 : .s1x1
        }
    }

    private func trigger(_ definition: PartitionWidgetDefinition, transitionID: String) {
        switch definition.action {
        case let .route(builder):
            appState.push(builder(transitionID))
        case let .rawLink(link, title):
            appState.openRawLink(link, title: title, transitionID: transitionID)
        case let .homeTab(dTab):
            appState.homeSelectedDisplayTabID = dTab.id
            if case let .builtin(tab) = dTab {
                appState.homeSelectedTab = tab
            }
            appState.selectedTab = .home
        }
    }

    // MARK: - 4-Column Control Center Grid Packing Engine

    private struct GridLayoutResult {
        let frames: [String: CGRect]
        let totalHeight: CGFloat
        let unitSize: CGFloat
    }

    private static func computeGridLayout(
        items: [PlacedPartitionWidget],
        totalWidth: CGFloat,
        spacing: CGFloat
    ) -> GridLayoutResult {
        let unitSize = max(54, (totalWidth - spacing * 3.0) / 4.0)

        var occupied: [[Bool]] = []
        func isFree(col: Int, row: Int, colSpan: Int, rowSpan: Int) -> Bool {
            guard col + colSpan <= 4 else { return false }
            while occupied.count < row + rowSpan {
                occupied.append([false, false, false, false])
            }
            for r in row..<(row + rowSpan) {
                for c in col..<(col + colSpan) where occupied[r][c] {
                    return false
                }
            }
            return true
        }

        func markOccupied(col: Int, row: Int, colSpan: Int, rowSpan: Int) {
            for r in row..<(row + rowSpan) {
                for c in col..<(col + colSpan) {
                    occupied[r][c] = true
                }
            }
        }

        var frames: [String: CGRect] = [:]
        var maxBottom: CGFloat = 0

        for item in items {
            let cs = item.size.columnSpan
            let rs = item.size.rowSpan
            var placedRow = 0
            var placedCol = 0
            outer: while true {
                for col in 0..<4 {
                    if isFree(col: col, row: placedRow, colSpan: cs, rowSpan: rs) {
                        placedCol = col
                        break outer
                    }
                }
                placedRow += 1
            }
            markOccupied(col: placedCol, row: placedRow, colSpan: cs, rowSpan: rs)

            let x = CGFloat(placedCol) * (unitSize + spacing)
            let y = CGFloat(placedRow) * (unitSize + spacing)
            let w = CGFloat(cs) * unitSize + CGFloat(max(0, cs - 1)) * spacing
            let h = CGFloat(rs) * unitSize + CGFloat(max(0, rs - 1)) * spacing
            let rect = CGRect(x: x, y: y, width: w, height: h)
            frames[item.id] = rect
            maxBottom = max(maxBottom, rect.maxY)
        }

        return GridLayoutResult(frames: frames, totalHeight: maxBottom, unitSize: unitSize)
    }

    private static func nearestSwapTarget(
        draggedID: String,
        draggedCenter: CGPoint,
        frames: [String: CGRect],
        unitSize: CGFloat
    ) -> String? {
        var bestID: String?
        var bestDistance: CGFloat = .greatestFiniteMagnitude
        for (id, rect) in frames where id != draggedID {
            if rect.contains(draggedCenter) {
                return id
            }
            let dx = rect.midX - draggedCenter.x
            let dy = rect.midY - draggedCenter.y
            let dist = hypot(dx, dy)
            if dist < max(unitSize * 0.68, 46) && dist < bestDistance {
                bestDistance = dist
                bestID = id
            }
        }
        return bestID
    }

    // MARK: - HomeTab Mapping Helpers

    private static func icon(for tab: HomeTabType) -> String {
        switch tab {
        case .feed: return "sparkles.rectangle.stack"
        case .follow: return "person.2"
        case .hot: return "flame"
        case .headline: return "newspaper"
        case .topic: return "number.circle"
        case .product: return "iphone.gen3"
        case .dyh: return "doc.richtext"
        case .secondHand: return "tag"
        case .review: return "checkmark.seal"
        case .coolpic: return "photo.on.rectangle.angled"
        case .question: return "questionmark.bubble"
        case .goods: return "bag"
        case .app: return "app.badge.checkmark"
        case .game: return "gamecontroller"
        case .album: return "square.stack.3d.down.right"
        case .none: return "square.grid.2x2"
        }
    }

    private static func action(for tab: HomeTabType, displayTab: HomeDisplayTab) -> PartitionWidgetAction {
        switch tab {
        case .headline: return .rawLink("/main/headline", "头条")
        case .topic: return .rawLink("#/page?url=V11_VERTICAL_TOPIC&title=话题", "话题")
        case .product: return .route { .productCategoryBrowser(transitionID: $0) }
        case .dyh: return .rawLink("/user/dyhSubscribe", "看看号")
        case .coolpic: return .route { .coolpic(tag: "全部", transitionID: $0) }
        case .secondHand: return .rawLink("#/page?url=V11_FIND_GOOD_GOODS_HOME&title=好物推荐", "好物推荐")
        case .review: return .rawLink("#/board/数码测评", "评测")
        case .goods: return .rawLink("#/page?url=V11_FIND_GOODS&title=好物", "好物")
        case .question: return .rawLink("#/page?url=V9_HOME_TAB_WENDA&title=问答", "问答")
        case .app: return .rawLink("/v6/apk/index?apkType=1", "应用")
        case .game: return .rawLink("/v6/apk/index?apkType=2", "游戏")
        case .album: return .rawLink("/v6/album/list", "应用集")
        case .follow: return .route { .followFeed(transitionID: $0) }
        case .feed, .hot, .none: return .homeTab(displayTab)
        }
    }
}

private struct ControlCenterResizeArcShape: Shape {
    func path(in rect: CGRect) -> Path {
        var arc = Path()
        arc.addArc(
            center: CGPoint(x: rect.minX + 6, y: rect.minY + 6),
            radius: 22,
            startAngle: .degrees(14),
            endAngle: .degrees(76),
            clockwise: false
        )
        return arc.strokedPath(StrokeStyle(lineWidth: 7.5, lineCap: .round))
    }
}

private struct ControlCenterResizeGrip: View {
    var body: some View {
        let shape = ControlCenterResizeArcShape()
        Color.clear
            .frame(width: 36, height: 36)
            .glassEffect(.regular.interactive(), in: shape)
    }
}

private struct PartitionGridLongPressOverlay: UIViewRepresentable {
    let isEditing: Bool
    let frames: [String: CGRect]
    let onBegan: @MainActor (String, CGRect) -> Void
    let onChanged: @MainActor (String, CGSize) -> Void
    let onEnded: @MainActor () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> PassthroughGridTouchView {
        let view = PassthroughGridTouchView()
        view.backgroundColor = .clear
        view.coordinator = context.coordinator
        let lp = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleLongPress(_:))
        )
        lp.minimumPressDuration = isEditing ? 0.20 : 0.34
        lp.allowableMovement = isEditing ? 18 : 12
        lp.delaysTouchesBegan = false
        lp.cancelsTouchesInView = true
        lp.delegate = context.coordinator
        view.addGestureRecognizer(lp)
        context.coordinator.longPressRecognizer = lp
        return view
    }

    func updateUIView(_ uiView: PassthroughGridTouchView, context: Context) {
        context.coordinator.parent = self
        uiView.coordinator = context.coordinator
        context.coordinator.longPressRecognizer?.minimumPressDuration = isEditing ? 0.20 : 0.34
        context.coordinator.longPressRecognizer?.allowableMovement = isEditing ? 18 : 12
    }

    final class PassthroughGridTouchView: UIView {
        weak var coordinator: Coordinator?

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard let coordinator, coordinator.shouldIntercept(point: point) else {
                return nil
            }
            return self
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: PartitionGridLongPressOverlay
        weak var longPressRecognizer: UILongPressGestureRecognizer?
        private var activeID: String?
        private var startPoint: CGPoint = .zero

        init(parent: PartitionGridLongPressOverlay) {
            self.parent = parent
        }

        func shouldIntercept(point: CGPoint) -> Bool {
            if activeID != nil { return true }
            guard let (_, rect) = parent.frames.first(where: { $0.value.contains(point) }) else {
                return false
            }
            if parent.isEditing {
                // Tight corner exclusions so 1x1 center icon area always allows drag-to-reorder
                let inDeleteCorner = point.x < rect.minX + 26 && point.y < rect.minY + 26
                let inResizeCorner = point.x > rect.maxX - 28 && point.y > rect.maxY - 28
                return !inDeleteCorner && !inResizeCorner
            }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            activeID == nil
        }

        @objc func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            guard let view = recognizer.view else { return }
            let loc = recognizer.location(in: view)

            switch recognizer.state {
            case .began:
                guard let (id, rect) = parent.frames.first(where: { $0.value.contains(loc) }) else {
                    return
                }
                activeID = id
                startPoint = loc
                parent.onBegan(id, rect)

            case .changed:
                guard let id = activeID else { return }
                let delta = CGSize(width: loc.x - startPoint.x, height: loc.y - startPoint.y)
                parent.onChanged(id, delta)

            case .ended, .cancelled, .failed:
                if activeID != nil {
                    activeID = nil
                    parent.onEnded()
                }

            default:
                break
            }
        }
    }
}

private struct PartitionWidgetPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let catalog: [PartitionWidgetDefinition]
    let placedIDs: Set<String>
    let onAdd: (PartitionWidgetDefinition) -> Void
    let onRemove: (String) -> Void
    let onResetDefault: () -> Void

    var body: some View {
        NavigationStack {
            List {
                ForEach(PartitionWidgetCategory.allCases) { category in
                    let items = catalog.filter { $0.category == category }
                    if !items.isEmpty {
                        Section(category.rawValue) {
                            ForEach(items) { def in
                                let isPlaced = placedIDs.contains(def.id)
                                HStack(spacing: 12) {
                                    Image(systemName: def.systemImage)
                                        .font(.title3)
                                        .foregroundStyle(Color.accentColor)
                                        .frame(width: 28)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(def.title)
                                            .font(.body.weight(.medium))
                                        if !def.subtitle.isEmpty {
                                            Text(def.subtitle)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }

                                    Spacer()

                                    if isPlaced {
                                        Button {
                                            onRemove(def.id)
                                        } label: {
                                            Text("移除")
                                                .font(.subheadline.weight(.medium))
                                                .frame(width: 56, height: 22)
                                        }
                                        .buttonStyle(.bordered)
                                        .tint(.red)
                                    } else {
                                        Button {
                                            onAdd(def)
                                        } label: {
                                            Text("添加")
                                                .font(.subheadline.weight(.medium))
                                                .frame(width: 56, height: 22)
                                        }
                                        .buttonStyle(.borderedProminent)
                                    }
                                }
                            }
                        }
                    }
                }

                Section {
                    Button("恢复默认小组件布局", role: .destructive) {
                        onResetDefault()
                        dismiss()
                    }
                }
            }
            .navigationTitle("添加小组件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
        }
    }
}
