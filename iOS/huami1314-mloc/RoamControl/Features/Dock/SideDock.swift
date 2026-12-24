import SwiftUI

/// 贴在屏幕边缘的侧栏。收起时是一枚胶囊状的玻璃把手，向里拉（或点一下）就长成一列图标托盘。
///
/// 形状（`DockShape`）只认一个 0…1 的进度；拖动时进度直接跟手，松手后交给弹簧，
/// 过冲出来的那一点回弹就是水滴的颤。所有尺寸都来自 `DockConfiguration`，设置页里实时可调。
///
/// 展开后图标从最下面的收起键开始、往上逐个从靠墙的一侧弹出来，弹完就是完整的面板；
/// 长按某个图标再上下滑，一块玻璃镜片跟着手指走，松手选中。
/// 展开时地图上盖着一层透明罩（在 `HomeView` 里，只盖地图）：地图上的第一下碰触只负责收起侧栏，
/// 不穿透到地图，不会误选点、误挪图；搜索栏、卡片、按钮不在罩下面，照常响应。
/// 收起后停手一阵（默认 5 秒）会自动淡到很淡，不挡视线；碰一下就亮回来。
struct SideDock: View {
    @Binding var isOpen: Bool
    /// 搜索、画路径时整个收起，免得挡手。
    var isHidden = false
    /// 第一次出现时把手探头晃一下，告诉用户它能拉。设置页预览里关掉。
    var showsIntroPeek = true
    let onSelect: (DockEntry) -> Void

    @AppStorage(DockConfiguration.storageKey) private var storedConfiguration = ""
    @AppStorage("dock.introPeeked") private var hasPeeked = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 手指拖动中的进度；nil 表示没在拖，进度由 `isOpen` 决定。
    @State private var dragProgress: Double?
    @State private var peek: Double = 0
    /// 拖动中进度是否已越过一半，用来在越线那一下给一次轻触感。
    @State private var pastHalf = false
    @State private var thresholdTicks = 0
    /// 手势无论怎么结束（含被来电、通知下拉等打断）都会自动复位，用来兜住 `onEnded` 不触发的情形。
    @GestureState private var isGestureActive = false
    /// 停手一阵后把手淡下去，不挡视线。碰一下、展开收起、改设置都会让它亮回来。
    @State private var isFaded = false
    /// 这一次拖动是不是在翻图标区；nil 是还没判。起手时判一次、整个过程不变，手一离开就清掉。
    @State private var isScrolling: Bool?
    /// 长按图标之后的滑动选择；nil 是没在选。
    @State private var scrub: Scrub?
    /// 手指按在某个图标上（从按下到抬起、被打断），无论怎么结束都自动复位，用来兜住 `onEnded` 不触发的情形。
    @GestureState private var isHolding = false
    /// 进入滑动选择、滑到另一格时各给一下触感。
    @State private var scrubArmTicks = 0
    @State private var focusTicks = 0

    /// 自动淡化的计时依据。任何一项变了，计时就重来：碰到把手、展开或收起、改设置、搜索时让开。
    private struct FadeKey: Hashable {
        let configuration: DockConfiguration
        let isOpen: Bool
        let isDragging: Bool
        let isHidden: Bool
    }

    /// 滑动选择中的状态。
    private struct Scrub: Equatable {
        /// 镜片下面的图标。
        var index: Int
        /// 镜片的纵向中心（托盘坐标，夹在第一个与最后一个图标的中心之间）。
        var y: CGFloat
        /// 手指拖出托盘太远：松手就是取消，镜片缩小变淡作提示。
        var isCancelling: Bool
    }

    private var currentConfiguration: DockConfiguration {
        DockConfiguration(json: storedConfiguration)
    }

    private enum Motion {
        /// 手指先走这么远才算拖，在这之内松手算轻点。
        static let dragSlop: Double = 6
        /// 松手时（含惯性落点）进度过这条线就展开，否则缩回。
        static let settleFraction: Double = 0.5
        /// 进度过这条线图标开始弹出，退回这条线以下收回。点一下展开时进度一步到 1，直接弹。
        static let popThreshold: Double = 0.5
        /// 第一个图标等玻璃长开一点再弹（玻璃的弹簧到 0.15 秒时已长到七成多）。
        static let popLead: Double = 0.12
        /// 相邻两个图标开始弹的间隔。
        static let popStagger: Double = 0.07
        /// 按住图标这么久才算长按，进入滑动选择。
        static let scrubDelay: Double = 0.28
        /// 长按成立之前手指挪动超过这么远，长按就失败，当是在拖。
        static let scrubSlop: CGFloat = 10
        /// 滑动选择时，手指离托盘左右两侧超过这么远，松手就是取消。
        static let scrubCancelMargin: CGFloat = 44
    }

