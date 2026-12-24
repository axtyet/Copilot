import CoreLocation
import Foundation
import MapKit
// MapCamera 属于 MapKit 与 SwiftUI 的跨模块叠加层，两个都 import 才看得见。
import SwiftUI

/// 地球视图用到的纯数学：球面几何、缓动曲线与飞行路径。
///
/// 不碰界面。镜头的节奏、弧度、航向摆幅都在这个文件里，
/// 真机上觉得不顺时只需要调这里的常量。角度对外一律用度，内部计算用弧度。
enum GlobeMath {
    /// 地球平均半径，米。
    static let earthRadius: CLLocationDistance = 6_371_000

    static func radians(_ degrees: Double) -> Double {
        degrees * .pi / 180
    }

    static func degrees(_ radians: Double) -> Double {
        radians * 180 / .pi
    }

    // MARK: - 球面几何

    /// 两点的球面夹角（弧度），haversine 公式。
    static func angle(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        let lat1 = radians(a.latitude)
        let lat2 = radians(b.latitude)
        let deltaLat = lat2 - lat1
        let deltaLon = radians(b.longitude - a.longitude)
        let h = sin(deltaLat / 2) * sin(deltaLat / 2)
            + cos(lat1) * cos(lat2) * sin(deltaLon / 2) * sin(deltaLon / 2)
        return 2 * asin(min(1, h.squareRoot()))
    }

    /// 沿大圆在两点间插值，`fraction` 为 0 取 a，为 1 取 b。
    static func interpolate(
        from a: CLLocationCoordinate2D,
        to b: CLLocationCoordinate2D,
        fraction: Double
    ) -> CLLocationCoordinate2D {
        let delta = angle(from: a, to: b)
        let sinDelta = sin(delta)
        // 两点重合或恰好对跖时没有唯一的大圆，原地不动。
        guard delta > 1e-9, abs(sinDelta) > 1e-9 else { return a }

        let weightA = sin((1 - fraction) * delta) / sinDelta
        let weightB = sin(fraction * delta) / sinDelta
        let va = unitVector(a)
        let vb = unitVector(b)
        return coordinate(
            x: weightA * va.x + weightB * vb.x,
            y: weightA * va.y + weightB * vb.y,
            z: weightA * va.z + weightB * vb.z
        )
    }

