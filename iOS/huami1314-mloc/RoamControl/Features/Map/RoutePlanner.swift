import CoreLocation
import MapKit
import Observation

/// 规划从起点到目的地的路线。
///
/// 通过 `MovementMode` 决定使用哪种交通方式。
/// MapKit 仅支持步行与驾车两种路网，骑行与跑步沿用步行路网。
///
/// 默认会一并请求备选路线，至多保留三条方案供界面挑选。只拿到一条时，
/// 对外表现与只请求一条完全相同：`route` 就是那一条，`hasAlternatives` 为假，
/// 界面上不会出现任何方案选择。
@MainActor
@Observable
final class RoutePlanner {
    /// 本次规划得到的全部方案，首条为 MapKit 的首选。
    private(set) var alternatives: [RouteAlternative] = []
    /// 当前选中的方案在 `alternatives` 中的下标。
    private(set) var selectedIndex = 0
    private(set) var destination: LocationTarget?
    /// 规划用的起点；nil 表示交给 MapKit 取设备当前位置。
    private(set) var origin: LocationTarget?
    private(set) var mode: MovementMode = .walking
    private(set) var isLoading = false
    /// 正在等「我的位置」定位，按钮据此显示「正在获取你的位置…」。
    private(set) var isLocatingOrigin = false
    private(set) var errorMessage: String?

    @ObservationIgnored
    private var directions: MKDirections?
    /// 每次开始新规划或清空时加一，用来作废还在等定位的那一次。
    @ObservationIgnored
    private var locatingRun = 0

    /// 当前选中的路线。
    var route: MKRoute? {
        alternatives.indices.contains(selectedIndex) ? alternatives[selectedIndex].route : nil
    }

    /// 是否有不止一条方案可选。
    var hasAlternatives: Bool {
        alternatives.count >= 2
    }

    /// 规划路线，返回首选的一条。
    ///
    /// - Parameter includesAlternatives: 是否同时请求备选路线。会话恢复要的是
    ///   接着原来那条路走下去，不是重新挑一条，应当传 `false`。
    @discardableResult
    func preview(
        to target: LocationTarget,
        from source: LocationTarget? = nil,
        mode requestedMode: MovementMode = .walking,
        includesAlternatives: Bool = true
    ) async -> MKRoute? {
        directions?.cancel()
        // 先断开旧请求，下面提前返回时它的回调才不会把结果写回来。
        directions = nil
        locatingRun += 1
        isLocatingOrigin = false
        alternatives = []
        selectedIndex = 0
        destination = target
        origin = source
        mode = requestedMode
        errorMessage = nil

        if let source, Self.isSamePlace(source, target) {
            isLoading = false
            errorMessage = "起点和终点是同一个位置，无法规划路线。"
            return nil
        }

        isLoading = true

        let request = MKDirections.Request()
        if let source {
            request.source = MKMapItem(
                location: CLLocation(latitude: source.latitude, longitude: source.longitude),
                address: nil
            )
        } else {
            request.source = .forCurrentLocation()
        }
        request.destination = MKMapItem(
            location: CLLocation(latitude: target.latitude, longitude: target.longitude),
            address: nil
        )
        request.transportType = requestedMode.transportType
        request.requestsAlternateRoutes = includesAlternatives

        let calculation = MKDirections(request: request)
        directions = calculation

        defer {
            if directions === calculation {
                directions = nil
                isLoading = false
            }
        }

        do {
            let response = try await calculation.calculate()
            guard directions === calculation else { return nil }

            // 不要备选时只看首条，与此前只取 `routes.first` 的行为一致。
            let routes = includesAlternatives ? response.routes : Array(response.routes.prefix(1))
            let built = RouteAlternative.alternatives(from: routes)
            guard let preferred = built.first else {
                errorMessage = requestedMode.routeUnavailableMessage
                return nil
            }

            alternatives = built
            return preferred.route
        } catch is CancellationError {
            return nil
        } catch {
            guard directions === calculation else { return nil }
            errorMessage = Self.failureMessage(for: error, mode: requestedMode)
            return nil
        }
    }

    /// 起点是「我的位置」：先等 wloc 自己定位，再按显式起点规划（MapKit 当场取位置没跟上只会报「服务器出错」）。
    @discardableResult
    func preview(
        to target: LocationTarget,
        locatingOrigin locate: @MainActor () async -> LocationTarget?,
        mode requestedMode: MovementMode = .walking
    ) async -> MKRoute? {
        directions?.cancel()
        directions = nil
        locatingRun += 1
        let run = locatingRun
        alternatives = []
        selectedIndex = 0
        destination = target
        origin = nil
        mode = requestedMode
        errorMessage = nil
        isLoading = true
        isLocatingOrigin = true

        let located = await locate()
        guard run == locatingRun else { return nil }
        isLocatingOrigin = false

        guard let located else {
            isLoading = false
            errorMessage = "拿不到你现在的位置（定位没开，或者还没定到）。等几秒再试，或先把附近的点设为起点。"
            return nil
        }
        return await preview(to: target, from: located, mode: requestedMode)
    }

    /// 切换到第 `index` 条方案，返回切换后的路线；下标无效或本来就选着它时返回 nil。
    @discardableResult
    func selectAlternative(at index: Int) -> MKRoute? {
        guard alternatives.indices.contains(index), index != selectedIndex else { return nil }
        selectedIndex = index
        return alternatives[index].route
    }

    /// 只保留当前选中的方案。
    ///
    /// 一开始移动，其余方案就不再成立：折返后规划器的目的地会改成起点，
    /// 而备选方案仍是去程方向——这时还允许切换，模拟器拿到的就是一条方向相反的路。
    func keepOnlySelectedAlternative() {
        guard hasAlternatives, alternatives.indices.contains(selectedIndex) else { return }
        alternatives = [alternatives[selectedIndex]]
        selectedIndex = 0
    }

    func clear() {
        directions?.cancel()
        directions = nil
        alternatives = []
        selectedIndex = 0
        destination = nil
        origin = nil
        locatingRun += 1
        isLocatingOrigin = false
        isLoading = false
        errorMessage = nil
    }

    func retargetExistingRoute(to target: LocationTarget) {
        guard route != nil else { return }
        destination = target
        errorMessage = nil
    }

    private static func isSamePlace(_ a: LocationTarget, _ b: LocationTarget) -> Bool {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude)) < 1
    }

    /// 按失败原因给提示；只有确实是网络错误才说「检查网络」。
    private static func failureMessage(for error: Error, mode: MovementMode) -> String {
        let nsError = error as NSError
        let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        if error is URLError || underlying?.domain == NSURLErrorDomain {
            return "连不上路线服务，请检查网络后重试。"
        }
        if let error = error as? MKError {
            switch error.code {
            case .directionsNotFound:
                return mode.routeUnavailableMessage + "起点和终点可能相距太远，或之间没有可走的路。"
            case .loadingThrottled:
                return "路线请求太频繁，被系统暂时限制了，请等一分钟再试。"
            case .placemarkNotFound:
                return "无法确定起点或终点的位置，请重新选择。"
            default:
                break
            }
        }
        if error is CLError {
            return "拿不到你现在的位置，请检查定位权限，或先把附近的点设为起点。"
        }
        if let reason = nsError.localizedFailureReason, !reason.isEmpty {
            return mode.routeTitle + "规划失败：" + reason
        }
        return mode.routeTitle + "规划失败，换个起点或终点再试。"
    }
}