    /// 图标区的坐标空间名：长按滑动时手指位置按托盘自己的坐标算，不随托盘整体移动。
    private static let traySpace = "dock.tray"

    var body: some View {
        GeometryReader { proxy in
            let configuration = DockConfiguration(json: storedConfiguration)
            let layout = DockLayout(configuration: configuration, availableHeight: proxy.size.height)
            let progress = dragProgress ?? (isOpen ? 1 : peek)
            let canvas = layout.canvasSize
            let centerY = verticalCenter(
                layout: layout,
                configuration: configuration,
                height: proxy.size.height,
                progress: progress
            )
            let centerX = layout.side == .leading ? canvas.width / 2 : proxy.size.width - canvas.width / 2

            // 侧栏自己不铺全屏的透明罩：那会把搜索栏、卡片、按钮的第一下触摸也吃掉（要点两下）。
            // 地图那一层的罩由 HomeView 单独盖，只盖地图。
            ZStack {
                dock(layout: layout, configuration: configuration, progress: progress)
                    .frame(width: canvas.width, height: canvas.height)
                    .position(x: centerX, y: centerY)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        // 侧栏贴的是物理边缘，左右固定，不随阅读方向翻转。
        .environment(\.layoutDirection, .leftToRight)
        .opacity(isHidden ? 0 : 1)
        .allowsHitTesting(!isHidden)
        .accessibilityHidden(isHidden)
        .animation(.easeInOut(duration: 0.2), value: isHidden)
        .onChange(of: isHidden) { _, hidden in
            guard hidden else { return }
            dragProgress = nil
            if isOpen { setOpen(false) }
        }
        .onChange(of: isOpen) { _, open in
            if !open { endScrub() }
        }
        .onChange(of: isGestureActive) { _, active in
            guard !active else { return }
            isScrolling = nil
            // 正常结束时 onEnded 已经把 dragProgress 清了；还在，说明手势被打断，弹回原位。
            if dragProgress != nil { setOpen(isOpen) }
        }
        .onChange(of: isHolding) { _, holding in
            if !holding { endScrub() }
        }
        .sensoryFeedback(trigger: isOpen) { _, opened in
            opened ? .impact(flexibility: .soft, intensity: 0.9) : .impact(flexibility: .rigid, intensity: 0.5)
        }
        .sensoryFeedback(.selection, trigger: thresholdTicks)
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.9), trigger: scrubArmTicks)
        .sensoryFeedback(.selection, trigger: focusTicks)
        .task { await playIntroPeek() }
        .task(id: FadeKey(
            configuration: currentConfiguration,
            isOpen: isOpen,
            isDragging: dragProgress != nil,
            isHidden: isHidden
        )) {
            await scheduleAutoFade(currentConfiguration)
        }
    }

    // MARK: - 布局

    /// 把手中心在可用高度里的位置；展开时整体挪进安全范围，托盘永远不会戳出屏幕。
    private func verticalCenter(
        layout: DockLayout,
        configuration: DockConfiguration,
        height: CGFloat,
        progress: Double
    ) -> CGFloat {
        let handleHalf = layout.handleLength / 2 + DockLayout.edgeMargin
        let wanted = height * CGFloat(configuration.verticalPosition)
        let handleCenter = min(max(wanted, handleHalf), max(height - handleHalf, handleHalf))

        let trayHalf = layout.trayHeight / 2 + DockLayout.edgeMargin
        let openCenter: CGFloat
        if trayHalf * 2 <= height {
            openCenter = min(max(handleCenter, trayHalf), height - trayHalf)
        } else {
            openCenter = height / 2
        }
        let t = CGFloat(min(max(progress, 0), 1))
        return handleCenter + (openCenter - handleCenter) * t
    }

    // MARK: - 主体

