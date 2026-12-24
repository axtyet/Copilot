import CoreLocation
import MapKit

/// 一条可供挑选的路线方案。
///
/// MapKit 一次可能给出几条走法不同的路线。界面要并排比较它们、在地图上
/// 标出各自的耗时、还要能点按折线来切换——这些都比 `MKRoute` 多需要一点
/// 信息，统一在拿到路线时算好，不让视图每次重绘都去遍历折线。
struct RouteAlternative {
    let route: MKRoute

    /// 折线上的全部点位，供地图点按时判断落在哪条方案上。
    let points: [MKMapPoint]

    /// 沿折线逐段累加的长度，单位为米。
    ///
    /// 不用 `route.distance`：模拟器是按折线点位逐段推进的（见 `SimulatedPath`），
    /// 两者可能差出几米到几十米。方案按钮上的数字要和路线卡对得上，
    /// 就只能用同一种算法。
    let distance: CLLocationDistance

    /// 「建议」或「最短」，其余方案为 nil。只有一条方案时也是 nil。
    let badge: String?

    /// 地图上耗时气泡的落点。
    let labelCoordinate: CLLocationCoordinate2D

    /// 按所选速度走完这条路线的耗时，与路线卡的预计耗时同一口径。
    func duration(at speed: MovementSpeed) -> TimeInterval {
        guard speed.metresPerSecond > 0 else { return 0 }
        return distance / speed.metresPerSecond
    }
}

extension RouteAlternative {
    /// 最多保留的方案数。苹果地图自己也只并排给三条，再多卡片上就挤不下了。
    static let maximumCount = 3

    /// 两条路线全程相距都不超过这个距离，就当作同一条。
    ///
    /// MapKit 偶尔会给出只在某个路口错开几步的「备选」，并排列出来只会让人
    /// 以为界面出了问题。
    static let duplicateToleranceMetres: CLLocationDistance = 25

    /// 由 MapKit 返回的路线构造方案列表，顺序与 MapKit 一致，首条即其首选。
    ///
    /// 首选路线无条件保留、不参与任何筛选——只拿到一条时的行为因此与引入多方案
    /// 之前完全相同，连点位不足这类退化情况也照旧交给模拟器去报错。
    static func alternatives(from routes: [MKRoute]) -> [RouteAlternative] {
        var kept: [(route: MKRoute, points: [MKMapPoint], outline: [MKMapPoint])] = []

        for route in routes {
            let points = RouteGeometry.points(of: route.polyline)
            let outline = RouteGeometry.resample(points, count: 256)

            if !kept.isEmpty {
                guard points.count >= 2 else { continue }

                let tolerance = RouteGeometry.mapPoints(
                    forMetres: duplicateToleranceMetres,
                    near: points[0]
                )
                let probes = RouteGeometry.resample(points, count: 48)
                let isDuplicate = kept.contains { other in
                    probes.allSatisfy { probe in
                        RouteGeometry.distance(from: probe, to: other.outline) <= tolerance
                    }
                }
                if isDuplicate { continue }
            }

            kept.append((route: route, points: points, outline: outline))
            if kept.count == maximumCount { break }
        }

        let distances = kept.map { RouteGeometry.length(of: $0.points) }
        let shortestIndex = distances.indices.min { distances[$0] < distances[$1] }

        return kept.indices.map { index in
            let others = kept.indices
                .filter { $0 != index }
                .map { kept[$0].outline }
            let anchor = RouteGeometry.labelAnchor(on: kept[index].points, awayFrom: others)

            let badge: String?
            if kept.count < 2 {
                badge = nil
            } else if index == 0 {
                badge = "建议"
            } else if index == shortestIndex {
                badge = "最短"
            } else {
                badge = nil
            }

            return RouteAlternative(
                route: kept[index].route,
                points: kept[index].points,
                distance: distances[index],
                badge: badge,
                labelCoordinate: anchor?.coordinate ?? kept[index].route.polyline.coordinate
            )
        }
    }
}

/// 路线方案用到的平面几何。
///
/// 全部在 `MKMapPoint` 空间里算：它是墨卡托投影下的平面坐标，局部范围内
/// 距离与屏幕上看到的成正比，比经纬度直接相减可靠，又省掉球面距离的开销。
/// 这里只用来比远近、找落点；报给用户看的长度一律走 `length(of:)`。
enum RouteGeometry {
    /// 展开折线的全部点位。
    static func points(of polyline: MKPolyline) -> [MKMapPoint] {
        let buffer = polyline.points()
        return (0..<polyline.pointCount).map { buffer[$0] }
    }

