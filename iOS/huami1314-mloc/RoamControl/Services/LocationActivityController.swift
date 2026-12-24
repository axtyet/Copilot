import ActivityKit
import Foundation

/// 实时活动（锁屏 + 灵动岛）要显示的一次输入。
///
/// 由主应用各处（会话开始、移动每一拍、摇杆每一步）喂进来，控制器据此 + 外观设置
/// 算出最终的 `ContentState`。`movement` 为 nil 表示定点不动。
struct LiveActivityInput {
    var placeName: String
    var latitude: Double
    var longitude: Double
    var movement: Movement?

    struct Movement {
        /// 步行 / 跑步 / 骑行 / 驾车 / 摇杆
        var modeLabel: String
        /// 该方式的 SF Symbol（figure.walk / figure.run / figure.outdoor.cycle / car.fill / dpad.fill）
        var modeIcon: String
        var speedKmh: Double
        /// 沿路线/手绘的已走与总长（米）；摇杆没有总长时 total 传 0。
        var travelled: Double
        var total: Double
        /// 第几趟（往返时 > 1）
        var leg: Int
        var paused: Bool
    }
}

/// 管理位置模拟的实时活动。
///
/// 存在的意义是覆盖应用内提示覆盖不到的场景：用户把 App 划掉后，模拟位置仍然生效
/// 却无处提醒。实时活动由系统维持，应用不运行也会显示。
///
/// 外观全部由 `CardStyleSettings` 决定，这里算好塞进状态；扩展只渲染，不读设置。
@MainActor
final class LocationActivityController {
    static let shared = LocationActivityController()

    private var activity: Activity<LocationActivityAttributes>?
    private var startedAt = Date.now
    /// 每次开始新的引导/普通卡片都会加一，避免旧的「3 秒后收卡」任务误收新活动。
    private var lifecycleToken = 0

    private init() {}

    private var systemAllows: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    /// 开始或更新。已有活动走更新，避免重复堆叠。
    /// 外观开关关掉时直接不起（会话本身不受影响），已在的话收掉。
    func start(_ input: LiveActivityInput) {
        lifecycleToken &+= 1
        let settings = CardStyleSettings.load()
        guard settings.liveActivityEnabled else {
            stop()
            return
        }

        let state = Self.makeState(input, settings: settings)
        // 本进程已有句柄：更新即可，不另起一张。
        guard activity == nil else {
            update(state)
            return
        }
        guard systemAllows else { return }

        // 起新卡前先记下已有的所有卡（可能是上一进程被划掉后残留的）。实例句柄只认
        // 本进程起的那张，收不掉别处留下的，所以必须走静态的 activities 清理。
        let stale = Activity<LocationActivityAttributes>.activities

        startedAt = .now
        do {
            activity = try Activity.request(
                attributes: LocationActivityAttributes(startedAt: startedAt),
                content: ActivityContent(state: state, staleDate: nil),
                pushType: nil
            )
        } catch {
            // 用户在系统设置里关掉了实时活动，或已达并发上限。功能本身不受影响。
            activity = nil
        }

        // 新卡起好后再收旧卡，避免中间出现一张都没有的空窗；也避免锁屏越堆越多。
        Self.end(stale)
    }

    /// 刷新（移动每一拍 / 坐标变更）。没有活动时忽略。
    func refresh(_ input: LiveActivityInput) {
        guard activity != nil else { return }
        update(Self.makeState(input, settings: CardStyleSettings.load()))
    }

    func stop() {
        lifecycleToken &+= 1
        activity = nil
        // relaunch 后 self.activity 是 nil，只收它收不掉上一进程留下的残卡，
        // 所以一律收掉所有本类型活动（含别处起的）。
        Self.end(Activity<LocationActivityAttributes>.activities)
    }

    // MARK: - 定位服务刷新引导（灵动岛 / 锁屏实时活动）

