//
//  SearchModels.swift
//  mtsk
//
//  Created by Codex on 2026/4/20.
//

import Foundation

enum SearchScope: Hashable, Codable, Sendable {
    case all
    case group(String)
    case single(sourceID: String, sourceName: String)
    case type(SearchSourceTypeFilter)

    var title: String {
        switch self {
        case .all:
            return String(localized: "全部书源")
        case .group(let name):
            return String(localized: "分组: \(name)")
        case .single(_, let name):
            return String(localized: "书源: \(name)")
        case .type(let type):
            return type.title
        }
    }

    var shortTitle: String {
        switch self {
        case .all:
            return String(localized: "全部")
        case .group(let name):
            return name
        case .single(_, let name):
            return name
        case .type(let type):
            switch type {
            case .all: return String(localized: "全部")
            case .text: return String(localized: "文本")
            case .comic: return String(localized: "漫画")
            case .audio: return String(localized: "音频")
            case .video: return String(localized: "视频")
            }
        }
    }

    var isSingleSource: Bool {
        if case .single = self { return true }
        return false
    }

    var singleSourceID: String? {
        if case .single(let sourceID, _) = self { return sourceID }
        return nil
    }

    var singleSourceName: String? {
        if case .single(_, let sourceName) = self { return sourceName }
        return nil
    }
}

enum SourceOperationStatus: Hashable, Codable, Sendable {
    case running
    case success(elapsedMs: Int, resultCount: Int)
    case empty(elapsedMs: Int)
    case networkError(message: String)
    case ruleError(message: String)
    case requiresAuthOrVerification(message: String)
    case requiresPayment(message: String)

    var isSuccess: Bool {
        if case .success = self { return true }
        return false
    }

    var isEmpty: Bool {
        if case .empty = self { return true }
        return false
    }

    var isRunning: Bool {
        if case .running = self { return true }
        return false
    }

    var canRetry: Bool {
        switch self {
        case .networkError, .empty:
            return true
        default:
            return false
        }
    }

    /// 需要登录/验证：点按优先走登录流程（无登录入口时回落诊断），
    /// 而不是普通重试——未登录时重试必然再失败。
    var requiresAuth: Bool {
        if case .requiresAuthOrVerification = self { return true }
        return false
    }

    var title: String {
        switch self {
        case .running:
            return String(localized: "搜索中…")
        case .success(_, let count):
            return String(localized: "\(count)条结果")
        case .empty:
            return String(localized: "无结果")
        case .networkError:
            return String(localized: "网络异常")
        case .ruleError:
            return String(localized: "解析异常")
        case .requiresAuthOrVerification:
            return String(localized: "需要验证")
        case .requiresPayment:
            return String(localized: "需付费")
        }
    }

    static func classify(report: SourceRunReport, resultCount: Int) -> SourceOperationStatus {
        if report.success {
            if resultCount > 0 {
                return .success(elapsedMs: report.elapsedMs, resultCount: resultCount)
            } else {
                return .empty(elapsedMs: report.elapsedMs)
            }
        }
        let msg = (report.message ?? "").lowercased()
        // 请求成功、只是列表里一本也没有（`SearchSchedulingPolicy.taggedFailureMessage`）：
        // 和「成功但 0 条」一样算正常结束，不要显示成规则错误。
        if msg.hasPrefix("[empty]") {
            return .empty(elapsedMs: report.elapsedMs)
        }
        let authHints = [
            "需要登录", "登录后", "请登录", "验证码", "captcha", "cloudflare",
            "challenge", "blocked", "http 403", "http 429", "forbidden", "access denied"
        ]
        if authHints.contains(where: { msg.contains($0) }) {
            return .requiresAuthOrVerification(message: report.message ?? String(localized: "需要登录或安全验证"))
        }
        let payHints = ["付费", "购买", "payaction", "vip"]
        if payHints.contains(where: { msg.contains($0) }) {
            return .requiresPayment(message: report.message ?? String(localized: "需要购买或付费访问"))
        }
        let netHints = [
            "timeout", "timed out", "timedout", "network", "offline",
            "connection refused", "not connected", "hostname", "ssl",
            "502", "503", "504", "could not connect"
        ]
        if netHints.contains(where: { msg.contains($0) }) {
            return .networkError(message: report.message ?? "网络连接超时或失败")
        }
        return .ruleError(message: report.message ?? "书源规则解析错误")
    }
}

struct SearchSessionViewState: Equatable, Sendable {
    var query: String = ""
    var page: Int = 1
    var scope: SearchScope = .all
    var resultFilter: SearchResultFilterMode = .noFilter
    var runID: String = ""
    var isPaused: Bool = false
    var perSourceStates: [String: SourceOperationStatus] = [:]
    var results: [SearchBookItem] = []
    var deduplicatedOriginSummary: [String: Int] = [:]
    var hasMore: Bool = false
}
