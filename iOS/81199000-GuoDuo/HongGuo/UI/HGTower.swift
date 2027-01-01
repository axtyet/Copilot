import SwiftUI
import UIKit
import AVFoundation

// 旋转片塔：竖着一列是一个分类。整座塔是一整面，往哪个方向都能拖、能甩：上下挑片，左右转分类（首尾相连），
// 上下只动手指按着的那一列，别的列不动，各记各的位置。停下来就在封面里放预览，点封面进播放；双指捏合放大缩小。
// 分类、片单、播放都用专辑架那一套（HGShelfHome），这里只管摆和手势。

extension HGShelfItem {
    /// 封面宽高比；只有 NAS 会告诉我们，其余都是竖封面
    var coverAspect: CGFloat? {
        guard case .nas(let i)? = external, let a = i.PrimaryImageAspectRatio, a > 0 else { return nil }
        return CGFloat(a)
    }
}

struct HGTower: UIViewRepresentable {
    let categories: [HGShelfCategory]
    let current: String
    /// 变一次 = 从分类列表里点选的，从那个分类的第一部看起
    let top: Int
    /// 当前和左右几列的片单；没给的列沿用上次的
    let lists: [String: [HGShelfItem]]
    /// 塔占的那块（不含顶上分类名）
    let region: CGRect
    let headerY: CGFloat
    let onTurn: (String) -> Void
    let onSettle: (String, Int) -> Void
    let onNeedMore: () -> Void
    let onPlay: (HGShelfItem) -> Void
    let onPick: () -> Void
    /// 正在滑 / 转 / 捏；停稳了报 false
    let onMove: (Bool) -> Void
    /// 左右各露出几列（缩小后看得到更多）
    let onSpan: (Int) -> Void
    /// 正中封面里放的预览
    var video: AVPlayer?
    var videoID: String?

    func makeUIView(context: Context) -> HGTowerView { HGTowerView() }
    func updateUIView(_ v: HGTowerView, context: Context) {
        v.onTurn = onTurn; v.onSettle = onSettle; v.onNeedMore = onNeedMore; v.onPlay = onPlay; v.onPick = onPick; v.onMove = onMove; v.onSpan = onSpan
        v.apply(categories: categories, current: current, top: top, lists: lists, region: region, headerY: headerY)
        v.setVideo(video, id: videoID)
    }
    static func dismantleUIView(_ v: HGTowerView, coordinator: ()) { v.stop() }
}

final class HGTowerView: UIView {
    /// col 可以一直往一个方向数下去，取余才是第几个分类
    private struct Slot: Hashable { var col: Int; var row: Int }
    /// 临界阻尼弹簧：不过冲，带着松手时的速度接着走
    private struct Spring {
        var target: CGFloat, v: CGFloat, w: CGFloat
        mutating func step(_ x: CGFloat, _ dt: CGFloat) -> CGFloat {
            let d = x - target, c = v + w * d, e = exp(-w * dt)
            v = (v - w * c * dt) * e
            return target + (d + c * dt) * e
        }
    }
    private static let step: CGFloat = 40 * .pi / 180
    private static let zoomKey = "hg.tower.zoom"

    var onTurn: (String) -> Void = { _ in }
    var onSettle: (String, Int) -> Void = { _, _ in }
    var onNeedMore: () -> Void = {}
    var onPlay: (HGShelfItem) -> Void = { _ in }
    var onPick: () -> Void = {}
    var onMove: (Bool) -> Void = { _ in }
    var onSpan: (Int) -> Void = { _ in }

    private var cats: [HGShelfCategory] = []
    private var lists: [String: [HGShelfItem]] = [:]
    private var wide: [String: Bool] = [:]
    private var region = CGRect.zero
    private var headerY: CGFloat = 0

    /// 转到第几列 / 每列各滑到第几部 / 手里那列拉过头的那一点
    private var rot: CGFloat = 0
    private var depth: [String: CGFloat] = [:]
    /// 上下滑的是哪一列：斜着拖时塔会转走，滑的还是按下去的那列
    private var grip = ""
    private var over: CGFloat = 0
    private var turning: Spring?
    private var sliding: [String: Spring] = [:]
    /// 外面最后给的分类；自己转出去、外面还没跟上的那几个
    private var given = ""
    private var pending: [String] = []
    private var top = 0
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var told: (String, Int)?
    private var ticked = 0
    private var tickedCol = 0

