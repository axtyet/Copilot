import SwiftUI

/// 八方位名，正北起顺时针。索引与 `JoystickVector.compassIndex` 对应。
private let joystickCompass = ["北", "东北", "东", "东南", "南", "西南", "西", "西北"]

/// 圆形摇杆控件（参考 Scripting 版 WLOC 重做）。
///
/// 手指按住底盘朝任意方向推，松手自动回中并停止。相比"按位移"，这里按"触点相对
/// 底盘中心的位置"算方向——在底盘边缘按下时帽子不会从中心突然跑开、与手指分家。
/// 死区之外出力重新铺到 0→1，刚出死区几乎不动、推到底才满速，中间连续可调。
struct JoystickPad: View {
    @Binding var vector: JoystickVector
    var isEnabled: Bool = true

    private let padRadius: CGFloat = 58
    private let knobRadius: CGFloat = 23
    private let tickRadius: CGFloat = 47
    /// 死区。手指搭在摇杆上难免抖十几个点，不留死区就会"没推也在走"。
    private let deadZone: Double = 0.14

    private var magnitude: Double { vector.magnitude }
    private var pushing: Bool { magnitude > 0 }
    /// 推到底时帽子正好贴着底盘内缘，不探出去。
    private var reach: CGFloat { padRadius - knobRadius }

    var body: some View {
        ZStack {
            base
            powerRing
            ticks
            knob
        }
        .frame(width: padRadius * 2, height: padRadius * 2)
        .contentShape(Circle())
        .gesture(dragGesture)
        .opacity(isEnabled ? 1 : 0.5)
        .allowsHitTesting(isEnabled)
        // 方向每跨一格"咔"一下，不用盯着屏幕也知道在转向。
        .sensoryFeedback(.selection, trigger: vector.compassIndex)
        .accessibilityElement()
        .accessibilityLabel("方向摇杆")
        .accessibilityHint("拖动以控制移动方向，松开停止")
    }

    /// 底盘。中心深、边缘浅，做出往下凹的感觉，帽子才像坐在里面。
    private var base: some View {
        Circle().fill(
            RadialGradient(
                colors: [.black.opacity(0.42), Color(white: 0.47).opacity(0.16)],
                center: .center,
                startRadius: 0,
                endRadius: padRadius
            )
        )
    }

    /// 出力环。推得越满越亮越粗——半力和满力在屏幕上本来长得一样，这是唯一的强度指示。
    private var powerRing: some View {
        Circle()
            .strokeBorder(
                pushing ? Color.wlocAccent : Color.white.opacity(0.16),
                lineWidth: 1 + magnitude * 2.5
            )
            .padding(1.5)
            .opacity(pushing ? 0.35 + magnitude * 0.65 : 1)
    }

    /// 八向刻度，当前方向那颗变亮变大。
    private var ticks: some View {
        ForEach(0..<8, id: \.self) { index in
            let radians = Double(index) * 45 * .pi / 180
            let on = index == vector.compassIndex
            Circle()
                .fill(on ? Color.wlocAccent : Color.white.opacity(0.28))
                .frame(width: on ? 7 : 4, height: on ? 7 : 4)
                .offset(x: sin(radians) * tickRadius, y: -cos(radians) * tickRadius)
        }
    }

    /// 摇杆帽。左上高光 + 投影，推到哪跟到哪。阴影半径压到 3——越大，每帧重算范围越大。
    private var knob: some View {
        Circle()
            .fill(
                RadialGradient(
                    colors: [
                        Color(red: 98 / 255, green: 178 / 255, blue: 1),
                        Color(red: 0, green: 122 / 255, blue: 1)
                    ],
                    center: UnitPoint(x: 0.34, y: 0.28),
                    startRadius: 1,
                    endRadius: knobRadius * 2
                )
            )
            .frame(width: knobRadius * 2, height: knobRadius * 2)
            .offset(x: vector.x * reach, y: -vector.y * reach)
            .shadow(color: .black.opacity(0.4), radius: 3, y: 2)
    }

    /// 跟手：用触点相对底盘中心的位置，而不是相对按下点的位移。
    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let rawX = (value.location.x - padRadius) / padRadius
                let rawY = -(value.location.y - padRadius) / padRadius
                let distance = hypot(rawX, rawY)
                guard distance >= deadZone else {
                    vector = .zero
                    return
                }
                // 出力在死区之外重新铺到 0→1：直接用 distance 的话一越过死区就从 0
                // 跳到 14%，手感是"一推就窜"。推出底盘之外按满力处理，方向不变。
                let power = min(1, (distance - deadZone) / (1 - deadZone))
                vector = JoystickVector(x: (rawX / distance) * power, y: (rawY / distance) * power)
            }
            .onEnded { _ in
                // 松手才动画回中；拖动中帧帧直接跟手不加动画，免得帽子追不上手指。
                withAnimation(.interactiveSpring(duration: 0.2)) {
                    vector = .zero
                }
            }
    }
}

