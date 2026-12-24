import MapKit
import Observation
import QuartzCore
import SwiftUI

/// 地球视图的状态与镜头飞行。
///
/// 只管「现在是不是地球模式、是不是正在飞」和飞行的时间推进；
/// 镜头怎么走由 `GlobeFlightPath` 决定，怎么落到地图上由调用方的 `apply` 决定。
@MainActor
@Observable
final class GlobeController {
    /// 飞行进行到哪个进度时做两件交接。镜头还在飞，但界面和地图样式提前换回首页，
    /// 落地那一刻就不会整屏硬切一下。
    private enum Handover {
        /// 地图换回用户自己的样式：后面这段下降里瓦片就按最终样式加载，落地时已经画好。
        static let mapStyle = 0.7
        /// 首页界面（搜索栏、卡片、侧栏）淡回来，选中的点也在这时落到卡片上。
        static let interface = 0.82
    }

    /// 地球视图是否开启：开启时首页浮层让位、收藏点以标签立在球面上。
    private(set) var isActive = false
    /// 镜头正在飞行。此间关掉地图手势，免得用户一碰就把动画打断。
    private(set) var isFlying = false
    /// 地图是否还用地球的样子（卫星影像）。飞到后段会先换回用户的样式。
    private(set) var showsGlobeStyle = false

    /// 进入前的镜头，退出时飞回去。
    @ObservationIgnored
    private(set) var returnCamera: MapCamera?
    @ObservationIgnored
    private var driver: FrameDriver?

    func begin(returningTo camera: MapCamera?) {
        returnCamera = camera
        isActive = true
        showsGlobeStyle = true
    }

    /// 交还首页界面：地球模式的浮层与标签退场，首页的浮层回来。镜头可以还在飞。
    func handOver() {
        isActive = false
        showsGlobeStyle = false
    }

    func end() {
        cancelFlight()
        returnCamera = nil
        isActive = false
        showsGlobeStyle = false
    }

    /// 沿 `path` 飞行，每一帧把最新的镜头交给 `apply`。
    ///
    /// 飞到 `Handover.interface` 时调一次 `handover`，飞完调 `completion`。
    /// 被取消（比如中途 `end()`）时两个都不会再调。
    func fly(
        along path: GlobeFlightPath,
        apply: @escaping @MainActor (MapCamera) -> Void,
        handover: @escaping @MainActor () -> Void,
        completion: @escaping @MainActor () -> Void
    ) {
        cancelFlight()
        isFlying = true
        let duration = path.suggestedDuration
        let started = CACurrentMediaTime()
        var handedOver = false

        // 跟着屏幕刷新走，而不是自己算 16 毫秒睡一觉：后者与刷新错拍，画面会一顿一顿。
        // 进度按真实经过的时间算，掉帧时镜头只是不那么顺，时长不会变。
        // 返回 false 表示飞完了或控制器已经不在了，驱动随即自己停掉，不会空转。
        let driver = FrameDriver { [weak self] now in
            guard let self else { return false }
            let progress = min(1, (now - started) / duration)

            apply(path.camera(at: progress))

            if progress >= Handover.mapStyle, showsGlobeStyle {
                showsGlobeStyle = false
            }
            if progress >= Handover.interface, !handedOver {
                handedOver = true
                handover()
            }
            if progress >= 1 {
                cancelFlight()
                completion()
                return false
            }
            return true
        }
        self.driver = driver
        driver.start()
    }

    func cancelFlight() {
        driver?.stop()
        driver = nil
        isFlying = false
    }
}

/// 每个屏幕刷新回调一次的小驱动。
@MainActor
private final class FrameDriver: NSObject {
    private var link: CADisplayLink?
    /// 每帧回调；返回 false 表示不用再来了，驱动会自己停。
    private let onFrame: @MainActor (CFTimeInterval) -> Bool

    init(onFrame: @escaping @MainActor (CFTimeInterval) -> Bool) {
        self.onFrame = onFrame
        super.init()
    }

    func start() {
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        // 60 就够：镜头每帧都要写进地图，120 只会让地图多画一倍而不会更顺。
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick() {
        // 回调里可能把自己停掉并释放，先把自己续住，免得闭包跑到一半对象没了。
        withExtendedLifetime(self) {
            if !onFrame(CACurrentMediaTime()) {
                stop()
            }
        }
    }
}