    private func dock(layout: DockLayout, configuration: DockConfiguration, progress: Double) -> some View {
        let side = configuration.side
        let shape = DockShape(layout: layout, progress: progress)
        let pull = pullGesture(layout: layout, side: side)
        let resting = Self.restingOpacity(
            idle: configuration.idleOpacity,
            faded: configuration.fadedOpacity,
            isFaded: isFaded,
            progress: progress
        )
        // 图标弹没弹出来：拖拽时过半才弹；点开、松手展开时进度一步到 1，直接弹
        let revealed = progress >= Motion.popThreshold

        return ZStack(alignment: side.alignment) {
            surface(shape: shape, configuration: configuration)
                .allowsHitTesting(false)

            // 长按滑动时跟着手指的玻璃镜片，在图标下面、玻璃表面上面
            lens(layout: layout, configuration: configuration)
                .allowsHitTesting(false)

            tray(layout: layout, configuration: configuration, revealed: revealed)
                .clipShape(shape)
                .contentShape(Rectangle())
                .simultaneousGesture(pull)
                .allowsHitTesting(isOpen)

            handleBar(
                layout: layout,
                side: side,
                tint: TintPalette.color(for: configuration.barTint),
                progress: progress
            )

            if !isOpen {
                // 比看得见的把手大一圈，手指好抓。
                Color.clear
                    .frame(width: layout.handleReach + 24, height: layout.handleLength + 40)
                    .contentShape(Rectangle())
                    .onTapGesture { setOpen(true) }
                    .gesture(pull)
                    .accessibilityElement()
                    .accessibilityLabel("侧边栏")
                    .accessibilityHint("展开功能入口")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { setOpen(true) }
            }
        }
        .opacity(resting)
    }

    @ViewBuilder
    private func surface(shape: DockShape, configuration: DockConfiguration) -> some View {
        switch configuration.surface {
        case .glass:
            // 玻璃在浅色地图上几乎透明，胶囊的轮廓认不出：底下垫一层很淡的色，边上补一圈光
            Color.clear
                .background { shape.fill(Color.primary.opacity(0.05)) }
                .glassEffect(.regular, in: shape)
                .overlay { rim(shape: shape, side: configuration.side) }
        case .frosted:
            shape
                .fill(.regularMaterial)
                .overlay { rim(shape: shape, side: configuration.side) }
                .shadow(color: .black.opacity(0.18), radius: 10, y: 2)
        }
    }

    /// 玻璃边缘的光：外缘一圈发丝暗线托出轮廓；里面一圈亮边，光从离墙的一侧斜着打过来、越往里越淡；
    /// 再往里一层柔和的内发光，让边有厚度。浅色、深色地图上都认得出轮廓。
    private func rim(shape: DockShape, side: DockSide) -> some View {
        let lit: UnitPoint = side == .leading ? .topTrailing : .topLeading
        let shade: UnitPoint = side == .leading ? .bottomLeading : .bottomTrailing
        return ZStack {
            shape.stroke(Color.black.opacity(0.1), lineWidth: 1.5)
            shape.stroke(
                LinearGradient(
                    colors: [.white.opacity(0.85), .white.opacity(0.18), .white.opacity(0.5)],
                    startPoint: lit,
                    endPoint: shade
                ),
                lineWidth: 0.9
            )
            shape.stroke(Color.white.opacity(0.26), lineWidth: 6)
                .blur(radius: 4)
                .clipShape(shape)
        }
        .allowsHitTesting(false)
    }

    // MARK: - 托盘

    /// 托盘内容。一律按展开后的尺寸排好，再被不断长大的玻璃形状裁出来。
    /// 图标不跟着框一起缩放，而是等玻璃长开之后，从最下面的收起键开始往上逐个从靠墙的一侧弹出来。
    private func tray(layout: DockLayout, configuration: DockConfiguration, revealed: Bool) -> some View {
        let side = configuration.side
        let entries = configuration.visibleEntries
        let tint = TintPalette.color(for: configuration.barTint)
        // 藏起来时挪到墙的那一侧，被屏幕边缘挡掉，弹出来就像是从墙里钻出来
        let hidden = -side.outwardSign * (layout.iconSize + 16)

        return VStack(spacing: 0) {
            Color.clear.frame(height: layout.topPadding)

            entriesArea(layout: layout, configuration: configuration, entries: entries, revealed: revealed)

            Color.clear.frame(height: layout.gapBeforeDivider)

            // 分隔线最后点亮：图标都弹完了，面板才算完整
            glowingDivider(width: layout.trayWidth * 0.7, tint: tint)
                .modifier(DividerIgnite(
                    revealed: revealed,
                    delay: Self.popDelay(order: entries.count + 1),
                    reduceMotion: reduceMotion
                ))

            Color.clear.frame(height: layout.gapAfterDivider)

            Button {
                setOpen(false)
            } label: {
                DockCollapseLabel(symbol: side.collapseSymbol, size: layout.collapseButtonSize)
            }
            .buttonStyle(DockPressStyle())
            .modifier(PopEffect(revealed: revealed, order: 0, hidden: hidden, reduceMotion: reduceMotion))
            .accessibilityLabel("收起侧栏")

            Color.clear.frame(height: layout.bottomPadding)
        }
        .frame(width: layout.trayWidth, height: layout.trayHeight)
        .coordinateSpace(.named(Self.traySpace))
    }

