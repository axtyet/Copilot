import SwiftUI
import UIKit

// MARK: - UIKit 手势宿主：Pan 起手定方向（短视频横向导航/影库横向快进，竖向漏给 ScrollView）+ 单击/双击/长按
// 纯 SwiftUI 的 .gesture/.simultaneousGesture 会吞掉整段手势序列导致竖滑分页失效；
// 下沉 UIKit 用一个 UIPanGestureRecognizer，在 shouldBegin 里按起手速度方向仲裁：
//   · 横向主导 → 本次手势归导航或 seek（由调用方选择）
//   · 纵向主导 → return false，手势漏给外层 ScrollView 分页切视频
// 起手那一帧定轴，整段锁死，中途不改（=你说的"一发力就定方向"）。
struct PlayerGestureView: UIViewRepresentable {
    /// 手指刚落下（只报单指点击那一路），用来先认下碰到哪条弹幕
    var onTouchDown: (CGPoint, UIView) -> Void = { _, _ in }
    /// 单击先问它：返回 true 表示点的是弹幕（或收起弹幕菜单），不再走 onSingleTap
    var onTapDanmaku: () -> Bool = { false }
    var onSingleTap: () -> Void
    var onDoubleTap: (CGFloat, CGFloat) -> Void          // (触点x, 宽度)
    var onLongPress: (Bool) -> Void                       // pressing
    /// 小红书同款：长按 2 倍速后手指下滑一段 → 锁定 2 倍速（松手也不恢复）
    var onLongPressLock: () -> Void = {}
    /// 长按后手指上滑一段 → 取消锁定、恢复 1 倍
    var onLongPressUnlock: () -> Void = {}
    var onContextMenu: (() -> Void)? = nil
    var onSeekBegan: () -> Void
    var onSeekChanged: (CGFloat, CGFloat) -> Void         // (横向位移, 宽度)
    var onSeekEnded: () -> Void
    var onEdgeChanged: (CGFloat) -> Void = { _ in }        // 左缘右滑过程中：位移跟手
    var onEdgeEnded: (CGFloat, CGFloat, CGFloat) -> Void = { _, _, _ in }  // 松手：(位移, 横向速度, 屏宽)
    /// 竖向优先（抖音短视频：上下滑切视频是主操作，只有明显横向才接管导航）；影库保持横向偏置
    var verticalFirst = false
    /// When provided, a horizontal gesture navigates once on release and never seeks.
    var onHorizontalSwipe: ((Bool) -> Void)? = nil // true = left
    /// 经典频道跟手。有它时横滑按位移上报，不再在松手时发一次性的 onHorizontalSwipe。
    var onHorizontalDrag: ((CGFloat, CGFloat) -> Void)? = nil
    /// 松手：(位移, 预测落点, 宽度, 是否取消)
    var onHorizontalDragEnd: ((CGFloat, CGFloat, CGFloat, Bool) -> Void)? = nil

    var onPinchBegan: () -> Void = {}
    var onPinchChanged: (CGFloat) -> Void = { _ in }
    /// 正常松手：参数是识别器的最终 scale，不读可能还没刷新的 SwiftUI state。
    var onPinchEnded: (CGFloat) -> Void = { _ in }
    /// 取消或失败只收回临时缩放，不改铺满偏好。
    var onPinchCancelled: () -> Void = {}
    /// 双指左滑（两指一起往左划一段）：推荐页进全集 / 完整播放页开选集
    var onTwoFingerSwipeLeft: (() -> Void)? = nil
    /// 双指右滑：开 / 关沉浸式
    var onTwoFingerSwipeRight: (() -> Void)? = nil
    /// 双指上滑 / 下滑（DouDuo 同款：默认下滑沉浸、上滑更多菜单）
    var onTwoFingerSwipeUp: (() -> Void)? = nil
    var onTwoFingerSwipeDown: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .clear
        v.accessibilityIdentifier = "douyin.video.gestures"
        v.isUserInteractionEnabled = true
        let c = context.coordinator
        c.view = v

