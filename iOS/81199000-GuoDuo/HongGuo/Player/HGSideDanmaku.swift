import SwiftUI
import QuartzCore

/// 气泡弹幕：一条一个气泡，新的从左下角进来把旧的往上顶（跟电视版一致）
enum HGSideDanmaku {
    static let padX: CGFloat = 10, padY: CGFloat = 5, gap: CGFloat = 7, inner: CGFloat = 12
    static let life = 14.0, fadeIn = 0.22, fadeOut = 0.7, maxWait = 5.0
    static let pendingCap = 8, maxLines = 2
    /// 列宽变化不超过这么多，摞着的气泡不清
    static let keepWidth: CGFloat = 40

    /// 左侧空白处能放气泡的宽度；不是横屏竖视频、或窄得放不下 6 个字就返回 nil（改垫在画面上）
    static func width(page: CGSize, videoAspect: Double, leading: CGFloat, fontSize: CGFloat) -> CGFloat? {
        guard page.width > page.height, page.height > 1, videoAspect > 0, videoAspect < 1 else { return nil }
        let w = (page.width - page.height * videoAspect) / 2 - leading - inner
        return w - padX * 2 >= fontSize * 6 ? w : nil
    }
    /// 气泡垫在画面上时底色要透一些；垫在黑边上用实底
    static let fillSolid: CGFloat = 0.9, fillOverVideo: CGFloat = 0.46

    private static func portraitVideoOnPortraitPage(_ page: CGSize, _ videoAspect: Double) -> Bool {
        page.height >= page.width && videoAspect > 0 && videoAspect < 1
    }
    /// 气泡垫在画面上时那一列的宽度：竖屏占屏宽六成，横屏占三成半，给右边的画面和菜单留出来
    static func overVideoWidth(page: CGSize, leading: CGFloat) -> CGFloat? {
        guard page.width > 1, page.height > 1 else { return nil }
        if page.width > page.height { return min(320, page.width * 0.36) }
        return min(300, page.width * 0.6) - max(0, leading - 12)
    }
    /// 短剧自带的字幕，下沿大多不低于画面高度的这个位置
    static let subtitleFloor: CGFloat = 0.81
    /// 行数选「自动」时气泡最多往上堆多高，行数就按这个高度算。
    /// 竖屏沉浸式看竖屏视频：只用自带字幕下面那一截。画面是铺满裁切的，屏越方上下裁得越多，字幕在屏上就越靠下，留给气泡的越少。
    /// 其它情况：屏高三成
    static func overVideoHeight(page: CGSize, videoAspect: Double, immersive: Bool, bottom: CGFloat) -> CGFloat {
        guard immersive, portraitVideoOnPortraitPage(page, videoAspect) else { return max(96, min(280, page.height * 0.3)) }
        let shownHeight = max(page.height, page.width / CGFloat(max(videoAspect, 0.1)))
        let subtitleBottom = page.height / 2 + (subtitleFloor - 0.5) * shownHeight
        return max(60, page.height - subtitleBottom - bottom)
    }