    /// 图标区。放得下就是一列普通的图标，每个图标上都能长按再滑动选择；
    /// 放不下（横屏、图标调得很大）就截短成能上下滑的一块，上下边缘淡出提示还有内容。
    @ViewBuilder
    private func entriesArea(
        layout: DockLayout,
        configuration: DockConfiguration,
        entries: [DockEntry],
        revealed: Bool
    ) -> some View {
        let column = tileColumn(layout: layout, configuration: configuration, entries: entries, revealed: revealed)
        if layout.isScrollable {
            ScrollView(.vertical, showsIndicators: false) {
                column
            }
            .frame(height: layout.entriesViewportHeight)
            .scrollBounceBehavior(.always, axes: .vertical)
            .mask { scrollFade }
        } else {
            column
                .frame(height: layout.entriesViewportHeight)
        }
    }

    private func tileColumn(
        layout: DockLayout,
        configuration: DockConfiguration,
        entries: [DockEntry],
        revealed: Bool
    ) -> some View {
        let hidden = -configuration.side.outwardSign * (layout.iconSize + 16)
        let focusedIndex = scrub?.index

        return VStack(spacing: layout.iconSpacing) {
            ForEach(Array(entries.enumerated()), id: \.element) { index, entry in
                Button {
                    select(entry)
                } label: {
                    DockTile(entry: entry, size: layout.iconSize, framed: configuration.iconFrame)
                }
                .buttonStyle(DockPressStyle())
                .simultaneousGesture(scrubGesture(index: index, layout: layout))
                // 最下面的图标是第 1 个弹的（收起键是第 0 个），往上依次加一
                .modifier(PopEffect(revealed: revealed, order: entries.count - index, hidden: hidden, reduceMotion: reduceMotion))
                // 镜片停在哪个图标上，哪个就放大一点
                .scaleEffect(focusedIndex == index ? 1.16 : 1)
                .animation(.spring(response: 0.26, dampingFraction: 0.7), value: focusedIndex == index)
                .accessibilityLabel(entry.title)
                .accessibilityHint(entry.accessibilityHint ?? "")
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// 图标区需要滑动时，上下边缘各一小段渐隐，提示还有内容。
    private var scrollFade: some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: 0.08),
                .init(color: .black, location: 0.92),
                .init(color: .clear, location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    /// 分隔线：中间亮、两头渐隐的一道发光线，外面带一圈光晕。颜色跟把手上的光条一致，
    /// 亮芯用白色，浅色深色玻璃上都看得见，又不至于刺眼。
    private func glowingDivider(width: CGFloat, tint: Color) -> some View {
        ZStack {
            Capsule()
                .fill(LinearGradient(
                    stops: [
                        .init(color: tint.opacity(0), location: 0),
                        .init(color: tint.opacity(0.95), location: 0.3),
                        .init(color: tint.opacity(0.95), location: 0.7),
                        .init(color: tint.opacity(0), location: 1),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                ))
                .frame(width: width, height: 2)
                .shadow(color: tint.opacity(0.9), radius: 3)
                .shadow(color: tint.opacity(0.55), radius: 8)
                .shadow(color: tint.opacity(0.3), radius: 16)

            Capsule()
                .fill(LinearGradient(
                    stops: [
                        .init(color: .white.opacity(0), location: 0),
                        .init(color: .white.opacity(0.9), location: 0.4),
                        .init(color: .white.opacity(0.9), location: 0.6),
                        .init(color: .white.opacity(0), location: 1),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                ))
                .frame(width: width * 0.9, height: 0.8)
        }
        .frame(height: DockLayout.dividerHeight)
    }

    /// 托盘里一个元素的弹出：藏起来时缩小、变透明、挪到墙的那一侧；弹出时带点回弹地滑到位。
    /// 动画挂在 `revealed` 上，每个元素自己带延迟，所以是逐个弹、不是一起出现。
    ///
    /// 显式标 `@MainActor`：它要读 `SideDock` 的静态成员，而 `SideDock` 因遵循 `View` 是主线程隔离的；
    /// 嵌套类型不继承外层隔离，`ViewModifier` 本身未必标了主线程，不标的话 Swift 5 模式下也是硬错误。
    @MainActor
    private struct PopEffect: ViewModifier {
        let revealed: Bool
        let order: Int
        let hidden: CGFloat
        let reduceMotion: Bool

        private var animation: Animation {
            if reduceMotion { return .easeOut(duration: 0.2) }
            if revealed { return SideDock.popAnimation(delay: SideDock.popDelay(order: order)) }
            return SideDock.retractAnimation
        }

        func body(content: Content) -> some View {
            content
                .opacity(revealed ? 1 : 0)
                .scaleEffect(revealed ? 1 : 0.6)
                .offset(x: revealed || reduceMotion ? 0 : hidden)
                .animation(animation, value: revealed)
        }
    }

    /// 分隔线只淡入，且在所有图标弹完之后才亮。同 `PopEffect`，显式标 `@MainActor`。
    @MainActor
    private struct DividerIgnite: ViewModifier {
        let revealed: Bool
        let delay: Double
        let reduceMotion: Bool

        private var animation: Animation {
            if reduceMotion { return .easeOut(duration: 0.2) }
            if revealed { return .easeOut(duration: 0.4).delay(delay) }
            return SideDock.retractAnimation
        }

        func body(content: Content) -> some View {
            content
                .opacity(revealed ? 1 : 0)
                .animation(animation, value: revealed)
        }
    }

    /// 第 `order` 个元素开始弹的时刻（秒）。最下面的收起键是 0，往上依次加 1，最后是分隔线点亮。
    private static func popDelay(order: Int) -> Double {
        Motion.popLead + Double(order) * Motion.popStagger
    }

    /// 弹出：欠阻尼，过冲约 7%，就是「弹出去一下」。
    private static func popAnimation(delay: Double) -> Animation {
        .spring(response: 0.42, dampingFraction: 0.62).delay(delay)
    }

    /// 收回：快一点、不带回弹，免得玻璃已经缩回去了图标还挂在外面。
    private static let retractAnimation = Animation.easeIn(duration: 0.14)

    /// 侧栏此刻有多不透明。平时是 `idle`，停手一阵后淡到 `faded`（不会比平时还亮）；
    /// 一拉出来就逐渐变实，进度到 25% 全亮，展开后一直是 1。
    /// 用进度算而不是看有没有在拖：状态位一跳，不透明度就会生硬地跳一下。
    private static func restingOpacity(idle: Double, faded: Double, isFaded: Bool, progress: Double) -> Double {
        let base = isFaded ? min(faded, idle) : idle
        return base + (1 - base) * min(max(progress * 4, 0), 1)
    }

    /// 收起时把手正中那条发光的竖条。随拉出迅速淡掉，让位给图标。
    private func handleBar(layout: DockLayout, side: DockSide, tint: Color, progress: Double) -> some View {
        let metrics = layout.metrics(at: progress)
        let width = max(layout.handleReach * 0.192, 3)
        let height = max(layout.handleLength * 0.297, 14)
        let inset = max(metrics.reach / 2 - width / 2, 0)

        return Capsule()
            .fill(tint)
            .overlay {
                // 上亮下深，像参考图里那条光柱
                Capsule().fill(LinearGradient(
                    colors: [.white.opacity(0.55), .clear],
                    startPoint: .top,
                    endPoint: .center
                ))
            }
            .overlay {
                Capsule().fill(LinearGradient(
                    colors: [.clear, .black.opacity(0.14)],
                    startPoint: .center,
                    endPoint: .bottom
                ))
            }
            .frame(width: width, height: height)
            // 三层光晕由近到远：贴身一圈亮的，中间一圈柔的，最外一圈很淡地散开
            .shadow(color: tint.opacity(0.9), radius: 3)
            .shadow(color: tint.opacity(0.55), radius: 9)
            .shadow(color: tint.opacity(0.3), radius: 18)
            .padding(side == .leading ? .leading : .trailing, inset)
            .opacity(max(0, 1 - progress * 2.6))
            .allowsHitTesting(false)
    }

    // MARK: - 长按滑动选择

    /// 长按某个图标（`index`）再上下滑：玻璃镜片跟着手指走，松手选中。
    ///
    /// 挂在每个图标自己身上、先长按后拖动（`sequenced`）：按满 `scrubDelay` 才算数，
    /// 之前手指挪过 `scrubSlop` 就当是在拖（拉侧栏、翻图标），长按自己判失败，别的手势都和以前一样。
    /// 不用一落下就生效的零距离拖动：它会吃掉图标上 Button 的点击。
    private func scrubGesture(index: Int, layout: DockLayout) -> some Gesture {
        LongPressGesture(minimumDuration: Motion.scrubDelay, maximumDistance: Motion.scrubSlop)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.traySpace)))
            .updating($isHolding) { _, state, _ in state = true }
            .onChanged { value in
                guard isOpen, dragProgress == nil, !layout.isScrollable else { return }
                // 长按成立之后才有 .second；拖动的第一个值可能要等手指动了才来，所以 drag 可以是 nil
                guard case .second(true, let drag) = value else { return }
                if let current = scrub {
                    if let drag { moveScrub(current, to: drag.location, layout: layout) }
                } else {
                    beginScrub(index: index, at: drag?.location, layout: layout)
                }
            }
            .onEnded { _ in
                finishScrub()
            }
    }

    private func beginScrub(index: Int, at location: CGPoint?, layout: DockLayout) {
        // 还没拿到手指位置时，镜片先落在按住的那个图标正中
        let y = Self.lensCenter(y: location?.y ?? layout.tileCenter(index), layout: layout)
        let focused = location.flatMap { Self.tileIndex(atY: $0.y, layout: layout) } ?? index
        withAnimation(.spring(response: 0.3, dampingFraction: 0.72)) {
            scrub = Scrub(index: focused, y: y, isCancelling: false)
        }
        scrubArmTicks += 1
    }

    private func moveScrub(_ current: Scrub, to location: CGPoint, layout: DockLayout) {
        var updated = current
        let index = Self.tileIndex(atY: location.y, layout: layout) ?? current.index
        if index != current.index { focusTicks += 1 }
        updated.index = index
        updated.y = Self.lensCenter(y: location.y, layout: layout)
        updated.isCancelling = Self.isOutsideTray(x: location.x, layout: layout)
        // 不带动画：镜片跟手，平滑由镜片自己身上的弹簧负责
        scrub = updated
    }

    /// 手指抬起：在滑动选择里且没拖出托盘，就选中镜片下面的图标。
    private func finishScrub() {
        defer { endScrub() }
        guard let scrub, !scrub.isCancelling else { return }
        let entries = currentConfiguration.visibleEntries
        guard entries.indices.contains(scrub.index) else { return }
        select(entries[scrub.index])
    }

    private func endScrub() {
        guard scrub != nil else { return }
        withAnimation(.easeOut(duration: 0.16)) { scrub = nil }
    }

    /// 手指纵向位置（托盘坐标）落在哪个图标上；落在第一个之上或最后一个之下超过半个间距就不算。
    private static func tileIndex(atY y: CGFloat, layout: DockLayout) -> Int? {
        let pitch = layout.iconSize + layout.iconSpacing
        let first = layout.tileCenter(0)
        let raw = floor((y - first) / pitch + 0.5)
        let index = Int(min(max(raw, 0), CGFloat(layout.entryCount - 1)))
        let off = abs(y - layout.tileCenter(index))
        return off <= layout.iconSize / 2 + layout.iconSpacing / 2 ? index : nil
    }

    /// 镜片的纵向中心：跟着手指，但夹在第一个与最后一个图标的中心之间。
    private static func lensCenter(y: CGFloat, layout: DockLayout) -> CGFloat {
        min(max(y, layout.tileCenter(0)), layout.tileCenter(layout.entryCount - 1))
    }

    /// 手指拖到托盘左右两侧太远的地方，松手就取消。
    private static func isOutsideTray(x: CGFloat, layout: DockLayout) -> Bool {
        x < -Motion.scrubCancelMargin || x > layout.trayWidth + Motion.scrubCancelMargin
    }

    /// 长按滑动时跟着手指的玻璃镜片和图标名字。放不下要滚动的托盘里不做（位置对不上）。
    @ViewBuilder
    private func lens(layout: DockLayout, configuration: DockConfiguration) -> some View {
        if let scrub, !layout.isScrollable {
            let entries = configuration.visibleEntries
            let width = min(layout.trayWidth - 6, layout.iconSize + 14)
            let height = layout.iconSize + 14
            Color.clear
                .frame(width: layout.trayWidth, height: layout.trayHeight)
                .overlay(alignment: .topLeading) {
                    lensGlass(width: width, height: height, configuration: configuration)
                        .offset(x: (layout.trayWidth - width) / 2, y: scrub.y - height / 2)
                        .scaleEffect(scrub.isCancelling ? 0.85 : 1)
                        .opacity(scrub.isCancelling ? 0.45 : 1)
                        .animation(.interactiveSpring(response: 0.2, dampingFraction: 0.8), value: scrub)
                }
                .overlay(alignment: configuration.side == .leading ? .topLeading : .topTrailing) {
                    if entries.indices.contains(scrub.index), !scrub.isCancelling {
                        scrubLabel(entries[scrub.index].title, layout: layout, side: configuration.side)
                            .offset(y: scrub.y - 15)
                            .animation(.interactiveSpring(response: 0.2, dampingFraction: 0.8), value: scrub.y)
                    }
                }
                .transition(.scale(scale: 0.7).combined(with: .opacity))
        }
    }

    @ViewBuilder
    private func lensGlass(width: CGFloat, height: CGFloat, configuration: DockConfiguration) -> some View {
        let shape = RoundedRectangle(cornerRadius: height * 0.34, style: .continuous)
        let edge = LinearGradient(
            colors: [.white.opacity(0.9), .white.opacity(0.2)],
            startPoint: .top,
            endPoint: .bottom
        )
        switch configuration.surface {
        case .glass:
            Color.clear
                .frame(width: width, height: height)
                .glassEffect(.regular, in: shape)
                .overlay { shape.strokeBorder(edge, lineWidth: 0.9) }
        case .frosted:
            shape
                .fill(.thinMaterial)
                .frame(width: width, height: height)
                .overlay { shape.strokeBorder(edge, lineWidth: 0.9) }
        }
    }

    /// 镜片旁边的图标名字，浮在托盘外侧、离墙的一边。
    private func scrubLabel(_ title: String, layout: DockLayout, side: DockSide) -> some View {
        let gap = Color.clear.frame(width: layout.trayWidth + 8, height: 1)
        let label = Text(title)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .glassEffect(.regular, in: Capsule())
            .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
            .fixedSize()

        return HStack(spacing: 0) {
            if side == .leading {
                gap
                label
            } else {
                label
                gap
            }
        }
    }

    // MARK: - 拉动手势

    /// 拉出 / 推回。把手与托盘共用：收起时向里拉展开，展开时向墙推收起。
    private func pullGesture(layout: DockLayout, side: DockSide) -> some Gesture {
        // 手指走完这段距离，托盘正好展开：外缘大致跟着指尖。
        let travel = Double(max(layout.trayWidth - layout.handleReach, 24))
        let sign = Double(side.outwardSign)

        // 用屏幕坐标：被拖的这块视图自己会随进度移动，.local 参考系会跟着漂、把位移吃掉一部分
        // （摇杆浮层踩过：表现为不跟手加抖动）。
        return DragGesture(minimumDistance: Motion.dragSlop, coordinateSpace: .global)
            .updating($isGestureActive) { _, state, _ in state = true }
            .onChanged { value in
                // 长按进入了滑动选择：这一下拖动归镜片，侧栏不动
                if scrub != nil {
                    isScrolling = true
                    return
                }
                // 图标区在手势底下滚：起手就是竖着多的，是在翻图标，别把侧栏跟着拉动
                let scrolling = isScrolling ?? Self.startsScrolling(isOpen: isOpen, translation: value.translation)
                if isScrolling == nil { isScrolling = scrolling }
                guard !scrolling else { return }

                let moved = Double(value.translation.width) * sign
                // 扣掉起拖的死区，免得一开始就跳一格
                let adjusted = moved > 0 ? max(moved - Motion.dragSlop, 0) : min(moved + Motion.dragSlop, 0)
                let base = isOpen ? 1.0 : 0.0
                let raw = base + adjusted / travel

                let crossed = raw > Motion.settleFraction
                if dragProgress == nil {
                    pastHalf = crossed
                    // 手一上来就先亮起来，不等计时任务重启
                    if isFaded { withAnimation(.easeOut(duration: 0.15)) { isFaded = false } }
                } else if crossed != pastHalf {
                    pastHalf = crossed
                    thresholdTicks += 1
                }
                dragProgress = Self.rubberBand(raw)
            }
            .onEnded { value in
                defer { isScrolling = nil }
                guard isScrolling != true else { return }
                let base = isOpen ? 1.0 : 0.0
                // predictedEndTranslation 已含惯性：甩一下也能开，慢慢拖不过半则缩回
                let projected = base + Double(value.predictedEndTranslation.width) * sign / travel
                setOpen(projected > Motion.settleFraction)
            }
    }

    /// 这一下拖动是不是在翻图标区。只有展开后才有可翻的东西；展开后竖着多过横着的就算翻、让给滚动，
    /// 否则手指竖着一划，只要带一点朝墙的偏移，托盘就被顺手缩回去了。
    private static func startsScrolling(isOpen: Bool, translation: CGSize) -> Bool {
        isOpen && abs(translation.width) < abs(translation.height)
    }

    /// 拉过头或往墙里推时的阻尼：越拉越沉，不会无限跟手。
    private static func rubberBand(_ x: Double) -> Double {
        if x > 1 { return 1 + 0.3 * tanh((x - 1) / 0.3) }
        if x < 0 { return -0.15 * tanh(-x / 0.15) }
        return x
    }

    /// 收起用的动画。`HomeView` 碰到地图时收侧栏也用它，两处手感一致。
    static func closeAnimation(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.4, dampingFraction: 0.82)
    }

    private func setOpen(_ open: Bool) {
        let animation: Animation
        if open {
            // 欠阻尼：过冲约 5%、约 0.45 秒稳定，就是水滴颤的那一下
            animation = reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.46, dampingFraction: 0.68)
        } else {
            animation = Self.closeAnimation(reduceMotion: reduceMotion)
        }
        withAnimation(animation) {
            dragProgress = nil
            isOpen = open
        }
    }

