import ActivityKit
import Foundation

/// 位置模拟的实时活动（锁屏 + 灵动岛）。主应用与灵动岛扩展共用此定义。
///
/// 设计约定：**所有要显示的内容都由主应用算好塞进 `ContentState`，扩展只管渲染。**
/// 扩展进程读不到主应用的设置，也不该重算业务逻辑；颜色用语义 token 字符串传，
/// 由扩展侧映射回 `Color`（避免把不可 Codable 的 Color 放进状态）。
struct LocationActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// 大标题。空串表示「交给卡片按状态自动生成」（位置模拟中 / 步行中 / 已暂停）。
        var title: String
        /// 副标题（地名 / 坐标 / 自定义）。空串表示显示坐标，避免与底行坐标重复两次。
        var place: String
        /// 精确坐标，形如「39.90603, 116.42173」。
        var coordinateText: String
        /// 底行左侧那一句：定点时是坐标，移动时是「速度 · 里程 · 趟数」，已算好。
        var footnote: String
        /// 圆形图标的 SF Symbol；空串表示用 `mappin.and.ellipse`（定点）。
        var modeIcon: String
        /// 是否沿路线/手绘移动（有总长）。为真时分隔线换成进度条。
        var hasProgress: Bool
        /// 进度 0…1。
        var progress: Double
        /// 是否暂停。暂停时主色强制转橙。
        var paused: Bool
        /// 主色 token（systemGreen / systemBlue / … / label）。
        var tintToken: String
        /// 恢复按钮颜色 token。
        var restoreTintToken: String
        /// 收起态图标：SF Symbol 名或 Emoji；空串表示不显示。
        var compactIcon: String
        /// `compactIcon` 是 Emoji（走 Text）而非 SF Symbol（走 Image）。
        var compactIconIsEmoji: Bool
        /// 收起态右侧文字，已算好；空串表示不显示。
        var compactText: String
        /// 收起态右侧改放系统计时（设置选了「计时」）；为真时忽略 `compactText`。
        var compactTimer: Bool
        /// 以下字段非 nil 时表示当前卡片是「定位服务刷新引导」，而不是普通位置模拟卡片。
        /// 用可选字段是为了兼容旧版本已存在的实时活动状态。
        var refreshGuideStep: Int? = nil
        var refreshGuideCountdown: Int? = nil
        var refreshGuideHeadline: String? = nil
        var refreshGuideSubtitle: String? = nil
    }

    /// 会话开始时间，卡片上的「已持续」计时由系统按它自己走，不烧更新配额。
    var startedAt: Date
}
