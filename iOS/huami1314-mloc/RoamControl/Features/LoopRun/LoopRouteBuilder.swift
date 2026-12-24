import CoreLocation
import Foundation
import MapKit

/// 一条规划好的跑步环线。
struct LoopRouteCandidate: Identifiable {
    let id = UUID()
    /// 模拟器要走的路径。长度也取它的，与地图上看到、实际走的是同一把尺子。
    let path: SimulatedPath
    /// 有多大比例的路程在重复走已经走过的路，0 到 1。
    let retraceRatio: Double
    /// 第几个方位试出来的，「换一条」从它的下一个开始。
    let variant: Int
    let arrows: [LoopRouteArrow]
    /// 缓存一份坐标：地图每次重绘都要用，不必每次从点位重新换算。
    let coordinates: [CLLocationCoordinate2D]

    var distance: CLLocationDistance {
        path.totalDistance
    }

    var points: [MKMapPoint] {
        path.points
    }
}

/// 路线上的一个方向箭头。
struct LoopRouteArrow: Identifiable {
    let id: Int
    let coordinate: CLLocationCoordinate2D
    /// 方位角，度，正北为 0，顺时针为正。
    let bearing: Double
}

/// 环线规划失败的原因，文案直接给用户看。
enum LoopRouteFailure: Error {
    case locationUnavailable
    /// 起点附近走不通：附近没有可走的路，或途经点落在了走不到的地方。
    case noRoute
    /// 试遍了方位，最接近的一条也差得太远（米）。
    case tooFar(closest: Double)
    case throttled
    case offline
    case other(String)

    var message: String {
        switch self {
        case .locationUnavailable:
            "拿不到你现在的位置（定位没开，或者还没定到）。等几秒再试，或者先在地图上点一个起点。"
        case .noRoute:
            "起点附近走不通，规划不出环线。换个起点再试。"
        case .tooFar(let closest):
            "没能规划出接近这个距离的环线，最接近的一条是 "
                + String(format: "%.1f", closest / 1_000)
                + " 公里。附近的路可能不够多，换个起点或距离试试。"
        case .throttled:
            "路线请求太频繁，被系统暂时限制了，请等一分钟再试。"
        case .offline:
            "连不上路线服务，请检查网络后重试。"
        case .other(let reason):
            reason.isEmpty ? "环线规划失败，换个起点或距离再试。" : "环线规划失败：" + reason
        }
    }

    /// 把系统错误归到上面几类。
    static func classify(_ error: Error) -> LoopRouteFailure {
        if let failure = error as? LoopRouteFailure { return failure }

        let nsError = error as NSError
        let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        if error is URLError || underlying?.domain == NSURLErrorDomain {
            return .offline
        }
        if let error = error as? MKError {
            switch error.code {
            case .directionsNotFound, .placemarkNotFound:
                return .noRoute
            case .loadingThrottled:
                return .throttled
            default:
                break
            }
        }
        return .other(nsError.localizedFailureReason ?? "")
    }

    static func message(for error: Error) -> String {
        classify(error).message
    }
}

/// 向 MapKit 要步行路线。
///
/// 规划一圈要连着发好几段请求，MapKit 又不接受途经点，所以每两个相邻的点各问一次。
@MainActor
enum LoopRouteRouter {
    /// 依次经过 `coordinates` 的每一段，所有请求同时发出。
    /// 返回的每一项是对应那一段的折线点位；任何一段走不通就整体抛出错误。
    static func segments(through coordinates: [CLLocationCoordinate2D]) async throws -> [[MKMapPoint]] {
        let count = coordinates.count - 1
        guard count >= 1 else { return [] }

        return try await withThrowingTaskGroup(of: (Int, [MKMapPoint]).self, returning: [[MKMapPoint]].self) { group in
            for index in 0..<count {
                let from = coordinates[index]
                let to = coordinates[index + 1]
                group.addTask { @MainActor in
                    let points = try await LoopRouteRouter.segment(from: from, to: to)
                    return (index, points)
                }
            }

            var results = [[MKMapPoint]](repeating: [], count: count)
            for try await (index, points) in group {
                results[index] = points
            }
            return results
        }
    }

    private static func segment(
        from start: CLLocationCoordinate2D,
        to end: CLLocationCoordinate2D
    ) async throws -> [MKMapPoint] {
        let request = MKDirections.Request()
        request.source = MKMapItem(
            location: CLLocation(latitude: start.latitude, longitude: start.longitude),
            address: nil
        )
        request.destination = MKMapItem(
            location: CLLocation(latitude: end.latitude, longitude: end.longitude),
            address: nil
        )
        request.transportType = .walking
        request.requestsAlternateRoutes = false

        let directions = MKDirections(request: request)
        return try await withTaskCancellationHandler {
            let response = try await directions.calculate()
            guard let route = response.routes.first else { throw LoopRouteFailure.noRoute }
            return RouteGeometry.points(of: route.polyline)
        } onCancel: {
            // 被新的规划顶掉时把还在路上的请求也撤掉，省下系统限流的额度。
            Task { @MainActor in directions.cancel() }
        }
    }
}

/// 在起点周围规划一条接近目标长度的环线。
///
/// 做法：圆过起点，圆上均匀摆几个途经点，依次步行连起来；量一下实际走多长，
/// 再按偏差缩放圆的半径重来，几轮就能逼近。某个方位走不通（比如圆压在河上）就换下一个方位。
@MainActor
enum LoopRouteBuilder {
    /// 一次规划最多发出的路线请求数。每轮 4 段，留出换方位重来的余地，
    /// 又碰不到系统每分钟约 50 次的限制。
    static let requestBudget = 24

