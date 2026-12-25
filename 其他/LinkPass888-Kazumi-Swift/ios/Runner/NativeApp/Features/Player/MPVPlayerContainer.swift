//
//  MPVPlayerContainer.swift
//  Kazumi
//
//  把 mpv 的画面接进 SwiftUI，并叠一层弹幕（换掉原来的 KSPlayer 容器）。
//
//  只换画面这一层：上面的控制栏、手势、选集、截图全是自己写的 SwiftUI。
//  画面对外暴露的状态模型（PlayerSurfaceModel）已经拆到 PlayerSurfaceModel.swift，
//  macOS 侧复用同一份；这份文件只剩 UIKit 的宿主视图与弹幕叠层。
//

import Foundation
import SwiftUI
import UIKit

// MARK: - 画面

/// 画面 + 弹幕叠在一起的那块 UIView。
final class MPVHostView: UIView, UIPointerInteractionDelegate {
    let metalView = MPVMetalView()
    let overlay = DanmakuOverlayView()
    weak var engine: MPVEngine?

    /// 视频尺寸、填充方式与弹幕顶部留白，由容器在 updateUIView 里推进来。
    private var videoSize: CGSize = .zero
    /// 上一次 layout 时的尺寸：用来认出「画面被撑大了」这件事。
    private var lastLayoutSize: CGSize = .zero
    private var fillMode: MPVPlayerContainer.MPVFillMode = .fit
    private var danmakuTopInset: CGFloat = 0
    private var hidesPointer = false
    private lazy var pointerInteraction = UIPointerInteraction(delegate: self)

