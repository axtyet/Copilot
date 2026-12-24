//
//  ReaderError.swift
//  mtsk
//
//  Created by Codex on 2026/3/19.
//

import Foundation

enum ReaderError: LocalizedError {
    case invalidJSON
    case invalidXBS
    case invalidSource(String)
    case unsupportedScheme(String)
    case invalidRequestInfo
    case javaScriptExecutionFailed(String)
    case networkFailure(String)
    case parserFailure(String)
    case jsTimeout(String)
    /// JS 共享域锁等待预算耗尽：调用方不等了，本次执行被放弃且从未开始。
    /// 与 jsTimeout 的区别：jsTimeout 是“调用方超时、执行可能仍在跑”；
    /// realmBusy 是“等待锁超时、执行从未开始、无堆积”。
    case realmBusy(String)
    case emptySearchKeyword
    case sourceNotFound(String)
    case missingField(String)
    case sourceBlocked(String)
    case sourceAccessDenied(SourceAccessFailure)
    case webViewUnavailable
    case storageFailure(String)

    var failureReason: String? {
        guard case .sourceAccessDenied(let failure) = self else { return nil }
        return failure.xbsConfigError
    }

    var recoverySuggestion: String? {
        guard case .sourceAccessDenied(let failure) = self, failure.xbsRefusalFormat != nil else { return nil }
        return failure.message
    }

    var errorDescription: String? {
        switch self {
        case .invalidJSON:
            return "书源 JSON 不是合法格式。"
        case .invalidXBS:
            return "XBS 书源无法解码。"
        case .invalidSource(let message):
            return "书源不合法：\(message)"
        case .unsupportedScheme(let scheme):
            return "当前构建不允许使用 \(scheme) 书源。"
        case .invalidRequestInfo:
            return "requestInfo 无法构造请求。"
        case .javaScriptExecutionFailed(let message):
            return "脚本执行失败：\(message)"
        case .networkFailure(let message):
            return "网络请求失败：\(message)"
        case .parserFailure(let message):
            return "解析失败：\(message)"
        case .jsTimeout(let message):
            return "书源脚本执行超时：\(message)。可尝试换源或禁用该书源。"
        case .realmBusy(let message):
            return "书源脚本等待执行超时：\(message)。未堆积新的执行，可稍后重试或更换书源。"
        case .emptySearchKeyword:
            return "请输入小说名。"
        case .sourceNotFound(let sourceID):
            return "未找到书源：\(sourceID)"
        case .missingField(let name):
            return "缺少必要字段：\(name)"
        case .sourceBlocked(let message):
            return "书源需要处理：\(message)"
        case .sourceAccessDenied(let failure):
            return failure.xbsRefusalFormat?.renderedText ?? failure.message
        case .webViewUnavailable:
            return "当前环境暂时无法启动 WebView 任务。"
        case .storageFailure(let message):
            return "数据存储失败：\(message)"
        }
    }
}
