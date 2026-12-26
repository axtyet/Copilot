import Foundation

struct SearchItem: Hashable, Sendable {
    var name: String
    var src: String
}

struct PluginSearchResponse: Hashable, Sendable {
    var pluginName: String
    var data: [SearchItem]
}

struct Road: Hashable, Sendable {
    var name: String
    var data: [String]
    var identifier: [String]
}

enum PluginSearchStatus: String, Sendable {
    case pending
    case success
    case error
    case noResult
    case captcha
}

enum RuleError: Error, LocalizedError, Sendable {
    case captchaRequired(plugin: String)
    case noResult(plugin: String)
    case searchFailed(plugin: String, cause: String?)
    case chapterFailed(plugin: String, cause: String?)

    var errorDescription: String? {
        switch self {
        case .captchaRequired(let plugin):
            String(localized: "\(String(describing: plugin)) 需要完成验证")
        case .noResult(let plugin):
            String(localized: "\(String(describing: plugin)) 没有搜索结果")
        case .searchFailed(let plugin, _):
            String(localized: "\(String(describing: plugin)) 的检索没能加载")
        case .chapterFailed(let plugin, _):
            String(localized: "\(String(describing: plugin)) 的剧集没能加载")
        }
    }

    var pluginName: String {
        switch self {
        case .captchaRequired(let plugin), .noResult(let plugin),
             .searchFailed(let plugin, _), .chapterFailed(let plugin, _):
            plugin
        }
    }
}

enum XPathRuleFormatKind: String, Sendable {
    case invalidUrl
    case invalidDocument
    case invalidSelector
}

enum XPathRuleField: String, Sendable {
    case searchList
    case searchName
    case searchResult
    case chapterRoads
    case chapterResult
    case captchaDetectValue
    case captchaImage
    case captchaButton

    var label: String {
        switch self {
        case .searchList: String(localized: "搜索结果列表")
        case .searchName: String(localized: "条目名称")
        case .searchResult: String(localized: "条目链接")
        case .chapterRoads: String(localized: "播放线路列表")
        case .chapterResult: String(localized: "剧集列表")
        case .captchaDetectValue: String(localized: "验证页检测")
        case .captchaImage: String(localized: "验证码图片")
        case .captchaButton: String(localized: "验证按钮")
        }
    }
}

struct XPathRuleFormatError: Error, LocalizedError, Sendable {
    let message: String
    let kind: XPathRuleFormatKind
    var field: XPathRuleField?
    var expression: String?
    var cause: String?

    var errorDescription: String? {
        "XPathRuleFormat.\(kind.rawValue): \(message)\(cause.map { " (\($0))" } ?? "")"
    }
}

struct ApiRuleFormatError: Error, LocalizedError, Sendable {
    let message: String

    var errorDescription: String? { "ApiRuleFormat: \(message)" }
}

enum NetworkError: Error, LocalizedError, Sendable {
    case cancelled
    case badResponse(status: Int, body: String, headers: [String: String])
    case transport(String)
    case timeout(String)
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .cancelled: String(localized: "请求已取消")
        case .badResponse(let status, _, _): String(localized: "服务器返回 HTTP \(String(describing: status))")
        case .transport(let message): message
        case .timeout(let message): message
        case .decoding(let message): message
        }
    }

    var isCancellation: Bool {
        if case .cancelled = self { return true }
        return false
    }
}
