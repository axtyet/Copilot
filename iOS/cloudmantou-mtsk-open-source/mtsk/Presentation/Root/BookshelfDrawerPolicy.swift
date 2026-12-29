import CoreGraphics
import Foundation

enum BookshelfDrawerPolicy {
    static func menuWidth(windowWidth: CGFloat, isModern: Bool, classicVisibleStrip: CGFloat = 90) -> CGFloat {
        guard windowWidth > 0 else { return 0 }
        if isModern { return min(windowWidth * 0.72, 320) }
        return min(max(windowWidth - classicVisibleStrip, 300), 470)
    }

    /// 抽屉拉开进度（0 收起 … 1 全开）：书架页推挤、圆角阴影与抽屉视差共用这一口径。
    /// 窗口宽度未就绪（`menuWidth == 0`）时返回 0。
    static func progress(offset: CGFloat, menuWidth: CGFloat) -> CGFloat {
        guard menuWidth > 0 else { return 0 }
        return min(max(offset / menuWidth, 0), 1)
    }

    /// 手势方向锁定结果：一旦判定为 `.horizontal` 或 `.vertical`，同一次触摸内不再翻转，
    /// 避免竖向滚动中途手指弧线偏移把抽屉或书籍左滑突然拽出来。
    enum AxisDecision: Equatable {
        case undecided
        case horizontal
        case vertical
    }

    /// 松手后抽屉落到哪一端（0 = 关，width = 开）。只会落在两端，不会停在中间。
    ///
    /// 为了避免误触：从关闭状态要拖过菜单宽度的 30% 才会打开，拖得不够松手就收回去；
    /// 打开状态同理，往回拖过 30% 才会关上。快速甩动也要先真的拖出一小段（15%）才算，
    /// 手指轻轻蹭一下边缘、或者很短的滑动，都不会把侧栏带出来。
    static let commitFraction: CGFloat = 0.3
    /// 横向位移需明显大于纵向位移（约小于 36° 仰角）才接管横滑，避开单手拇指竖滑的自然弧线。
    static let horizontalDominanceRatio: CGFloat = 1.35
    private static let flickMinimumTravelFraction: CGFloat = 0.15
    private static let flickProjectedFraction: CGFloat = 0.6
    private static let classificationMinimumDistance: CGFloat = 10

    /// 左边缘保留原有入口。其余位置让横向滚动、图表等控件优先处理。
    static let leftEdgeActivationWidth: CGFloat = 40

    enum RightSwipeAction: Equatable {
        case openDrawer
        case stepBack(to: HomeMode)
    }

    /// 判断当前触摸起点是否允许启动首页水平手势。
    static func allowsHorizontalDragStart(
        page: HomeMode,
        drawerOffset: CGFloat,
        startX: CGFloat,
        inReservedArea: Bool
    ) -> Bool {
        drawerOffset >= 0.5 || page == .bookshelf || startX <= leftEdgeActivationWidth || !inReservedArea
    }

    /// 根据当前可见首页标签顺序决定右滑动作：最左页打开抽屉，其余页退回左侧相邻页。
    static func rightSwipeAction(
        currentPage: HomeMode,
        orderedPages: [HomeMode]
    ) -> RightSwipeAction {
        if let index = orderedPages.firstIndex(of: currentPage), index > 0 {
            return .stepBack(to: orderedPages[index - 1])
        }
        return .openDrawer
    }

    static func classifyDrawerDrag(
        drawerOffset: CGFloat,
        translation: CGSize,
        isBlockingDrawer: Bool
    ) -> AxisDecision {
        let dx = translation.width
        let dy = translation.height
        guard hypot(dx, dy) >= classificationMinimumDistance else { return .undecided }
        guard abs(dx) > abs(dy) * horizontalDominanceRatio else { return .vertical }
        if drawerOffset < 0.5 {
            // 抽屉关闭时：有已展开/正在左滑的书籍行，或者手势是往左滑，整次触摸直接锁定忽略。
            if isBlockingDrawer || dx <= 0 { return .vertical }
        } else if dx >= 0 {
            return .vertical
        }
        return .horizontal
    }

