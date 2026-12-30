import Foundation

enum ReaderPanel: String, Identifiable {
    case tools
    case settings
    case fonts
    case theme
    case interaction
    case catalog
    case sourceSwitch
    case tutorial
    case paging
    case speech
    case cache
    case reviews
    case dialogueHighlight

    var id: String { rawValue }

    var title: String {
        switch self {
        case .settings: return "阅读设置"
        case .fonts: return "字体选择"
        case .paging: return "翻页方式"
        case .theme: return "阅读背景"
        case .interaction: return "手势"
        case .tools: return "更多"
        case .speech: return "听书"
        case .cache: return "缓存"
        case .reviews: return "书评"
        case .dialogueHighlight: return "对话高亮"
        case .sourceSwitch: return "换源"
        case .catalog: return "目录"
        case .tutorial: return "阅读说明"
        }
    }

    var isSettingsDetail: Bool {
        [.fonts, .paging, .theme, .interaction, .tools].contains(self)
    }
}

/// Navigation inside one secondary panel, independent of its show/hide lifecycle.
/// 在线（`ReaderPanel`）与本地（本地 `Panel`）共用同一套路径栈，标题解析留给各自页面。
struct ReaderPanelNavigation<Panel: Equatable> {
    enum Direction: Equatable { case replace, forward, backward }
    private(set) var path: [Panel] = []
    var parent: Panel? { path.dropLast().last }

    mutating func open(_ panel: Panel, asDetail: Bool) -> Direction {
        guard asDetail else {
            path = [panel]
            return .replace
        }
        if let index = path.firstIndex(of: panel) {
            let direction: Direction = index < path.count - 1 ? .backward : .replace
            path = Array(path.prefix(index + 1))
            return direction
        }
        if asDetail, !path.isEmpty {
            path.append(panel)
            return .forward
        }
        path = [panel]
        return .replace
    }

    mutating func clear() { path = [] }
}

struct ReaderTutorialStep {
    let title: String
    let message: String
}
