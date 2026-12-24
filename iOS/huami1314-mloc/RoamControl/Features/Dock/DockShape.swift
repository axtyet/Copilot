import SwiftUI

/// 侧栏形状的手感常量。
///
/// 这批数是照两张参考图量出来的：把手（收起态）与托盘（展开态）的轮廓各取几十个点，
/// 用三次贝塞尔拟合后，叠回原图核对，平均偏差约 1 像素、最大不到尺寸的 2.5%。
/// 手感不对只改这里，不用碰路径代码。
enum DockTuning {
    /// 凹圆角（墙面 → 把手）的贝塞尔手柄系数。越大越贴近直角、两端拖尾越长。
    static let filletK: CGFloat = 0.725
    /// 凸圆角手柄系数。0.5523 是正圆；把手略圆滑，托盘更方一点。
    static let cornerKHandle: CGFloat = 0.575
    static let cornerKTray: CGFloat = 0.64

    // 把手：以凸出量 P 为单位
    static let handleTailRatio: CGFloat = 0.675      // 凹圆角沿墙方向的长度
    static let handleDepthRatio: CGFloat = 0.586     // 凹圆角向外的深度
    static let handleCornerXRatio: CGFloat = 0.413   // 外侧凸圆角横向半径
    static let handleCornerYRatio: CGFloat = 0.525   // 外侧凸圆角纵向半径（比横向大，所以不是正圆）

    // 托盘：以托盘宽 W 为单位
    static let trayCornerRatio: CGFloat = 0.34       // 三个凸圆角的半径，与图标圆角 + 内边距同心
    static let trayTailLengthRatio: CGFloat = 0.42   // 底部凹圆角沿墙长度
    static let trayTailDepthRatio: CGFloat = 0.50    // 底部凹圆角向外深度

    // 拉出过程里的「水滴」
    /// 拉到一半时，顶部颈部多拉长的比例。让颈部在一半处才断开，而不是刚一拉就断。
    static let neckStretch: CGFloat = 0.6
    /// 底部凹圆角在拉到一半时多拉长的比例。
    static let tailStretch: CGFloat = 0.8
    /// 拉到一半时整体高度的收缩，模拟体积守恒。
    static let squash: CGFloat = 0.06

    /// 胶囊收起态：拉到这个进度，胶囊已经完全变成水滴形，此后每一帧都与「水滴」样式逐帧一致。
    /// 拉出来的那段动画用户觉得好，所以胶囊只占开头这一小截，之后一点都不改。
    static let capsuleFade: CGFloat = 0.2

    /// 形状向屏外多画的一截，让玻璃与屏幕边缘长在一起，墙侧不露玻璃的边。
    static let bleed: CGFloat = 6
}

/// 把用户配置落成具体尺寸。形状与内容共用这一份，托盘高度只算一次，两边不会对不上。
struct DockLayout: Equatable {
    /// 各段留白占图标外框的比例，同样是从参考图量出来的。
    private enum Ratio {
        static let trayWidth: CGFloat = 1.42
        static let topPadding: CGFloat = 0.41
        static let gapBeforeDivider: CGFloat = 0.256
        static let gapAfterDivider: CGFloat = 0.32
        static let collapseButton: CGFloat = 0.93
        static let bottomPadding: CGFloat = 0.47
    }

    static let dividerHeight: CGFloat = 1
    /// 托盘上下至少离可用区域边缘这么远。
    static let edgeMargin: CGFloat = 12

    let side: DockSide
    let handleStyle: DockHandleStyle
    /// 胶囊圆角大小，1 是横向半径正好为凸出量的一半；默认取参考图把手的圆钝角。
    let capsuleCornerScale: CGFloat
    let handleReach: CGFloat
    let handleLength: CGFloat
    let softness: CGFloat
    let iconSize: CGFloat
    let iconSpacing: CGFloat
    let entryCount: Int
    /// 图标区真正露出来的高度。放得下就是全部图标的总高；放不下就截短，其余的手指上下滑着看。
    let entriesViewportHeight: CGFloat

