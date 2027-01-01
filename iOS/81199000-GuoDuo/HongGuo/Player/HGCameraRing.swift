import SwiftUI
import UIKit

/// 沉浸式播放时，把播放进度画成一圈套在前摄外面：
/// 直板机套灵动岛（药丸），Duo 外屏套前摄挖孔（圆）。刘海屏、Duo 内屏（平时没有挖孔遮挡）不画。
enum HGCameraCutout {
    enum Kind { case pill, circle }
    struct Hole { let frame: CGRect; let kind: Kind }
    /// 设置「灵动岛进度圈」
    static let key = "hg.cameraRing.v1"
    /// 设置「内屏显示时间信号」：Duo 展开内屏沉浸式时不藏时间信号，进度圈套在它外面。默认关
    static let innerStatusKey = "hg.innerStatus.v1"

    /// Duo 展开内屏（两边都够宽；外屏短边 466）
    @MainActor static func isInner(_ size: CGSize) -> Bool { DYDuoMetrics.isDuoHardware && min(size.width, size.height) >= 600 }

    /// 内屏右上角的时间信号。系统只报它占的整块区域，这里取区域里那层淡胶囊底的边缘：
    /// 横屏区域 84×124，胶囊平时 53.5×86（上下排），出现定位箭头时撑到 55×101，而系统报的区域不变、
    /// 分不出是哪种，所以固定按大的取，圈里再垫一层底（见 HGCameraRing）；竖屏区域 144×82，胶囊 105.5×57（左右排，右边固定，
    /// 左边随时间文字宽窄差几个点，按 24 小时制的宽度取）
    @MainActor static func statusPill(in g: GeometryProxy) -> Hole? {
        guard isInner(g.size), #available(iOS 27.1, *) else { return nil }
        for r in g.reservedRegions(kind: .occlusion) where r.isActive {
            let f = r.frame
            guard f.minY < 10, f.midX > g.size.width / 2, f.width >= 70, f.width < 200, f.height >= 70, f.height < 200 else { continue }
            let box = f.height > f.width
                ? CGRect(x: f.maxX - 75.5, y: f.minY + 13.5, width: 55, height: 101)
                : CGRect(x: f.maxX - 127, y: f.minY + 19.5, width: 105.5, height: 57)
            return Hole(frame: box, kind: .pill)
        }
        return nil
    }

    /// 挖孔在 g 自己坐标系里的位置；没有就 nil
    @MainActor static func find(in g: GeometryProxy) -> Hole? {
        let bounds = CGRect(origin: .zero, size: g.size)
        if #available(iOS 27.1, *) {
            // Duo 外屏：系统给出前摄挖孔（小圆，约 37pt）；同时给的整条状态栏竖带太大，跳过
            for r in g.reservedRegions(kind: .occlusion) where r.isActive {
                let f = r.frame
                if f.width > 8, f.height > 8, f.width < 70, f.height < 70, f.intersects(bounds) {
                    return Hole(frame: f, kind: .circle)
                }
            }
        }
        if DYDuoMetrics.isDuoHardware { return nil }
        guard let island = islandInWindow() else { return nil }
        let origin = g.frame(in: .global).origin
        let f = island.offsetBy(dx: -origin.x, dy: -origin.y)
        return f.intersects(bounds) ? Hole(frame: f, kind: .pill) : nil
    }

    /// 灵动岛在窗口里的位置。系统公开接口在直板机上只报整条状态栏，
    /// 这里读屏幕描述里的排除区（竖屏坐标，读不到就不画），再转到当前界面方向。
    /// 刘海屏的排除区贴着屏幕顶边，不是浮着的药丸，不算。
    @MainActor static func islandInWindow() -> CGRect? {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.keyWindow != nil }),
              let window = scene.keyWindow else { return nil }
        let screen = scene.screen
        guard screen.responds(to: NSSelectorFromString("_exclusionArea")),
              let shape = screen.value(forKey: "_exclusionArea") as AnyObject?,
              shape.responds(to: NSSelectorFromString("rect")),
              let rect = (shape.value(forKey: "rect") as? NSValue)?.cgRectValue else { return nil }
        guard rect.minY > 4, rect.width > rect.height * 2, rect.height > 20, rect.height < 50 else { return nil }
        return window.convert(rect, from: screen.fixedCoordinateSpace)
    }
}