    private enum Axis { case turn, slide, both }
    private var axis: Axis?
    private var originRot: CGFloat = 0
    private var originDepth: CGFloat = 0
    /// 手指按住了正在飞的塔
    private var held = false
    private var stoppedAt: CFTimeInterval = 0

    /// 双指缩放，记住上次的大小
    private var zoom: CGFloat = {
        let z = UserDefaults.standard.double(forKey: HGTowerView.zoomKey)
        return z > 0 ? CGFloat(z) : 1
    }()
    private var zoomFrom: CGFloat = 1
    private var pinching = false
    private var moving = false
    private var span = 2
    private let pan = UIPanGestureRecognizer()
    private var video: AVPlayer?
    private var videoID: String?
    private weak var playingTile: HGTowerTile?

    /// 封面都放这层：顶上淡出，不压着分类名
    private let stage = UIView(), fade = CAGradientLayer()
    private var tiles: [Slot: HGTowerTile] = [:]
    private var spare: [HGTowerTile] = []
    private var names: [Int: UIButton] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        fade.colors = [UIColor.clear.cgColor, UIColor.clear.cgColor, UIColor.black.cgColor]
        stage.layer.mask = fade
        addSubview(stage)
        pan.addTarget(self, action: #selector(panned))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
        addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched)))
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        // 妙控键盘 / 鼠标滚轮
        pan.allowedScrollTypesMask = .all
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: 数据

    private func mod(_ k: Int) -> Int { let n = max(1, cats.count); return ((k % n) + n) % n }
    private func cat(_ k: Int) -> String { cats[mod(k)].id }
    private var col: Int { Int((turning?.target ?? rot).rounded()) }
    /// 这一列现在看到第几部：短的列停在最后一部
    private func at(_ id: String) -> CGFloat {
        let d = depth[id] ?? 0
        guard let n = lists[id]?.count else { return d }
        return min(d, CGFloat(max(0, n - 1)))
    }
    private var fast: Bool { UIAccessibility.isReduceMotionEnabled }

    func apply(categories: [HGShelfCategory], current: String, top: Int, lists new: [String: [HGShelfItem]], region: CGRect, headerY: CGFloat) {
        guard !categories.isEmpty else { return }
        var dirty = region != self.region || headerY != self.headerY
        self.region = region; self.headerY = headerY
        let index = categories.firstIndex { $0.id == current } ?? 0
        if categories != cats {
            // 换了一组（短剧 / 某个影库）：从选中的那列开始；只是多了几个题材就留在原来那列
            let same = categories.contains { c in cats.contains { $0.id == c.id } }
            cats = categories
            if !same { lists = [:]; wide = [:]; depth = [:]; over = 0; sliding = [:] }
            clear()
            rot = CGFloat(index); turning = nil; axis = nil; held = false; told = nil
            pending = []; tickedCol = index
            dirty = true
        } else if current != given, !pending.contains(current), mod(col) != index {
            // 从列表里选的：走近的那边转过去；离得远的只转最后两格，不用一路转过几百列
            let n = cats.count
            var d = mod(index - mod(col))
            if d > n / 2 { d -= n }
            let to = col + d
            if abs(d) > 2 { clear(); rot = CGFloat(to - (d > 0 ? 2 : -2)) }
            turning = Spring(target: CGFloat(to), v: 0, w: fast ? 40 : 7)
            run(); dirty = true
        }
        given = current
        if pending.last == current { pending = [] }
        if top != self.top { self.top = top; depth[current] = 0; over = 0; sliding[current] = nil; dirty = true }
        for (id, items) in new where lists[id] != items {
            let old = lists[id]
            lists[id] = items
            let known = items.prefix(60).compactMap(\.coverAspect)
            wide[id] = known.filter { $0 > 1 }.count * 2 > known.count
            if let old, !old.isEmpty, let was = depth[id] {
                let end = CGFloat(old.count - 1), i = min(old.count - 1, max(0, Int(was.rounded())))
                // 继续观看：刚看的那部排到最前，跟过去；其余重排时别跳到别的片
                if id == "continue", old.first?.id != items.first?.id { depth[id] = 0; sliding[id] = nil }
                else if let j = items.firstIndex(where: { $0.id == old[i].id }), j != i { depth[id] = CGFloat(j); sliding[id] = nil }
                // 停在最后一部时后面又拉到了新的：还停在这部
                else if was > end { depth[id] = end; sliding[id] = nil }
            }
            for (s, t) in tiles where cat(s.col) == id { fill(t, s) }
            dirty = true
        }
        if dirty { arrange(); tell() }
    }

    private func clear() {
        for t in tiles.values { recycle(t) }
        tiles = [:]
        names.values.forEach { $0.removeFromSuperview() }
        names = [:]
    }

    // MARK: 摆放

    private struct Size { var w: CGFloat; var h: CGFloat; var pitch: CGFloat; var radius: CGFloat; var step: CGFloat }
    /// 没缩放时多宽、最宽能放到多宽
    private func widths(_ id: String) -> (base: CGFloat, cap: CGFloat) {
        let room = max(40, region.height - 44)
        if wide[id] == true {
            return (min(region.width * 0.72, region.height * 0.5 * 16 / 9, 600), min(region.width * 0.94, room * 16 / 9))
        }
        // 横着的屏幕高度紧，正中那张多占一点
        let tall: CGFloat = region.width > region.height ? 0.78 : 0.64
        return (min(region.width * (region.height > region.width * 1.5 ? 0.66 : 0.56), region.height * tall / 1.4, 400), min(region.width * 0.94, room / 1.4))
    }
    private func size(_ id: String) -> Size {
        let r = widths(id)
        let w = min(max(r.base, r.cap), r.base * zoom).rounded(), h = (wide[id] == true ? w * 9 / 16 : w * 1.4).rounded()
        // 缩小后塔身不跟着变细，露出更多列
        let radius = max((w + 18) / (2 * sin(Self.step / 2)), region.width * 0.48)
        return Size(w: w, h: h, pitch: h + 38, radius: radius, step: 2 * asin(min(1, (w + 18) / (2 * radius))))
    }

    override func layoutSubviews() { super.layoutSubviews(); arrange() }

    private func arrange() {
        guard !cats.isEmpty, region.width > 40, region.height > 40, bounds.width > 0 else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if stage.frame != bounds { stage.frame = bounds; fade.frame = bounds }
        fade.locations = [0, NSNumber(value: Double((region.minY - 8) / bounds.height)), NSNumber(value: Double((region.minY + 22) / bounds.height))]
        let n = CGFloat(cats.count)
        let a = size(cat(Int(rot.rounded(.down)))), b = size(cat(Int(rot.rounded(.up)))), t = rot - rot.rounded(.down)
        let radius = a.radius + (b.radius - a.radius) * t, step = a.step + (b.step - a.step) * t
        let side = 1.31 / step      // 转过 75° 就只剩一条边了
        var persp = CATransform3DIdentity
        persp.m34 = -1 / max(900, (a.w + (b.w - a.w) * t) * 5)
        // 细长屏：正中那张往上提，停在第一部时上面不空一大块；上一部仍露出半截
        let ha = a.h + (b.h - a.h) * t
        let mid = CGPoint(x: region.midX, y: min(region.midY - 12, region.minY + ha * 0.5 + max(24, region.height * 0.1)))
        var keep = Set<Slot>()
        for k in Int((rot - side).rounded(.up))...Int((rot + side).rounded(.down)) {
            let d = CGFloat(k) - rot
            // 分类不够一圈时，同一个分类别在两边各出现一次
            guard d > -n / 2 && d <= n / 2 else { continue }
            let id = cat(k), z = size(id), s = at(id) + (id == grip ? over : 0)
            // 缩小后往下看过几部，这一列就回到中间，上下都有片；各列算各列的，不带着别的列动
            let down = min(1, max(0, at(id) / 3)) * min(1, max(0, (1 - zoom) / 0.3))
            let center = CGPoint(x: mid.x, y: mid.y + (region.midY - 12 - mid.y) * down)
            let count = lists[id]?.count ?? 100_000       // 还没拉到：先摆空的
            guard count > 0 else { continue }
            let angle = d * step, face = max(0, cos(angle))
            // 侧到只剩一条边的不画，否则是一道锯齿黑线
            guard face > 0.26 else { continue }
            let reach = bounds.height * 0.7 / z.pitch
            let c = s - d * 0.24
            let r0 = max(0, Int((c - reach).rounded(.down))), r1 = min(count - 1, Int((c + reach).rounded(.up)))
            guard r0 <= r1 else { continue }
            for r in r0...r1 {
                let slot = Slot(col: k, row: r)
                keep.insert(slot)
                let tile = tiles[slot] ?? make(slot)
                let y = (CGFloat(r) - s) * z.pitch + d * z.pitch * 0.24
                let on = max(0, 1 - abs(d) * 2) * max(0, 1 - abs(CGFloat(r) - s) * 2)
                let box = CGRect(x: 0, y: 0, width: z.w, height: z.h)
                if tile.bounds != box { tile.bounds = box }
                tile.center = center
                var m = CATransform3DMakeTranslation(0, y, radius + on * 18)
                m = CATransform3DConcat(m, CATransform3DMakeRotation(angle, 0, 1, 0))
                m = CATransform3DConcat(m, CATransform3DMakeTranslation(0, 0, -radius))
                tile.layer.transform = CATransform3DConcat(m, persp)
                tile.light(on: on, face: face)
                tile.alpha = min(1, (face - 0.26) / 0.2)
            }
        }
        for (s, t) in tiles where !keep.contains(s) { recycle(t); tiles[s] = nil }
        arrangeNames()
        placeVideo()
        report()
        let most = max(2, Int(side.rounded(.up)))
        if most != span { span = most; DispatchQueue.main.async { self.onSpan(most) } }
    }

    private func report() {
        let now = axis != nil || held || turning != nil || !sliding.isEmpty || over != 0 || pinching
        guard now != moving else { return }
        moving = now
        DispatchQueue.main.async { self.onMove(now) }
    }

    // MARK: 封面里的预览

    func setVideo(_ p: AVPlayer?, id: String?) {
        guard p !== video || id != videoID else { return }
        video = p; videoID = id
        placeVideo()
    }
    private func placeVideo() {
        // 同一部可能在好几个分类里：只放在正中那列的那张上
        let to = video == nil ? nil : tiles.first { $0.key.col == col && $0.value.itemID == videoID }?.value
        if playingTile !== to { playingTile?.play(nil) }
        playingTile = to
        to?.play(video)
    }

    private func arrangeNames() {
        let gap = min(210, region.width * 0.34)
        var keep = Set<Int>()
        for k in Int((rot - 1.6).rounded(.up))...Int((rot + 1.6).rounded(.down)) {
            let d = CGFloat(k) - rot
            guard cats.count >= 4 || (d > -CGFloat(cats.count) / 2 && d <= CGFloat(cats.count) / 2) else { continue }
            keep.insert(k)
            let b = names[k] ?? makeName(k)
            let near = max(0, 1 - abs(d))
            b.center = CGPoint(x: region.midX + d * gap, y: headerY)
            b.transform = CGAffineTransform(scaleX: 0.68 + near * 0.32, y: 0.68 + near * 0.32)
            b.alpha = max(0, 1 - abs(d) * 0.55)
            let main = abs(d) < 0.5
            b.tintColor = main ? HGTowerTile.gold : .white
            b.imageView?.alpha = main ? 1 : 0
            b.accessibilityIdentifier = main ? "hg.tower.category" : "hg.tower.side"
        }
        for (k, b) in names where !keep.contains(k) { b.removeFromSuperview(); names[k] = nil }
    }

    private func makeName(_ k: Int) -> UIButton {
        var c = UIButton.Configuration.plain()
        var t = AttributedString(cats[mod(k)].title)
        t.font = .systemFont(ofSize: 22, weight: .heavy)
        c.attributedTitle = t
        c.titleLineBreakMode = .byTruncatingTail
        c.image = UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .heavy))
        c.imagePlacement = .trailing; c.imagePadding = 5
        c.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10)
        let b = UIButton(configuration: c)
        b.accessibilityLabel = cats[mod(k)].title
        b.accessibilityHint = "列出全部分类"
        b.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if k == self.col { self.onPick() } else { self.turn(to: k, v: 0) }
        }, for: .touchUpInside)
        let want = b.sizeThatFits(CGSize(width: 400, height: 44))
        b.bounds = CGRect(x: 0, y: 0, width: min(want.width, max(120, region.width * 0.52)), height: 44)
        addSubview(b)
        names[k] = b
        return b
    }

    private func make(_ s: Slot) -> HGTowerTile {
        let t = spare.popLast() ?? HGTowerTile()
        t.isHidden = false
        if t.superview == nil { stage.addSubview(t) }
        tiles[s] = t
        fill(t, s)
        return t
    }

    private func fill(_ t: HGTowerTile, _ s: Slot) {
        let id = cat(s.col), z = size(id)
        t.onActivate = { [weak self] in self?.choose(s) }
        let list = lists[id]
        t.show(list.flatMap { $0.indices.contains(s.row) ? $0[s.row] : nil }, cellAspect: z.w / z.h, px: z.w < 170 ? 420 : 760)
    }

    private func recycle(_ t: HGTowerTile) { t.clear(); t.isHidden = true; spare.append(t) }

    // MARK: 动

    private func run() {
        guard link == nil else { return }
        last = 0
        let l = CADisplayLink(target: self, selector: #selector(tick))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
    }
    func stop() { link?.invalidate(); link = nil }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stop() } else if turning != nil || !sliding.isEmpty || over != 0 { run() }
    }

    @objc private func tick(_ l: CADisplayLink) {
        let dt = last == 0 ? 1 / 120 : min(1 / 20, l.timestamp - last)
        last = l.timestamp
        if var s = turning {
            rot = s.step(rot, dt)
            if abs(rot - s.target) < 0.002, abs(s.v) < 0.02 { rot = s.target; turning = nil } else { turning = s }
        }
        for (id, spring) in sliding {
            var s = spring
            let d = s.step(depth[id] ?? 0, dt)
            if abs(d - s.target) < 0.002, abs(s.v) < 0.02 { depth[id] = s.target; sliding[id] = nil } else { depth[id] = d; sliding[id] = s }
        }
        if axis == nil, over != 0 { over *= exp(-11 * dt); if abs(over) < 0.002 { over = 0 } }
        arrange()
        clicks()
        tell()
        report()
        if turning == nil, sliding.isEmpty, over == 0 || axis != nil { stop() }
    }

    /// 每过一部、每转过一列轻轻「哒」一下
    private func clicks() {
        let c = Int(rot.rounded()), r = Int(at(cat(c)).rounded())
        guard c != tickedCol || r != ticked else { return }
        tickedCol = c; ticked = r
        HGShelfHaptics.shared.tick()
    }

    /// 慢下来就报一次停在哪部；飞快滑过的不报
    private func tell() {
        guard !cats.isEmpty else { return }
        let id = cat(col), n = lists[id]?.count ?? 0
        guard n > 0, axis == nil, !held, abs(sliding[id]?.v ?? 0) < 2.5 else { return }
        let r = min(n - 1, max(0, Int(at(id).rounded())))
        // 没转动时才换清楚的大图
        if turning == nil, sliding[id] == nil { tiles[Slot(col: col, row: r)]?.sharpen() }
        guard told?.0 != id || told?.1 != r else { return }
        told = (id, r)
        DispatchQueue.main.async { self.onSettle(id, r) }
    }

    /// 带着松手的速度滑过去，但不冲过头
    private func spring(from x: CGFloat, to: CGFloat, v: CGFloat, w: CGFloat) -> Spring {
        let d = to - x, w = fast ? 40 : w
        return Spring(target: to, v: v * d > 0 ? (d > 0 ? 1 : -1) * min(abs(v), abs(d) * w) : 0, w: w)
    }

    private func turn(to k: Int, v: CGFloat, w: CGFloat = 9) {
        turning = spring(from: rot, to: CGFloat(k), v: v, w: w)
        run()
        let id = cat(k)
        guard id != (pending.last ?? given) else { return }
        pending.append(id)
        DispatchQueue.main.async { self.onTurn(id) }
    }

    private func slide(_ id: String, to r: CGFloat, v: CGFloat, w: CGFloat) {
        let n = lists[id]?.count ?? 1
        sliding[id] = spring(from: at(id), to: min(CGFloat(max(0, n - 1)), max(0, r.rounded())), v: v, w: w)
        run()
        if id == cat(col), Int(r) >= n - 8 { DispatchQueue.main.async { self.onNeedMore() } }
    }

    /// 停在两格中间的，归到最近那格
    private func settle() {
        if turning == nil, abs(rot - rot.rounded()) > 0.001 { turn(to: Int(rot.rounded()), v: 0) }
        settleRows()
        if over != 0 { run() }
    }
    private func settleRows(except skip: String? = nil) {
        for (id, d) in depth where id != skip && sliding[id] == nil && abs(d - d.rounded()) > 0.001 { slide(id, to: d, v: 0, w: 9) }
    }

    // MARK: 手势

    override func touchesBegan(_ touches: Set<UITouch>, with e: UIEvent?) {
        super.touchesBegan(touches, with: e)
        // 正在飞快地滑 / 转：手指按下就停住，这一下不算点击
        for (id, s) in sliding where abs(s.v) > 1.5 { sliding[id] = nil; held = true }
        if let s = turning, abs(s.v) > 0.8 { turning = nil; held = true }
        if held { stoppedAt = CACurrentMediaTime() }
    }
    override func touchesEnded(_ t: Set<UITouch>, with e: UIEvent?) { super.touchesEnded(t, with: e); released() }
    override func touchesCancelled(_ t: Set<UITouch>, with e: UIEvent?) { super.touchesCancelled(t, with: e); released() }
    private func released() {
        if held { stoppedAt = CACurrentMediaTime() }
        held = false
        guard axis == nil, !cats.isEmpty else { return }
        settle()
        report()
    }

    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        guard !cats.isEmpty else { return }
        switch g.state {
        case .began:
            // 第一根手指可能已经带着滑起来了：让它停下归位
            pan.isEnabled = false; pan.isEnabled = true
            pinching = true; stoppedAt = CACurrentMediaTime()
            let r = widths(cat(col))
            zoomFrom = min(zoom, max(1, r.cap / r.base))
        case .changed:
            let r = widths(cat(col)), top = max(1, r.cap / r.base), z = min(top, max(0.45, zoomFrom * g.scale))
            if z != zoom, z == top || z == 0.45 { HGShelfHaptics.shared.tick() }
            zoom = z
            arrange()
        case .ended, .cancelled, .failed:
            pinching = false; stoppedAt = CACurrentMediaTime()
            // 接近原来大小就吸回去
            if abs(zoom - 1) < 0.06 { zoom = 1 }
            UserDefaults.standard.set(Double(zoom), forKey: Self.zoomKey)
            for (s, t) in tiles { fill(t, s) }
            arrange(); tell()
        default: break
        }
    }

    @objc private func panned(_ g: UIPanGestureRecognizer) {
        guard !cats.isEmpty else { return }
        let t = g.translation(in: self), v = g.velocity(in: self)
        switch g.state {
        case .began:
            // 明显横着 / 竖着就只走那个方向，免得手抖带歪；斜着拖两个方向一起走
            let x = abs(t.x) + abs(v.x) * 0.02, y = abs(t.y) + abs(v.y) * 0.02
            axis = cats.count < 2 || y > x * 2 ? .slide : x > y * 2 ? .turn : .both
            if axis != .slide { turning = nil }
            if axis != .turn {
                let id = cat(col)
                if id != grip { grip = id; over = 0 }
                depth[id] = at(id); sliding[id] = nil
            }
            originRot = rot; originDepth = at(grip) + over / 0.3
            settleOther()
            g.setTranslation(.zero, in: self)
        case .changed:
            guard let axis else { return }
            if axis != .slide { rot = originRot - t.x / turnWidth }
            if axis != .turn {
                let id = grip, end = CGFloat(max(0, (lists[id]?.count ?? 1) - 1))
                let p = originDepth - t.y / size(id).pitch
                let d = min(end, max(0, p))
                depth[id] = d
                over = (p - d) * 0.3
            }
            clicks()
            arrange()
        case .ended, .cancelled, .failed:
            guard let was = axis else { return }
            axis = nil; held = false
            // 慢推停得利索，甩得越快滑得越远
            if was != .slide {
                // 大屏封面宽，按封面算会甩不动：惯性最多按 260 宽算
                let vr = -v.x / min(260, turnWidth), w = 8 - 5 * min(1, abs(v.x) / 1400), start = originRot.rounded()
                let p = rot + min(8, max(-8, vr / w))
                var to = p.rounded()
                if to == start, abs(p - start) > 0.3 { to += p > start ? 1 : -1 }
                turn(to: Int(to), v: vr, w: w)
            }
            if was != .turn {
                let vr = -v.y / size(grip).pitch, w = 8 - 5 * min(1, abs(v.y) / 2500)
                // 跟横着一样：拖过三成就走一格，大屏封面高也不会弹回原位
                let start = originDepth.rounded(), p = at(grip) + vr / w
                var to = p.rounded()
                if to == start, abs(p - start) > 0.3 { to += p > start ? 1 : -1 }
                slide(grip, to: to, v: vr, w: w)
            }
            settle()
            report()
        default: break
        }
    }
    private var turnWidth: CGFloat { max(90, size(cat(Int(originRot.rounded()))).w * 1.05) }
    /// 只拖一个方向时，另一个方向若被按停在半路，先归位
    private func settleOther() {
        if axis == .slide, turning == nil, abs(rot - rot.rounded()) > 0.001 { turn(to: Int(rot.rounded()), v: 0) }
        settleRows(except: axis == .turn ? nil : grip)
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        guard CACurrentMediaTime() - stoppedAt > 0.4 else { return }
        let p = g.location(in: self)
        let hit = tiles.filter { $0.value.frame.contains(p) }.min { abs(CGFloat($0.key.col) - rot) < abs(CGFloat($1.key.col) - rot) }
        if let s = hit?.key { choose(s) }
    }

    /// 点哪张放哪张；旁边的先转到正中
    private func choose(_ s: Slot) {
        let id = cat(s.col)
        guard let list = lists[id], list.indices.contains(s.row) else {
            if s.col != col { turn(to: s.col, v: 0) }
            return
        }
        if s.col != col || Int((sliding[id]?.target ?? at(id)).rounded()) != s.row {
            HGShelfHaptics.shared.tick()
            if s.col != col { turn(to: s.col, v: 0) }
            slide(id, to: CGFloat(s.row), v: 0, w: 8)
        }
        onPlay(list[s.row])
    }
}

