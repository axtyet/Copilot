import Foundation

/// 锁屏卡片与灵动岛外观的配置项。
///
/// 这些值由设置页写入 `UserDefaults`，再由 `LocationActivityController` 在构建
/// 实时活动状态时读取、算成最终要显示的文字/图标/颜色塞进 `ContentState`。
/// 扩展进程不读这里——它只认算好的状态。

enum CardStatusMode: String, CaseIterable, Identifiable {
    case auto          // 跟着状态：位置模拟中 / 步行中 / 已暂停
    case custom        // 固定一句话

    var id: Self { self }
    var title: String {
        switch self {
        case .auto: "跟着状态"
        case .custom: "自定义文本"
        }
    }
    var detail: String {
        switch self {
        case .auto: "位置模拟中 / 步行中 / 已暂停"
        case .custom: "固定显示一句话，可放 Emoji"
        }
    }
}

enum CardSubtitleMode: String, CaseIterable, Identifiable {
    case place         // 地名，查不到退回坐标
    case coord         // 始终坐标
    case custom

    var id: Self { self }
    var title: String {
        switch self {
        case .place: "地点名"
        case .coord: "坐标"
        case .custom: "自定义文本"
        }
    }
    var detail: String {
        switch self {
        case .place: "查不到地名时退回坐标"
        case .coord: "始终显示经纬度"
        case .custom: "用下面填的内容，可放 Emoji"
        }
    }
}

enum IslandIconMode: String, CaseIterable, Identifiable {
    case mode          // 跟随移动方式
    case fixed         // 固定定位箭头
    case emoji
    case none

    var id: Self { self }
    var title: String {
        switch self {
        case .mode: "跟随移动方式"
        case .fixed: "定位箭头"
        case .emoji: "自定义 Emoji"
        case .none: "不显示"
        }
    }
    var detail: String {
        switch self {
        case .mode: "步行、跑步、骑行、驾车各用各的图标"
        case .fixed: "始终用同一个箭头"
        case .emoji: "用下面填的字符，什么都行"
        case .none: "只留文字"
        }
    }
}

enum IslandTextMode: String, CaseIterable, Identifiable {
    case elapsed       // 已持续计时（系统自己走）
    case status        // 模拟中 / 移动中 / 已暂停
    case place
    case coordinate
    case speed
    case progress
    case custom
    case none

    var id: Self { self }
    var title: String {
        switch self {
        case .elapsed: "计时"
        case .status: "状态"
        case .place: "地点名"
        case .coordinate: "坐标"
        case .speed: "速度"
        case .progress: "路线进度"
        case .custom: "自定义文本"
        case .none: "不显示"
        }
    }
    var detail: String {
        switch self {
        case .elapsed: "已持续多久，由系统自己走"
        case .status: "模拟中 / 移动中 / 已暂停"
        case .place: "查不到地名时退回坐标"
        case .coordinate: "纬度, 经度"
        case .speed: "定点模拟时不显示"
        case .progress: "百分比，非路线模式不显示"
        case .custom: "用下面填的内容，可放 Emoji"
        case .none: "只留图标"
        }
    }
}

// 主色（restoreTint / islandTint）现为字符串：预设语义色 token 或自定义 hex。
// 与 Color 的互转、预设清单见 Shared/TintPalette.swift。

/// 一次性读好的外观配置。`LocationActivityController` 构建状态时用。
struct CardStyleSettings {
    var liveActivityEnabled: Bool
    var cardStatus: CardStatusMode
    var cardCustomStatus: String
    var cardSubtitle: CardSubtitleMode
    var cardCustomSubtitle: String
    var restoreTint: String
    var islandTint: String
    var islandIcon: IslandIconMode
    var islandEmoji: String
    var islandText: IslandTextMode
    var islandCustomText: String

    enum Key {
        static let liveActivityEnabled = "cardLiveActivityEnabled"
        static let cardStatus = "cardStatusMode"
        static let cardCustomStatus = "cardCustomStatus"
        static let cardSubtitle = "cardSubtitleMode"
        static let cardCustomSubtitle = "cardCustomSubtitle"
        static let restoreTint = "cardRestoreTint"
        static let islandTint = "cardIslandTint"
        static let islandIcon = "cardIslandIcon"
        static let islandEmoji = "cardIslandEmoji"
        static let islandText = "cardIslandText"
        static let islandCustomText = "cardIslandCustomText"
    }

    static func load(from defaults: UserDefaults = .standard) -> CardStyleSettings {
        func str(_ key: String, _ fallback: String) -> String {
            defaults.string(forKey: key) ?? fallback
        }
        return CardStyleSettings(
            liveActivityEnabled: defaults.object(forKey: Key.liveActivityEnabled) as? Bool ?? true,
            cardStatus: CardStatusMode(rawValue: str(Key.cardStatus, "")) ?? .auto,
            cardCustomStatus: str(Key.cardCustomStatus, ""),
            cardSubtitle: CardSubtitleMode(rawValue: str(Key.cardSubtitle, "")) ?? .place,
            cardCustomSubtitle: str(Key.cardCustomSubtitle, ""),
            restoreTint: str(Key.restoreTint, "systemRed"),
            islandTint: str(Key.islandTint, "systemGreen"),
            islandIcon: IslandIconMode(rawValue: str(Key.islandIcon, "")) ?? .mode,
            islandEmoji: str(Key.islandEmoji, "📍"),
            islandText: IslandTextMode(rawValue: str(Key.islandText, "")) ?? .elapsed,
            islandCustomText: str(Key.islandCustomText, "")
        )
    }
}