    /// 把当前实时活动切成「定位服务刷新」引导；没有实时活动时临时起一张。
    func showRefreshGuide(step: Int, headline: String, subtitle: String, countdown: Int? = nil) {
        guard systemAllows else { return }
        // 每次引导状态变化都要让旧的「3 秒后收卡」任务失效：
        // 例如失败结果还在展示时，用户点了重试并进入 10 秒倒计时，旧任务不能把卡收掉。
        lifecycleToken &+= 1
        let state = Self.makeGuideState(
            step: step,
            headline: headline,
            subtitle: subtitle,
            countdown: countdown
        )
        guard activity == nil else {
            update(state)
            return
        }
        let stale = Activity<LocationActivityAttributes>.activities
        startedAt = .now
        do {
            activity = try Activity.request(
                attributes: LocationActivityAttributes(startedAt: startedAt),
                content: ActivityContent(state: state, staleDate: nil),
                pushType: nil
            )
        } catch {
            activity = nil
        }
        Self.end(stale)
    }

    /// 引导结束：先展示结果 3 秒，再恢复普通位置模拟卡片（或结束活动）。
    func finishRefreshGuide(
        succeeded: Bool,
        message: String,
        headline: String? = nil,
        restore: LiveActivityInput? = nil
    ) {
        let title = headline ?? (succeeded ? "WLOC 定位已生效" : "WLOC 定位尚未生效")
        let state = Self.makeGuideState(
            step: succeeded ? 4 : 5,
            headline: title,
            subtitle: message,
            countdown: nil
        )
        update(state)
        let token = lifecycleToken
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            guard let self, self.activity != nil, self.lifecycleToken == token else { return }
            let settings = CardStyleSettings.load()
            if let restore, settings.liveActivityEnabled {
                self.update(Self.makeState(restore, settings: settings))
            } else {
                self.stop()
            }
        }
    }

    /// 结束给定的一组实时活动，立即消失、不留在通知中心。
    private static func end(_ activities: [Activity<LocationActivityAttributes>]) {
        guard !activities.isEmpty else { return }
        Task {
            for activity in activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    private func update(_ state: LocationActivityAttributes.ContentState) {
        guard let activity else { return }
        Task {
            await activity.update(ActivityContent(state: state, staleDate: nil))
        }
    }

    // MARK: - 状态计算（把设置 + 输入算成最终要显示的内容）

    private static func makeState(
        _ input: LiveActivityInput,
        settings: CardStyleSettings
    ) -> LocationActivityAttributes.ContentState {
        let m = input.movement
        let moving = m != nil
        let paused = m?.paused ?? false
        let hasProgress = (m?.total ?? 0) > 0
        let progress = hasProgress ? min(1, max(0, (m!.travelled) / (m!.total))) : 0
        let coordinateText = Self.coordinateText(latitude: input.latitude, longitude: input.longitude)
        let shortCoord = String(format: "%.2f,%.2f", input.latitude, input.longitude)

        let subtitle = Self.subtitle(input: input, settings: settings)
        let title = Self.title(input: input, settings: settings, moving: moving, paused: paused)
        let footnote = Self.footnote(input: input, moving: moving, subtitle: subtitle)

        let tint = paused ? "systemOrange" : settings.islandTint

        let compactIcon = Self.compactIcon(settings: settings, movement: m)
        let compactText = Self.compactText(
            settings: settings, input: input, moving: moving, paused: paused,
            hasProgress: hasProgress, progress: progress, shortCoord: shortCoord
        )

        return LocationActivityAttributes.ContentState(
            title: title,
            place: subtitle,
            coordinateText: coordinateText,
            footnote: footnote,
            modeIcon: m?.modeIcon ?? "",
            hasProgress: hasProgress,
            progress: progress,
            paused: paused,
            tintToken: tint,
            restoreTintToken: settings.restoreTint,
            compactIcon: compactIcon,
            compactIconIsEmoji: settings.islandIcon == .emoji,
            compactText: compactText,
            compactTimer: settings.islandText == .elapsed
        )
    }

    private static func makeGuideState(
        step: Int,
        headline: String,
        subtitle: String,
        countdown: Int?
    ) -> LocationActivityAttributes.ContentState {
        let icon: String
        let tint: String
        let compactIcon: String
        var compactText = ""
        var hasProgress = false
        var progress = 0.0
        switch step {
        case 1:
            icon = "power"
            tint = "systemIndigo"
            compactIcon = "power"
            compactText = "刷新"
        case 2:
            icon = "timer"
            tint = "systemIndigo"
            compactIcon = "timer"
            if let countdown {
                compactText = "\(countdown)s"
                hasProgress = true
                progress = Double(max(0, min(10, 10 - countdown))) / 10
            } else {
                compactText = "倒计时"
            }
        case 3:
            icon = "location.fill"
            tint = "systemIndigo"
            compactIcon = "location.fill"
            compactText = "确认中"
        case 4:
            icon = "checkmark.seal.fill"
            tint = "systemGreen"
            compactIcon = "checkmark"
            compactText = "已生效"
        default:
            icon = "exclamationmark.triangle.fill"
            tint = "systemRed"
            compactIcon = "exclamationmark"
            compactText = "未生效"
        }
        return LocationActivityAttributes.ContentState(
            title: headline,
            place: subtitle,
            coordinateText: "",
            footnote: step == 2 ? "关闭定位服务倒计时，结束后重新打开" : "",
            modeIcon: icon,
            hasProgress: hasProgress,
            progress: progress,
            paused: false,
            tintToken: tint,
            restoreTintToken: tint,
            compactIcon: compactIcon,
            compactIconIsEmoji: false,
            compactText: compactText,
            compactTimer: false,
            refreshGuideStep: step,
            refreshGuideCountdown: countdown,
            refreshGuideHeadline: headline,
            refreshGuideSubtitle: subtitle
        )
    }

    /// 大标题。暂停压过一切；其余按设置（自定义 / 跟着状态）。
    private static func title(
        input: LiveActivityInput,
        settings: CardStyleSettings,
        moving: Bool,
        paused: Bool
    ) -> String {
        if paused { return "已暂停" }
        if settings.cardStatus == .custom {
            let t = settings.cardCustomStatus.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { return t }
        }
        if let label = input.movement?.modeLabel, !label.isEmpty { return "\(label)中" }
        return "位置模拟中"
    }

    /// 副标题。空串表示让卡片显示坐标（避免与底行重复）。
    private static func subtitle(input: LiveActivityInput, settings: CardStyleSettings) -> String {
        switch settings.cardSubtitle {
        case .place: return input.placeName
        case .coord: return ""
        case .custom: return settings.cardCustomSubtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// 底行左侧：定点放坐标（副标题已是坐标则留空），移动放速度/里程/趟数。
    private static func footnote(input: LiveActivityInput, moving: Bool, subtitle: String) -> String {
        guard let m = input.movement else {
            return subtitle.isEmpty ? "" : Self.coordinateText(latitude: input.latitude, longitude: input.longitude)
        }
        var parts: [String] = []
        if m.speedKmh > 0 { parts.append(String(format: "%.1f km/h", m.speedKmh)) }
        if m.total > 0 {
            parts.append(String(format: "%.2f/%.2f km", m.travelled / 1000, m.total / 1000))
        }
        if m.leg > 1 { parts.append("第 \(m.leg) 趟") }
        return parts.joined(separator: " · ")
    }

    private static func compactIcon(settings: CardStyleSettings, movement: LiveActivityInput.Movement?) -> String {
        switch settings.islandIcon {
        case .mode:
            let icon = movement?.modeIcon ?? ""
            return icon.isEmpty ? "location.fill" : icon
        case .fixed:
            return "location.fill"
        case .emoji:
            let e = settings.islandEmoji.trimmingCharacters(in: .whitespacesAndNewlines)
            return e.isEmpty ? "📍" : e
        case .none:
            return ""
        }
    }

    private static func compactText(
        settings: CardStyleSettings,
        input: LiveActivityInput,
        moving: Bool,
        paused: Bool,
        hasProgress: Bool,
        progress: Double,
        shortCoord: String
    ) -> String {
        switch settings.islandText {
        case .elapsed:
            return ""
        case .status:
            return !moving ? "模拟中" : (paused ? "已暂停" : "移动中")
        case .place:
            return input.placeName.isEmpty ? shortCoord : input.placeName
        case .coordinate:
            return shortCoord
        case .speed:
            return moving ? String(format: "%.1f", input.movement?.speedKmh ?? 0) : ""
        case .progress:
            return hasProgress ? "\(Int((progress * 100).rounded()))%" : ""
        case .custom:
            return settings.islandCustomText.trimmingCharacters(in: .whitespacesAndNewlines)
        case .none:
            return ""
        }
    }

    private static func coordinateText(latitude: Double, longitude: Double) -> String {
        String(format: "%.5f, %.5f", latitude, longitude)
    }
}
