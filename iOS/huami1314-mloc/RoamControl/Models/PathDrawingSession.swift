import CoreLocation
import Foundation
import Observation

/// 手绘路径的编辑会话。
///
/// 用户在地图上依次点选若干点位，连成一条折线，
/// 完成后转换为统一的 `SimulatedPath` 交给移动控制器执行。
@MainActor
@Observable
final class PathDrawingSession {
    private(set) var points: [CLLocationCoordinate2D] = []
    private(set) var isDrawing = false

    /// 至少两个点才能构成可移动的路径。
    var canFinish: Bool {
        points.count >= 2
    }

    var pointCount: Int {
        points.count
    }

    /// 当前已绘制路径的累计长度，单位为米。
    var totalDistance: CLLocationDistance {
        guard points.count >= 2 else { return 0 }

        var sum: CLLocationDistance = 0
        for index in 1..<points.count {
            sum += GeoMath.distance(from: points[index - 1], to: points[index])
        }
        return sum
    }

    var distanceText: String {
        let distance = totalDistance
        if distance >= 1000 {
            let kilometres = (distance / 100).rounded() / 10
            return String(format: "%.1f", kilometres) + " 公里"
        }
        return String(Int(distance.rounded())) + " 米"
    }

    // MARK: - 编辑

    func begin() {
        points = []
        isDrawing = true
    }

    func append(_ coordinate: CLLocationCoordinate2D) {
        guard isDrawing, GeoMath.isValid(coordinate) else { return }

        // 与上一个点过近时忽略，避免误触产生大量无效点。
        if let last = points.last, GeoMath.distance(from: last, to: coordinate) < 1 {
            return
        }
        points.append(coordinate)
    }

    func removeLast() {
        guard isDrawing, !points.isEmpty else { return }
        points.removeLast()
    }

    func cancel() {
        points = []
        isDrawing = false
    }

    /// 结束绘制并生成路径，点位不足时返回 nil。
    func finish(name: String = "手绘路径") -> SimulatedPath? {
        guard canFinish else { return nil }

        let path = SimulatedPath(
            coordinates: points,
            source: .drawnPath,
            displayName: name
        )
        isDrawing = false
        return path.isUsable ? path : nil
    }

    /// 生成终点位置，用于会话展示与历史记录。
    func destinationTarget(name: String = "手绘路径终点") -> LocationTarget? {
        guard let last = points.last else { return nil }
        return LocationTarget(
            name: name,
            subtitle: "共 " + String(points.count) + " 个点 · " + distanceText,
            latitude: last.latitude,
            longitude: last.longitude
        )
    }
}
