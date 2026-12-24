import CoreLocation
import Foundation

/// 位置扰动。
///
/// 真实 GPS 即便在静止状态下也存在数米的随机漂移。
/// 完全固定不动的坐标与真实设备的表现并不一致，
/// 因此可以在下发坐标前叠加一个半径受限的随机偏移，让轨迹更接近真机。
///
/// 该功能默认关闭：需要精确落点的场景（打卡、导航起点）不适合开启。
enum LocationJitter {
    /// 可选的扰动半径档位，单位为米。
    static let availableRadii: [Double] = [0, 3, 5, 10]

    /// 在给定半径内对坐标施加一次随机偏移。
    ///
    /// - Parameters:
    ///   - coordinate: 原始坐标
    ///   - radiusMetres: 扰动半径，小于等于 0 时原样返回
    static func apply(
        to coordinate: CLLocationCoordinate2D,
        radiusMetres: Double
    ) -> CLLocationCoordinate2D {
        guard radiusMetres > 0 else { return coordinate }

        // 在圆内均匀取点：角度均匀，半径按平方根分布，避免过度集中于圆心。
        let angle = Double.random(in: 0..<(2 * Double.pi))
        let distance = radiusMetres * sqrt(Double.random(in: 0...1))

        let shifted = GeoMath.coordinate(
            from: coordinate,
            bearingRadians: angle,
            distance: distance
        )
        return GeoMath.isValid(shifted) ? shifted : coordinate
    }

    /// 半径的展示文案。
    static func title(forRadius radius: Double) -> String {
        guard radius > 0 else { return "关闭" }
        return String(Int(radius)) + " 米"
    }
}