    /// 行数选「自动」：这么高的地方能摞下几条单行气泡
    static func autoRows(height: CGFloat, fontSize: CGFloat) -> Int {
        let pitch = ceil(UIFont.systemFont(ofSize: fontSize, weight: .medium).lineHeight) + padY * 2 + gap
        return max(1, Int((height + gap) / pitch))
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
    /// 气泡最多往上堆多高，0 = 不限（一直堆到顶）
    var maxHeight: CGFloat = 0
    /// 最多同时摞几条，0 = 不限
    var maxRows = 0
    /// 气泡底色的不透明度
    var fill: CGFloat = HGSideDanmaku.fillSolid
    var carry: DYDanmakuCarry? = nil
    @AppStorage(DYDanmakuPolicy.densityKey) private var density = DYDanmakuPolicy.Density.standard.rawValue
    @AppStorage(DYDanmakuPolicy.deduplicateKey) private var deduplicate = true
    @AppStorage(DYDanmakuStyle.opacityKey) private var opacity = 1.0
    @AppStorage(DYDanmakuStyle.fontKey) private var font = 17.0

    func makeUIView(context: Context) -> HGSideDanmakuView { HGSideDanmakuView() }
    func updateUIView(_ v: HGSideDanmakuView, context: Context) {
        v.update(items: items, clock: clock, leading: leading, width: width, bottomInset: bottomInset, topInset: topInset,
                 maxHeight: maxHeight, maxRows: maxRows, fill: fill,
                 interval: HGSideDanmaku.interval(.init(rawValue: density) ?? .standard),
                 deduplicate: deduplicate, opacity: opacity, fontSize: CGFloat(font > 0 ? font : 17) - 2, carry: carry)
    }
    static func dismantleUIView(_ v: HGSideDanmakuView, coordinator: ()) { v.retire() }
}

final class HGSideDanmakuView: UIView, DYDanmakuTappable {
    private struct Bubble { let d: DYDanmaku; let layer: CALayer; let height: CGFloat; let born: Double }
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
    private var maxHeight: CGFloat = 0, fill = HGSideDanmaku.fillSolid
    /// 行数上限，和最近进来的那条把整摞顶起了多高（超出行数的那条跟着这一下淡掉）
    private var maxRows = 0, pushSpan: CGFloat = 1
    private var link: CADisplayLink?
    private var lastTS: CFTimeInterval = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(items new: [DYDanmaku], clock c: DYDanmakuClock, leading l: CGFloat, width w: CGFloat, bottomInset b: CGFloat, topInset tp: CGFloat,
                maxHeight mh: CGFloat, maxRows mr: Int, fill fl: CGFloat,
                interval i: Double, deduplicate dd: Bool, opacity: Double, fontSize f: CGFloat, carry: DYDanmakuCarry? = nil) {
        let jumped = c.epoch != clock.epoch
        clock = c; leading = l; bottomInset = b; topInset = tp; interval = i; deduplicate = dd; maxHeight = mh; maxRows = mr
        alpha = max(0.1, min(1, opacity))
        let t = clock.now(Date())
        // 字号、底色变了，或者列宽变了一大截（转屏）才清空重摞。
        // 列宽只差一点（换了一集，片子比例差一丝）不清：摞着的留着，后面新出的按新宽度折行
        let reflow = f != fontSize || fl != fill || abs(w - width) > HGSideDanmaku.keepWidth
        width = w; fontSize = f; fill = fl
        if reflow { restart(at: t, why: "列宽或字号变了") }
        if new != items {
            // 弹幕分段到达：接着当前位置往后看，过去的不倒着补
            items = new.filter { $0.offset.isFinite && $0.offset >= 0 }.sorted { $0.offset < $1.offset }
            seekCursor(max(lastT, 0))
        }
        if jumped { restart(at: t, why: "拖了进度") }
        if let carry, carry.side !== self, !handedOff {
            if let prev = carry.side { adopt(prev) }
            carry.side = self
        }
        // 暂停时也要跑到底边挪到位（菜单出来要让开剧名），挪完在 tick 里停
        if clock.playing || !settled { start() }
        render(dt: 0)
    }

    private var settled: Bool {
        push == 0 && abs((bottomNow ?? bounds.height - bottomInset) - (bounds.height - bottomInset)) < 0.5
    }

    /// 换集：上一集那一层摞着的气泡接过来，不清空重摞。列宽、字号、底色不一样的不接；那一层拆掉超过 1 秒的也不接
    private func adopt(_ prev: HGSideDanmakuView) {
        guard !prev.shown.isEmpty, abs(prev.width - width) <= HGSideDanmaku.keepWidth, prev.fontSize == fontSize, prev.fill == fill,
              prev.retiredAt.map({ Date().timeIntervalSince($0) < 1 }) ?? true else {
            HGTrace.log("气泡 换集没接：上一层 \(prev.shown.count) 条 宽 \(Int(prev.width))→\(Int(width)) 字号 \(Int(prev.fontSize))→\(Int(fontSize)) 拆了 \(prev.retiredAt.map { String(format: "%.1f", Date().timeIntervalSince($0)) } ?? "-") 秒")
            return
        }
        HGTrace.log("气泡 换集接过来 \(prev.shown.count) 条")
        prev.handedOff = true
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for b in prev.shown { layer.addSublayer(b.layer) }
        CATransaction.commit()
        shown = prev.shown; prev.shown = []
        life = prev.life; lastEnter = prev.lastEnter; push = prev.push; pushSpan = prev.pushSpan; bottomNow = prev.bottomNow
    }

    /// 时间自己退回去了（换集、循环回开头），不是用户拖的：摞着的气泡留着，只把后面要出的从新位置排起
    private func rewind(at t: Double) {
        HGTrace.log("气泡 时间回到 \(Int(t)) 秒，留着 \(shown.count) 条")
        pending = []; lastShown = [:]
        lastT = t
        seekCursor(t - 0.01)
    }

    // MARK: 点弹幕

    private var held: String?

    func danmaku(at p: CGPoint) -> DYDanmaku? {
        shown.last { $0.d.cid != nil && $0.layer.opacity > 0.3 && frame(of: $0).insetBy(dx: -4, dy: -3).contains(p) }?.d
    }

    @discardableResult func hold(_ id: String?) -> CGRect? {
        held = nil
        guard let id, let b = shown.first(where: { $0.d.id == id }) else { return nil }
        held = id
        return frame(of: b)
    }

    func drop(_ cid: String) {
        for b in shown where b.d.cid == cid { b.layer.removeFromSuperlayer() }
        shown.removeAll { $0.d.cid == cid }
        pending.removeAll { $0.d.cid == cid }
        render(dt: 0)
    }

    private func frame(of b: Bubble) -> CGRect { CGRect(origin: b.layer.position, size: b.layer.bounds.size) }

    private func seekCursor(_ t: Double) { cursor = items.firstIndex { $0.offset > t } ?? items.count }

