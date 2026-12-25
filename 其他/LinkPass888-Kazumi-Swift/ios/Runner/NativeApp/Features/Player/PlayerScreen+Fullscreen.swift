//
//  PlayerScreen+Fullscreen.swift
//  Kazumi
//
//  从 PlayerScreen.swift 机械搬移：全屏进出与转屏请求链。
//  竖屏平滑路径、横屏单次重建无动画、退出小框估算口径
//  一行未改。
//

import AVFoundation
import AVKit
import MediaPlayer
import SwiftUI
import UIKit

extension PlayerScreen {
    /// 画面按压：短按切控制栏 / 播放暂停，长按临时倍速（对应原版
    /// `player_item.dart` 的 onLongPressStart / onLongPressEnd）。
    ///
    /// 用 `onLongPressGesture` 的 pressing 回调而不是两个手势叠加：
    /// 同一次按压只会走一条分支，长按松手不会再触发一次短按。
    /// 全屏开关：进横屏 + 隐藏状态栏；退出回竖屏（原版 `DisplayModeService` 也是
    /// 退出时显式回 portraitUp，而不是「系统默认」）。
    ///
    /// 方向请求走 `requestGeometryUpdate`，只影响本次会话，不改 Info.plist 里
    /// 声明的支持方向（竖屏/横屏本来都支持）。
    /// 全屏只有一种：横屏铺满（LP 2026-10-25，不做竖屏全屏）。
    /// 所以进入时先要横屏，退出时回竖屏；转回竖屏的那一下由布局兜底退出全屏，
    /// 免得留下一个「竖着也算全屏」的状态。
    func toggleFullscreen() {
        if isFullscreen {
            exitFullscreen()
        } else if usesInlineFullscreen {
            // 常规宽度不转屏：只收起选集区、藏状态栏（Colo 7725 §4.2 A）。
            // 不带布局动画、只重建一次：点下去立刻按全屏尺寸钉住
            // drawable 并重建 VO，再翻态，bounds 一步到位、位置
            // 一步对。跟随尺寸多次重建试过，退出时先缩到偏了的
            // 位置、重建后才回正，还会闪「正在跳转」，用户定案
            // 改回单次重建（LP 2026-12-11）。
            surface.onBeginPinnedTransition?(hostWindowSize(fallback: containerSize))
            isFullscreen = true
        } else {
            // 点下去立刻翻全屏态，再发转屏请求：转屏动画里 PlayerStageLayout
            // 已经按全屏铺画面，视频在转的过程中就放大。反过来等系统真横了
            // 才翻态的话，转的那一下布局先掉进横屏宽栏、视频先小着转、转完
            // 才跳大（LP 2026-12-11 真机验证，e0b5236 的方向修错了）。
            // 转场通道要在翻态和发请求之前开。转屏进入容器按横屏
            // 全屏的最终尺寸钉住 drawable 立即重建一次 VO，转屏
            // 全程大图、落定不跳；只靠尺寸停稳后去抖重建消不掉
            // 落定那一下的突变（LP 2026-12-11 真机验证）。
            // 已经横屏不转屏时同样单次重建：点下去立刻按全屏
            // 尺寸钉住 drawable 并重建一次，再翻态，不带布局
            // 动画。多次重建试过，退出先偏位再回正、还闪
            // 「正在跳转」，用户定案改回单次（LP 2026-12-11）。
            surface.onBeginPinnedTransition?(fullscreenTransitionTargetSize)
            isFullscreen = true
            enterLandscape()
        }
        showControls()
        noteInteraction()
    }

    /// 要横屏，并且**确认它真的转过去了**。
    ///
    /// 以前是「请求一次，睡 0.8 秒，还没横就退全屏」。第二次进全屏时系统那边
    /// 刚被上一轮锁回竖屏，转场本来就慢一点，0.8 秒常常不够——于是请求发出去了、
    /// 界面也进了全屏，却在转场半路被自己退回来，看起来就是「切回竖屏后再也切不了全屏」
    /// （LP 2026-10-28 第 2 条）。
    /// 现在改成：发请求，然后每 100 毫秒看一眼，最多等 3 秒；中途还没转就再请求一次
    /// （有些机型第二次请求才认）；3 秒还没转，才算系统真的拒绝，退回竖屏。
    func enterLandscape() {
        // 只发一次请求，重试和收尾都在 requestOrientation 那一条链里
        // （原来这里自己又数 30 次、第 10 次再发一遍，是最早那批并发来源之一）。
        requestOrientation(.landscapeRight)
    }

    /// 窗口现在的界面方向：直接问 UIKit，不依赖 SwiftUI 的尺寸回调有没有送到。
    var windowInterfaceOrientation: UIInterfaceOrientation? {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        // `UIWindowScene.interfaceOrientation` 在 iOS 26 弃用，改看有效几何里的那一个。
        return scene?.effectiveGeometry.interfaceOrientation
    }

    /// 窗口现在是不是横的。
    var isWindowLandscape: Bool {
        windowInterfaceOrientation?.isLandscape ?? false
    }