    /// 从 a 指向 b 的初始方位角（弧度，正北为 0，顺时针）。
    static func initialBearing(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        let lat1 = radians(a.latitude)
        let lat2 = radians(b.latitude)
        let deltaLon = radians(b.longitude - a.longitude)
        let y = sin(deltaLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(deltaLon)
        return atan2(y, x)
    }

    /// 从 c 出发，沿 `bearing` 方向走 `angle` 弧度后的位置。
    static func destination(
        from c: CLLocationCoordinate2D,
        bearing: Double,
        angle: Double
    ) -> CLLocationCoordinate2D {
        let lat1 = radians(c.latitude)
        let lon1 = radians(c.longitude)
        let lat2 = asin(sin(lat1) * cos(angle) + cos(lat1) * sin(angle) * cos(bearing))
        let lon2 = lon1 + atan2(
            sin(bearing) * sin(angle) * cos(lat1),
            cos(angle) - sin(lat1) * sin(lat2)
        )
        return CLLocationCoordinate2D(
            latitude: degrees(lat2),
            longitude: normalizedLongitude(degrees(lon2))
        )
    }

    /// 相机在 `altitude` 米高空时，能看到的球面半角（弧度）。
    static func horizonAngle(altitude: CLLocationDistance) -> Double {
        acos(earthRadius / (earthRadius + max(altitude, 1)))
    }

    /// 点离镜头中心 `angle` 弧度时的可见度：1 完全可见，0 已在地平线之后。
    ///
    /// 临近地平线的一小段是渐变：标签先缩短、变淡，再沉下去，不会突然消失。
    static func visibility(angle: Double, horizon: Double) -> Double {
        let band = max(horizon * 0.14, radians(0.05))
        return smoothstep((horizon - angle) / band)
    }

    // MARK: - 缓动

    static func smoothstep(_ x: Double) -> Double {
        let t = min(max(x, 0), 1)
        return t * t * (3 - 2 * t)
    }

    static func smootherstep(_ x: Double) -> Double {
        let t = min(max(x, 0), 1)
        return t * t * t * (t * (t * 6 - 15) + 10)
    }

    // MARK: - 角度

    /// 沿最短弧在两个航向之间插值（度）。
    static func lerpHeading(from a: Double, to b: Double, fraction: Double) -> Double {
        let delta = (b - a + 540).truncatingRemainder(dividingBy: 360) - 180
        return a + delta * fraction
    }

    /// 航向归一到 0..<360。
    static func normalizedHeading(_ heading: Double) -> Double {
        let value = heading.truncatingRemainder(dividingBy: 360)
        let wrapped = value < 0 ? value + 360 : value
        // 极小的负数加 360 会舍入成恰好 360，而约定是 0..<360
        return wrapped >= 360 ? 0 : wrapped
    }

    /// 经度归一到 -180...180。
    static func normalizedLongitude(_ longitude: Double) -> Double {
        var value = longitude.truncatingRemainder(dividingBy: 360)
        if value > 180 { value -= 360 }
        if value < -180 { value += 360 }
        return value
    }

    // MARK: - 私有

    private static func unitVector(_ c: CLLocationCoordinate2D) -> (x: Double, y: Double, z: Double) {
        let lat = radians(c.latitude)
        let lon = radians(c.longitude)
        return (cos(lat) * cos(lon), cos(lat) * sin(lon), sin(lat))
    }

    private static func coordinate(x: Double, y: Double, z: Double) -> CLLocationCoordinate2D {
        let length = (x * x + y * y + z * z).squareRoot()
        guard length > 0 else { return CLLocationCoordinate2D(latitude: 0, longitude: 0) }
        return CLLocationCoordinate2D(
            latitude: degrees(asin(min(1, max(-1, z / length)))),
            longitude: degrees(atan2(y, x))
        )
    }
}

/// 从高处落向目标的镜头路径，用 `camera(at:)` 取任一时刻的镜头。
///
/// 要的是「飞船在轨道上选定一个地点后，镜头切进去」的感觉，而不是垂直砸下去：
/// - 中心沿大圆前进，同时向一侧鼓出一段弧，地面轨迹是弯的；
/// - 航向先摆开一个角度再收回，球面随之转动；
/// - 高度按对数下降（等比例，视觉上匀速）；
/// - 俯仰在高空保持俯视，后半程才压下来，临近地面才看到地平线。
struct GlobeFlightPath {
    /// 路径的高端（起点）与低端（落点）。落点比起点低时是「入大气层」。
    let high: MapCamera
    let low: MapCamera

    init(high: MapCamera, low: MapCamera) {
        self.high = high
        self.low = low
    }

    /// 可以在真机上调的几个手感常量。
    private enum Tuning {
        /// 中心在这个时间比例内到位，之后是在目标正上方的收尾。
        /// 到位得太晚，远处的点飞到一半还在画面外，看不到自己要去哪（0.8 时 6000 km 有近四分之一的时间如此）。
        static let arrival = 0.6
        /// 向侧面鼓出的弧度占总夹角的比例，及上限（度）。
        static let swingRatio = 0.22
        static let swingLimitDegrees = 18.0
        /// 航向摆幅（度）。
        static let headingSwingDegrees = 55.0
        /// 俯仰从这个时间比例开始压下来。
        static let tiltStart = 0.2
        static let minimumDistance = 100.0
        static let maximumPitch = 80.0
        /// 视觉侧漂：幅度占「当前可视半角」的比例。上面那条大圆弧的幅度跟路程成正比，
        /// 路程一短就几乎没有，点离画面中心近时镜头只是一路放大；这一段与路程无关，
        /// 近处的点也能飞出一条看得见的弧。
        static let bulgeRatio = 0.35
        /// 前后方向的漂移占侧漂的比例。与侧向错开相位，目标在屏幕上走出一个水滴形的环，
        /// 而不是左右来回的一条线。
        static let bulgeForward = 0.6
        /// 路程超过这个夹角（度）后，大圆弧自己已经够弯，侧漂随路程淡出。
        static let bulgeFadeDegrees = 25.0
    }

    /// 建议时长：转过的角度越大、落差越大，飞得越久。
    var suggestedDuration: TimeInterval {
        let sweep = GlobeMath.angle(from: high.centerCoordinate, to: low.centerCoordinate) / .pi
        let drop = max(0, log10(max(high.distance, 1) / max(low.distance, 1)))
        return min(max(1.8 + 0.9 * sweep + 0.3 * drop, 2.4), 3.8)
    }

