import CoreLocation
import Foundation

/// 地理坐标的基础运算。
///
/// 供摇杆推进、路径插值等需要「从某点朝某方向走一段距离」的场景使用。
enum GeoMath {
    /// 地球平均半径，单位为米。
    static let earthRadius = 6_371_000.0

    /// 从起点沿指定方位角前进一段距离后的坐标。
    ///
    /// - Parameters:
    ///   - origin: 起点坐标
    ///   - bearingRadians: 方位角，正北为 0，顺时针递增
    ///   - distance: 前进距离，单位为米
    static func coordinate(
        from origin: CLLocationCoordinate2D,
        bearingRadians: Double,
        distance: CLLocationDistance
    ) -> CLLocationCoordinate2D {
        guard distance != 0 else { return origin }

        let angularDistance = distance / earthRadius
        let latitude1 = origin.latitude * Double.pi / 180.0
        let longitude1 = origin.longitude * Double.pi / 180.0

        let sinLatitude2 = sin(latitude1) * cos(angularDistance)
            + cos(latitude1) * sin(angularDistance) * cos(bearingRadians)
        let latitude2 = asin(min(max(sinLatitude2, -1.0), 1.0))

        let numerator = sin(bearingRadians) * sin(angularDistance) * cos(latitude1)
        let denominator = cos(angularDistance) - sin(latitude1) * sin(latitude2)
        let longitude2 = longitude1 + atan2(numerator, denominator)

        var degreesLongitude = longitude2 * 180.0 / Double.pi
        while degreesLongitude > 180.0 { degreesLongitude -= 360.0 }
        while degreesLongitude < -180.0 { degreesLongitude += 360.0 }

        return CLLocationCoordinate2D(
            latitude: latitude2 * 180.0 / Double.pi,
            longitude: degreesLongitude
        )
    }

    /// 两点间的大圆距离，单位为米。
    static func distance(
        from start: CLLocationCoordinate2D,
        to end: CLLocationCoordinate2D
    ) -> CLLocationDistance {
        let latitude1 = start.latitude * Double.pi / 180.0
        let latitude2 = end.latitude * Double.pi / 180.0
        let deltaLatitude = latitude2 - latitude1
        let deltaLongitude = (end.longitude - start.longitude) * Double.pi / 180.0

        let haversine = pow(sin(deltaLatitude / 2.0), 2)
            + cos(latitude1) * cos(latitude2) * pow(sin(deltaLongitude / 2.0), 2)
        return 2.0 * earthRadius * asin(min(sqrt(haversine), 1.0))
    }

    /// 判断坐标是否位于有效范围内。
    static func isValid(_ coordinate: CLLocationCoordinate2D) -> Bool {
        coordinate.latitude >= -90.0
            && coordinate.latitude <= 90.0
            && coordinate.longitude >= -180.0
            && coordinate.longitude <= 180.0
    }
}