        let single = UITapGestureRecognizer(target: c, action: #selector(Coordinator.handleSingle(_:)))
        single.numberOfTapsRequired = 1
        single.delegate = c
        c.single = single

        let double = UITapGestureRecognizer(target: c, action: #selector(Coordinator.handleDouble(_:)))
        double.numberOfTapsRequired = 2
        double.delegate = c
        single.require(toFail: double)

        let long = UILongPressGestureRecognizer(target: c, action: #selector(Coordinator.handleLong(_:)))
        long.minimumPressDuration = DYBoostTiming.holdSeconds
        // Before recognition this is a stationary press. A drag must fail it,
        // even if the finger stops moving and stays down on the next video.
        long.allowableMovement = 12
        long.delegate = c
        c.long = long

        let pan = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.handlePan(_:)))
        pan.delegate = c
        pan.maximumNumberOfTouches = 1
        c.pan = pan

        // 屏幕左缘右滑退出（系统级边缘手势，只在最左 ~20pt 触发，不抢中间区域）
        let edge = UIScreenEdgePanGestureRecognizer(target: c, action: #selector(Coordinator.handleEdge(_:)))
        edge.edges = .left
        edge.delegate = c
        c.edge = edge
        pan.require(toFail: edge)

        let pinch = UIPinchGestureRecognizer(target: c, action: #selector(Coordinator.handlePinch(_:)))
        pinch.delegate = c
        c.pinch = pinch
        // 双指左滑：两指平移（距离不变）跟捏合区分——起手横向为主、向左才接管
        let two = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.handleTwoFinger(_:)))
        two.minimumNumberOfTouches = 2
        two.maximumNumberOfTouches = 2
        two.delegate = c
        c.twoFinger = two
        v.addGestureRecognizer(two)
        v.addGestureRecognizer(pinch)
        v.addGestureRecognizer(single)
        v.addGestureRecognizer(double)
        v.addGestureRecognizer(long)
        v.addGestureRecognizer(pan)
        v.addGestureRecognizer(edge)
        return v
    }

