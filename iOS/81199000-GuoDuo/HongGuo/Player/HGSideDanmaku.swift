import SwiftUI
import QuartzCore

/// 横屏看竖屏视频：弹幕放画面左边的空白处，一条一个气泡，新的从底部进来把旧的往上顶（跟电视版一致）
enum HGSideDanmaku {
    /// 竖屏弹幕：true = 左侧气泡（默认），false = 照旧横飞
    static let key = "hg.danmaku.side.v1"
    static let options: [(title: String, value: Bool)] = [("左侧", true), ("横飞", false)]
    static let padX: CGFloat = 10, padY: CGFloat = 5, gap: CGFloat = 7, inner: CGFloat = 12
    static let life = 14.0, fadeIn = 0.22, fadeOut = 0.7, maxWait = 5.0
    static let pendingCap = 8, maxLines = 2

    /// 左侧能放气泡的宽度；不是横屏竖视频、或窄得放不下 6 个字就返回 nil（照旧横飞）
    static func width(page: CGSize, videoAspect: Double, leading: CGFloat, fontSize: CGFloat) -> CGFloat? {
        guard page.width > page.height, page.height > 1, videoAspect > 0, videoAspect < 1 else { return nil }
        let w = (page.width - page.height * videoAspect) / 2 - leading - inner
        return w - padX * 2 >= fontSize * 6 ? w : nil
    }
    static func interval(_ d: DYDanmakuPolicy.Density) -> Double {
        switch d { case .sparse: 1.8; case .standard: 0.9; case .dense: 0.6 }
    }
}

struct HGSideDanmakuLayer: UIViewRepresentable {
    let items: [DYDanmaku]
    let clock: DYDanmakuClock
    let leading: CGFloat
    let width: CGFloat
    let bottomInset: CGFloat
    let topInset: CGFloat
    @AppStorage(DYDanmakuPolicy.densityKey) private var density = DYDanmakuPolicy.Density.standard.rawValue
    @AppStorage(DYDanmakuPolicy.deduplicateKey) private var deduplicate = true
    @AppStorage(DYDanmakuStyle.opacityKey) private var opacity = 1.0
    @AppStorage(DYDanmakuStyle.fontKey) private var font = 17.0

    func makeUIView(context: Context) -> HGSideDanmakuView { HGSideDanmakuView() }
    func updateUIView(_ v: HGSideDanmakuView, context: Context) {
        v.update(items: items, clock: clock, leading: leading, width: width, bottomInset: bottomInset, topInset: topInset,
                 interval: HGSideDanmaku.interval(.init(rawValue: density) ?? .standard),
                 deduplicate: deduplicate, opacity: opacity, fontSize: CGFloat(font > 0 ? font : 17) - 2)
    }
    static func dismantleUIView(_ v: HGSideDanmakuView, coordinator: ()) { v.stop() }
}

final class HGSideDanmakuView: UIView {
    private struct Bubble { let layer: CALayer; let height: CGFloat; let born: Double }
    private var items: [DYDanmaku] = []
    private var cursor = 0
    private var pending: [(d: DYDanmaku, at: Double)] = []
    private var shown: [Bubble] = []                 // 旧的在前
    private var lastShown: [String: Double] = [:]
    private var clock = DYDanmakuClock()
    private var lastT = -1.0
    /// 只在播放时走的时钟：暂停期间气泡不老化
    private var life = 0.0, lastEnter = -10.0
    private var push: CGFloat = 0
    private var leading: CGFloat = 0, width: CGFloat = 0, bottomInset: CGFloat = 24, topInset: CGFloat = 0, bottomNow: CGFloat?
    private var interval = 0.9, deduplicate = true, fontSize: CGFloat = 15
    private var link: CADisplayLink?
    private var lastTS: CFTimeInterval = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(items new: [DYDanmaku], clock c: DYDanmakuClock, leading l: CGFloat, width w: CGFloat, bottomInset b: CGFloat, topInset tp: CGFloat,
                interval i: Double, deduplicate dd: Bool, opacity: Double, fontSize f: CGFloat) {
        let jumped = c.epoch != clock.epoch
        clock = c; leading = l; bottomInset = b; topInset = tp; interval = i; deduplicate = dd
        alpha = max(0.1, min(1, opacity))
        let t = clock.now(Date())
        if w != width || f != fontSize { width = w; fontSize = f; restart(at: t) }
        if new != items {
            // 弹幕分段到达：接着当前位置往后看，过去的不倒着补
            items = new.filter { $0.offset.isFinite && $0.offset >= 0 }.sorted { $0.offset < $1.offset }
            seekCursor(max(lastT, 0))
        }
        if jumped { restart(at: t) }
        // 暂停时也要跑到底边挪到位（菜单出来要让开剧名），挪完在 tick 里停
        if clock.playing || !settled { start() }
        render(dt: 0)
    }

    private var settled: Bool {
        push == 0 && abs((bottomNow ?? bounds.height - bottomInset) - (bounds.height - bottomInset)) < 0.5
    }

    private func seekCursor(_ t: Double) { cursor = items.firstIndex { $0.offset > t } ?? items.count }