/// 一张封面 + 底下的片名
final class HGTowerTile: UIView {
    static let gold = UIColor(red: 0.94, green: 0.83, blue: 0.6, alpha: 1)
    private let cover = UIView(), back = UIImageView(), front = UIImageView(), shade = UIView()
    private let title = UILabel(), empty = UILabel()
    private var job: Task<Void, Never>?
    private var shown: (url: URL?, px: CGFloat) = (nil, 0)
    private var cellAspect: CGFloat = 1
    private var lit = false
    private(set) var itemID: String?
    private var screen: HGShelfVideo.PlayerView?
    private weak var on: AVPlayer?
    var onActivate: () -> Void = {}

    override init(frame: CGRect) {
        super.init(frame: frame)
        cover.clipsToBounds = true
        cover.layer.cornerCurve = .continuous
        cover.layer.cornerRadius = 9
        cover.backgroundColor = UIColor(white: 0.17, alpha: 1)
        cover.layer.borderColor = UIColor.white.withAlphaComponent(0.16).cgColor
        cover.layer.borderWidth = 0.6
        empty.textColor = UIColor.white.withAlphaComponent(0.6)
        empty.font = .systemFont(ofSize: 15, weight: .medium)
        empty.numberOfLines = 3; empty.textAlignment = .center
        back.contentMode = .scaleAspectFill; back.alpha = 0.35
        front.contentMode = .scaleAspectFill
        shade.backgroundColor = .black
        title.textAlignment = .center
        title.lineBreakMode = .byTruncatingTail
        title.textColor = .white
        for v in [empty, back, front, shade] { v.clipsToBounds = true; cover.addSubview(v) }
        addSubview(cover); addSubview(title)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityIdentifier = "hg.tower.tile"
        layer.allowsEdgeAntialiasing = true
        cover.layer.allowsEdgeAntialiasing = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func accessibilityActivate() -> Bool { onActivate(); return true }

    override func layoutSubviews() {
        super.layoutSubviews()
        cover.frame = bounds
        empty.frame = bounds.insetBy(dx: 10, dy: 10)
        back.frame = bounds; front.frame = bounds; shade.frame = bounds
        screen?.frame = bounds
        title.font = .systemFont(ofSize: min(17, max(13, bounds.width * 0.062)), weight: .semibold)
        title.frame = CGRect(x: 0, y: bounds.height + 7, width: bounds.width, height: 22)
    }

    /// on：离正中多近（1 = 正中）；face：正对着人多少
    func light(on: CGFloat, face: CGFloat) {
        shade.alpha = 1 - min(1, 0.12 + 0.56 * face + 0.32 * on)
        title.alpha = max(0, face * 1.5 - 0.5) * (0.72 + 0.28 * on)
        let f = on > 0.5
        guard f != lit else { return }
        lit = f
        title.textColor = f ? Self.gold : .white
        cover.layer.borderColor = (f ? Self.gold : UIColor.white.withAlphaComponent(0.16)).cgColor
        cover.layer.borderWidth = f ? 2 : 0.6
        accessibilityTraits = f ? [.button, .selected] : .button
    }

    /// 画面盖在封面上，出了首帧才淡入；nil = 撤掉，露回封面
    func play(_ p: AVPlayer?) {
        guard p !== on else { return }
        on = p
        accessibilityValue = p == nil ? nil : "预览中"
        guard let p else {
            guard let v = screen else { return }
            screen = nil
            UIView.animate(withDuration: 0.25, delay: 0, options: .allowUserInteraction) { v.alpha = 0 } completion: { _ in v.removeFromSuperview() }
            return
        }
        let v = screen ?? HGShelfVideo.PlayerView()
        if screen == nil {
            v.isUserInteractionEnabled = false; v.clipsToBounds = true; v.frame = bounds
            cover.insertSubview(v, belowSubview: shade)
            screen = v
        }
        v.attach(p)
    }

    func show(_ item: HGShelfItem?, cellAspect: CGFloat, px: CGFloat) {
        itemID = item?.id
        title.text = item?.series.series_title
        empty.text = item?.series.series_title
        accessibilityLabel = item?.series.series_title ?? "载入中"
        self.cellAspect = cellAspect
        load(item?.series.coverURL, px)
    }
    /// 停在正中的那张换清楚的图；其余只用小图，滑起来不占内存
    func sharpen() { load(shown.url, 1350) }

    private func load(_ url: URL?, _ px: CGFloat) {
        if url == shown.url, px <= shown.px { return }
        if url != shown.url { set(nil) }
        shown = (url, px)
        job?.cancel()
        guard let url else { return }
        let src = px <= 760 ? HGJellyfin.small(url) : url
        if let hit = HGImageCache.shared.cachedThumb(src, longest: px) { set(hit); return }
        job = Task { [weak self] in
            let img = await HGImageCache.shared.thumb(src, longest: px)
            guard !Task.isCancelled, let self else { return }
            guard let img else { self.shown.px = 0; return }
            let first = self.front.image == nil
            self.set(img)
            if first { self.front.alpha = 0; UIView.animate(withDuration: 0.2, delay: 0, options: .allowUserInteraction) { self.front.alpha = 1 } }
        }
    }

    private func set(_ img: UIImage?) {
        front.image = img
        front.alpha = 1
        // 跟格子横竖相反的图：完整放中间，后面垫一层放大的自己，不裁掉半张
        let a = img.map { $0.size.width / max(1, $0.size.height) } ?? cellAspect
        let odd = max(a / cellAspect, cellAspect / a) > 1.45
        front.contentMode = odd ? .scaleAspectFit : .scaleAspectFill
        back.image = odd ? img : nil
    }

    func clear() { play(nil); itemID = nil; job?.cancel(); job = nil; shown = (nil, 0); set(nil) }
}

/// NAS 电影没有详情页：点胶囊上的「详情」弹这张简介
struct HGTowerInfo: View {
    let item: HGShelfItem
    let play: () -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HGCachedImage(url: item.series.coverURL, fit: true) { Color(white: 0.2) }
                    .frame(maxWidth: .infinity).frame(height: 220)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                Text(item.series.series_title).font(.title2.bold())
                if !item.subtitle.isEmpty { Text(item.subtitle).font(.subheadline).foregroundStyle(.secondary) }
                Button { dismiss(); play() } label: { Label("播放", systemImage: "play.fill").font(.headline).frame(maxWidth: .infinity).frame(height: 34) }
                    .buttonStyle(.borderedProminent).tint(HGShelfFont.gold).foregroundStyle(.black)
                Text(item.series.description.flatMap { $0.isEmpty ? nil : $0 } ?? "没有简介").font(.body).foregroundStyle(.secondary)
            }
            .padding(20)
        }
        .presentationDetents([.medium, .large])
        .environment(\.colorScheme, .dark)
        .accessibilityIdentifier("hg.tower.info")
    }
}
