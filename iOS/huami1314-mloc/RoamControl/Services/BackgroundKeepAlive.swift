import CoreLocation
import Foundation

/// 用一个低功耗后台定位会话维持应用在后台运行。
///
/// 模拟位置靠一条到设备的活连接维持，应用一旦被挂起连接就断、位置回退。
/// 本应用借 `location` 后台模式续命：开一个 3 公里精度的 `CLLocationManager`，
/// iOS 只要还在给它送位置更新就不会挂起应用。相机等应用不会打断定位更新——
/// 而音频会话会被相机抢走，这正是此前静音音频保活在拍照时失效的原因。
///
/// 采用引用计数，静态定位、路径模拟、摇杆同时运行时只开一个会话。
@MainActor
final class BackgroundKeepAlive: NSObject, CLLocationManagerDelegate {
    static let shared = BackgroundKeepAlive()

    /// 用户可在设置中关闭。关闭后切到其他应用，模拟位置会在数十秒内停止。
    var isEnabled = true {
        didSet { refresh() }
    }

    private let manager = CLLocationManager()
    private var isRunning = false
    private var activityCount = 0

    private override init() {
        super.init()
        manager.delegate = self
        // 保活不需要精确位置，取最省电的精度即可。
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        manager.pausesLocationUpdatesAutomatically = false
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = false
    }

    func acquire() {
        activityCount += 1
        refresh()
    }

    func release() {
        activityCount = max(activityCount - 1, 0)
        refresh()
    }

    private func refresh() {
        let shouldRun = isEnabled && activityCount > 0
        guard shouldRun != isRunning else { return }
        if shouldRun {
            start()
        } else {
            stop()
        }
    }

    private func start() {
        // 请求「始终」授权是为了隐藏后台定位指示条；用户只给「使用期间」也能保活，
        // 只是后台会显示蓝色定位条，功能不受影响。
        manager.requestAlwaysAuthorization()
        manager.startUpdatingLocation()
        isRunning = true
    }

    private func stop() {
        manager.stopUpdatingLocation()
        isRunning = false
    }

    // 保活只借定位更新维持运行，不消费位置数据（真实定位由地图自行获取）。
    nonisolated func locationManager(
        _ manager: CLLocationManager,
        didUpdateLocations locations: [CLLocation]
    ) {}
}