    init(configuration: DockConfiguration, availableHeight: CGFloat) {
        side = configuration.side
        handleStyle = configuration.handleStyle
        capsuleCornerScale = CGFloat(configuration.capsuleCornerScale)
        handleReach = CGFloat(configuration.handleReach)
        handleLength = CGFloat(configuration.handleLength)
        softness = CGFloat(configuration.softness)
        iconSize = CGFloat(configuration.iconSize)
        iconSpacing = CGFloat(configuration.iconSpacing)
        entryCount = max(configuration.visibleEntries.count, 1)

        // 屏幕不够高（横屏、图标调得很大）就把图标区截短、让它能滑，而不是把图标缩小。至少露出两个。
        let icon = CGFloat(configuration.iconSize)
        let spacing = CGFloat(configuration.iconSpacing)
        let count = max(configuration.visibleEntries.count, 1)
        let content = Self.contentHeight(icon: icon, spacing: spacing, count: count)
        let room = max(availableHeight - 2 * Self.edgeMargin - Self.chromeHeight(icon: icon), 0)
        let minimum = min(content, Self.contentHeight(icon: icon, spacing: spacing, count: 2))
        entriesViewportHeight = min(content, max(room, minimum))
    }

    /// 图标区里全部图标加间距的总高。
    private static func contentHeight(icon: CGFloat, spacing: CGFloat, count: Int) -> CGFloat {
        let n = CGFloat(count)
        return n * icon + max(n - 1, 0) * spacing
    }

    /// 图标区之外的所有高度：上边距、分隔线前后的空隙、分隔线、收起键、下边距。
    private static func chromeHeight(icon: CGFloat) -> CGFloat {
        icon * (Ratio.topPadding + Ratio.gapBeforeDivider + Ratio.gapAfterDivider
            + Ratio.collapseButton + Ratio.bottomPadding) + dividerHeight
    }

    var entriesContentHeight: CGFloat {
        Self.contentHeight(icon: iconSize, spacing: iconSpacing, count: entryCount)
    }

    /// 图标没法一次全露出来，需要手指上下滑。
    var isScrollable: Bool {
        entriesContentHeight > entriesViewportHeight + 0.5
    }

    var trayWidth: CGFloat { iconSize * Ratio.trayWidth }
    var trayHeight: CGFloat { Self.chromeHeight(icon: iconSize) + entriesViewportHeight }
    var topPadding: CGFloat { iconSize * Ratio.topPadding }
    var gapBeforeDivider: CGFloat { iconSize * Ratio.gapBeforeDivider }
    var gapAfterDivider: CGFloat { iconSize * Ratio.gapAfterDivider }
    var collapseButtonSize: CGFloat { iconSize * Ratio.collapseButton }
    var bottomPadding: CGFloat { iconSize * Ratio.bottomPadding }

    /// 第 `index` 个入口图标的中心，自托盘上沿算起。
    func tileCenter(_ index: Int) -> CGFloat {
        topPadding + CGFloat(index) * (iconSize + iconSpacing) + iconSize / 2
    }

    /// 分隔线中心，自托盘上沿算起。
    var dividerCenter: CGFloat {
        topPadding + entriesViewportHeight + gapBeforeDivider + Self.dividerHeight / 2
    }

    /// 收起键中心，自托盘上沿算起。
    var collapseCenter: CGFloat {
        dividerCenter + Self.dividerHeight / 2 + gapAfterDivider + collapseButtonSize / 2
    }

    /// 画布 = 托盘外框 + 余量：横向给弹簧过冲，纵向给上下两端凹圆角的拖尾。
    var canvasSize: CGSize {
        CGSize(width: trayWidth + 18, height: trayHeight + 2 * (trayWidth * 1.3 + 16))
    }
}

/// 某一进度下的几何。单位 pt，墙在 x = 0，向外为正，y 向下。
struct DockMetrics: Equatable {
    var reach: CGFloat
    var halfHeight: CGFloat
    /// 顶部墙面圆角的纵向长度。正：凹圆角，在顶边之上沿墙；负：凸圆角，在顶边之下。
    var topLength: CGFloat
    var topDepth: CGFloat
    var bottomLength: CGFloat
    var bottomDepth: CGFloat
    var cornerX: CGFloat
    var cornerY: CGFloat
    var cornerK: CGFloat

    /// 保证路径合法：各段非负、横向不重叠、不超出外框。弹簧过冲到 0 以下或 1 以上时也成立。
    func clamped() -> DockMetrics {
        let reach = max(self.reach, 4)
        let halfHeight = max(self.halfHeight, 8)
        let cornerX = min(max(self.cornerX, 0), reach * 0.5)
        let cornerY = min(max(self.cornerY, 0), halfHeight)
        // 墙面圆角的横向深度 + 外侧圆角的横向半径 ≤ 凸出量，否则顶边会「倒着走」
        let room = max(reach - cornerX, 0)
        var topLength = self.topLength
        var bottomLength = self.bottomLength
        if topLength < 0 { topLength = -min(-topLength, halfHeight) }
        if bottomLength < 0 { bottomLength = -min(-bottomLength, halfHeight) }
        return DockMetrics(
            reach: reach,
            halfHeight: halfHeight,
            topLength: topLength,
            topDepth: min(max(topDepth, 0), room),
            bottomLength: bottomLength,
            bottomDepth: min(max(bottomDepth, 0), room),
            cornerX: cornerX,
            cornerY: cornerY,
            cornerK: cornerK
        )
    }
}