    private func select(_ entry: DockEntry) {
        // 长按滑动选择松手时，图标上的按钮也会跟着收到抬起：已经收起了就别再选第二遍
        guard isOpen else { return }
        setOpen(false)
        onSelect(entry)
    }

    /// 收起后停手 `fadeDelay` 秒，把手慢慢淡到 `fadedOpacity`。
    /// 每次计时依据（`FadeKey`）变化，旧的计时被取消、先亮起来再重新数。
    private func scheduleAutoFade(_ configuration: DockConfiguration) async {
        if isFaded {
            withAnimation(.easeOut(duration: 0.15)) { isFaded = false }
        }
        guard configuration.autoFade, !isOpen, dragProgress == nil, !isHidden else { return }

        try? await Task.sleep(for: .seconds(configuration.fadeDelay))
        guard !Task.isCancelled else { return }
        withAnimation(.easeInOut(duration: reduceMotion ? 0.3 : 0.8)) { isFaded = true }
    }

    /// 首次出现时探头：把手鼓出一点再缩回，只演一次。
    private func playIntroPeek() async {
        guard showsIntroPeek, !hasPeeked, !reduceMotion else { return }
        try? await Task.sleep(for: .seconds(1.2))
        guard !isOpen, dragProgress == nil, !isHidden else { return }
        withAnimation(.spring(response: 0.34, dampingFraction: 0.55)) { peek = 0.22 }
        try? await Task.sleep(for: .seconds(0.55))
        withAnimation(.spring(response: 0.5, dampingFraction: 0.75)) { peek = 0 }
        hasPeeked = true
    }
}