    private var overlayLeading: NSLayoutConstraint!
    private var overlayTop: NSLayoutConstraint!
    private var overlayWidth: NSLayoutConstraint!
    private var overlayHeight: NSLayoutConstraint!

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        addInteraction(pointerInteraction)
        metalView.translatesAutoresizingMaskIntoConstraints = false
        overlay.translatesAutoresizingMaskIntoConstraints = false
        addSubview(metalView)
        addSubview(overlay)
        overlayLeading = overlay.leadingAnchor.constraint(equalTo: leadingAnchor)
        overlayTop = overlay.topAnchor.constraint(equalTo: topAnchor)
        overlayWidth = overlay.widthAnchor.constraint(equalToConstant: 0)
        overlayHeight = overlay.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            // Metal 画面仍然铺满整块：mpv 自己在里面按 fit/crop/stretch 出画面。
            metalView.leadingAnchor.constraint(equalTo: leadingAnchor),
            metalView.trailingAnchor.constraint(equalTo: trailingAnchor),
            metalView.topAnchor.constraint(equalTo: topAnchor),
            metalView.bottomAnchor.constraint(equalTo: bottomAnchor),
            // 弹幕只贴在「视频矩形」里，不再铺到黑边上（DEFECT 1）。
            overlayLeading,
            overlayTop,
            overlayWidth,
            overlayHeight,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            engine?.requestRender()
        }
    }

    /// 上一次已触发 VO 重建时的物理 drawable 尺寸：相同尺寸不重复重建。
    private var committedDrawableSize: CGSize = .zero
    /// 非按钮触发的尺寸变化（物理转屏宽栏切换、分屏、折叠开合）和转回
    /// 竖屏的退出全屏走这条路：尺寸停稳 32ms 后去抖重配视频输出，
    /// 只重建 1 次。按钮进出全屏不走这里：点下去立刻按目标尺寸
    /// 钉住 drawable 单次重建（见 `beginTransition(to:)`）。
    /// MPVKit 的 MoltenVK 上下文只在 mpv 建视频输出时读一次 drawableSize，
    /// 之后尺寸变了也不会自己跟上，重建之前旧帧只能靠 resizeAspect
    /// 等比缩放撑着。提交时再复核一遍尺寸没变，才真正重建，
    /// 不拿中间尺寸去建。
    private var pendingSizeCommit: Task<Void, Never>?

    private func scheduleSizeCommit() {
        pendingSizeCommit?.cancel()
        // 记下排程这一刻的目标尺寸：提交时若已经变了，说明尺寸还没停，
        // 重新排程等它停稳，不拿中间尺寸去重建。
        let scheduledDrawableSize = metalView.metalLayer.drawableSize
        pendingSizeCommit = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(32))
            guard let self, !Task.isCancelled else { return }
            self.pendingSizeCommit = nil
            self.metalView.setNeedsLayout()
            self.metalView.updateDrawableSize()
            let targetDrawableSize = self.metalView.metalLayer.drawableSize
            guard targetDrawableSize == scheduledDrawableSize else {
                self.scheduleSizeCommit()
                return
            }
            guard targetDrawableSize.width > 1, targetDrawableSize.height > 1 else { return }
            guard targetDrawableSize != self.committedDrawableSize else { return }
            guard self.videoSize.width > 0, self.videoSize.height > 0 else { return }
            self.committedDrawableSize = targetDrawableSize
            self.engine?.reconfigureVideoOutputForSurfaceResize()
        }
    }

    // MARK: - 按钮进出全屏钉住单次重建

    /// 按钮进出全屏钉住的目标 bounds 尺寸（pt），nil 表示没钉。
    private var pinTargetBoundsSize: CGSize?
    /// 尺寸停稳检测计时：钉住期间 layout 一变就重置，停稳了才解钉。
    private var pinSettleTask: Task<Void, Never>?
    /// 钉住之后 bounds 动过没有：用来分辨「转屏还没开始」和「已经停稳」。
    private var pinSawLayoutChange = false
    /// 「还没开始动」的宽限只给一轮，免得真停稳了还一直等。
    private var pinGraceRearmed = false
    /// 停稳尺寸和目标对不上时已经多等了几轮：转屏动画可能还没开始，
    /// 不能一对不上就解钉；但也不能无限等，预算用完按被拒处理。
    private var pinMismatchRearms = 0

    /// 按钮进出全屏点下去那一刻调用：按目标尺寸钉住 drawable
    /// 并立即只重建一次 VO，翻态后 bounds 一步落到目标尺寸、
    /// 位置一步对。竖屏转屏进入、已经横屏 / 内联进入、不转屏
    /// 退出（落回 16:9 小框）共用这一条路，目标尺寸由页面算。
    ///
    /// 为什么不能只靠去抖：转屏途中 bounds 逐帧抖动，每次 layout 都会把
    /// 去抖计时器取消重排，重建被推到落定那一刻，画面必然在落定时
    /// 从小图跳成大图——去抖压得再短也消不掉这个突变
    /// （LP 2026-12-11 真机验证：32ms 版只是比 180ms 版好一点，仍会突然变大）。
    /// 钉住之后 mpv 从转屏第一帧起就按最终尺寸出图，整个动画靠系统
    /// 转屏平滑缩放，落定不再跳。重建仍只做一次，方法不变（切 vo 列表）。
    /// 这个钉法是原理推导（模拟 AVPlayerLayer 先按最终尺寸出图、动画里
    /// 靠 CA 缩放），同栈的开源播放器都是停稳后重建、接受中间小画面，
    /// 没人这么做过；竖屏这条已真机验证没问题，不要动。
    /// 不转屏进出不带布局动画：跟随尺寸多次重建试过，退出先缩到
    /// 偏了的位置、重建后才回正，还闪「正在跳转」，用户定案改回
    /// 单次重建（LP 2026-12-11）。
    func beginTransition(to targetBoundsSize: CGSize) {
        guard targetBoundsSize.width > 1, targetBoundsSize.height > 1 else { return }
        let scale = metalView.traitCollection.displayScale
        let scaleValue = scale > 0 ? scale : 1
        let pinnedDrawableSize = CGSize(
            width: targetBoundsSize.width * scaleValue,
            height: targetBoundsSize.height * scaleValue
        )
        // 钉住接管这次尺寸变化：去抖先停掉，免得它在落定后再
        // 补一刀。快速连点进出全屏时新钉住直接覆盖旧钉住，
        // 每次点击至多重建一次。
        pendingSizeCommit?.cancel()
        pendingSizeCommit = nil
        pinTargetBoundsSize = targetBoundsSize
        pinSawLayoutChange = false
        pinGraceRearmed = false
        pinMismatchRearms = 0
        metalView.pinnedDrawableSize = pinnedDrawableSize
        metalView.updateDrawableSize()
        // 还没有画面（首帧未到）时不重建、也不记 committed：drawable 已经
        // 钉在目标尺寸，mpv 建 VO 时读到的就是对的；committed 留给解钉后
        // 的去抖路径对账，免得记了「已按目标重建」却其实没建过。
        // pinned 与 committed 相同说明 VO 已经按这个尺寸建好了
        // （快速转回原尺寸这类），跳过重建，画面尺寸本来就对。
        if Self.shouldRebuildForPinnedSize(
            drawableSize: pinnedDrawableSize,
            committedDrawableSize: committedDrawableSize,
            hasVideo: videoSize.width > 0 && videoSize.height > 0
        ) {
            committedDrawableSize = pinnedDrawableSize
            engine?.reconfigureVideoOutputForSurfaceResize()
        }
        armPinSettleTimer(after: .milliseconds(100))
    }

    /// 钉住时这一拍要不要立即重建：有画面、drawable 有效、
    /// 且与上次重建尺寸不同才建，相同尺寸去重。纯函数，供单元测试。
    static func shouldRebuildForPinnedSize(
        drawableSize: CGSize,
        committedDrawableSize: CGSize,
        hasVideo: Bool
    ) -> Bool {
        hasVideo
            && drawableSize.width > 1 && drawableSize.height > 1
            && drawableSize != committedDrawableSize
    }

    /// 尺寸停稳检测：layout 一变就重置计时，100ms 没再变才算停稳。
    /// 不用固定长超时——目标算错或转屏被拒时，错误尺寸只挂到停稳
    /// 加几轮耐心预算（见 settlePin），不会挂几秒。
    private func armPinSettleTimer(after delay: Duration) {
        pinSettleTask?.cancel()
        pinSettleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            self.pinSettleTask = nil
            self.settlePin()
        }
    }

    private func settlePin() {
        guard let target = pinTargetBoundsSize else { return }
        // 钉住之后 bounds 还没动过：转屏请求是异步的，动画可能还没开始，
        // 这时候解钉会把刚钉好的大图又打回小图。再宽限一轮；
        // 还不动就按停稳处理（转屏被拒且布局也没变的那种）。
        if !pinSawLayoutChange, !pinGraceRearmed {
            pinGraceRearmed = true
            armPinSettleTimer(after: .milliseconds(250))
            return
        }
        let settled = bounds.size
        let matchesTarget = abs(settled.width - target.width) <= 1
            && abs(settled.height - target.height) <= 1
        // 对不上先别急着解钉：翻态后 layout 先变一轮（竖屏全窗口），
        // 系统转屏动画可能还没开始，这时解钉就前功尽弃、
        // 又回到落定突变。再等几轮（4 × 150ms）；真被拒的话错误尺寸
        // 也只多挂几百毫秒，requestOrientation 那边 3 秒超时还会退全屏。
        if !matchesTarget, pinMismatchRearms < 4 {
            pinMismatchRearms += 1
            armPinSettleTimer(after: .milliseconds(150))
            return
        }
        pinTargetBoundsSize = nil
        metalView.pinnedDrawableSize = nil
        // 解钉后 drawable 跟回实际 bounds（钉住期间它一直停在目标尺寸）。
        metalView.updateDrawableSize()
        if matchesTarget {
            // VO 已经按目标尺寸建好；committed 对齐到实际 drawable，
            // 后面的去抖提交会被去重挡掉，不在落定后再重建一次。
            committedDrawableSize = metalView.metalLayer.drawableSize
        } else {
            // 停稳尺寸和目标对不上（转屏被拒、目标算错、中途转回）：
            // 走去抖路径在实际尺寸重建一次，把画面纠回来。
            scheduleSizeCommit()
        }
    }

    /// 转回竖屏退出时取消残留的转场状态：快速进出时进全屏钉住
    /// 可能还没结束，钉住的目标尺寸继续挂着 drawable 会和退出
    /// 后的实际 bounds 比例对不上。取消后 drawable 跟回实际
    /// bounds，交给去抖路径在尺寸停稳后重建一次（已按实际尺寸
    /// 建好时去重挡掉）。没在转场中时是空操作。
    func cancelTransition() {
        guard pinTargetBoundsSize != nil else { return }
        pinSettleTask?.cancel()
        pinSettleTask = nil
        pinTargetBoundsSize = nil
        metalView.pinnedDrawableSize = nil
        metalView.updateDrawableSize()
        scheduleSizeCommit()
    }

    /// 更新视频矩形所需的三样东西；真正的尺寸在 layoutSubviews 里按当前 bounds 算。
    func updateVideoLayout(
        videoSize: CGSize,
        fillMode: MPVPlayerContainer.MPVFillMode,
        danmakuTopInset: CGFloat
    ) {
        // 画面尺寸 / 填充方式变了也要同步 drawable：暂停时没有新帧，
        // 旧尺寸的 swapchain 会被系统拉伸（同下面的 layoutSubviews）。
        let geometryChanged = videoSize != self.videoSize || fillMode != self.fillMode
        let insetChanged = danmakuTopInset != self.danmakuTopInset
        // SwiftUI 每个状态快照都会走这里；三项都没变时不要再触发布局。
        guard geometryChanged || insetChanged else { return }
        self.videoSize = videoSize
        self.fillMode = fillMode
        self.danmakuTopInset = danmakuTopInset
        setNeedsLayout()
        if geometryChanged {
            metalView.setNeedsLayout()
            metalView.updateDrawableSize()
            if videoSize.width > 0, videoSize.height > 0,
               metalView.metalLayer.drawableSize != committedDrawableSize {
                scheduleSizeCommit()
            }
        }
    }

    func updatePointerHidden(_ hidden: Bool) {
        guard hidden != hidesPointer else { return }
        hidesPointer = hidden
        pointerInteraction.invalidate()
    }

    func pointerInteraction(
        _ interaction: UIPointerInteraction,
        styleFor region: UIPointerRegion
    ) -> UIPointerStyle? {
        hidesPointer ? .hidden() : nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 尺寸一变就同步 CAMetalLayer.drawableSize（LP 2026-10-28 第 5 条）。
        // 暂停时没有新帧，如果不更新 swapchain，进全屏后旧画面会被系统拉伸。
        if bounds.size != lastLayoutSize {
            lastLayoutSize = bounds.size
            metalView.setNeedsLayout()
            // 钉住期间 updateDrawableSize 写的是钉住尺寸，不跟 bounds 走；
            // 弹幕 overlay 矩形照常按 bounds 算（下面那段）。
            metalView.updateDrawableSize()
            if pinTargetBoundsSize != nil {
                // 按钮进出全屏钉住中：drawable 停在钉住的目标尺寸，
                // 不排去抖提交，只重置停稳计时，等落定解钉。
                pinSawLayoutChange = true
                armPinSettleTimer(after: .milliseconds(100))
            } else {
                // 非按钮尺寸变化：bounds 连续抖动多次也只在停稳 32ms 后
                // 重建 1 次 VO，消除连建多次 swapchain 的卡顿与闪屏。
                scheduleSizeCommit()
            }
        }
        let rect = fillMode.videoRect(in: bounds, videoSize: videoSize)
        // 顶部按宿主视图坐标系内顶栏实际侵入视频矩形的深度（`max(0, danmakuTopInset - rect.minY)`）扣减；
        // 控制栏隐藏或顶栏落在视频上方黑边内时侵入量为 0，底部仍留 20% 给字幕。
        let inset = max(0, danmakuTopInset - rect.minY)
        let top = rect.minY + inset
        let height = max(0, rect.height * 0.8 - inset)
        // 只在数值变了才改约束，避免 layoutSubviews 里反复触发布局。
        if overlayLeading.constant != rect.minX { overlayLeading.constant = rect.minX }
        if overlayTop.constant != top { overlayTop.constant = top }
        if overlayWidth.constant != rect.width { overlayWidth.constant = rect.width }
        if overlayHeight.constant != height { overlayHeight.constant = height }
    }
}

