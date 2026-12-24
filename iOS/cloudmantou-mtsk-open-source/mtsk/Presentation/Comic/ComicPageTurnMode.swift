//
//  ComicPageTurnMode.swift
//  mtsk
//
//  翻页方式。对齐参考 App 漫画阅读页「翻页」菜单（持久化键 `cr_pageType`）：
//  滚动模式（上下）／普通模式（左右无间隔）／普通模式（左右有间隔）／
//  日漫模式（右左无间隔）／日漫模式（右左有间隔）。
//

import CoreGraphics
import Foundation

/// 阅读偏好层：朝向与页间隔只影响渲染。
/// 落盘进度仍只用 `ComicReadingMode`（`comic_reading_progress.mode`），
/// 不把朝向写进进度模型，避免旧进度无法解析。
enum ComicPageTurnMode: String, CaseIterable, Sendable {
    case scroll
    case ltrNoGap
    case ltrGap
    case rtlNoGap
    case rtlGap

    var title: String {
        switch self {
        case .scroll: return "滚动模式（上下）"
        case .ltrNoGap: return "普通模式（左右无间隔）"
        case .ltrGap: return "普通模式（左右有间隔）"
        case .rtlNoGap: return "日漫模式（右左无间隔）"
        case .rtlGap: return "日漫模式（右左有间隔）"
        }
    }

    /// 单页/滚动的持久化语义。
    var readingMode: ComicReadingMode {
        self == .scroll ? .scroll : .page
    }

    var isScroll: Bool { self == .scroll }

    /// 日漫模式：从右往左翻（菜单里的「右左」）。
    var isRightToLeft: Bool {
        self == .rtlNoGap || self == .rtlGap
    }

    /// 相邻页之间留间隔（菜单里的「有间隔」）。
    var hasPageGap: Bool {
        self == .ltrGap || self == .rtlGap
    }

    /// 单页模式下相邻页之间的间隔宽度（参考菜单的「有间隔」）。
    static let pageGap: CGFloat = 12
}
