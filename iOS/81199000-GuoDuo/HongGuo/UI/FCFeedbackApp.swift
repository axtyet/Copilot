import SwiftUI

/// 反馈中心在果多里的配置：名称 / 颜色 / 日志（FCFeedback.swift 是两个 App 共用的，别在那里写 App 专属的东西）
enum FCFeedbackApp {
    static let name = "果多"
    /// 官网反馈接口的项目名
    static let project = "GuoDuo"

    static var background: Color { HGTheme.background }
    static var surface: Color { HGTheme.surface }
    static var surfaceHigh: Color { HGTheme.surfaceHigh }
    static var accent: Color { HGTheme.accent }
    static var onAccent: Color { HGTheme.textPrimary }
    static var textPrimary: Color { HGTheme.textPrimary }
    static var textSecondary: Color { HGTheme.textSecondary }
    static var textTertiary: Color { HGTheme.textTertiary }
    static var radius: CGFloat { HGTheme.radius }

    static func log(_ s: String) { HGTrace.log(s) }
    static var logURL: URL { HGTrace.url }
    static var logSize: Int? { HGTrace.fileSize }
    /// 果多日志里没有用户名（只有剧名、集数、接口状态），原样上传
    static func scrubLog(_ d: Data) -> Data { d }
}