/// 悬浮在地图上的摇杆面板（卡片版式参考 Scripting 版 WLOC：把手 + 方式/回中/停止 + 底盘 + 读数）。
///
/// 摇杆浮在地图之上而不是塞进「更多移动方式」那张 sheet 里——推着走时要能看见
/// 自己移动到哪。挡住视线就拖开，不必关掉面板再重开。
///
/// 拖动只认顶部那根横条：整块都能拖的话，手指落在底盘上就分不清是推摇杆还是挪面板。
struct JoystickOverlay: View {
    let joystick: JoystickController
    @Binding var offset: CGSize
    let onRecenter: () -> Void
    let onStop: () -> Void

    /// 本次拖动的临时位移，松手才并入 `offset`。
    ///
    /// 拖动过程中不能直接写 `offset`——它绑在 HomeView 的 `@State` 上，每帧写一次
    /// 就等于每帧重算整个首页。只动自己的状态，重绘就只限这一个浮层。
    @State private var dragOffset: CGSize = .zero

    private let cardWidth: CGFloat = 160

    var body: some View {
        VStack(spacing: 8) {
            grabber
            header
            JoystickPad(vector: vectorBinding, isEnabled: joystick.phase == .active)
            readout
        }
        .padding(EdgeInsets(top: 6, leading: 12, bottom: 12, trailing: 12))
        .frame(width: cardWidth)
        // 不用 .regularMaterial：毛玻璃要实时采样背后的地图（桥接的 MKMapView），浮层每动
        // 一帧就得跨边界重采样一次。不透明底 + 细描边，看着接近，开销差一个量级。
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(Color(uiColor: .systemBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(.secondary.opacity(0.22), lineWidth: 0.5)
        )
        .compositingGroup()
        // 阴影半径压下来：越大，移动时每帧要重算的范围越大。
        .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
        .offset(x: offset.width + dragOffset.width, y: offset.height + dragOffset.height)
    }

    /// 把手。只有这根横条能拖，双击复位。
    private var grabber: some View {
        Capsule()
            .fill(.secondary.opacity(0.45))
            .frame(width: 36, height: 5)
            .frame(maxWidth: .infinity, minHeight: 20)
            .contentShape(Rectangle())
            // 用 highPriorityGesture 而不是 gesture：浮层压在地图上，地图自己也有平移
            // 手势，两者竞争时的仲裁延迟会表现成"推了一下才动"。
            .highPriorityGesture(dragGesture)
            .onTapGesture(count: 2) {
                offset = .zero
                dragOffset = .zero
            }
            .accessibilityLabel("拖动摇杆面板")
            .accessibilityHint("拖动可移动面板，双击复位")
    }

    /// 顶部：方式名 + 回中 + 停止。
    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "dpad.fill")
                .font(.caption2)
                .foregroundStyle(.tint)
            Text(joystick.mode.title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            // 镜头不自动跟，走出视野点这个拉回来——保留当前缩放。
            Button(action: onRecenter) {
                Image(systemName: "scope")
                    .font(.title3)
                    .foregroundStyle(.tint)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("把镜头拉回当前位置")

            Button(action: onStop) {
                Image(systemName: "stop.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.red)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("停止摇杆并恢复真实位置")
        }
    }

    /// 读数。方位和折算后的实际速度直接写出来——光看帽子位置估不出速度。
    /// 等宽数字，跳动时宽度不变，免得整张卡片跟着抖。
    private var readout: some View {
        Text(readoutText)
            .font(.caption2)
            .monospacedDigit()
            .lineLimit(1)
            .foregroundStyle(readoutColor)
            .frame(maxWidth: .infinity)
    }

    private var readoutText: String {
        if case .failed(let message) = joystick.phase { return message }
        let vector = joystick.vector
        if vector.magnitude > 0, vector.compassIndex >= 0 {
            let kmh = joystick.speed.kilometresPerHour * vector.magnitude
            return joystickCompass[vector.compassIndex] + " · " + String(format: "%.1f", kmh) + " km/h"
        }
        let status = joystick.statusText
        return status.isEmpty ? "拖横条可挪位置" : status
    }

    private var readoutColor: Color {
        if case .failed = joystick.phase { return .red }
        return joystick.vector.magnitude > 0 ? .primary : .secondary
    }

    /// 坐标空间取 `.global`、`minimumDistance` 取 0：横条随浮层移动，用 local 参考系
    /// 会被不断改写导致跟不上手指又逐帧累积抖动；钉在全局坐标系起点才固定。
    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { value in
                dragOffset = value.translation
            }
            .onEnded { value in
                offset = CGSize(
                    width: offset.width + value.translation.width,
                    height: offset.height + value.translation.height
                )
                dragOffset = .zero
            }
    }

    private var vectorBinding: Binding<JoystickVector> {
        Binding(
            get: { joystick.vector },
            set: { joystick.vector = $0 }
        )
    }
}
