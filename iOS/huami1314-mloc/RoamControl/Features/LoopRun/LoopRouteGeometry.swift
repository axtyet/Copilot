import Foundation

/// 跑步环线里不碰 MapKit 的那一半：途经点怎么摆、半径怎么逼近目标长度、
/// 重复路段怎么量、方向箭头放哪。
///
/// 全是纯函数，进出的只有数字和数组，所以能脱离 MapKit 单独验证。
/// 请求路线、拼接折线、保存状态在 `LoopRouteBuilder` 与 `LoopRunPlanner`。
enum LoopRouteGeometry {
    // MARK: - 参数

    /// 起点之外的途经点数。三个点加起点围成四边形：比三角形圆，每圈 4 段请求，
    /// 也不会多到碰系统对路线请求的限流。
    static let waypointCount = 3

    /// 同一个方位最多规划几轮（每轮重新摆点、重新请求）。
    static let maxIterations = 4

    /// 实际长度与目标的差在这个比例内就收工；目标很短时按下限算。
    static let toleranceFraction = 0.05
    static let toleranceMinimum = 100.0

    /// 轮数用完仍没到上面的精度时，差在这个范围内也认。
    static let acceptableFraction = 0.12
    static let acceptableMinimum = 250.0

    /// 所有方位都试过、没有一条够准时，差在这个范围内的最接近的一条照样给用户，
    /// 卡片上会写明差了多少；再差就当规划失败。
    static let usableFraction = 0.30
    static let usableMinimum = 500.0

    /// 圆半径的上下限，单位米。
    static let minimumRadius = 60.0
    static let maximumRadius = 15_000.0

    /// 城市路网的绕行系数（路上实际要走的长度 ÷ 直线长度）。只用来猜第一轮的半径，
    /// 猜得不准没关系：之后每一轮都按实测的长度校正。
    static let assumedDetour = 1.3

    /// 「换一条」时圆心方位转过的角度。黄金角让相继的几次互相错得最开。
    static let variantAngle = 137.50776405

    /// 重复路段的判定：折线按 `retraceSpacing` 米取样；某个样点与路程上至少隔了
    /// `retraceMinimumGap` 米的更早的样点不到 `retraceReach` 米，就算在重复走同一段路。
    static let retraceSpacing = 20.0
    static let retraceMinimumGap = 150.0
    static let retraceReach = 15.0

    /// 方向箭头的疏密：整条路线大约画 `arrowCount` 个，间距夹在上下限之间。
    static let arrowCount = 10.0
    static let arrowMinimumSpacing = 250.0
    static let arrowMaximumSpacing = 4_000.0

    /// 消耗估算：每公斤体重每公里约 1.036 千卡，体重按 60 公斤算。
    static let assumedBodyMass = 60.0
    static let kilocaloriesPerKilogramKilometre = 1.036

    // MARK: - 途经点

    /// 以起点为原点、用「方位角 + 距离」表示的一个点。方位角是弧度，正北为 0，顺时针为正，
    /// 可以直接交给 `GeoMath.coordinate(from:bearingRadians:distance:)`。
    struct Offset {
        let bearing: Double
        let distance: Double
    }

    /// 第一轮用的半径：让内接多边形的周长乘上绕行系数，正好等于目标长度。
    static func initialRadius(target: Double) -> Double {
        let vertices = Double(waypointCount + 1)
        let perimeterPerRadius = 2.0 * vertices * sin(Double.pi / vertices)
        let radius = target / (perimeterPerRadius * assumedDetour)
        return min(max(radius, minimumRadius), maximumRadius)
    }

    /// 环线的途经点。圆经过起点，圆心在起点的 `bearingDegrees` 方向、相距一个半径；
    /// 途经点把圆等分，从起点出发按 `clockwise` 的方向依次排开，返回的顺序就是要走的顺序。
    static func waypointOffsets(radius: Double, bearingDegrees: Double, clockwise: Bool) -> [Offset] {
        let centre = bearingDegrees * Double.pi / 180.0
        let startAngle = centre + Double.pi
        let step = 2.0 * Double.pi / Double(waypointCount + 1)
        let direction = clockwise ? 1.0 : -1.0
        var offsets: [Offset] = []
        for index in 1...waypointCount {
            let angle = startAngle + direction * step * Double(index)
            let east = radius * sin(centre) + radius * sin(angle)
            let north = radius * cos(centre) + radius * cos(angle)
            offsets.append(Offset(bearing: atan2(east, north), distance: hypot(east, north)))
        }
        return offsets
    }

    /// 第 `variant` 次尝试的圆心方位（度，0 到 360 之间）。第 0 次朝正北，之后每次转一个黄金角。
    static func circleBearingDegrees(variant: Int) -> Double {
        (Double(variant) * variantAngle).truncatingRemainder(dividingBy: 360.0)
    }

    /// 单数次换个绕行方向：同一个方位也能出两条不一样的环线。
    static func isClockwise(variant: Int) -> Bool {
        variant % 2 == 0
    }

    // MARK: - 逼近目标长度

    /// `length` 与 `target` 的差是否在「比例或下限、取大者」之内。
    static func isWithin(length: Double, of target: Double, fraction: Double, minimum: Double) -> Bool {
        abs(length - target) <= max(target * fraction, minimum)
    }

    /// 够准了，不用再迭代。
    static func isClose(length: Double, to target: Double) -> Bool {
        isWithin(length: length, of: target, fraction: toleranceFraction, minimum: toleranceMinimum)
    }

    /// 轮数用完后，差这么多还能直接用。
    static func isAcceptable(length: Double, of target: Double) -> Bool {
        isWithin(length: length, of: target, fraction: acceptableFraction, minimum: acceptableMinimum)
    }