    /// 退出全屏 / 离开播放页时，要不要把界面显式转回竖屏。
    ///
    /// 手机本来就横着拿（或平放着看不出方向）时不要：强制转竖之后系统会跟着
    /// 设备方向再转回横屏，看起来就是「先竖一下再转回横」的抖动。
    /// 只有设备明确竖着时，全屏锁出来的横屏才需要显式转回去
    /// （只放开方向集合不会触发旋转，其它页面会停在横屏）。
    ///
    /// 不看「进全屏前的界面方向」：全屏期间用户可能转动机身、开关方向锁定，
    /// 进全屏那一刻的快照到退出时已经不成立了。设备方向不受方向锁定影响，
    /// 锁定时它照样报物理方向（锁定只禁自动旋转，不拦 `requestGeometryUpdate`）。
    var needsPortraitOnExit: Bool {
        switch UIDevice.current.orientation {
        case .portrait, .portraitUpsideDown: return true
        default: return false
        }
    }

    /// 本场景的窗口。手势坐标是 `.global`（窗口坐标），安全区和尺寸都按它算：
    /// iOS 26 起 `UIScreen.main` 弃用，而分屏 / 镜像 / 外接屏里窗口比主屏小。
    var hostWindow: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard let scene else { return nil }
        return scene.windows.first { $0.isKeyWindow } ?? scene.windows.first
    }

    /// 窗口尺寸。窗口还没就绪（拖动时不会发生，窗口不在就收不到手势）时退回画面自己的尺寸。
    func hostWindowSize(fallback: CGSize) -> CGSize {
        guard let bounds = hostWindow?.bounds, bounds.width > 0, bounds.height > 0 else { return fallback }
        return bounds.size
    }

    /// 本场景所在的那块屏。`UIScreen.brightness` 只有主屏支持，而 iOS 26 起不能再写
    /// `UIScreen.main`，只能从场景里取（iPhone 上场景的屏就是主屏）。
    static var hostScreen: UIScreen? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.screen
    }

    /// 转屏进全屏钉住的目标尺寸：全屏时宿主铺满窗口
    /// （`PlayerStageLayout` 全屏分支把播放器放到整个 bounds，
    /// 外层又忽略四边安全区），横屏最终尺寸就是窗口长边为宽、
    /// 短边为高。已经横屏 / 内联的进入同样按目标尺寸钉住单次重建。
    var fullscreenTransitionTargetSize: CGSize {
        let window = hostWindowSize(fallback: containerSize)
        return CGSize(
            width: max(window.width, window.height),
            height: min(window.width, window.height)
        )
    }

    /// 不转屏退出时落回的小画面框尺寸：与 `PlayerStageLayout`
    /// 非全屏分支同一套算法（宽形态左栏 16:9、竖形态顶部
    /// 16:9），总尺寸用 `containerSize` 推算。点退出那一刻按
    /// 这个尺寸钉住 drawable 单次重建，翻态后 bounds 一步落
    /// 到这里。推算与实际 bounds 有安全区口径差，可能先小后
    /// 放大补一次重建，LP 2026-12-11 定案接受、不做实测记录。
    var exitTransitionTargetSize: CGSize {
        let total = containerSize
        guard total.width > 0, total.height > 0 else { return .zero }
        let ratio = max(playback.aspectRatioMode.frameAspectRatio, 0.1)
        if total.width > total.height {
            let sidebarWidth = min(total.width * 0.5, Self.wideSidebarWidth(for: total.width))
            let leftWidth = max(1, total.width - sidebarWidth)
            let idealPlayerHeight = (leftWidth / ratio).rounded()
            let maxPlayerHeight = max(180, total.height - Self.minWideInfoHeight)
            let playerHeight = min(total.height, min(idealPlayerHeight, maxPlayerHeight))
            return CGSize(width: leftWidth, height: playerHeight)
        }
        let playerHeight = min(
            (total.width / ratio).rounded(),
            (total.height * 0.65).rounded()
        )
        return CGSize(width: total.width, height: playerHeight)
    }

    func exitFullscreen() {
        guard isFullscreen else { return }
        // 分两条路：
        // 不转屏的退出（内联 / 横着拿落回宽栏）：点下去立刻按
        // 落回的 16:9 小画面框尺寸钉住 drawable 并只重建一次，
        // 再翻态，bounds 一步跳回小框、位置一步对，不带动画。
        // 多次重建试过，先缩到偏了的位置、重建后才回正，用户
        // 定案改回单次重建（LP 2026-12-11）。这里钉小图和转回
        // 竖屏那条不同：没有转屏动画中途的中间 bounds，翻态
        // 同一拍 bounds 就落到小框，不会出现三段定位。
        // 转回竖屏的退出原样不变：绝不预钉小图（bounds 还停在
        // 横屏全屏、转屏中途比例对不上，三段定位错误，
        // LP 2026-12-11 真机验证），只取消残留的转场状态，靠
        // 系统转屏动画 + 容器去抖重建。
        if usesInlineFullscreen || !needsPortraitOnExit {
            surface.onBeginPinnedTransition?(exitTransitionTargetSize)
        } else {
            surface.onCancelFullscreenTransition?()
        }
        // 退出不带布局动画、直接一步缩小到位（LP 2026-12-11 定：
        // 退出不需要动画）。
        isFullscreen = false
        sawLandscape = false
        if !usesInlineFullscreen {
            if needsPortraitOnExit {
                requestOrientation(.portrait, releaseAfterSuccess: true)
            } else {
                // 手机横着拿（或平放）：放开方向保持横屏即可，别再请求竖屏。
                releaseOrientation()
            }
        }
        showControls()
    }

    /// 离开播放页时恢复 App 默认方向，让其它页面继续支持横屏浏览。
    func releaseOrientation() {
        orientationRequestTask?.cancel()
        orientationGeneration += 1
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        OrientationLock.release(scene: scene)
        if let scene { notifyOrientationChange(in: scene) }
    }

    func requestOrientation(
        _ mask: UIInterfaceOrientationMask,
        releaseAfterSuccess: Bool = false
    ) {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { return }
        // 让 `supportedInterfaceOrientations` 跟着变，否则请求会被忽略。
        OrientationLock.mask = mask
        notifyOrientationChange(in: scene)
        // **整条转屏只留一条链**：新请求先把旧链取消，旧链里的每一步都先核对自己的
        // 代号还是不是最新的。以前是「requestOrientation 内部发两次 + 半秒兜底再发一次
        // + enterLandscape 自己数着再发一次 + 布局看到竖屏又退全屏发一次」，
        // 四条一起转、互相打断，表现出来就是「横屏切回竖屏后再也横不了」
        // （LP 2026-10-28；@developer3 4308 定位到的并发来源）。
        orientationRequestTask?.cancel()
        orientationGeneration += 1
        let generation = orientationGeneration
        let wantsLandscape = !mask.intersection(.landscape).isEmpty
        orientationRequestTask = Task { @MainActor in
            for attempt in 0..<12 {          // 12 × 250ms = 3 秒
                await Task.yield()
                guard !Task.isCancelled, generation == orientationGeneration else { return }
                // 只在最初和大约 1 秒时各发一次：每 250 毫秒都重发会让转场发抖
                // （@developer3 4320）。其余时间只轮询系统转没转过去。
                if attempt == 0 || attempt == 4 {
                    notifyOrientationChange(in: scene)
                    // 系统原话只记运行日志，播放信息里只放人话：NSError 的描述
                    // 用户看不懂（LP 2026-12-11；原来是原话直接进播放信息）。
                    // 这个回调**必须**是 nonisolated：UIKit 在自己的队列上调它，
                    // 闭包只要继承主线程隔离，一进去就撞断言闪退（LP 4753）。
                    let failure = orientationFailure
                    scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { @Sendable error in
                        KazumiLogBuffer.player("requestGeometryUpdate rejected: \(error.localizedDescription)")
                        failure.record(generation: generation, message: String(localized: "转屏被系统拒绝"))
                    }
                }
                // 回调什么时候到不由我们定，每轮都取一次；取到就记进「播放信息」。
                if let failure = orientationFailure.take(generation: generation) {
                    lastOrientationResult = failure
                }
                // 已经到了就收工，别再多发。
                if scene.effectiveGeometry.interfaceOrientation.isLandscape == wantsLandscape {
                    lastOrientationResult = String(localized: "已转过去")
                    // 记一笔真的横过屏：手机本来就横着拿时点全屏，尺寸不会变、
                    // 几何回调不触发，转回竖屏那一下的兜底退出就靠这个标志。
                    if wantsLandscape {
                        sawLandscape = true
                    }
                    if releaseAfterSuccess {
                        OrientationLock.release(scene: scene)
                    }
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard !Task.isCancelled, generation == orientationGeneration else { return }
            // 等满了才算系统真的不给转：这时候把方向锁放回默认，
            // 别留着「只许横屏」的锁卡住其它页面
            // （Colo 2026-10-28 §14.10 / @developer3 4311 第三条）。
            // isFullscreen 是点全屏那一下就翻了的，这里要把它退回来，
            // 恢复 99bbae6 之前「请求发出去了、界面进了全屏、转场半路
            // 没转过去就退回来」的兜底语义；用户再点全屏会重新发一条
            // 请求、重设方向锁，所以不会像以前那样「退过一次就再也转不动」。
            if !lastOrientationResult.hasPrefix(String(localized: "转屏被系统拒绝")) {
                lastOrientationResult = String(localized: "请求了但系统没转（等满 3 秒）")
            }
            isFullscreen = false
            OrientationLock.mask = OrientationLock.appDefault
        }
    }

    /// 把场景里每个窗口的整条控制器链都标记为需要重算支持方向。
    func notifyOrientationChange(in scene: UIWindowScene) {
        for window in scene.windows {
            Self.markOrientationDirty(window.rootViewController)
        }
    }

    static func markOrientationDirty(_ controller: UIViewController?) {
        guard let controller else { return }
        controller.setNeedsUpdateOfSupportedInterfaceOrientations()
        for child in controller.children {
            markOrientationDirty(child)
        }
        markOrientationDirty(controller.presentedViewController)
    }

}