// MARK: - 托盘里的零件

/// 一个功能入口：iOS 风格的扁平图标——纯色圆角块加白色符号，没有渐变、高光和阴影。
/// 圆角取 22.37%，是 iOS 图标那条连续曲线的比例。
/// `framed` 时外面再套一圈玻璃底座（参考图 2 里每个图标外面那圈）：图标缩到底座的 87%（照参考图量的），
/// 点击范围仍是整个底座。设置页里入口列表用的是不带底座的。
struct DockTile: View {
    let entry: DockEntry
    let size: CGFloat
    var framed = true

    var body: some View {
        let art = framed ? size * 0.87 : size
        ZStack {
            if framed {
                bezel
            }
            RoundedRectangle(cornerRadius: art * 0.2237, style: .continuous)
                .fill(entry.tint)
                .frame(width: art, height: art)
                .overlay {
                    Image(systemName: entry.symbol)
                        .font(.system(size: art * 0.5, weight: .semibold))
                        .foregroundStyle(.white)
                }
        }
        .frame(width: size, height: size)
    }

    /// 底座：比图标大一圈的半透明圆角块，边上一圈亮边由上往下渐隐，下面垫一层淡淡的影子托起来。
    private var bezel: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
        return shape
            .fill(Color.white.opacity(0.15))
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.6), .white.opacity(0.08)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.8
                )
            }
            .shadow(color: .black.opacity(0.16), radius: 4, y: 2)
    }
}

/// 托盘底部的收起键：和图标底座同一套圆角，淡色的块带一圈亮边和一点影子，像参考图里压凹下去的那一块。
private struct DockCollapseLabel: View {
    let symbol: String
    let size: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
        shape
            .fill(Color.primary.opacity(0.1))
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.5), .white.opacity(0.06)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.8
                )
            }
            .shadow(color: .black.opacity(0.12), radius: 3, y: 1.5)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.38, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
    }
}

/// 按下时轻轻缩一下，松开弹回。
private struct DockPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}