    /// `progress` 为 0 取高端镜头，为 1 取落点镜头。
    func camera(at progress: Double) -> MapCamera {
        let t = min(max(progress, 0), 1)

        // 中心：沿大圆前进，80% 的时间到位，再向侧面鼓出一段弧。
        let travel = GlobeMath.smootherstep(t / Tuning.arrival)
        let ground = GlobeMath.interpolate(
            from: high.centerCoordinate,
            to: low.centerCoordinate,
            fraction: travel
        )
        let arc = swung(ground, travel: travel)

        // 高度：对数插值，等比例下降。用 smoothstep 而不是 smootherstep：
        // 两头的停顿短一些，起步和落地都不拖。
        let eased = GlobeMath.smoothstep(t)
        let logHigh = log(max(high.distance, Tuning.minimumDistance))
        let logLow = log(max(low.distance, Tuning.minimumDistance))
        let distance = exp(logHigh + (logLow - logHigh) * eased)

        // 航向：起终点航向照常过渡，中途向一侧摆开再收回。
        let base = GlobeMath.lerpHeading(from: high.heading, to: low.heading, fraction: eased)
        let swing = side * Tuning.headingSwingDegrees * sin(.pi * eased)
        let heading = GlobeMath.normalizedHeading(base + swing)

        // 视觉侧漂：近处的点也要有一条看得见的弧。
        let center = drifted(arc, heading: heading, distance: distance, eased: eased)

        // 俯仰：高空保持俯视，后半程才压下来。
        let tilt = GlobeMath.smoothstep((t - Tuning.tiltStart) / (1 - Tuning.tiltStart))
        let pitch = min(max(high.pitch + (low.pitch - high.pitch) * tilt, 0), Tuning.maximumPitch)

        return MapCamera(centerCoordinate: center, distance: distance, heading: heading, pitch: pitch)
    }

    /// 目标在东侧取 +1，在西侧取 -1：弧线和航向都朝同一侧摆，方向才连贯。
    private var side: Double {
        let delta = GlobeMath.normalizedLongitude(
            low.centerCoordinate.longitude - high.centerCoordinate.longitude
        )
        return delta >= 0 ? 1 : -1
    }

    /// 沿屏幕方向再漂一段：侧向（航向 ±90°）与前后错开相位，镜头中心走出一条「(」形的弧，
    /// 目标在屏幕上画出一个水滴形的环。幅度跟当前可视半角成比例，所以近处的点也看得出来；
    /// 起点和终点处（eased 为 0 或 1）漂移量为零，路程长的点漂移随路程淡出。
    private func drifted(
        _ point: CLLocationCoordinate2D,
        heading: Double,
        distance: Double,
        eased: Double
    ) -> CLLocationCoordinate2D {
        let total = GlobeMath.angle(from: high.centerCoordinate, to: low.centerCoordinate)
        let weight = 1 - GlobeMath.smoothstep(total / GlobeMath.radians(Tuning.bulgeFadeDegrees))
        let scale = weight * GlobeMath.horizonAngle(altitude: distance)

        let lateral = Tuning.bulgeRatio * scale * sin(.pi * eased)
        let forward = Tuning.bulgeForward * Tuning.bulgeRatio * scale * sin(2 * .pi * eased)
        let magnitude = (lateral * lateral + forward * forward).squareRoot()
        guard magnitude > 0 else { return point }

        // 一次走完：方向取航向转向屏幕右侧、再按前后分量掰回来的那个角，距离是两个分量的合成。
        // 分两段走在高纬度会走样（经线向两极汇拢，第二段与第一段不再垂直），离心会大出三四成。
        let bearing = GlobeMath.radians(heading) + atan2(side * lateral, forward)
        return GlobeMath.destination(from: point, bearing: bearing, angle: magnitude)
    }

    /// 把大圆上的点向侧面推开一点，让地面轨迹成一条弧。起点和终点处推开量为零。
    private func swung(_ ground: CLLocationCoordinate2D, travel: Double) -> CLLocationCoordinate2D {
        let total = GlobeMath.angle(from: high.centerCoordinate, to: low.centerCoordinate)
        guard total > GlobeMath.radians(0.05) else { return ground }

        let amplitude = min(total * Tuning.swingRatio, GlobeMath.radians(Tuning.swingLimitDegrees))
        let offset = amplitude * sin(.pi * travel)
        let bearing = GlobeMath.initialBearing(from: ground, to: low.centerCoordinate)
        return GlobeMath.destination(from: ground, bearing: bearing + side * .pi / 2, angle: offset)
    }
}