    /// 按住 2 倍速 / 捏合时把外层分页停了：这一集放完自动换下一部，这一页整个被拆掉，
    /// 松手的回调再也收不到——拆的时候把外层滑动还回去，否则推荐页再也滑不动
    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.releaseFrozenScroll()
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self   // 刷新闭包，回调读到最新 @State
        // 双指竖滑要留给「沉浸 / 更多」：外层分页只认单指，两根手指不再翻集
        if onTwoFingerSwipeUp != nil || onTwoFingerSwipeDown != nil {
            DispatchQueue.main.async {
                // 推荐流外层分页不一定在我们的父链上（SwiftUI 宿主分层）：整窗找竖向分页的滚动视图
                func walk(_ x: UIView, _ d: Int) {
                    guard d < 60 else { return }
                    if let sv = x as? UIScrollView, sv.isPagingEnabled || sv.contentSize.height > sv.bounds.height * 1.5 {
                        sv.panGestureRecognizer.maximumNumberOfTouches = 1
                    }
                    for s in x.subviews { walk(s, d + 1) }
                }
                if let w = uiView.window { walk(w, 0) }
            }
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: PlayerGestureView
        weak var view: UIView?
        weak var single: UITapGestureRecognizer?
        weak var pan: UIPanGestureRecognizer?
        weak var edge: UIScreenEdgePanGestureRecognizer?
        weak var long: UILongPressGestureRecognizer?
        weak var pinch: UIPinchGestureRecognizer?
        weak var twoFinger: UIPanGestureRecognizer?
        private var twoFingerFired = false
        private var twoFingerSpan: CGFloat = 0
        private func span(_ g: UIGestureRecognizer, in v: UIView) -> CGFloat {
            guard g.numberOfTouches >= 2 else { return 0 }
            let a = g.location(ofTouch: 0, in: v), b = g.location(ofTouch: 1, in: v)
            return hypot(a.x - b.x, a.y - b.y)
        }
        private var pressStartY: CGFloat = 0
        private var pressLocked = false
        private var pressOpensMenu = false
        private var lastLongEnd = Date.distantPast
        private var longActive = false
        private weak var frozenScroll: UIScrollView?
        init(_ p: PlayerGestureView) { parent = p }

        func releaseFrozenScroll() {
            frozenScroll?.panGestureRecognizer.isEnabled = true; frozenScroll = nil
            releaseTwoFingerScroll()
        }

        @objc func handleSingle(_ g: UITapGestureRecognizer) {
            // UIKit may deliver a tap when a recognized hold ends.
            if longActive || Date().timeIntervalSince(lastLongEnd) < 0.8 { return }
            if parent.onTapDanmaku() { return }
            parent.onSingleTap()
        }

        @objc func handleDouble(_ g: UITapGestureRecognizer) {
            guard let v = view else { return }
            parent.onDoubleTap(g.location(in: v).x, v.bounds.width)
        }

        @objc func handleLong(_ g: UILongPressGestureRecognizer) {
            switch g.state {
            case .began:
                // Only a recognized hold may turn into the lock/unlock drag.
                longActive = true
                g.allowableMovement = .greatestFiniteMagnitude
                pressStartY = g.location(in: view).y; pressLocked = false
                // 长按期间下滑不能触发外层切视频：先把外层 ScrollView 的滑动关掉，松手再恢复
                var p = view?.superview
                while let x = p, !(x is UIScrollView) { p = x.superview }
                if let sv = p as? UIScrollView { sv.panGestureRecognizer.isEnabled = false; frozenScroll = sv }
                // The system status column is part of the screen. Its width must
                // not shift the 30% / 70% boundaries of the video gestures.
                let coordinateView: UIView? = view?.window ?? view
                let fraction = g.location(in: coordinateView).x / max(coordinateView?.bounds.width ?? 1, 1)
                pressOpensMenu = parent.onContextMenu != nil && (0.3...0.7).contains(fraction)
                if pressOpensMenu {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    parent.onContextMenu?()
                } else {
                    #if DEBUG
                    #endif
                    parent.onLongPress(true)
                }
            case .changed:
                guard !pressOpensMenu else { return }
                let dy = g.location(in: view).y - pressStartY
                if !pressLocked, abs(dy) > 50 {
                    pressLocked = true
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    if dy > 0 { parent.onLongPressLock() } else { parent.onLongPressUnlock() }
                }
            case .ended, .cancelled, .failed:
                g.allowableMovement = 12
                frozenScroll?.panGestureRecognizer.isEnabled = true; frozenScroll = nil
                pressLocked = false
                if longActive { lastLongEnd = Date() }
                longActive = false
                if !pressOpensMenu { parent.onLongPress(false) }
                pressOpensMenu = false
            default: break
            }
        }

        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            switch gesture.state {
            case .began:
                // A second finger cancels any single-finger boost/navigation.
                long?.isEnabled = false
                pan?.isEnabled = false
                var ancestor = view?.superview
                while let current = ancestor, !(current is UIScrollView) { ancestor = current.superview }
                if let scroll = ancestor as? UIScrollView {
                    scroll.panGestureRecognizer.isEnabled = false
                    frozenScroll = scroll
                }
                parent.onPinchBegan()
                parent.onPinchChanged(gesture.scale)
            case .changed:
                parent.onPinchChanged(gesture.scale)
            case .ended:
                parent.onPinchEnded(gesture.scale)
                restoreAfterPinch()
            case .cancelled, .failed:
                parent.onPinchCancelled()
                restoreAfterPinch()
            default: break
            }
        }