// MARK: - SwiftUI 容器

struct MPVPlayerContainer: UIViewRepresentable {
    let url: URL
    let referer: String?
    let userAgent: String?
    /// 登录态的 Cookie 头（规则登录过才有）。
    let cookie: String?
    /// 代理地址（`http://主机:端口`），nil 表示不走（LP 5331：用户在设置里手填）。
    let proxyURL: String?
    /// 超分着色器的绝对路径，空数组表示关闭（顺序就是挂载顺序）。
    let shaderPaths: [String]
    /// 画面填充方式。
    let fillMode: MPVFillMode
    /// mpv 的视频比例覆盖；`no` 使用片源比例。
    let videoAspectOverride: String
    let danmaku: [DanmakuComment]
    let danmakuStyle: DanmakuOverlayView.Style
    let danmakuPlaybackRate: Double
    /// 弹幕顶部留白：传入当前 `MPVHostView` 坐标系下顶栏下缘位置，仅在实际侵入视频区域时扣减。
    let danmakuTopInset: CGFloat
    /// 桌面端播放中指针静默隐藏状态。
    var hidesPointer: Bool = false
    /// 低内存模式的档位（设置页选的那一档，LP 5547 / 原版 Flutter 的 `LowMemoryMode`）。
    let lowMemoryMode: LowMemoryMode
    /// 硬件解码开关（LP 5549）。
    let hardwareDecodeEnabled: Bool
    let hardwareDecodeMode: HardwareDecodeMode
    /// 后台自动画中画开关：开启时内核固定使用可复制硬解帧，关闭时允许零拷贝直通。
    var backgroundAutoPiP: Bool = false
    let surface: PlayerSurfaceModel

