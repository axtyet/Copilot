import CoreLocation
import Foundation
import Observation

/// 距离快捷档上的一格。
struct LoopRunPreset: Identifiable {
    let title: String
    let kilometres: Double
    /// 朗读用：数字档读「5 公里」，半马全马读全称。
    let spokenTitle: String

    var id: Double { kilometres }
}

/// 「跑步环线」的状态：起点、目标公里数、配速，以及规划出来的那一条。
///
/// 规划本身在 `LoopRouteBuilder`，这里只管何时发起、何时作废：
/// 改公里数要等一小会儿再发（滑杆一路拖过去不该每一格都打一轮请求），
/// 新的一轮发起时上一轮的结果一律丢掉。
@MainActor
@Observable
final class LoopRunPlanner {
    /// 目标距离的范围与步进（公里）。
    static let kilometreRange: ClosedRange<Double> = 1...50
    static let kilometreStep = 0.5

    static let presets: [LoopRunPreset] = [
        LoopRunPreset(title: "1", kilometres: 1, spokenTitle: "1 公里"),
        LoopRunPreset(title: "2", kilometres: 2, spokenTitle: "2 公里"),
        LoopRunPreset(title: "3", kilometres: 3, spokenTitle: "3 公里"),
        LoopRunPreset(title: "5", kilometres: 5, spokenTitle: "5 公里"),
        LoopRunPreset(title: "8", kilometres: 8, spokenTitle: "8 公里"),
        LoopRunPreset(title: "10", kilometres: 10, spokenTitle: "10 公里"),
        LoopRunPreset(title: "15", kilometres: 15, spokenTitle: "15 公里"),
        LoopRunPreset(title: "半马", kilometres: 21.1, spokenTitle: "半程马拉松"),
        LoopRunPreset(title: "全马", kilometres: 42.2, spokenTitle: "全程马拉松")
    ]

    /// 改了公里数后等多久才开始规划。一次规划要打好几个路线请求，系统每分钟只放行约 50 个，
    /// 连点几个档位不该每一下都发一轮。
    static let planningDelay: Duration = .milliseconds(900)

    /// 环线终点（也就是起点）在路线卡、历史记录、实时活动里的名字。
    /// 路线卡据此判断路径是不是被反过来走了（返回时终点会换成「路线起点」）。
    static let destinationName = "环线起点"

    /// 面板开着。开着时底部是环线卡片，地图上画预览。
    private(set) var isActive = false
    private(set) var start: LocationTarget?
    /// 目标距离，公里。
    private(set) var kilometres = 5.0
    var speed = MovementMode.running.defaultSpeed
    private(set) var candidate: LoopRouteCandidate?
    /// 正在等「我的位置」定位。
    private(set) var isLocatingStart = false
    /// 正在规划（含改完公里数后的那一小段等待）。
    private(set) var isPlanning = false
    private(set) var errorMessage: String?

    @ObservationIgnored
    private var planTask: Task<Void, Never>?
    /// 每发起一轮加一，晚到的上一轮结果据此作废。
    @ObservationIgnored
    private var runID = 0
    /// 下一次从第几个方位试起。
    @ObservationIgnored
    private var variant = 0
    /// 取「我的位置」的办法。起点没定下来之前，每次重新规划都要靠它。
    @ObservationIgnored
    private var locateStart: (@MainActor () async -> LocationTarget?)?

    /// 规划好了、也不在重新规划，可以开始跑。
    var canStart: Bool {
        candidate != nil && !isPlanning
    }

    /// 能不能点「换一条」。起点还没定下来（定位失败）时它变成「重新定位」，也要能点。
    var canReroll: Bool {
        isActive && !isPlanning && (start != nil || locateStart != nil)
    }

    // MARK: - 打开与关闭