private func blend(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
    a + (b - a) * t
}

private func smoothstep(_ x: CGFloat) -> CGFloat {
    let t = min(max(x, 0), 1)
    return t * t * (3 - 2 * t)
}

extension DockLayout {
    /// 进度 0 是把手，1 是托盘；弹簧过冲时会略小于 0 或大于 1，公式照样外推。
    func metrics(at progress: Double) -> DockMetrics {
        let t = CGFloat(progress)
        let reachA = handleReach
        let reachB = trayWidth
        let halfHeightA = handleLength / 2
        let halfHeightB = trayHeight / 2

        // 收起态：弯月面凹圆角，以横向深度为尺寸
        let depthA = min(DockTuning.handleDepthRatio * reachA * softness, 0.8 * reachA)
        let tailRatio = DockTuning.handleTailRatio / DockTuning.handleDepthRatio
        let tailA = DockTuning.handleTailRatio * reachA * softness
        let cornerXA = DockTuning.handleCornerXRatio * reachA
        let cornerYA = DockTuning.handleCornerYRatio * reachA

        // 展开态
        let radiusB = DockTuning.trayCornerRatio * reachB
        let tailB = DockTuning.trayTailLengthRatio * reachB * softness
        let depthB = min(DockTuning.trayTailDepthRatio * reachB * softness, 0.8 * reachB)

        let settled = min(max(t, 0), 1)
        let swell = sin(CGFloat.pi * settled)

        let reach = blend(reachA, reachB, t)
        let halfHeight = blend(halfHeightA, halfHeightB, Self.heightProgress(t)) * (1 - DockTuning.squash * swell)

        // 顶部：凹 → 凸。中途多拉长一截，把「颈部断开」推迟到接近一半。
        let topSize = blend(depthA, -radiusB, t) + DockTuning.neckStretch * depthA * swell

        // 底部：凹圆角一直在，随展开变大；中途同样拉长。
        var bottomLength = blend(tailA, tailB, t) + DockTuning.tailStretch * tailA * swell
        var bottomDepth = blend(depthA, depthB, t)

        var cornerX = blend(cornerXA, radiusB, t)
        var cornerY = blend(cornerYA, radiusB, t)
        let cornerK = blend(DockTuning.cornerKHandle, DockTuning.cornerKTray, settled)

        let top = Self.wallCorner(size: topSize, tailRatio: tailRatio)
        var topLength = top.length
        var topDepth = top.depth

        // 胶囊收起态：起点是胶囊，拉到 capsuleFade 时与水滴样式完全重合，此后一点不改，
        // 所以拉出来那一段动画还是原来的。
        let capsuleWeight: CGFloat = handleStyle == .capsule ? 1 - smoothstep(t / DockTuning.capsuleFade) : 0
        if capsuleWeight > 0 {
            // 四个角都是参考图把手那种圆钝的椭圆凸角（横向小一点、纵向大一点，顶边有一小段是平的）。
            // 墙侧两个角由凹圆角（弯月面）翻成同样的凸圆角：墙面圆角是（长、深）两个量，
            // 各自混到胶囊的（−纵向半径、横向半径）上；翻过 0 的那一刻长度≈0，顶边直连到墙，
            // 是干净的直角，不会出现斜坡。
            let corner = Self.capsuleCorner(reach: reachA, length: handleLength, scale: capsuleCornerScale)
            topLength = blend(topLength, -corner.y, capsuleWeight)
            topDepth = blend(topDepth, corner.x, capsuleWeight)
            bottomLength = blend(bottomLength, -corner.y, capsuleWeight)
            bottomDepth = blend(bottomDepth, corner.x, capsuleWeight)
            cornerX = blend(cornerX, corner.x, capsuleWeight)
            cornerY = blend(cornerY, corner.y, capsuleWeight)
        }

        return DockMetrics(
            reach: reach,
            halfHeight: halfHeight,
            topLength: topLength,
            topDepth: topDepth,
            bottomLength: bottomLength,
            bottomDepth: bottomDepth,
            cornerX: cornerX,
            cornerY: cornerY,
            cornerK: cornerK
        ).clamped()
    }

