import CoreLocation
import Foundation
import MapKit

/// 一条可供模拟移动使用的路径。
///
/// 位置模拟的核心只需要「一串有序坐标」加「一个速度」，因此所有路径来源
/// （MapKit 路线、GPX 文件、手绘路径）都统一收敛到这个类型，
/// 移动控制器无需关心路径是怎么来的。
///
/// 新增路径来源时，只需在 `Source` 中增加分支并提供一个构造入口即可，
/// 距离累积与插值取点的逻辑不必重复实现。
struct SimulatedPath {
    /// 路径的来源，用于界面展示与会话恢复时的区分。
    enum Source: Equatable, Codable {
        case route(MovementMode)
        case gpxFile(name: String)
        case drawnPath
        /// 按公里数自动规划的跑步环线。
        case loopRun

        var title: String {
            switch self {
            case .route(let mode): mode.routeTitle
            case .gpxFile: "GPX 轨迹"
            case .drawnPath: "手绘路径"
            case .loopRun: "跑步环线"
            }
        }

        var symbolName: String {
            switch self {
            case .route(let mode): mode.symbolName
            case .gpxFile: "point.topleft.down.to.point.bottomright.curvepath"
            case .drawnPath: "scribble.variable"
            case .loopRun: "figure.run"
            }
        }
    }

    /// 路径上的有序点位。
    let points: [MKMapPoint]
    /// 每个点位对应的累积距离，长度与 `points` 一致。
    let cumulativeDistances: [CLLocationDistance]
    let source: Source
    /// 展示用名称，例如目的地名或 GPX 文件名。
    let displayName: String

    /// 路径总长度，单位为米。
    var totalDistance: CLLocationDistance {
        cumulativeDistances.last ?? 0
    }

    /// 至少需要两个点位才能构成可移动的路径。
    var isUsable: Bool {
        points.count >= 2 && totalDistance > 0
    }

    var startCoordinate: CLLocationCoordinate2D? {
        points.first?.coordinate
    }

    var endCoordinate: CLLocationCoordinate2D? {
        points.last?.coordinate
    }

    var coordinates: [CLLocationCoordinate2D] {
        points.map { $0.coordinate }
    }

    // MARK: - 构造

    init(points: [MKMapPoint], source: Source, displayName: String) {
        self.points = points
        self.cumulativeDistances = Self.cumulativeDistanceValues(for: points)
        self.source = source
        self.displayName = displayName
    }

    init(coordinates: [CLLocationCoordinate2D], source: Source, displayName: String) {
        self.init(
            points: coordinates.map(MKMapPoint.init),
            source: source,
            displayName: displayName
        )
    }

    /// 从 MapKit 路线构造，会展开折线上的全部点位。
    init(route: MKRoute, mode: MovementMode, displayName: String) {
        let polyline = route.polyline
        let buffer = polyline.points()
        let extracted = (0..<polyline.pointCount).map { buffer[$0] }
        self.init(points: extracted, source: .route(mode), displayName: displayName)
    }

    // MARK: - 取点

    /// 取路径上距起点 `distance` 米处的坐标，落在两点之间时做线性插值。
    func coordinate(at distance: CLLocationDistance) -> CLLocationCoordinate2D? {
        guard let first = points.first else { return nil }
        guard points.count > 1, totalDistance > 0 else { return first.coordinate }
        if distance <= 0 { return first.coordinate }
        if distance >= totalDistance { return points.last?.coordinate }

        guard let upperIndex = cumulativeDistances.firstIndex(where: { $0 >= distance }) else {
            return points.last?.coordinate
        }
        let lowerIndex = max(upperIndex - 1, 0)
        let lowerDistance = cumulativeDistances[lowerIndex]
        let upperDistance = cumulativeDistances[upperIndex]
        let segmentLength = upperDistance - lowerDistance
        guard segmentLength > 0 else { return points[upperIndex].coordinate }

        let fraction = (distance - lowerDistance) / segmentLength
        let start = points[lowerIndex]
        let end = points[upperIndex]
        return MKMapPoint(
            x: start.x + ((end.x - start.x) * fraction),
            y: start.y + ((end.y - start.y) * fraction)
        ).coordinate
    }

    /// 反向路径，用于原路返回。
    func reversed() -> SimulatedPath {
        SimulatedPath(
            points: points.reversed(),
            source: source,
            displayName: displayName
        )
    }

    // MARK: - 内部

    private static func cumulativeDistanceValues(
        for points: [MKMapPoint]
    ) -> [CLLocationDistance] {
        guard !points.isEmpty else { return [] }

        var values: [CLLocationDistance] = [0]
        values.reserveCapacity(points.count)
        for index in 1..<points.count {
            values.append(
                values[index - 1] + points[index - 1].distance(to: points[index])
            )
        }
        return values
    }
}