    /// 相邻点位的实际距离逐段累加，单位为米。与 `SimulatedPath` 的算法一致。
    static func length(of points: [MKMapPoint]) -> CLLocationDistance {
        guard points.count >= 2 else { return 0 }

        var total: CLLocationDistance = 0
        for index in 1..<points.count {
            total += points[index - 1].distance(to: points[index])
        }
        return total
    }

    /// 沿折线按长度等距取 `count` 个点，首尾必定在内。
    ///
    /// 按长度而不是按下标取：MapKit 的折线在弯道上点很密，长直路上可能只有
    /// 首尾两个点，按下标取样会全挤在弯道里，长直路中段一个样本都落不到。
    static func resample(_ points: [MKMapPoint], count: Int) -> [MKMapPoint] {
        guard points.count >= 2, count >= 2 else { return points }

        var cumulative: [Double] = [0]
        cumulative.reserveCapacity(points.count)
        for index in 1..<points.count {
            cumulative.append(cumulative[index - 1] + planarDistance(points[index - 1], points[index]))
        }
        guard let total = cumulative.last, total > 0 else { return [points[0]] }

        var result: [MKMapPoint] = []
        result.reserveCapacity(count)
        var segment = 1
        for step in 0..<count {
            let target = total * Double(step) / Double(count - 1)
            while segment < points.count - 1, cumulative[segment] < target {
                segment += 1
            }

            let start = points[segment - 1]
            let end = points[segment]
            let span = cumulative[segment] - cumulative[segment - 1]
            let fraction = span > 0
                ? min(max((target - cumulative[segment - 1]) / span, 0), 1)
                : 0
            result.append(MKMapPoint(
                x: start.x + (end.x - start.x) * fraction,
                y: start.y + (end.y - start.y) * fraction
            ))
        }
        return result
    }

    /// 点到折线的最短平面距离，单位为地图点。折线为空时返回无穷大。
    static func distance(from point: MKMapPoint, to line: [MKMapPoint]) -> Double {
        guard let first = line.first else { return .infinity }
        guard line.count >= 2 else { return planarDistance(point, first) }

        var nearest = Double.infinity
        for index in 1..<line.count {
            nearest = min(nearest, distance(from: point, toSegment: line[index - 1], line[index]))
        }
        return nearest
    }

    /// `metres` 米在给定点所在纬度上对应多少地图点。
    static func mapPoints(forMetres metres: CLLocationDistance, near point: MKMapPoint) -> Double {
        metres * MKMapPointsPerMeterAtLatitude(point.coordinate.latitude)
    }

    /// 在 `line` 上找离 `others` 最远的点，作为耗时气泡的落点；折线为空时返回 nil。
    ///
    /// 几条方案起终点相同，开头结尾往往还共用路段，气泡标在那里就会叠成一团。
    /// 取「到其他方案的最近距离」最大的那个点，就是这条路线最有辨识度的位置——
    /// 苹果地图的耗时气泡也是标在各条路线分岔开的地方。只有一条时取中点。
    static func labelAnchor(on line: [MKMapPoint], awayFrom others: [[MKMapPoint]]) -> MKMapPoint? {
        let candidates = resample(line, count: 64)
        guard !candidates.isEmpty else { return nil }

        let middle = candidates[candidates.count / 2]
        guard !others.isEmpty else { return middle }

        var best = middle
        var bestClearance = -Double.infinity
        for candidate in candidates {
            let clearance = others.map { distance(from: candidate, to: $0) }.min() ?? 0
            if clearance > bestClearance {
                bestClearance = clearance
                best = candidate
            }
        }
        return best
    }

    // MARK: - 内部

    private static func planarDistance(_ a: MKMapPoint, _ b: MKMapPoint) -> Double {
        hypot(b.x - a.x, b.y - a.y)
    }

    private static func distance(
        from point: MKMapPoint,
        toSegment start: MKMapPoint,
        _ end: MKMapPoint
    ) -> Double {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return planarDistance(point, start) }

        let projection = ((point.x - start.x) * dx + (point.y - start.y) * dy) / lengthSquared
        let t = min(max(projection, 0), 1)
        return planarDistance(point, MKMapPoint(x: start.x + t * dx, y: start.y + t * dy))
    }
}