    /// 打开面板并立刻规划一条。`target` 为 nil 时用 `locate` 取「我的位置」。
    func begin(
        from target: LocationTarget?,
        locatingStart locate: @escaping @MainActor () async -> LocationTarget?
    ) {
        cancelWork()
        isActive = true
        start = target
        locateStart = locate
        candidate = nil
        errorMessage = nil
        variant = 0
        launchPlan(delay: .zero)
    }

    /// 用户点了「开始跑步」：面板收起，路线交给模拟器；预览用的路线留着，地图上的箭头还要用。
    func finish() {
        cancelWork()
        isActive = false
        locateStart = nil
    }

    func close() {
        cancelWork()
        isActive = false
        locateStart = nil
        start = nil
        candidate = nil
        errorMessage = nil
    }

    // MARK: - 调整

    func setKilometres(_ value: Double) {
        let rounded = (value * 10).rounded() / 10
        let clamped = min(max(rounded, Self.kilometreRange.lowerBound), Self.kilometreRange.upperBound)
        guard isActive, abs(clamped - kilometres) > 0.001 else { return }

        kilometres = clamped
        launchPlan(delay: Self.planningDelay)
    }

    /// 换了起点：旧路线跟新起点对不上，先撤掉再规划。
    func setStart(_ target: LocationTarget) {
        guard isActive else { return }
        start = target
        candidate = nil
        variant = 0
        launchPlan(delay: .milliseconds(300))
    }

    /// 地图上选中的那个点换了名字（先是坐标、反查完才换成地名）：只更新显示，不重新规划。
    func refreshStart(_ target: LocationTarget) {
        guard isActive, start?.id == target.id else { return }
        start = target
    }

    /// 「换一条」：换个方位与绕行方向重新规划。起点还没定下来时是重新定位，方位不动。
    func reroll() {
        guard canReroll else { return }
        if start != nil { variant += 1 }
        launchPlan(delay: .zero)
    }

    // MARK: - 交给模拟器

    /// 模拟器跑完这圈的终点，也就是起点附近。
    func destinationTarget() -> LocationTarget? {
        guard let current = candidate, let end = current.path.endCoordinate else { return nil }
        let origin = start?.name ?? "我的位置"
        return LocationTarget(
            name: Self.destinationName,
            subtitle: "从「" + origin + "」出发 · " + String(format: "%.2f", current.distance / 1_000) + " 公里",
            latitude: end.latitude,
            longitude: end.longitude
        )
    }

    // MARK: - 内部

    private func cancelWork() {
        planTask?.cancel()
        planTask = nil
        runID += 1
        isPlanning = false
        isLocatingStart = false
    }

    private func launchPlan(delay: Duration) {
        planTask?.cancel()
        runID += 1
        let run = runID
        isPlanning = true
        // 上一轮若还在等定位，它已经作废；这一轮需要的话会自己再等
        isLocatingStart = false
        errorMessage = nil

        planTask = Task { @MainActor [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard let self, run == self.runID, !Task.isCancelled else { return }
            await self.plan(run: run)
        }
    }

    private func plan(run: Int) async {
        if start == nil, let locate = locateStart {
            isLocatingStart = true
            let located = await locate()
            guard run == runID else { return }
            isLocatingStart = false
            guard let located else {
                isPlanning = false
                errorMessage = LoopRouteFailure.locationUnavailable.message
                return
            }
            start = located
        }
        guard let origin = start else {
            isPlanning = false
            return
        }

        do {
            let found = try await LoopRouteBuilder.build(
                start: origin.coordinate,
                target: kilometres * 1_000,
                firstVariant: variant
            )
            guard run == runID else { return }
            candidate = found
            // 记下这次实际用到的方位：前面的方位走不通时会自动往后换
            variant = found.variant
            isPlanning = false
        } catch is CancellationError {
            // 被新的一轮顶掉了，那一轮会自己收尾
            return
        } catch {
            guard run == runID else { return }
            candidate = nil
            errorMessage = LoopRouteFailure.message(for: error)
            isPlanning = false
        }
    }
}
