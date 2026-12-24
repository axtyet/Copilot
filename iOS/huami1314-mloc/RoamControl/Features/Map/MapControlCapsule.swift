import SwiftUI

/// 地图右侧的控制胶囊：罗盘与「我的位置」收在同一粒玻璃里，样子照苹果地图。
///
/// 罗盘只在地图转过方向时才出现，所以只剩定位键时它是个圆，两个都在时是竖着的胶囊，
/// 罗盘出现、消失时胶囊跟着长高、缩短。两个键都没有（模拟中定位键不可用、地图又是正北）就整个不画。
struct MapControlCapsule: View {
    /// 地图当前朝向（0…360）。罗盘按它反向转动，N 始终指着真正的北。
    let heading: Double
    let showsCompass: Bool
    let showsLocation: Bool
    let isFindingLocation: Bool
    var reduceMotion = false
    let onResetHeading: () -> Void
    let onShowLocation: () -> Void

    /// 胶囊的宽与每个键的高，照苹果地图的截图量的：约 36 × 95 pt、两个键各占 48 pt 高，
    /// 所以是窄而高的胶囊；两端的半圆刚好圈住第一个和最后一个键。
    private static let width: CGFloat = 36
    private static let keyHeight: CGFloat = 48

    @ViewBuilder
    var body: some View {
        if showsCompass || showsLocation {
            VStack(spacing: 0) {
                if showsCompass {
                    Button(action: onResetHeading) {
                        CompassRoseDial()
                            .scaleEffect(0.82)
                            .rotationEffect(.degrees(-heading))
                            .frame(width: Self.width, height: Self.keyHeight)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(CapsuleKeyStyle())
                    .accessibilityLabel("地图回正北")
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
                }

                if showsLocation {
                    Button(action: onShowLocation) {
                        Group {
                            if isFindingLocation {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "location.fill")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.wlocAccentDeep)
                            }
                        }
                        .frame(width: Self.width, height: Self.keyHeight)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(CapsuleKeyStyle())
                    .disabled(isFindingLocation)
                    .accessibilityLabel("显示我的当前位置")
                }
            }
            .glassEffect(.regular, in: Capsule())
            .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
            .animation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.78), value: showsCompass)
            .transition(reduceMotion ? .opacity : .scale(scale: 0.8).combined(with: .opacity))
        }
    }
}

/// 键被按下时轻轻缩一下，松开弹回。
private struct CapsuleKeyStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

/// 罗盘小表盘：四个方位字母围一圈，N 是红的。
private struct CompassRoseDial: View {
    var body: some View {
        ZStack {
            Circle()
                .fill(.primary.opacity(0.06))

            Circle()
                .strokeBorder(.primary.opacity(0.28), lineWidth: 0.8)

            Text("N")
                .foregroundStyle(.red)
                .offset(y: -10.5)

            Text("E")
                .offset(x: 10.5)

            Text("S")
                .offset(y: 10.5)

            Text("W")
                .offset(x: -10.5)

            Circle()
                .fill(.primary.opacity(0.65))
                .frame(width: 3, height: 3)
        }
        .font(.system(size: 7.5, weight: .bold, design: .rounded))
        .foregroundStyle(.primary.opacity(0.78))
        .frame(width: 34, height: 34)
    }
}

#Preview {
    VStack(spacing: 24) {
        MapControlCapsule(
            heading: 35, showsCompass: true, showsLocation: true, isFindingLocation: false,
            onResetHeading: {}, onShowLocation: {}
        )
        MapControlCapsule(
            heading: 0, showsCompass: false, showsLocation: true, isFindingLocation: false,
            onResetHeading: {}, onShowLocation: {}
        )
    }
    .padding(40)
    .background(Color(red: 0.74, green: 0.86, blue: 0.78))
}