        @objc func handleTwoFinger(_ g: UIPanGestureRecognizer) {
            guard let v = view else { return }
            switch g.state {
            case .began:
                twoFingerFired = false
                twoFingerSpan = span(g, in: v)
                // DouDuo DYTwoFingerSwipeHost：两根手指一落下就不可能是翻页——
                // 先把外层分页 / 单指拖动停掉（捏合留着），视频不被带着走
                if let p = pan, p.state != .possible || true { p.isEnabled = false; p.isEnabled = true }
                // DouDuo cancelCompetitors 同款：从两根手指下面的视图一路往上，所有拖动 / 分页都停
                if let w = v.window {
                    var seen = Set<ObjectIdentifier>()
                    for i in 0..<g.numberOfTouches {
                        var a = w.hitTest(g.location(ofTouch: i, in: w), with: nil)
                        while let x = a {
                            for r in x.gestureRecognizers ?? [] where r is UIPanGestureRecognizer && r !== g {
                                guard seen.insert(ObjectIdentifier(r)).inserted else { continue }
                                if r.state == .began || r.state == .changed || r.state == .possible { r.isEnabled = false; r.isEnabled = true }
                            }
                            a = x.superview
                        }
                    }
                }
            case .changed, .ended:
                defer { if g.state == .ended { releaseTwoFingerScroll() } }
                guard !twoFingerFired else { return }
                let t = g.translation(in: v), vel = g.velocity(in: v)
                let now = span(g, in: v)
                let scale = twoFingerSpan > 0 && now > 0 ? now / twoFingerSpan : 1
                guard (0.75...1.3).contains(scale) else { return }
                if abs(t.x) > abs(t.y) * 1.3 {
                    let far = abs(t.x) >= min(max(50, v.bounds.width * 0.14), 80)
                    let flick = abs(t.x) > 28 && abs(vel.x) > 600
                    let left = t.x < 0
                    guard far || flick, let act = left ? parent.onTwoFingerSwipeLeft : parent.onTwoFingerSwipeRight else { return }
                    fireTwoFinger(act)
                } else if abs(t.y) > abs(t.x) * 1.3 {
                    // DouDuo DYTwoFingerSwipe：60pt 算数，28pt 且够快也算
                    let far = abs(t.y) >= 60
                    let flick = abs(t.y) >= 28 && abs(vel.y) >= 500
                    let up = t.y < 0
                    guard far || flick, let act = up ? parent.onTwoFingerSwipeUp : parent.onTwoFingerSwipeDown else { return }
                    fireTwoFinger(act)
                }
            case .cancelled, .failed:
                releaseTwoFingerScroll()
            default: break
            }
        }

        private weak var twoFingerScroll: UIScrollView?
        private func releaseTwoFingerScroll() { twoFingerScroll?.isScrollEnabled = true; twoFingerScroll = nil }

        private func fireTwoFinger(_ act: () -> Void) {
            twoFingerFired = true
            // 收掉捏合的临时缩放（触发它的 cancelled）
            if let p = pinch, p.state == .began || p.state == .changed { p.isEnabled = false; p.isEnabled = true }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            act()
        }

        private func restoreAfterPinch() {
            long?.isEnabled = true
            pan?.isEnabled = true
            frozenScroll?.panGestureRecognizer.isEnabled = true
            frozenScroll = nil
        }

        @objc func handleEdge(_ g: UIScreenEdgePanGestureRecognizer) {
            guard let v = view else { return }
            let dx = g.translation(in: v).x
            switch g.state {
            case .began:
                parent.onEdgeChanged(0)
            case .changed:
                parent.onEdgeChanged(max(0, dx))      // 跟手位移上报给容器，画面 1:1 右移
            case .ended, .cancelled, .failed:
                parent.onEdgeEnded(max(0, dx), g.velocity(in: v).x, v.bounds.width)
            default: break
            }
        }

        @objc func handlePan(_ g: UIPanGestureRecognizer) {
            guard let v = view else { return }
            if parent.onHorizontalDrag != nil || parent.onHorizontalDragEnd != nil {
                let dx = g.translation(in: v).x
                let width = max(v.bounds.width, 1)
                switch g.state {
                case .began, .changed:
                    parent.onHorizontalDrag?(dx, width)
                case .ended:
                    let predicted = dx + g.velocity(in: v).x * 0.2
                    parent.onHorizontalDragEnd?(dx, predicted, width, false)
                case .cancelled, .failed:
                    parent.onHorizontalDragEnd?(0, 0, width, true)
                default: break
                }
                return
            }
            if let navigate = parent.onHorizontalSwipe {
                guard g.state == .ended else { return }
                let dx = g.translation(in: v).x
                let velocity = g.velocity(in: v).x
                // 距离门槛按屏宽 12%，但最多 56pt（≈ 合屏外屏的 12%）：展开内屏宽一倍，手指不该多滑一倍
                guard abs(dx) >= min(max(40, v.bounds.width * 0.12), 56)
                    || (abs(dx) > 20 && abs(velocity) > 650) else { return }
                navigate(dx < 0)
                return
            }
            switch g.state {
            case .began: parent.onSeekBegan()
            case .changed: parent.onSeekChanged(g.translation(in: v).x, v.bounds.width)
            case .ended, .cancelled, .failed: parent.onSeekEnded()
            default: break
            }
        }