    /// 所有方位试完后，最接近的一条差这么多还值得给用户看。
    static func isUsable(length: Double, of target: Double) -> Bool {
        isWithin(length: length, of: target, fraction: usableFraction, minimum: usableMinimum)
    }

    /// 下一轮该用的半径；`nil` 表示不用再试了（已经够准、轮数用完，或者半径已经顶到头）。
    /// `radii` 与 `lengths` 是已经试过的几轮，按先后顺序一一对应。
    static func nextRadius(target: Double, radii: [Double], lengths: [Double]) -> Double? {
        if lengths.isEmpty || lengths.count != radii.count { return nil }
        let lastRadius = radii[radii.count - 1]
        let lastLength = lengths[lengths.count - 1]
        if lastLength <= 0 || isClose(length: lastLength, to: target) { return nil }
        if lengths.count >= maxIterations { return nil }

        // 环线长度大致与半径成正比，先按比例缩放；有了两轮数据就改用割线，
        // 它把「绕路」这类不随半径变化的部分也算进去了。
        var proposed = lastRadius * target / lastLength
        if lengths.count >= 2 {
            let previousRadius = radii[radii.count - 2]
            let previousLength = lengths[lengths.count - 2]
            if abs(lastRadius - previousRadius) > 1.0 {
                let slope = (lastLength - previousLength) / (lastRadius - previousRadius)
                if slope > 0 { proposed = lastRadius + (target - lastLength) / slope }
            }
        }

        // 一步别迈太大：路网稀疏的地方长度会跳，放开了容易来回震荡。
        proposed = min(max(proposed, lastRadius * 0.5), lastRadius * 2.0)
        proposed = min(max(proposed, minimumRadius), maximumRadius)
        if abs(proposed - lastRadius) < 1.0 { return nil }
        return proposed
    }

    /// 试过的几轮里最接近目标的是哪一轮（并列取靠前的）；一轮都没有时为 nil。
    static func bestIndex(target: Double, lengths: [Double]) -> Int? {
        if lengths.isEmpty { return nil }
        var best = 0
        for index in 1..<lengths.count {
            if abs(lengths[index] - target) < abs(lengths[best] - target) { best = index }
        }
        return best
    }

    // MARK: - 重复路段

    /// 一串等距取样点，平面米制坐标。
    struct Track {
        let xs: [Double]
        let ys: [Double]
    }

    /// 折线按 `spacing` 米等距取样，第一个样点就是起点。坐标数对不上或间距不合法时原样返回。
    static func resampled(xs: [Double], ys: [Double], spacing: Double) -> Track {
        if xs.count < 2 || xs.count != ys.count || spacing <= 0 {
            return Track(xs: xs, ys: ys)
        }
        var sampleXs: [Double] = []
        var sampleYs: [Double] = []
        var next = 0.0
        var travelled = 0.0
        for index in 1..<xs.count {
            let dx = xs[index] - xs[index - 1]
            let dy = ys[index] - ys[index - 1]
            let length = hypot(dx, dy)
            if length <= 0 { continue }
            while next <= travelled + length {
                let fraction = (next - travelled) / length
                sampleXs.append(xs[index - 1] + dx * fraction)
                sampleYs.append(ys[index - 1] + dy * fraction)
                next += spacing
            }
            travelled += length
        }
        return Track(xs: sampleXs, ys: sampleYs)
    }

    /// 路程里有多大比例是在重复走已经走过的路（0 到 1）。
    ///
    /// 只算「后来的那一遍」：原路去、原路回的一段路，回来的那一遍算重复，去的那一遍不算。
    /// 环线收尾时与开头共用的那段起点街道也会算进来，这是对的——它确实走了两遍。
    static func retraceRatio(xs: [Double], ys: [Double]) -> Double {
        let track = resampled(xs: xs, ys: ys, spacing: retraceSpacing)
        let count = track.xs.count
        let gap = Int(retraceMinimumGap / retraceSpacing)
        if count <= gap { return 0 }

        let reachSquared = retraceReach * retraceReach
        var repeated = 0
        for later in gap..<count {
            for earlier in 0...(later - gap) {
                let dx = track.xs[later] - track.xs[earlier]
                let dy = track.ys[later] - track.ys[earlier]
                if dx * dx + dy * dy < reachSquared {
                    repeated += 1
                    break
                }
            }
        }
        return Double(repeated) / Double(count)
    }

    // MARK: - 方向箭头

    /// 方向箭头落在离起点多少米的地方。起点处留半个间距、终点前留四分之一个间距，
    /// 免得箭头压在起点旗子上。
    static func arrowDistances(total: Double) -> [Double] {
        var distances: [Double] = []
        let spacing = min(max(total / arrowCount, arrowMinimumSpacing), arrowMaximumSpacing)
        var position = spacing / 2.0
        while position + spacing / 4.0 <= total {
            distances.append(position)
            position += spacing
        }
        return distances
    }

    /// 地图点空间里的一个方向向量对应的方位角（度，0 到 360 之间，正北为 0，顺时针为正）。
    /// 地图点的 y 轴朝南，所以北方对应 `dy` 为负。
    static func headingDegrees(dx: Double, dy: Double) -> Double {
        let degrees = atan2(dx, -dy) * 180.0 / Double.pi
        return degrees < 0 ? degrees + 360.0 : degrees
    }

    // MARK: - 估算

    /// 跑完这段距离消耗的千卡，粗略估算。
    static func kilocalories(distance: Double) -> Double {
        assumedBodyMass * (distance / 1_000.0) * kilocaloriesPerKilogramKilometre
    }
}