/// 进度圈颜色：和菜单胶囊同一套色，去掉画不出来的「透明」和贴着黑挖孔看不见的「黑色」；默认彩虹
enum HGRingTint {
    static let key = "hg.cameraRing.tint.v1"
    static let customKey = "hg.cameraRing.tintCustom.v1"
    static let fallback = DYNavTint.rainbow
    static let choices = DYNavTint.allCases.filter { $0 != .clear && $0 != .black }
    static func of(_ raw: String) -> DYNavTint { choices.first { $0.rawValue == raw } ?? fallback }
    static let rainbow: [Color] = [0, 0.08, 0.15, 0.33, 0.5, 0.6, 0.75, 0.88, 1]
        .map { Color(hue: $0, saturation: 0.45, brightness: 1) }
}

/// 套在挖孔外面的进度圈：离挖孔 3pt，细线，从顶端正中顺时针走，颜色在设置里选
struct HGCameraRing: View {
    let session: HGPlaybackSession
    /// true = 套内屏的时间信号；false = 套灵动岛 / 外屏前摄
    var status = false
    static let gap: CGFloat = 3
    static let lineWidth: CGFloat = 2.5
    /// 时间信号的垫底：盖住系统胶囊忽大忽小的边，圈始终贴着这层底
    static let plateOpacity = 0.6
    var body: some View {
        GeometryReader { g in
            if let hole = status ? HGCameraCutout.statusPill(in: g) : HGCameraCutout.find(in: g) {
                let pad = Self.gap + Self.lineWidth / 2
                let box = hole.frame.insetBy(dx: -pad, dy: -pad)
                HGCameraRingStroke(session: session, circle: hole.kind == .circle, lineWidth: Self.lineWidth)
                    .background { if status { Capsule().fill(.black.opacity(Self.plateOpacity)) } }
                    .frame(width: box.width, height: box.height)
                    .position(x: box.midX, y: box.midY)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("hg.player.cameraRing")
    }
}

/// iPad 没有灵动岛：沉浸式播放时右上角显示时间，外圈按播放进度走一圈（跟电视版同款）。「更多」里开关，默认开
enum HGPadClock {
    static let key = "hg.padClock.v1"
    @MainActor static var supported: Bool { UIDevice.current.userInterfaceIdiom == .pad }
}

struct HGPadClockPill: View {
    let session: HGPlaybackSession
    private static let format: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "HH:mm"; return f
    }()

    var body: some View {
        let k = HGNavMetrics.scale
        TimelineView(.everyMinute) { t in
            Text(Self.format.string(from: t.date))
                .font(.system(size: 17 * k, weight: .bold)).monospacedDigit()
                .foregroundStyle(.white.opacity(0.95))
                .accessibilityIdentifier("hg.player.clock")
        }
        .padding(.horizontal, 17 * k).padding(.vertical, 8 * k)
        .background(.black.opacity(0.5), in: Capsule())
        .overlay { HGCameraRingStroke(session: session, circle: false, lineWidth: 2).accessibilityHidden(true) }
        .padding(.top, 24).padding(.trailing, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .transition(.opacity)
    }
}

/// 只有这一小块读播放进度，每 0.25 秒只重画这一圈
private struct HGCameraRingStroke: View {
    let session: HGPlaybackSession
    let circle: Bool
    let lineWidth: CGFloat
    var body: some View {
        let frac = session.duration > 0 ? min(1, max(0, session.position / session.duration)) : 0
        HGRingLine(fraction: frac, circle: circle, lineWidth: lineWidth)
            .accessibilityValue("\(Int(frac * 100))%")
    }
}

/// 圈的画法，播放页和设置预览共用。彩虹 8 秒转一圈，纯色不转
private struct HGRingLine: View {
    let fraction: Double
    let circle: Bool
    let lineWidth: CGFloat
    @AppStorage(HGRingTint.key) private var raw = HGRingTint.fallback.rawValue
    @AppStorage(HGRingTint.customKey) private var custom = DYNavTint.defaultCustom

    var body: some View {
        ZStack {
            HGCutoutPath(circle: circle).stroke(.white.opacity(0.18), lineWidth: lineWidth)
            if let solid = HGRingTint.of(raw).solid(custom: custom) {
                line(solid)
            } else {
                TimelineView(.animation(minimumInterval: 1 / 30)) { t in
                    let turn = t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 8) / 8 * 360
                    line(AngularGradient(colors: HGRingTint.rainbow, center: .center, angle: .degrees(turn)))
                }
            }
        }
        .shadow(color: .black.opacity(0.45), radius: 1.5)
    }

    private func line(_ style: some ShapeStyle) -> some View {
        let shape = HGCutoutPath(circle: circle).trim(from: 0, to: max(fraction, 0.004))
        return ZStack {
            shape.stroke(style.opacity(0.3), style: StrokeStyle(lineWidth: lineWidth * 3.5, lineCap: .round))
            shape.stroke(style, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
        }
        .animation(.linear(duration: 0.25), value: fraction)
    }
}

/// 设置 → 进度圈颜色
struct HGRingTintScreen: View {
    @AppStorage(HGRingTint.key) private var raw = HGRingTint.fallback.rawValue
    @AppStorage(HGRingTint.customKey) private var custom = DYNavTint.defaultCustom
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 4)

    var body: some View {
        let tint = HGRingTint.of(raw)
        List {
            Section {
                ZStack {
                    LinearGradient(colors: [Color(uiColor: .systemGray), .black], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Capsule().fill(.black).frame(width: 110, height: 32)
                    HGRingLine(fraction: 0.7, circle: false, lineWidth: HGCameraRing.lineWidth).frame(width: 118.5, height: 40.5)
                }
                .frame(height: 110)
                .listRowInsets(EdgeInsets())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("进度圈预览")
                .accessibilityIdentifier("hg.settings.ringTint.preview")
            }
            Section {
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(HGRingTint.choices.filter { $0 != .custom }) { t in swatch(t, on: t == tint) }
                }
                .padding(.vertical, 8)
            } header: { Text("颜色") }
            .listRowBackground(HGTheme.groupedRow)
            Section {
                ColorPicker(selection: Binding(
                    get: { DYNavTint.color(hex: custom) ?? Color(uiColor: .systemBlue) },
                    set: { custom = DYNavTint.hex($0); raw = DYNavTint.custom.rawValue }), supportsOpacity: false) {
                    HStack(spacing: 10) {
                        Text("自定义颜色")
                        if tint == .custom { Image(systemName: "checkmark").font(.footnote.weight(.bold)).foregroundStyle(.tint) }
                    }
                }
                .accessibilityIdentifier("hg.settings.ringTint.custom")
            }
            .listRowBackground(HGTheme.groupedRow)
        }
        .scrollContentBackground(.hidden)
        .background(HGTheme.groupedBackground)
        .navigationTitle("进度圈颜色")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func swatch(_ t: DYNavTint, on: Bool) -> some View {
        Button { raw = t.rawValue } label: {
            VStack(spacing: 6) {
                ZStack {
                    if let c = t.solid(custom: custom) { Circle().fill(c) } else {
                        Circle().fill(AngularGradient(colors: HGRingTint.rainbow, center: .center))
                    }
                    Circle().strokeBorder(Color.secondary.opacity(0.35), lineWidth: 0.5)
                    if on {
                        Image(systemName: "checkmark").font(.system(size: 14, weight: .bold))
                            .foregroundStyle(t == .rainbow || t.prefersDarkGlyph(custom: custom) ? Color.black : Color.white)
                    }
                }
                .frame(width: 40, height: 40)
                .overlay(Circle().strokeBorder(on ? Color.accentColor : Color.clear, lineWidth: 2).padding(-4))
                Text(t.title).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(t.title)
        .accessibilityValue(on ? "已选择" : "")
        .accessibilityIdentifier("hg.settings.ringTint.\(t.rawValue)")
    }
}

/// 药丸 / 圆，起点在顶端正中、顺时针一圈（横屏时灵动岛是竖着的药丸）
struct HGCutoutPath: Shape {
    let circle: Bool
    func path(in r: CGRect) -> Path {
        var p = Path()
        if circle {
            p.addArc(center: CGPoint(x: r.midX, y: r.midY), radius: min(r.width, r.height) / 2,
                     startAngle: .degrees(-90), endAngle: .degrees(270), clockwise: false)
            return p
        }
        let rad = min(r.width, r.height) / 2
        p.move(to: CGPoint(x: r.midX, y: r.minY))
        if r.width >= r.height {
            p.addLine(to: CGPoint(x: r.maxX - rad, y: r.minY))
            p.addArc(center: CGPoint(x: r.maxX - rad, y: r.midY), radius: rad, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
            p.addLine(to: CGPoint(x: r.minX + rad, y: r.maxY))
            p.addArc(center: CGPoint(x: r.minX + rad, y: r.midY), radius: rad, startAngle: .degrees(90), endAngle: .degrees(270), clockwise: false)
        } else {
            p.addArc(center: CGPoint(x: r.midX, y: r.minY + rad), radius: rad, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - rad))
            p.addArc(center: CGPoint(x: r.midX, y: r.maxY - rad), radius: rad, startAngle: .degrees(0), endAngle: .degrees(180), clockwise: false)
            p.addLine(to: CGPoint(x: r.minX, y: r.minY + rad))
            p.addArc(center: CGPoint(x: r.midX, y: r.minY + rad), radius: rad, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        }
        p.closeSubpath()
        return p
    }
}