        // 方向仲裁：Pan 起手定轴。横向偏置——除非竖向明显主导才让给 ScrollView 切视频，
        // 否则都判为快进，避免快进时带点下滑分量被误识别成切视频。

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if g === single, let v = view { parent.onTouchDown(touch.location(in: v), v) }
            return true
        }

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            if g is UIPinchGestureRecognizer { return true }
            if g === twoFinger {
                guard let v = view else { return false }
                let vel = (g as! UIPanGestureRecognizer).velocity(in: v)
                if abs(vel.x) > abs(vel.y) {
                    return vel.x < 0 ? parent.onTwoFingerSwipeLeft != nil : parent.onTwoFingerSwipeRight != nil
                }
                return vel.y < 0 ? parent.onTwoFingerSwipeUp != nil : parent.onTwoFingerSwipeDown != nil
            }
            if let pinch, pinch.state == .began || pinch.state == .changed { return false }
            if g === long {
                if let pan, pan.state == .began || pan.state == .changed { return false }
                var ancestor = view?.superview
                while let current = ancestor {
                    if let scroll = current as? UIScrollView,
                       scroll.isDragging || scroll.panGestureRecognizer.state == .began || scroll.panGestureRecognizer.state == .changed {
                        return false
                    }
                    ancestor = current.superview
                }
            }
            if g is UIScreenEdgePanGestureRecognizer {
                return parent.onHorizontalSwipe == nil && parent.onHorizontalDrag == nil
            }
            guard let pg = g as? UIPanGestureRecognizer, let v = view else { return true }
            // 长按（2 倍速）期间不触发快进
            if let l = long, l.state == .began || l.state == .changed { return false }
            let vel = pg.velocity(in: v)
            // 底部 ~64pt 留给底部进度条手势，避免与全屏横滑重复触发
            let start = pg.location(in: v)
            if start.y > v.bounds.height - 64 { return false }
            // 起手那一帧速度可能是 0（0 >= 0 会被误判成快进，竖滑切不了视频）→ 退回用位移判方向；都为 0 让给分页
            var d = vel
            if abs(d.x) < 1, abs(d.y) < 1 { d = pg.translation(in: v) }
            if abs(d.x) < 0.5, abs(d.y) < 0.5 { return false }
            if parent.verticalFirst {
                // 横向要比竖向大 20% 才接管，其余一律交给分页切视频
                return abs(d.x) > abs(d.y) * 1.2
            }
            // 竖向速度要比横向大 50% 以上才算"切视频"，否则一律快进（横向偏置，抗误判）
            return abs(d.x) * 1.5 >= abs(d.y)
        }

        // 手势互斥：Pan 已激活（横向快进）→ 独占，不允许 ScrollView 同时响应
        // Pan 被拒绝（竖向）→ 返回 true 让 ScrollView 接管分页
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            // 双指左滑和捏合同时识别：松手 / 划够距离时再按两指间距分辨是哪一个
            if (g === twoFinger && other is UIPinchGestureRecognizer) || (other === twoFinger && g is UIPinchGestureRecognizer) { return true }
            if g is UIPinchGestureRecognizer || other is UIPinchGestureRecognizer { return false }
            if let pg = pan, pg.state == .began || pg.state == .changed {
                return false   // 横向导航/拖进度，独占
            }
            return true        // Pan 还没开始或已结束，让 ScrollView 自由分页
        }
    }
}
