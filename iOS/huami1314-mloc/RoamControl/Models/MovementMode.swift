import Foundation
import MapKit

/// 模拟移动的方式。
///
/// 每种方式对应一组速度档位，以及规划路线时使用的 MapKit 交通类型。
///
/// 注意：MapKit 只提供步行与驾车两种路线规划，没有骑行。
/// 因此骑行沿用步行路线（同样走人行道与自行车道），仅速度不同。
enum MovementMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case walking
    case running
    case cycling
    case driving

    var id: Self { self }

    var title: String {
        switch self {
        case .walking: "步行"
        case .running: "跑步"
        case .cycling: "骑行"
        case .driving: "驾车"
        }
    }

    var routeTitle: String {
        switch self {
        case .walking: "步行路线"
        case .running: "跑步路线"
        case .cycling: "骑行路线"
        case .driving: "驾车路线"
        }
    }

    var symbolName: String {
        switch self {
        case .walking: "figure.walk"
        case .running: "figure.run"
        case .cycling: "bicycle"
        case .driving: "car.fill"
        }
    }

    /// 实时活动（灵动岛 / 锁屏）圆形图标用的符号。骑行用 figure.outdoor.cycle，
    /// 比 bicycle 更贴近「人在骑」，与参考实现一致；其余与 symbolName 相同。
    var liveActivitySymbolName: String {
        switch self {
        case .walking: "figure.walk"
        case .running: "figure.run"
        case .cycling: "figure.outdoor.cycle"
        case .driving: "car.fill"
        }
    }

    /// 地图标注用的填充圆形图标。不能由 symbolName 拼接得到——
    /// 驾车那一项本身已带 .fill，接上去不是有效的符号名。
    var annotationSymbolName: String {
        switch self {
        case .walking: "figure.walk.circle.fill"
        case .running: "figure.run.circle.fill"
        case .cycling: "bicycle.circle.fill"
        case .driving: "car.circle.fill"
        }
    }

    /// 表示「正在移动」的图标。只有步行有 .motion 变体，其余沿用基础图标。
    var motionSymbolName: String {
        switch self {
        case .walking: "figure.walk.motion"
        case .running: "figure.run"
        case .cycling: "bicycle"
        case .driving: "car.fill"
        }
    }

    /// 地图标注的名称，例如「驾车位置」。
    var annotationTitle: String {
        title + "位置"
    }

    /// 规划路线时使用的交通类型。骑行与跑步沿用步行路网。
    var transportType: MKDirectionsTransportType {
        switch self {
        case .walking, .running, .cycling: .walking
        case .driving: .automobile
        }
    }

    /// 路线规划失败时的提示文案。按所选方式表述——跑步与骑行虽然走的是步行路网，
    /// 但对着「骑行」的选择报「找不到步行路线」只会让人以为选错了。
    var routeUnavailableMessage: String {
        "未找到通往该目的地的" + routeTitle + "。"
    }

    var speeds: [MovementSpeed] {
        switch self {
        case .walking:
            [
                MovementSpeed(title: "悠闲", metresPerSecond: 1.0),
                MovementSpeed(title: "正常", metresPerSecond: 1.4),
                MovementSpeed(title: "快走", metresPerSecond: 1.8)
            ]
        case .running:
            [
                MovementSpeed(title: "慢跑", metresPerSecond: 2.5),
                MovementSpeed(title: "正常", metresPerSecond: 3.3),
                MovementSpeed(title: "快跑", metresPerSecond: 4.2)
            ]
        case .cycling:
            [
                MovementSpeed(title: "休闲", metresPerSecond: 4.2),
                MovementSpeed(title: "正常", metresPerSecond: 5.6),
                MovementSpeed(title: "快骑", metresPerSecond: 8.3)
            ]
        case .driving:
            [
                MovementSpeed(title: "市区", metresPerSecond: 8.3),
                MovementSpeed(title: "郊区", metresPerSecond: 16.7),
                MovementSpeed(title: "高速", metresPerSecond: 25.0)
            ]
        }
    }

    var defaultSpeed: MovementSpeed {
        speeds[min(1, speeds.count - 1)]
    }

    /// 自定义速度那一档的固定标题，用来和预设档区分。
    static let customSpeedTitle = "自定义"

    /// 由 km/h 造一个自定义档位。
    static func customSpeed(kmh: Double) -> MovementSpeed {
        MovementSpeed(title: customSpeedTitle, metresPerSecond: kmh / 3.6)
    }

    /// 自定义速度的可选范围（km/h）。按方式各给一段——步行拉到 200 没意义，
    /// 驾车从 1 起步同理；上下限留得比预设档宽，但不离谱。
    var customSpeedRange: ClosedRange<Double> {
        switch self {
        case .walking: 0.5...12
        case .running: 4...30
        case .cycling: 5...60
        case .driving: 10...200
        }
    }

    /// 滑杆步进。慢速的步子细些，驾车粗些。
    var customSpeedStep: Double {
        switch self {
        case .walking, .running: 0.1
        case .cycling: 0.5
        case .driving: 1
        }
    }

    /// 换方式时把当前速度迁移到新方式：自定义就夹进新范围保留，否则取新方式默认档。
    /// 例如从驾车 120 km/h 切到步行，不夹就成了「步行 120 km/h」。
    func migratedSpeed(from current: MovementSpeed) -> MovementSpeed {
        guard current.isCustom else { return defaultSpeed }
        let kmh = min(
            customSpeedRange.upperBound,
            max(customSpeedRange.lowerBound, current.kilometresPerHour)
        )
        return MovementMode.customSpeed(kmh: kmh)
    }
}

/// 路线的往返计划。
///
/// MapKit 规划出来的是单向路线 A→B，要重复只能原路折返——
/// 跑完直接把位置传送回起点会产生坐标跳变，既不自然，也容易被识破。
/// 所以这里以「段」为单位计数：一段是走完整条路线一次，
/// 一次往返等于两段（A→B、B→A）。
enum RouteLapPlan: Int, CaseIterable, Identifiable, Codable, Sendable {
    /// 走到终点就结束，保持原有行为。
    case oneWay = 1
    case once = 2
    case twice = 4
    case threeTimes = 6
    /// 持续往返，直到手动停止。用 0 表示没有上限，不是「零段」。
    case unlimited = 0

    var id: Self { self }

    var title: String {
        switch self {
        case .oneWay: "单程"
        case .once: "往返 1 次"
        case .twice: "往返 2 次"
        case .threeTimes: "往返 3 次"
        case .unlimited: "不限"
        }
    }

    /// 计划内的总段数；`nil` 表示不限。
    var totalLegs: Int? {
        self == .unlimited ? nil : rawValue
    }

    /// 已走完 `completed` 段之后，是否还应继续。
    func allowsAnotherLeg(after completed: Int) -> Bool {
        guard let totalLegs else { return true }
        return completed < totalLegs
    }
}

/// 一档移动速度。
struct MovementSpeed: Identifiable, Hashable, Codable, Sendable {
    let title: String
    let metresPerSecond: Double

    var id: String { title }

    /// 是否是自定义档（无级调速），与三个预设档区分。
    var isCustom: Bool { title == MovementMode.customSpeedTitle }

    var kilometresPerHour: Double {
        metresPerSecond * 3.6
    }

    /// 用于界面展示的速度描述，例如「正常 · 5.0 km/h」。
    var detailText: String {
        let speed = (kilometresPerHour * 10).rounded() / 10
        return title + " · " + String(format: "%.1f", speed) + " km/h"
    }
}