    /// 按档位和当前网络算出这一集该给的缓存字节数。
    private func cacheSizeForPolicy() -> Int {
        PlaybackCachePolicy.bytes(
            mode: lowMemoryMode,
            isMetered: MeteredNetworkMonitor.shared.isMetered,
            isLocalPlayback: url.isFileURL
        )
    }

    /// 画面填充方式（对应原版 PlayerAspectRatio 的 BoxFit）。
    enum MPVFillMode {
        /// 等比适配，留黑边。
        case fit
        /// 等比填满，超出裁掉。
        case crop
        /// 不保持比例，拉满。
        case stretch
    }

    private var videoSizeForLayout: CGSize {
        videoAspectOverride == "4:3" ? CGSize(width: 4, height: 3) : surface.videoSize
    }

    func makeUIView(context: Context) -> MPVHostView {
        let host = MPVHostView()
        let engine = MPVEngine()
        // 缓存大小在 `start()` 之前定下来：低内存模式开着就是前向 16 MiB + 后向 4 MiB，
        // 否则前向 192 MiB + 后向 64 MiB。
        // 本地文件不按流量算（原版 Flutter 的 `isLocalPlayback`），所以文件播放永远走完整缓存。
        engine.applyCacheSize(cacheSizeForPolicy())
        engine.hardwareDecodeEnabled = hardwareDecodeEnabled
        engine.hardwareDecodeMode = hardwareDecodeMode
        engine.backgroundAutoPiPEnabled = backgroundAutoPiP
        // 播到一半 Wi-Fi 换成移动数据（或反过来）时，缓存档位要跟着换，不用重开这一集。
        // 「跟随网络」这一档在两种网络下取的值不一样，经多实例分发表弱引用订阅，避免强捕获与互相覆盖。
        context.coordinator.lowMemoryMode = lowMemoryMode
        context.coordinator.isLocalPlayback = url.isFileURL
        context.coordinator.meteredNetworkObserverToken = MeteredNetworkObserverHub.register { [weak engine, weak coordinator = context.coordinator] in
            guard let engine, let coordinator else { return false }
            engine.applyCacheSize(
                PlaybackCachePolicy.bytes(
                    mode: coordinator.lowMemoryMode,
                    isMetered: MeteredNetworkMonitor.shared.isMetered,
                    isLocalPlayback: coordinator.isLocalPlayback
                )
            )
            return true
        }
        engine.onSnapshot = { [weak surface] snapshot in
            surface?.handle(snapshot: snapshot)
        }
        engine.onLog = { message in
            KazumiLogBuffer.player("mpv: \(message)")
        }
        engine.onFirstFrame = { [weak surface] in
            surface?.hasFirstFrame = true
        }
        surface.onRecoverFromStall = { [weak engine, weak surface] time in
            guard let surface, surface.wantsPlaying, let engine else { return false }
            // 先确认命令真提交了，再重新武装首帧补播：引擎是本地文件、没有当前源或
            // 下发失败时会返回 false，这时界面状态一个字都不能动，恢复额度也不能消耗。
            guard engine.recoverFromStall(at: time) else { return false }
            // mpv 换文件会重设 pause；用户随后暂停会清掉它。
            surface.prepareForPlaybackRestart()
            return true
        }
        // 按钮进出全屏的转场通道：页面在点下去那一刻同步调用，
        // 赶在翻全屏态和发转屏请求之前。进出都按目标尺寸钉住
        // drawable 只重建一次；转回竖屏的退出只取消残留转场
        // 状态（见 exitFullscreen）。
        surface.onBeginPinnedTransition = { [weak host] targetBoundsSize in
            host?.beginTransition(to: targetBoundsSize)
        }
        surface.onCancelFullscreenTransition = { [weak host] in
            host?.cancelTransition()
        }
        engine.start(in: host.metalView)
        host.engine = engine

        context.coordinator.engine = engine
        context.coordinator.surface = surface
        context.coordinator.overlay = host.overlay
        surface.attach(engine: engine)
        surface.danmakuOverlay = host.overlay
        host.overlay.clock = surface
        host.updateVideoLayout(
            videoSize: videoSizeForLayout,
            fillMode: fillMode,
            danmakuTopInset: danmakuTopInset
        )
        host.updatePointerHidden(hidesPointer)
        context.coordinator.apply(
            url: url,
            referer: referer,
            userAgent: userAgent,
            cookie: cookie,
            shaders: shaderPaths,
            fill: fillMode,
            videoAspectOverride: videoAspectOverride,
            proxyURL: proxyURL
        )
        return host
    }