    /// 滚动容器的尺寸是否属于「横向滚动区」（发现页频道栏、筛选项、横向书单等）。
    /// 这类容器自己消费横向滑动：从它们上面起手时不拉起抽屉，避免和容器滚动同时发生。
    ///
    /// 判定要求横向真的溢出、纵向不溢出：纵向主滚动页（内容同时超出高度）与抽屉自身的
    /// 纵向菜单都会排除，即使其内容宽度有轻微溢出也不影响抽屉手势。
    /// 容差 1pt 吸收像素取整；容器尚未布局（宽或高为 0）时不算横向滚动区。
    static func isHorizontalScroller(contentSize: CGSize, boundsSize: CGSize) -> Bool {
        guard boundsSize.width > 0, boundsSize.height > 0 else { return false }
        let horizontalOverflow = contentSize.width > boundsSize.width + 1
        let verticalOverflow = contentSize.height > boundsSize.height + 1
        return horizontalOverflow && !verticalOverflow
    }

    /// 判断右滑退回上一页是否达到提交阈值（拖过距离阈值，或短促甩动且预测位移足够）。
    static func shouldCommitStepBack(
        pageWidth: CGFloat,
        translation: CGFloat,
        predicted: CGFloat
    ) -> Bool {
        guard translation > 0 else { return false }
        let distanceThreshold = max(60, pageWidth * 0.22)
        if translation >= distanceThreshold { return true }
        return translation >= 28 && predicted >= 90
    }

    static func target(width: CGFloat, start: CGFloat, translation: CGFloat, predicted: CGFloat) -> CGFloat {
        guard width > 0 else { return 0 }
        let current = min(max(start + translation, 0), width)
        let projected = min(max(start + predicted, 0), width)
        if start < width * 0.5 {
            let dragged = current >= width * commitFraction
            let flicked = current >= width * flickMinimumTravelFraction && projected >= width * flickProjectedFraction
            return dragged || flicked ? width : 0
        }
        let dragged = current <= width * (1 - commitFraction)
        let flicked = current <= width * (1 - flickMinimumTravelFraction) && projected <= width * (1 - flickProjectedFraction)
        return dragged || flicked ? 0 : width
    }

    /// 供 UIKit 弹簧动画使用的物理参数（等价于 SwiftUI `.spring(response:dampingFraction:)`）。
    struct SpringPhysics: Equatable, Sendable {
        let stiffness: CGFloat
        let damping: CGFloat
        let normalizedInitialVelocity: CGFloat
    }

    /// 由响应时间、阻尼比与当前/目标偏移及手势速度换算 `UISpringTimingParameters` 所需的刚度、阻尼与归一化初速度。
    ///
    /// - 单位质量 `m = 1` 下，无阻尼角频率 `ω = 2π / response`，刚度 `k = ω²`，阻尼 `c = 2ζω`。
    /// - 归一化初速度定义为 `velocityX / (target - current)`，并限幅到 `[-18, 18]`，避免极速甩动产生过冲尖峰。
    static func springPhysics(
        response: Double,
        dampingFraction: Double,
        currentOffset: CGFloat,
        targetOffset: CGFloat,
        velocityX: CGFloat
    ) -> SpringPhysics {
        let clampedResponse = max(response, 0.12)
        let clampedDamping = min(max(dampingFraction, 0.5), 1.2)
        let omega = 2.0 * Double.pi / clampedResponse
        let stiffness = CGFloat(omega * omega)
        let damping = CGFloat(2.0 * clampedDamping * omega)
        let remaining = targetOffset - currentOffset
        let normalizedVelocity: CGFloat
        if abs(remaining) > 1 {
            let raw = velocityX / remaining
            normalizedVelocity = min(max(raw, -18), 18)
        } else {
            normalizedVelocity = 0
        }
        return SpringPhysics(
            stiffness: stiffness,
            damping: damping,
            normalizedInitialVelocity: normalizedVelocity
        )
    }

    /// 推挤页面的显式阴影路径矩形：从局部 `x = leadingInset` 起步，仅在主页右侧与底边生成阴影，
    /// 配合正向水平偏移可确保投影不向左越过页面左缘（`x <= 0`），避免玻璃抽屉右缘透出黑线。
    static func contentShadowRect(in bounds: CGRect, leadingInset: CGFloat = 24) -> CGRect? {
        guard bounds.width > leadingInset, bounds.height > 0 else { return nil }
        return CGRect(
            x: leadingInset,
            y: 0,
            width: bounds.width - leadingInset,
            height: bounds.height
        )
    }
}