    private func restart(at t: Double, why: String) {
        if !shown.isEmpty { HGTrace.log("气泡 清空 \(shown.count) 条：\(why)") }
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
    private var retiredAt: Date?
    /// 气泡已经交给下一集那一层了：这一层不再往回接
    private var handedOff = false
    /// 这一层被拆掉了（换集、关弹幕）
    func retire() { stop(); retiredAt = Date() }

    fileprivate func tick(_ l: CADisplayLink) {
        let dt = lastTS > 0 ? min(0.064, l.timestamp - lastTS) : 0
        lastTS = l.timestamp
        render(dt: dt)
        if !clock.playing, settled { stop() }
    }

    private func render(dt: Double) {
        guard bounds.height > 1, width > 1 else { return }
        let t = clock.now(Date())
        if lastT >= 0, t + 0.5 < lastT { rewind(at: t) }   // 循环回开头 / 换集
        lastT = t
        // 点开菜单时整摞停住：不老化，也不进新的
        if clock.playing, held == nil { life += dt }
        while cursor < items.count, items[cursor].offset <= t {
            let d = items[cursor]; cursor += 1
            let key = DYDanmakuPolicy.normalized(d.text)
            if key.isEmpty || t - d.offset > HGSideDanmaku.maxWait { continue }
            if deduplicate, !d.mine, let last = lastShown[key], d.offset - last < 10 { continue }
            lastShown[key] = d.offset
            pending.append((d, life))
            if pending.count > HGSideDanmaku.pendingCap { pending.removeFirst() }
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if clock.playing, held == nil { enterNext() }
        push *= CGFloat(exp(-dt / 0.09))
        if push < 0.5 { push = 0 }
        // 菜单出现 / 藏起时底边平滑挪过去
        let target = bounds.height - bottomInset
        let base = bottomNow.map { $0 + (target - $0) * CGFloat(dt > 0 ? 1 - exp(-dt / 0.12) : 0) } ?? target
        bottomNow = base

        let top = max(bounds.height * 0.12, topInset, maxHeight > 0 ? base - maxHeight : 0)
        let fadeZone: CGFloat = maxHeight > 0 ? min(48, maxHeight * 0.3) : 48
        var bottom = base + push
        var keep: [Bubble] = []
        for b in shown.reversed() {
            let y = bottom - b.height, age = life - b.born
            bottom = y - HGSideDanmaku.gap
            // 超出行数的那一条：新气泡把整摞往上顶的这一下里淡掉，顶完就拿走
            let extra = maxRows > 0 && keep.count >= maxRows
            if y <= top || age >= HGSideDanmaku.life || (extra && (keep.count > maxRows || push <= 0)) {
                b.layer.removeFromSuperlayer(); continue
            }
            b.layer.position = CGPoint(x: leading, y: y)
            b.layer.opacity = Float(max(0, min(1, Double((y - top) / fadeZone), age / HGSideDanmaku.fadeIn,
                                               (HGSideDanmaku.life - age) / HGSideDanmaku.fadeOut,
                                               extra ? Double(push / max(pushSpan, 1)) : 1)))
            keep.append(b)
        }
        shown = keep.reversed()
    }

    private func enterNext() {
        pending.removeAll { life - $0.at > HGSideDanmaku.maxWait }
        guard !pending.isEmpty, life - lastEnter >= interval else { return }
        let d = pending.removeFirst().d
        let img = draw(d.text)
        let l = CALayer()
        l.anchorPoint = .zero
        l.contentsScale = img.scale
        l.contents = img.cgImage
        l.bounds = CGRect(origin: .zero, size: img.size)
        l.opacity = 0
        layer.addSublayer(l)
        shown.append(Bubble(d: d, layer: l, height: img.size.height, born: life))
        push += img.size.height + HGSideDanmaku.gap
        pushSpan = push
        lastEnter = life
    }

    /// 一条弹幕一个气泡，最多两行，超出省略
    private func draw(_ raw: String) -> UIImage {
        let text = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let font = UIFont.systemFont(ofSize: fontSize, weight: .medium)
        let style = NSMutableParagraphStyle(); style.lineBreakMode = .byWordWrapping
        let str = HGEmoji.attributed(text, font: font, attributes: [.font: font, .foregroundColor: UIColor.white, .paragraphStyle: style])
        let maxW = width - HGSideDanmaku.padX * 2
        let maxH = ceil(font.lineHeight * CGFloat(HGSideDanmaku.maxLines)) + 1
        let opts: NSStringDrawingOptions = [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        let r = str.boundingRect(with: CGSize(width: maxW, height: maxH), options: opts, context: nil)
        let size = CGSize(width: ceil(min(r.width, maxW)) + HGSideDanmaku.padX * 2, height: ceil(min(r.height, maxH)) + HGSideDanmaku.padY * 2)
        return UIGraphicsImageRenderer(size: size).image { _ in
            UIColor(red: 0.173, green: 0.173, blue: 0.188, alpha: fill).setFill()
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