    func updateUIView(_ uiView: MPVHostView, context: Context) {
        context.coordinator.surface = surface
        context.coordinator.lowMemoryMode = lowMemoryMode
        context.coordinator.isLocalPlayback = url.isFileURL
        surface.attach(engine: context.coordinator.engine)
        // 设置页改了档位、或者网络在 Wi-Fi 和移动数据之间换了，这一集当场换缓存大小，
        // 不用重开（原版 Flutter 的 `_onChanged` 也是立刻 apply）。
        context.coordinator.engine?.applyCacheSize(cacheSizeForPolicy())
        // 视频尺寸 / 填充方式 / 顶部留白变了，弹幕矩形跟着重算。
        uiView.updateVideoLayout(
            videoSize: videoSizeForLayout,
            fillMode: fillMode,
            danmakuTopInset: danmakuTopInset
        )
        uiView.updatePointerHidden(hidesPointer)
        context.coordinator.apply(
            url: url,
            referer: referer,
            userAgent: userAgent,
            cookie: cookie,
            shaders: shaderPaths,
            fill: fillMode,
            videoAspectOverride: videoAspectOverride,
            proxyURL: proxyURL
        )
        context.coordinator.overlay?.apply(
            comments: danmaku,
            style: danmakuStyle,
            playbackRate: danmakuPlaybackRate
        )
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    static func dismantleUIView(_ uiView: MPVHostView, coordinator: Coordinator) {
        coordinator.overlay?.clock = nil
        coordinator.overlay = nil
        uiView.overlay.clock = nil
        coordinator.surface?.attach(engine: nil)
        coordinator.engine?.stop()
        coordinator.engine = nil
        // 仅注销当前实例的订阅，不影响仍在活跃的其他播放器实例。
        if let token = coordinator.meteredNetworkObserverToken {
            MeteredNetworkObserverHub.unregister(token)
            coordinator.meteredNetworkObserverToken = nil
        }
    }

    @MainActor
    private enum MeteredNetworkObserverHub {
        private static var observers: [UUID: () -> Bool] = [:]

        static func register(_ handler: @escaping () -> Bool) -> UUID {
            let token = UUID()
            observers[token] = handler
            syncMonitorHandler()
            return token
        }

        static func unregister(_ token: UUID) {
            observers.removeValue(forKey: token)
            syncMonitorHandler()
        }

        private static func syncMonitorHandler() {
            if observers.isEmpty {
                MeteredNetworkMonitor.shared.onChange = nil
            } else if MeteredNetworkMonitor.shared.onChange == nil {
                MeteredNetworkMonitor.shared.onChange = {
                    let tokens = Array(observers.keys)
                    for token in tokens {
                        guard let handler = observers[token] else { continue }
                        if !handler() {
                            observers.removeValue(forKey: token)
                        }
                    }
                    if observers.isEmpty {
                        MeteredNetworkMonitor.shared.onChange = nil
                    }
                }
            }
        }
    }

    @MainActor
    final class Coordinator {
        weak var surface: PlayerSurfaceModel?
        weak var overlay: DanmakuOverlayView?
        var engine: MPVEngine?
        var meteredNetworkObserverToken: UUID?
        var lowMemoryMode: LowMemoryMode = .auto
        var isLocalPlayback = false

        private var lastRequest: MPVPlaybackRequest?
        private var lastLoadedURL: URL?
        private var lastShaders: [String] = []
        private var lastFill: MPVFillMode?
        private var lastVideoAspectOverride = ""
        private var lastProxy: String?

        func apply(
            url: URL,
            referer: String?,
            userAgent: String?,
            cookie: String?,
            shaders: [String],
            fill: MPVFillMode,
            videoAspectOverride: String,
            proxyURL: String?
        ) {
            guard let engine else { return }
            // 换档位时画面要重新出，但不用重新起播：mpv 换着色器当场生效。
            if shaders != lastShaders {
                lastShaders = shaders
                // 换着色器要现编 GLSL，质量档那几颗 VL 模型在手机上能卡几百毫秒。
                // 这一步原来跟着 SwiftUI 的更新走、在主线程上做，点完菜单整段卡住，
                // 点击就被吃掉、要点很多下（LP 2026-10-28）。
                // 2026-10-29 排查闪退得出的结论：与线程无关，瓶颈在编译本身；
                // 主线程上这 6 颗挂上去实测 82ms，LP 验收不闪退。
                engine.setShaders(shaders)
            }
            if fill != lastFill {
                lastFill = fill
                switch fill {
                case .fit:
                    engine.setOptionForPlayback("panscan", "0")
                    engine.setOptionForPlayback("keepaspect", "yes")
                case .crop:
                    engine.setOptionForPlayback("panscan", "1.0")
                    engine.setOptionForPlayback("keepaspect", "yes")
                case .stretch:
                    engine.setOptionForPlayback("panscan", "0")
                    engine.setOptionForPlayback("keepaspect", "no")
                }
            }
            if videoAspectOverride != lastVideoAspectOverride {
                lastVideoAspectOverride = videoAspectOverride
                engine.setOptionForPlayback("video-aspect-override", videoAspectOverride)
            }
            // 代理变了也要重新交给内核：设置里拨一下，正在放的那一集立刻生效。
            if proxyURL != lastProxy {
                lastProxy = proxyURL
                engine.setProxy(proxyURL)
            }
            let request = MPVPlaybackRequest(
                url: url,
                referer: referer,
                userAgent: userAgent,
                cookie: cookie
            )
            switch request.change(from: lastRequest) {
            case .unchanged:
                return
            case .headersOnly:
                // 同一地址只换了请求头（登录态的 Cookie 刷新这类）：更新断流恢复用的
                // 完整请求与内核头选项就够了，不重开文件，也不碰用户当前的暂停意图。
                // lastLoadedURL 对不上说明中间漏过一次换源，退回换源分支更安全。
                guard lastLoadedURL == url, engine.hasLoadedSource else {
                    lastRequest = request
                    lastLoadedURL = url
                    surface?.markWantsPlaying()
                    engine.load(request)
                    return
                }
                lastRequest = request
                engine.updatePlaybackRequest(request)
                KazumiLogBuffer.player("播放请求头已刷新（同一地址，不重开）")
            case .urlChanged:
                lastRequest = request
                lastLoadedURL = url
                surface?.markWantsPlaying()
                engine.load(request)
            }
        }
    }
}

extension MPVPlayerContainer.MPVFillMode {
    /// 画面在容器里的可见矩形（和 mpv 的 fit / crop / stretch 一致）。
    ///
    /// 弹幕层和控制层都从这里取同一份几何：横屏时屏幕比 16:9 宽，
    /// 两边是黑边，弹幕和控件都不该画进去（DEFECT 1 / 4）。
    func videoRect(in bounds: CGRect, videoSize: CGSize) -> CGRect {
        guard videoSize.width > 0, videoSize.height > 0,
              bounds.width > 0, bounds.height > 0
        else { return bounds }

        let scaleX = bounds.width / videoSize.width
        let scaleY = bounds.height / videoSize.height
        let scale: CGFloat
        switch self {
        case .stretch:
            return bounds
        case .fit:
            scale = min(scaleX, scaleY)
        case .crop:
            scale = max(scaleX, scaleY)
        }
        let size = CGSize(width: videoSize.width * scale, height: videoSize.height * scale)
        let rect = CGRect(
            x: bounds.midX - size.width / 2,
            y: bounds.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
        // crop 时矩形比容器大：只取可见部分，别把控件画到屏外。
        let visible = rect.intersection(bounds)
        return visible.isNull || visible.isEmpty ? bounds : visible
    }
}
