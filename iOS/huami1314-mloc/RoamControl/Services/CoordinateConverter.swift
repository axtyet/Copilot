import CoreLocation
import Foundation

/// 坐标系转换。
///
/// 背景：中国大陆的地图数据使用 GCJ-02（俗称火星坐标系，由国测局加密偏移），
/// 而 GPS 原始坐标以及 iOS 的模拟定位接口使用的都是 WGS-84。
/// 两者在国内相差约 300~500 米。
///
/// MapKit 在中国大陆返回的是 GCJ-02 坐标（苹果地图在国内使用高德数据）。
/// 如果把它直接下发给 locationd，系统会当作 WGS-84 处理，
/// 在展示时再叠加一次 GCJ-02 偏移，最终产生「双重偏移」，位置明显偏离。
///
/// 因此下发坐标前必须做一次 GCJ-02 到 WGS-84 的逆变换。
///
/// 转换只在中国大陆范围内生效，境外坐标原样返回。
enum CoordinateConverter {
    /// 克拉索夫斯基椭球长半轴
    private static let semiMajorAxis = 6_378_245.0
    /// 椭球偏心率的平方
    private static let eccentricitySquared = 0.006_693_421_622_965_943

    /// 判断坐标是否位于中国大陆范围之外。
    ///
    /// 采用国测局算法通用的粗略矩形边界。
    /// 注意：港澳台地区使用 WGS-84，但会落在此矩形内，
    /// 属于该算法的已知局限，业界普遍如此处理。
    static func isOutOfChina(latitude: Double, longitude: Double) -> Bool {
        if longitude < 72.004 || longitude > 137.8347 { return true }
        if latitude < 0.8293 || latitude > 55.8271 { return true }
        return false
    }

    /// WGS-84 转 GCJ-02。
    static func wgs84ToGcj02(
        latitude: Double,
        longitude: Double
    ) -> (latitude: Double, longitude: Double) {
        guard !isOutOfChina(latitude: latitude, longitude: longitude) else {
            return (latitude, longitude)
        }

        var deltaLatitude = transformLatitude(x: longitude - 105.0, y: latitude - 35.0)
        var deltaLongitude = transformLongitude(x: longitude - 105.0, y: latitude - 35.0)

        let radianLatitude = latitude / 180.0 * Double.pi
        var magic = sin(radianLatitude)
        magic = 1 - eccentricitySquared * magic * magic
        let sqrtMagic = sqrt(magic)

        deltaLatitude = (deltaLatitude * 180.0)
            / ((semiMajorAxis * (1 - eccentricitySquared)) / (magic * sqrtMagic) * Double.pi)
        deltaLongitude = (deltaLongitude * 180.0)
            / (semiMajorAxis / sqrtMagic * cos(radianLatitude) * Double.pi)

        return (latitude + deltaLatitude, longitude + deltaLongitude)
    }

    /// GCJ-02 转 WGS-84。
    ///
    /// GCJ-02 的偏移算法不可直接求逆，此处采用迭代逼近，
    /// 通常三到四次即可收敛到亚米级，足够定位模拟使用。
    static func gcj02ToWgs84(
        latitude: Double,
        longitude: Double
    ) -> (latitude: Double, longitude: Double) {
        guard !isOutOfChina(latitude: latitude, longitude: longitude) else {
            return (latitude, longitude)
        }

        var resultLatitude = latitude
        var resultLongitude = longitude

        for _ in 0..<10 {
            let encoded = wgs84ToGcj02(latitude: resultLatitude, longitude: resultLongitude)
            let deltaLatitude = latitude - encoded.latitude
            let deltaLongitude = longitude - encoded.longitude

            resultLatitude += deltaLatitude
            resultLongitude += deltaLongitude

            if abs(deltaLatitude) < 1e-9 && abs(deltaLongitude) < 1e-9 {
                break
            }
        }

        return (resultLatitude, resultLongitude)
    }

    /// 把界面选取的坐标转换为可直接下发给系统的 WGS-84 坐标。
    static func coordinateForDevice(
        latitude: Double,
        longitude: Double
    ) -> (latitude: Double, longitude: Double) {
        gcj02ToWgs84(latitude: latitude, longitude: longitude)
    }

    // MARK: - 内部

    private static func transformLatitude(x: Double, y: Double) -> Double {
        var result = -100.0 + 2.0 * x + 3.0 * y + 0.2 * y * y
            + 0.1 * x * y + 0.2 * sqrt(abs(x))
        result += (20.0 * sin(6.0 * x * Double.pi) + 20.0 * sin(2.0 * x * Double.pi)) * 2.0 / 3.0
        result += (20.0 * sin(y * Double.pi) + 40.0 * sin(y / 3.0 * Double.pi)) * 2.0 / 3.0
        result += (160.0 * sin(y / 12.0 * Double.pi) + 320.0 * sin(y * Double.pi / 30.0)) * 2.0 / 3.0
        return result
    }

    private static func transformLongitude(x: Double, y: Double) -> Double {
        var result = 300.0 + x + 2.0 * y + 0.1 * x * x
            + 0.1 * x * y + 0.1 * sqrt(abs(x))
        result += (20.0 * sin(6.0 * x * Double.pi) + 20.0 * sin(2.0 * x * Double.pi)) * 2.0 / 3.0
        result += (20.0 * sin(x * Double.pi) + 40.0 * sin(x / 3.0 * Double.pi)) * 2.0 / 3.0
        result += (150.0 * sin(x / 12.0 * Double.pi) + 300.0 * sin(x / 30.0 * Double.pi)) * 2.0 / 3.0
        return result
    }
}
