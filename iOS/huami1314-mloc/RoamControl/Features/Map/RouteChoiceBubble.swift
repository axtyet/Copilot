import SwiftUI

/// 地图上标在路线方案旁的耗时气泡，样式仿照苹果地图。
///
/// 选中的方案用实心蓝底白字，其余用白底蓝字。尖角朝下指着路线上的落点，
/// 所以挂到地图上时必须用 `anchor: .bottom`。
struct RouteChoiceBubble: View {
    let duration: String
    let badge: String?
    let isSelected: Bool
    let accessibilityText: String
    let action: () -> Void

    private static let durationFontSize: CGFloat = 13
    private static let badgeFontSize: CGFloat = 10
    private static let lineSpacing: CGFloat = 1
    private static let horizontalPadding: CGFloat = 9
    private static let verticalPadding: CGFloat = 5
    private static let tailSize = CGSize(width: 12, height: 6)

    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                VStack(spacing: Self.lineSpacing) {
                    Text(duration)
                        .font(.system(size: Self.durationFontSize, weight: .semibold))

                    if let badge {
                        Text(badge)
                            .font(.system(size: Self.badgeFontSize, weight: .medium))
                            .opacity(0.82)
                    }
                }
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, Self.horizontalPadding)
                .padding(.vertical, Self.verticalPadding)
                .background(fill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                BubbleTail()
                    .fill(fill)
                    .frame(width: Self.tailSize.width, height: Self.tailSize.height)
            }
            .foregroundStyle(isSelected ? Color.wlocOnAccent : Color.wlocAccentDeep)
            .compositingGroup()
            .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var fill: Color {
        isSelected ? .wlocAccent : Color(uiColor: .systemBackground)
    }

    // MARK: - 点按判定

    /// 以落点为基准，这个气泡在屏幕上占据的区域，四周再放宽一点。
    ///
    /// 落在气泡上的点按，地图自己的点按手势是否也会收到，取决于系统怎么分配
    /// 手势，不能指望；首页会按这个区域再判断一次。所以它必须罩得住气泡——
    /// 估小了，点在气泡边上会被当成在地图上选新地点，整个规划被清掉；
    /// 也不能一律按最大尺寸估——两个气泡挨得近时，点 B 会先落进 A 的框里。
    static func hitRect(anchoredAt anchor: CGPoint, duration: String, badge: String?) -> CGRect {
        let size = estimatedSize(duration: duration, badge: badge)
        let slop: CGFloat = 6
        return CGRect(
            x: anchor.x - size.width / 2 - slop,
            y: anchor.y - size.height - slop,
            width: size.width + slop * 2,
            height: size.height + slop * 2
        )
    }

    /// 按文字估出的气泡尺寸（含尖角），只会偏大、不会偏小。
    ///
    /// 字号固定、不随动态字体缩放，文字也不换行不截断，所以能按字形逐个估：
    /// 汉字是全角，宽约一个字号；数字、空格与字母都不超过字号的 0.66 倍。
    private static func estimatedSize(duration: String, badge: String?) -> CGSize {
        let durationWidth = textWidthUpperBound(duration, fontSize: durationFontSize)
        let badgeWidth = badge.map { textWidthUpperBound($0, fontSize: badgeFontSize) } ?? 0

        var height = verticalPadding * 2 + lineHeightUpperBound(fontSize: durationFontSize)
        if badge != nil {
            height += lineSpacing + lineHeightUpperBound(fontSize: badgeFontSize)
        }

        return CGSize(
            width: max(durationWidth, badgeWidth) + horizontalPadding * 2,
            height: height + tailSize.height
        )
    }

    private static func textWidthUpperBound(_ text: String, fontSize: CGFloat) -> CGFloat {
        text.unicodeScalars.reduce(0) { total, scalar in
            total + fontSize * (scalar.value >= 0x2E80 ? 1.04 : 0.66)
        }
    }

    /// 行高按 1.45 倍字号估：系统字体里的汉字是回落到苹方渲染的，苹方的上下
    /// 伸部比 SF 大，同一行混排时行高会被撑到约 1.4 倍，只按 SF 的 1.2 倍估会偏小。
    private static func lineHeightUpperBound(fontSize: CGFloat) -> CGFloat {
        (fontSize * 1.45).rounded(.up)
    }
}

/// 气泡底部指向落点的小尖角。
private struct BubbleTail: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

extension RouteAlternative {
    /// 按所选速度换算的耗时文字，例如「26 分钟」。
    ///
    /// 气泡的显示、气泡的点按判定、卡片上的方案按钮都从这里取，
    /// 判定框按的就是气泡上实际写着的那串字。
    func durationText(at speed: MovementSpeed) -> String {
        RouteMetricFormat.duration(duration(at: speed))
    }

    /// 朗读用的完整描述，例如「方案 2，28 分钟，2.3 公里，最短」。
    /// 地图气泡与卡片上的方案按钮共用，两处读出来才一致。
    func accessibilityDescription(number: Int, speed: MovementSpeed) -> String {
        var parts = [
            "方案 " + String(number),
            durationText(at: speed),
            RouteMetricFormat.distance(distance),
        ]
        if let badge {
            parts.append(badge)
        }
        return parts.joined(separator: "，")
    }
}