    private func restart(at t: Double) {
        shown.forEach { $0.layer.removeFromSuperlayer() }
        shown = []; pending = []; lastShown = [:]; push = 0; lastEnter = life - 10
        lastT = t
        seekCursor(t - 0.01)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stop() } else if clock.playing || !settled { start() }
    }

    private func start() {
        guard link == nil, window != nil else { return }
        let l = CADisplayLink(target: HGSideDanmakuTick(self), selector: #selector(HGSideDanmakuTick.tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        l.add(to: .main, forMode: .common)
        link = l; lastTS = 0
    }
    func stop() { link?.invalidate(); link = nil }

    fileprivate func tick(_ l: CADisplayLink) {
        let dt = lastTS > 0 ? min(0.064, l.timestamp - lastTS) : 0
        lastTS = l.timestamp
        render(dt: dt)
        if !clock.playing, settled { stop() }
    }

    private func render(dt: Double) {
        guard bounds.height > 1, width > 1 else { return }
        let t = clock.now(Date())
        if lastT >= 0, t + 0.5 < lastT { restart(at: t) }   // 循环回开头 / 换集
        lastT = t
        if clock.playing { life += dt }
        while cursor < items.count, items[cursor].offset <= t {
            let d = items[cursor]; cursor += 1
            let key = DYDanmakuPolicy.normalized(d.text)
            if key.isEmpty || t - d.offset > HGSideDanmaku.maxWait { continue }
            if deduplicate, let last = lastShown[key], d.offset - last < 10 { continue }
            lastShown[key] = d.offset
            pending.append((d, life))
            if pending.count > HGSideDanmaku.pendingCap { pending.removeFirst() }
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if clock.playing { enterNext() }
        push *= CGFloat(exp(-dt / 0.09))
        if push < 0.5 { push = 0 }
        // 菜单出现 / 藏起时底边平滑挪过去
        let target = bounds.height - bottomInset
        let base = bottomNow.map { $0 + (target - $0) * CGFloat(dt > 0 ? 1 - exp(-dt / 0.12) : 0) } ?? target
        bottomNow = base

        let top = max(bounds.height * 0.12, topInset), fadeZone: CGFloat = 48
        var bottom = base + push
        var keep: [Bubble] = []
        for b in shown.reversed() {
            let y = bottom - b.height, age = life - b.born
            bottom = y - HGSideDanmaku.gap
            if y <= top || age >= HGSideDanmaku.life { b.layer.removeFromSuperlayer(); continue }
            b.layer.position = CGPoint(x: leading, y: y)
            b.layer.opacity = Float(max(0, min(1, Double((y - top) / fadeZone), age / HGSideDanmaku.fadeIn,
                                               (HGSideDanmaku.life - age) / HGSideDanmaku.fadeOut)))
            keep.append(b)
        }
        shown = keep.reversed()
    }

    private func enterNext() {
        pending.removeAll { life - $0.at > HGSideDanmaku.maxWait }
        guard !pending.isEmpty, life - lastEnter >= interval else { return }
        let img = draw(pending.removeFirst().d.text)
        let l = CALayer()
        l.anchorPoint = .zero
        l.contentsScale = img.scale
        l.contents = img.cgImage
        l.bounds = CGRect(origin: .zero, size: img.size)
        l.opacity = 0
        layer.addSublayer(l)
        shown.append(Bubble(layer: l, height: img.size.height, born: life))
        push += img.size.height + HGSideDanmaku.gap
        lastEnter = life
    }

    /// 一条弹幕一个气泡，最多两行，超出省略
    private func draw(_ raw: String) -> UIImage {
        let text = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let font = UIFont.systemFont(ofSize: fontSize, weight: .medium)
        let style = NSMutableParagraphStyle(); style.lineBreakMode = .byWordWrapping
        let str = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: UIColor.white, .paragraphStyle: style])
        let maxW = width - HGSideDanmaku.padX * 2
        let maxH = ceil(font.lineHeight * CGFloat(HGSideDanmaku.maxLines)) + 1
        let opts: NSStringDrawingOptions = [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        let r = str.boundingRect(with: CGSize(width: maxW, height: maxH), options: opts, context: nil)
        let size = CGSize(width: ceil(min(r.width, maxW)) + HGSideDanmaku.padX * 2, height: ceil(min(r.height, maxH)) + HGSideDanmaku.padY * 2)
        return UIGraphicsImageRenderer(size: size).image { _ in
            UIColor(red: 0.173, green: 0.173, blue: 0.188, alpha: 0.9).setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 11).fill()
            str.draw(with: CGRect(x: HGSideDanmaku.padX, y: HGSideDanmaku.padY, width: size.width - HGSideDanmaku.padX * 2 + 1, height: maxH),
                     options: opts, context: nil)
        }
    }
}

/// CADisplayLink 强引用 target：弱引用中转，视图销毁不泄漏
private final class HGSideDanmakuTick: NSObject {
    weak var view: HGSideDanmakuView?
    init(_ v: HGSideDanmakuView) { view = v }
    @objc func tick(_ l: CADisplayLink) {
        guard let view else { l.invalidate(); return }
        MainActor.assumeIsolated { view.tick(l) }
    }
}