    /// 高度进度：前半程慢（先向外鼓），后半程快（展开成托盘）。
    ///
    /// 0…1 用 t²(2−t)：起点斜率 0、终点斜率 1，弹簧过冲时高度与宽度同比例，不会突兀拉长；
    /// t < 0（回弹）只给一点点收缩；t > 1 沿终点斜率外推。
    private static func heightProgress(_ t: CGFloat) -> CGFloat {
        if t <= 0 { return t * 0.25 }
        if t >= 1 { return t }
        return t * t * (2 - t)
    }

    /// 胶囊四个角的半径（x 横向，y 纵向）。纵横比取参考图把手实测的 0.525 / 0.413，
    /// 所以是圆钝的椭圆角，不是正半圆；纵向不超过半个把手长。
    private static func capsuleCorner(reach: CGFloat, length: CGFloat, scale: CGFloat) -> (x: CGFloat, y: CGFloat) {
        let x = scale * reach / 2
        let y = min(x * DockTuning.handleCornerYRatio / DockTuning.handleCornerXRatio, length / 2)
        return (x, y)
    }

    /// 墙面圆角的 (纵向长度, 横向深度)。size > 0 是凹圆角（弯月面），size < 0 是凸圆角（正圆）。
    ///
    /// 两种形态在 size = 0 处长度与深度同时归零，所以颈部「断开」那一刻是干净的直角，
    /// 不会出现一段斜坡。
    private static func wallCorner(size: CGFloat, tailRatio: CGFloat) -> (length: CGFloat, depth: CGFloat) {
        if size >= 0 { return (size * tailRatio, size) }
        return (size, -size)
    }
}

/// 侧栏的玻璃轮廓。`progress` 为 0 是水滴形的把手，为 1 是展开的托盘，之间连续变形。
///
/// 墙在 `rect` 的边缘（左侧停靠取 minX，右侧取 maxX），形状以 `rect.midY` 为纵向中心。
/// `progress` 是可动画数据：弹簧驱动它时，轮廓每一帧都由 `metrics(at:)` 重新算，
/// 过冲就是自然的果冻回弹。
struct DockShape: Shape {
    var layout: DockLayout
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let m = layout.metrics(at: progress)
        let sign: CGFloat = layout.side == .leading ? 1 : -1
        let wallX = layout.side == .leading ? rect.minX : rect.maxX
        let top = rect.midY - m.halfHeight
        let bottom = rect.midY + m.halfHeight

        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: wallX + sign * x, y: y)
        }

        var path = Path()

        // 1) 顶部墙面圆角：墙上 (0, top − L) → 顶边 (D, top)
        let topK = m.topLength >= 0 ? DockTuning.filletK : m.cornerK
        let start = point(0, top - m.topLength)
        path.move(to: start)
        path.addCurve(
            to: point(m.topDepth, top),
            control1: point(0, start.y + topK * m.topLength),
            control2: point(m.topDepth - topK * m.topDepth, top)
        )

        // 2) 顶边直线，到外侧圆角起点
        let cornerStart = m.reach - m.cornerX
        path.addLine(to: point(cornerStart, top))

        // 3) 右上凸圆角
        path.addCurve(
            to: point(m.reach, top + m.cornerY),
            control1: point(cornerStart + m.cornerK * m.cornerX, top),
            control2: point(m.reach, top + m.cornerY - m.cornerK * m.cornerY)
        )

        // 4) 外缘
        path.addLine(to: point(m.reach, bottom - m.cornerY))

        // 5) 右下凸圆角
        path.addCurve(
            to: point(cornerStart, bottom),
            control1: point(m.reach, bottom - m.cornerY + m.cornerK * m.cornerY),
            control2: point(cornerStart + m.cornerK * m.cornerX, bottom)
        )

        // 6) 底边直线，到底部墙面圆角起点
        path.addLine(to: point(m.bottomDepth, bottom))

        // 7) 底部墙面圆角：(D, bottom) → 墙上 (0, bottom + L)
        let bottomK = m.bottomLength >= 0 ? DockTuning.filletK : m.cornerK
        let end = point(0, bottom + m.bottomLength)
        path.addCurve(
            to: end,
            control1: point(m.bottomDepth - bottomK * m.bottomDepth, bottom),
            control2: point(0, end.y - bottomK * m.bottomLength)
        )

        // 8) 沿墙回到起点；向屏外多画一截，墙侧不留玻璃的边
        path.addLine(to: point(-DockTuning.bleed, end.y))
        path.addLine(to: point(-DockTuning.bleed, start.y))
        path.closeSubpath()
        return path
    }
}
