import MapKit
import SwiftUI

/// 地球上一个收藏点的摆放结果。
struct GlobePinPlacement: Identifiable {
    let target: LocationTarget
    /// 是否带标签。离镜头中心最近的几个带标签，其余只画小圆点。
    let showsLabel: Bool
    /// 0...1：1 完全可见，0 在地平线之后。越靠近球体边缘越小。
    let visibility: Double
    /// 杆子长度（点）。已按可见度缩放：临近边缘时变短，像沉了下去。
    let stemLength: CGFloat

    var id: String { target.id }

    /// 圆点中心在整个标注里的相对位置。拿它当 `Annotation` 的锚点，圆点中心就正好落在坐标上。
    var anchor: UnitPoint {
        let total = showsLabel
            ? GlobePinLayout.labelHeight + stemLength + GlobePinLayout.dotAreaHeight
            : GlobePinLayout.dotAreaHeight
        let centerFromTop = total - GlobePinLayout.dotAreaHeight / 2
        return UnitPoint(x: 0.5, y: centerFromTop / total)
    }
}

/// 决定哪些收藏点出现在地球上、带不带标签、沉得多深。
///
/// 球背面的点本来就不该看见：按镜头中心到点的球面夹角和地平线比较，
/// 越过地平线的点不画，临近地平线的点渐变。不需要把所有点位同时摆在球上。
enum GlobePinLayout {
    /// 同时带标签的上限。再多会挤成一团，其余的只画小圆点。
    static let maxLabelled = 10
    static let labelHeight: CGFloat = 26
    static let labelMaxWidth: CGFloat = 150
    /// 圆点所在方块的边长，同时是它的点击区域。
    static let dotAreaHeight: CGFloat = 26

    /// 杆子的三档长度。按坐标固定分档而不是按排名：镜头一转，标签不会来回换高度。
    private static let stemLengths: [CGFloat] = [34, 56, 78]

    private struct Candidate {
        let target: LocationTarget
        let angle: Double
        let visibility: Double
    }

    static func placements(for targets: [LocationTarget], camera: MapCamera?) -> [GlobePinPlacement] {
        let horizon: Double? = camera.map { camera in
            // 斜着看时相机的离地高度是视距乘上俯仰角的余弦。
            let pitch = min(max(camera.pitch, 0), 80)
            return GlobeMath.horizonAngle(altitude: camera.distance * cos(GlobeMath.radians(pitch)))
        }

        var candidates: [Candidate] = []
        for target in targets {
            var angle = 0.0
            var visibility = 1.0
            if let camera, let horizon {
                angle = GlobeMath.angle(from: camera.centerCoordinate, to: target.coordinate)
                visibility = GlobeMath.visibility(angle: angle, horizon: horizon)
            }
            if visibility > 0.01 {
                candidates.append(Candidate(target: target, angle: angle, visibility: visibility))
            }
        }
        candidates.sort { $0.angle < $1.angle }

        return candidates.enumerated().map { index, candidate in
            GlobePinPlacement(
                target: candidate.target,
                showsLabel: index < maxLabelled,
                visibility: candidate.visibility,
                stemLength: stemLength(for: candidate.target) * CGFloat(candidate.visibility)
            )
        }
    }

    private static func stemLength(for target: LocationTarget) -> CGFloat {
        stemLengths[Int(abs(target.longitude * 997)) % stemLengths.count]
    }
}

/// 立在球面上的一枚收藏点：顶部是标签（备注名），细杆向下连到球面上的圆点。
///
/// 点标签前往，长按可以修改备注。越靠近球体边缘越淡、越矮，到地平线后就沉下去不见了。
struct GlobePinView: View {
    let placement: GlobePinPlacement
    let onSelect: () -> Void
    let onEditRemark: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if placement.showsLabel {
                label
                stem
            }
            dot
        }
        .opacity(placement.visibility)
        .scaleEffect(0.6 + 0.4 * placement.visibility, anchor: placement.anchor)
        .contextMenu {
            Button("前往", systemImage: "location.fill", action: onSelect)
            Button("修改备注", systemImage: "pencil", action: onEditRemark)
        }
    }

    private var label: some View {
        Button(action: onSelect) {
            Text(placement.target.name)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(maxWidth: GlobePinLayout.labelMaxWidth)
                .frame(height: GlobePinLayout.labelHeight)
                .background(.black.opacity(0.6), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.35), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(placement.target.name)
        .accessibilityHint("前往这个地点")
    }

    private var stem: some View {
        Rectangle()
            .fill(.white.opacity(0.8))
            .frame(width: 1, height: max(placement.stemLength, 0))
    }

    private var dot: some View {
        Circle()
            .fill(.cyan)
            .frame(width: 9, height: 9)
            .overlay(Circle().strokeBorder(.white, lineWidth: 1))
            .shadow(color: .cyan.opacity(0.8), radius: 4)
            .frame(width: GlobePinLayout.dotAreaHeight, height: GlobePinLayout.dotAreaHeight)
            .contentShape(Rectangle())
            .onTapGesture(perform: onSelect)
    }
}

/// 正在模拟的位置：绿色圆点加一圈光晕，和收藏点区分开。
struct GlobeSimulationMarker: View {
    var body: some View {
        ZStack {
            Circle()
                .fill(.green.opacity(0.25))
                .frame(width: 34, height: 34)
            Circle()
                .fill(.green)
                .frame(width: 14, height: 14)
                .overlay(Circle().strokeBorder(.white, lineWidth: 2))
        }
        .accessibilityLabel("模拟中的位置")
    }
}

/// 地球视图的界面浮层：左上退出，顶部标题，底部操作提示。
struct GlobeHUD: View {
    let favouriteCount: Int
    /// 路线在跑时不能换目的地（与收藏夹里选点同一条规矩），此时标签点了不会前往。
    let isDestinationLocked: Bool
    let isFlying: Bool
    let onClose: () -> Void

    var body: some View {
        VStack {
            ZStack {
                HStack {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 44)
                            .glassEffect(.regular, in: Circle())
                            .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
                    }
                    .buttonStyle(.plain)
                    .disabled(isFlying)
                    .accessibilityLabel("退出地球视图")

                    Spacer()
                }

                Text("收藏地球")
                    .font(.headline)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glassEffect(.regular, in: Capsule())
            }

            Spacer()

            if !isFlying {
                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
        .padding(.horizontal, 16)
        .safeAreaPadding(.top)
        .padding(.top, 8)
        .padding(.bottom, 24)
    }

    private var hint: String {
        if isDestinationLocked {
            return "路线进行中，先停止才能前往收藏的地点。"
        }
        return favouriteCount == 0
            ? "还没有收藏。在地图上选好地点，点心形图标就能收藏。"
            : "拖动转动地球 · 点标签前往 · 长按标签修改备注"
    }
}

extension View {
    /// 进入地球视图时，把首页的搜索栏、卡片等浮层藏起来。只是看不见也点不到，状态原样保留。
    func globeHidden(_ hidden: Bool) -> some View {
        opacity(hidden ? 0 : 1)
            .allowsHitTesting(!hidden)
            .accessibilityHidden(hidden)
            .animation(.easeInOut(duration: 0.3), value: hidden)
    }
}
