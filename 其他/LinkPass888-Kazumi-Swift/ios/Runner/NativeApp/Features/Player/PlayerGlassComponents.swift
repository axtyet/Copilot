import SwiftUI
import UIKit

struct SurfaceTouchGesturesModifier<Drag: Gesture>: ViewModifier {
    let isEnabled: Bool
    let isSurfaceLocked: Bool
    let width: CGFloat
    let onDoubleTap: (CGFloat) -> Void
    let onSingleTap: () -> Void
    let dragGesture: Drag
    let isLongPressEnabled: Bool
    let onLongPressTriggered: () -> Void
    let onPressingChanged: (Bool) -> Void

    func body(content: Content) -> some View {
        let tapGesture = ExclusiveGesture(
            SpatialTapGesture(count: 2),
            SpatialTapGesture(count: 1)
        )
        .onEnded { value in
            switch value {
            case .first(let tap):
                onDoubleTap(tap.location.x)
            case .second:
                onSingleTap()
            }
        }

        return content
            .gesture(
                ExclusiveGesture(dragGesture, tapGesture),
                including: isEnabled ? .all : .none
            )
            .onLongPressGesture(minimumDuration: 0.5, maximumDistance: 24) {
                guard isEnabled, isLongPressEnabled else { return }
                onLongPressTriggered()
            } onPressingChanged: { pressing in
                guard isEnabled, isLongPressEnabled else {
                    if !pressing { onPressingChanged(false) }
                    return
                }
                onPressingChanged(pressing)
            }
    }
}

struct PlayerBoxModifier: ViewModifier {
    var fillsWindow: Bool
    var aspectRatio: CGFloat

    func body(content: Content) -> some View {
        content
            .aspectRatio(aspectRatio, contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: fillsWindow ? .infinity : nil)
    }
}

struct DanmakuSettingsGlyph: View {
    var color: Color = .white

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(lineWidth: 1.6)
                .frame(width: 18.5, height: 15.5)
                .overlay {
                    VStack(spacing: 2.5) {
                        Capsule()
                            .frame(width: 9, height: 1.6)
                            .offset(x: -1.5)
                        Capsule()
                            .frame(width: 7, height: 1.6)
                            .offset(x: 2)
                    }
                }
                .offset(x: -1, y: -1)
                .overlay(alignment: .bottomTrailing) {
                    Circle()
                        .frame(width: 9.5, height: 9.5)
                        .offset(x: 1, y: 1)
                        .blendMode(.destinationOut)
                }
                .compositingGroup()

            Image(systemName: "gearshape.fill")
                .font(.system(size: 8, weight: .bold))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .offset(x: 0.5, y: 0.5)
        }
        .foregroundStyle(color)
        .frame(width: 20, height: 18)
        .contentShape(Rectangle())
    }
}

struct PlayerPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

struct PlayerGlassShapeModifier<S: Shape>: ViewModifier {
    let shape: S

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(true), in: shape)
        } else {
            content.background {
                GlassBackdrop()
                    .clipShape(shape)
            }
        }
    }
}

extension View {
    func playerGlass<S: Shape>(in shape: S) -> some View {
        modifier(PlayerGlassShapeModifier(shape: shape))
    }
}

struct GlassBackdrop: UIViewRepresentable {
    func makeUIView(context: Context) -> UIVisualEffectView {
        let effect = UIGlassEffect(style: .regular)
        effect.isInteractive = true
        let view = UIVisualEffectView(effect: effect)
        view.backgroundColor = .clear
        view.clipsToBounds = true
        view.overrideUserInterfaceStyle = .dark
        return view
    }

    func updateUIView(_ uiView: UIVisualEffectView, context: Context) {}
}

final class OrientationFailure: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: (generation: Int, message: String)?

    func record(generation: Int, message: String) {
        lock.lock()
        defer { lock.unlock() }
        if let stored, stored.generation > generation { return }
        stored = (generation, message)
    }

    func take(generation: Int) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let stored, stored.generation == generation else { return nil }
        self.stored = nil
        return stored.message
    }
}

struct EdgeProgressRing: Shape {
    var fraction: Double
    var cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = min(cornerRadius, min(rect.width, rect.height) / 2)
        let arc = CGFloat.pi * r / 2
        let straightV = max(0, rect.height - 2 * r) / 2   // 单侧竖直线（上下一半）
        let straightH = max(0, rect.width - 2 * r)        // 单侧水平线
        let lengths: [CGFloat] = [straightV, arc, straightH, arc, 2 * straightV, arc, straightH, arc, straightV]
        let total = lengths.reduce(0, +)
        guard total > 0 else { return Path() }
        var remaining = total * max(0, min(1, fraction))

        let midY = rect.midY
        var cursor = CGPoint(x: rect.minX, y: midY)
        var path = Path()
        path.move(to: cursor)

        for (index, length) in lengths.enumerated() where remaining > 0 {
            let take = min(length, remaining)
            remaining -= take
            switch index {
            case 0: // 左中 → 左上角起点
                cursor.y -= take
                path.addLine(to: cursor)
            case 1: // 左上角
                let center = CGPoint(x: rect.minX + r, y: rect.minY + r)
                path.addArc(center: center, radius: r,
                            startAngle: .radians(.pi),
                            endAngle: .radians(.pi + (take / max(arc, 0.0001)) * (.pi / 2)),
                            clockwise: false)
                cursor = Self.point(center: center, r: r, angle: .pi + (take / max(arc, 0.0001)) * (.pi / 2))
            case 2: // 上边
                cursor.x += take
                path.addLine(to: cursor)
            case 3: // 右上角
                let center = CGPoint(x: rect.maxX - r, y: rect.minY + r)
                path.addArc(center: center, radius: r,
                            startAngle: .radians(.pi * 1.5),
                            endAngle: .radians(.pi * 1.5 + (take / max(arc, 0.0001)) * (.pi / 2)),
                            clockwise: false)
                cursor = Self.point(center: center, r: r, angle: .pi * 1.5 + (take / max(arc, 0.0001)) * (.pi / 2))
            case 4: // 右边
                cursor.y += take
                path.addLine(to: cursor)
            case 5: // 右下角
                let center = CGPoint(x: rect.maxX - r, y: rect.maxY - r)
                path.addArc(center: center, radius: r,
                            startAngle: .radians(0),
                            endAngle: .radians((take / max(arc, 0.0001)) * (.pi / 2)),
                            clockwise: false)
                cursor = Self.point(center: center, r: r, angle: (take / max(arc, 0.0001)) * (.pi / 2))
            case 6: // 下边
                cursor.x -= take
                path.addLine(to: cursor)
            case 7: // 左下角
                let center = CGPoint(x: rect.minX + r, y: rect.maxY - r)
                path.addArc(center: center, radius: r,
                            startAngle: .radians(.pi / 2),
                            endAngle: .radians(.pi / 2 + (take / max(arc, 0.0001)) * (.pi / 2)),
                            clockwise: false)
                cursor = Self.point(center: center, r: r, angle: .pi / 2 + (take / max(arc, 0.0001)) * (.pi / 2))
            default: // 左边 → 回到正中
                cursor.y -= take
                path.addLine(to: cursor)
            }
        }
        return path
    }

    private static func point(center: CGPoint, r: CGFloat, angle: CGFloat) -> CGPoint {
        CGPoint(x: center.x + r * cos(angle), y: center.y + r * sin(angle))
    }
}