    /// 一次规划最多换几个方位。
    static let variantsPerPlan = 3

    /// - Parameters:
    ///   - start: 起点（地图坐标）。
    ///   - target: 目标长度，米。
    ///   - firstVariant: 先试第几个方位；「换一条」传上一条的下一个。
    static func build(
        start: CLLocationCoordinate2D,
        target: CLLocationDistance,
        firstVariant: Int
    ) async throws -> LoopRouteCandidate {
        let segmentCount = LoopRouteGeometry.waypointCount + 1
        var spent = 0
        var closest: LoopRouteCandidate?

        for attempt in 0..<variantsPerPlan {
            let variant = firstVariant + attempt
            var radii: [Double] = []
            var lengths: [Double] = []
            var found: [LoopRouteCandidate] = []
            var radius = LoopRouteGeometry.initialRadius(target: target)

            while spent + segmentCount <= requestBudget {
                try Task.checkCancellation()
                spent += segmentCount

                let trial: LoopRouteCandidate
                do {
                    trial = try await loop(start: start, radius: radius, variant: variant)
                } catch {
                    if error is CancellationError { throw error }
                    let failure = LoopRouteFailure.classify(error)
                    // 这个方位走不通：换下一个方位；其余（没网、被限流……）换方位也没用
                    if case .noRoute = failure { break }
                    throw failure
                }

                radii.append(radius)
                lengths.append(trial.distance)
                found.append(trial)

                guard let next = LoopRouteGeometry.nextRadius(target: target, radii: radii, lengths: lengths) else {
                    break
                }
                radius = next
            }

            guard let best = LoopRouteGeometry.bestIndex(target: target, lengths: lengths) else { continue }
            let winner = found[best]
            if LoopRouteGeometry.isAcceptable(length: winner.distance, of: target) {
                return winner
            }
            if let current = closest {
                if abs(winner.distance - target) < abs(current.distance - target) { closest = winner }
            } else {
                closest = winner
            }
        }

        guard let closest else { throw LoopRouteFailure.noRoute }
        if LoopRouteGeometry.isUsable(length: closest.distance, of: target) { return closest }
        throw LoopRouteFailure.tooFar(closest: closest.distance)
    }

    /// 按给定半径与方位摆好途经点、请求各段、拼成一条环线。
    private static func loop(
        start: CLLocationCoordinate2D,
        radius: Double,
        variant: Int
    ) async throws -> LoopRouteCandidate {
        let offsets = LoopRouteGeometry.waypointOffsets(
            radius: radius,
            bearingDegrees: LoopRouteGeometry.circleBearingDegrees(variant: variant),
            clockwise: LoopRouteGeometry.isClockwise(variant: variant)
        )

        var chain = [start]
        for offset in offsets {
            chain.append(GeoMath.coordinate(from: start, bearingRadians: offset.bearing, distance: offset.distance))
        }
        chain.append(start)

        let segments = try await LoopRouteRouter.segments(through: chain)
        guard let built = assemble(segments, variant: variant) else { throw LoopRouteFailure.noRoute }
        return built
    }

    /// 把各段折线首尾相接成一条，并量出重复度、画好箭头。点位凑不成路线时返回 nil。
    static func assemble(_ segments: [[MKMapPoint]], variant: Int) -> LoopRouteCandidate? {
        var joined: [MKMapPoint] = []
        for segment in segments {
            for point in segment {
                // 相邻两段在途经点处各自吸附到路上，首尾常是同一个点，只留一个
                if let last = joined.last, last.distance(to: point) < 0.5 { continue }
                joined.append(point)
            }
        }
        guard joined.count >= 2 else { return nil }

        let path = SimulatedPath(points: joined, source: .loopRun, displayName: SimulatedPath.Source.loopRun.title)
        guard path.isUsable else { return nil }

        // 重复度要的是米制的平面坐标：以起点为原点，地图点按起点所在纬度换算成米
        let origin = joined[0]
        let metresPerPoint = MKMetersPerMapPointAtLatitude(origin.coordinate.latitude)
        let xs = joined.map { ($0.x - origin.x) * metresPerPoint }
        let ys = joined.map { ($0.y - origin.y) * metresPerPoint }

        return LoopRouteCandidate(
            path: path,
            retraceRatio: LoopRouteGeometry.retraceRatio(xs: xs, ys: ys),
            variant: variant,
            arrows: arrows(along: path),
            coordinates: path.coordinates
        )
    }

    /// 沿路径等距放方向箭头，朝向取箭头前后各 12 米两点连线的方向。
    private static func arrows(along path: SimulatedPath) -> [LoopRouteArrow] {
        var result: [LoopRouteArrow] = []
        for (index, along) in LoopRouteGeometry.arrowDistances(total: path.totalDistance).enumerated() {
            guard
                let tail = path.coordinate(at: along - 12),
                let head = path.coordinate(at: along + 12),
                let here = path.coordinate(at: along)
            else { continue }

            let from = MKMapPoint(tail)
            let to = MKMapPoint(head)
            result.append(LoopRouteArrow(
                id: index,
                coordinate: here,
                bearing: LoopRouteGeometry.headingDegrees(dx: to.x - from.x, dy: to.y - from.y)
            ))
        }
        return result
    }
}
