//
//  SourceNormalizer.swift
//  mtsk
//
//  Created by Codex on 2026/3/19.
//

import Foundation

struct SourceNormalizer {
    func normalize(alias: String, source: BookSource) -> NormalizedBookSource {
        let headers = source.httpHeaders ?? [:]
        let normalizedSearch = normalize(action: source.searchBook, fallbackHost: source.sourceUrl)
        let normalizedBookWorld = normalizeBookWorld(source.bookWorld, searchTemplate: source.searchBook, fallbackHost: source.sourceUrl)

        return NormalizedBookSource(
            alias: alias,
            sourceName: source.sourceName,
            sourceUrl: source.sourceUrl,
            sourceType: normalizeSourceType(source.sourceType),
            isEnabled: source.enable == 1,
            weight: Int(source.weight) ?? 0,
            miniAppVersion: source.miniAppVersion,
            lastModifyTime: source.lastModifyTime,
            httpHeaders: headers,
            searchBook: normalizedSearch,
            bookDetail: normalize(action: source.bookDetail, fallbackHost: source.sourceUrl),
            chapterList: normalize(action: source.chapterList, fallbackHost: source.sourceUrl),
            chapterContent: normalize(action: source.chapterContent, fallbackHost: source.sourceUrl),
            bookWorld: normalizedBookWorld,
            ruleEngine: source.legadoSource == nil ? "xiangse-adapter" : "legado",
            legadoSource: source.legadoSource
        )
    }

    private func normalizeBookWorld(
        _ bookWorld: [String: SourceAction]?,
        searchTemplate: SourceAction,
        fallbackHost: String
    ) -> [String: NormalizedSourceAction] {
        guard let bookWorld, !bookWorld.isEmpty else {
            return [:]
        }

        return bookWorld.mapValues { action in
            let merged = mergeBookWorldAction(action, fallback: searchTemplate)
            return normalize(action: merged, fallbackHost: fallbackHost)
        }
    }

    private func mergeBookWorldAction(_ action: SourceAction, fallback: SourceAction) -> SourceAction {
        let mergedMoreKeys = (fallback.moreKeys ?? [:]).merging(action.moreKeys ?? [:]) { _, new in new }

        return SourceAction(
            actionID: action.actionID.nonBlank ?? fallback.actionID,
            parserID: action.parserID.nonBlank ?? fallback.parserID,
            host: action.host.nonEmpty ?? fallback.host,
            httpHeaders: mergedHTTPHeaders(action: action.httpHeaders, fallback: fallback.httpHeaders),
            validConfig: action.validConfig,
            success: action.success.nonEmpty ?? fallback.success,
            responseFormatType: action.responseFormatType.nonBlank ?? fallback.responseFormatType,
            responseDecryptType: action.responseDecryptType,
            jsParser: action.jsParser.nonEmpty ?? fallback.jsParser,
            requestInfo: action.requestInfo.nonBlank ?? fallback.requestInfo,
            list: action.list.nonEmpty ?? fallback.list,
            bookName: action.bookName.nonEmpty ?? fallback.bookName,
            title: action.title.nonEmpty ?? fallback.title ?? fallback.bookName,
            detailUrl: action.detailUrl.nonEmpty ?? fallback.detailUrl ?? fallback.url,
            url: action.url.nonEmpty ?? fallback.url ?? fallback.detailUrl,
            author: action.author.nonEmpty ?? fallback.author,
            cover: action.cover.nonEmpty ?? fallback.cover,
            desc: action.desc.nonEmpty ?? fallback.desc,
            cat: action.cat.nonEmpty ?? fallback.cat,
            status: action.status.nonEmpty ?? fallback.status,
            lastChapterTitle: action.lastChapterTitle.nonEmpty ?? fallback.lastChapterTitle,
            updateTime: action.updateTime.nonEmpty ?? fallback.updateTime,
            chapterListUrl: action.chapterListUrl.nonEmpty ?? fallback.chapterListUrl,
            content: action.content.nonEmpty ?? fallback.content,
            nextPageUrl: action.nextPageUrl.nonEmpty ?? fallback.nextPageUrl,
            moreKeys: mergedMoreKeys.isEmpty ? nil : mergedMoreKeys
        )
    }

    private func normalize(action: SourceAction, fallbackHost: String) -> NormalizedSourceAction {
        NormalizedSourceAction(
            actionID: action.actionID,
            parserID: action.parserID,
            host: action.host.nonEmpty ?? fallbackHost,
            httpHeaders: action.httpHeaders ?? [:],
            validConfig: action.validConfig,
            success: action.success.nonEmpty,
            responseFormatType: normalizedResponseFormatType(action.responseFormatType),
            responseDecryptType: action.responseDecryptType,
            jsParser: action.jsParser.nonEmpty,
            requestInfo: action.requestInfo,
            list: action.list,
            bookName: action.bookName,
            title: action.title,
            detailUrl: action.detailUrl,
            url: action.url,
            author: action.author,
            cover: action.cover,
            desc: action.desc,
            cat: action.cat,
            status: action.status,
            lastChapterTitle: action.lastChapterTitle,
            updateTime: action.updateTime,
            chapterListUrl: action.chapterListUrl,
            content: action.content,
            nextPageUrl: action.nextPageUrl,
            moreKeys: (action.moreKeys ?? [:]).mapValues(\.stringValue)
        )
    }

    private func mergedHTTPHeaders(
        action: [String: String]?,
        fallback: [String: String]?
    ) -> [String: String]? {
        let merged = (fallback ?? [:]).merging(action ?? [:]) { _, new in new }
        return merged.isEmpty ? nil : merged
    }

    private func normalizedResponseFormatType(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else {
            // 2.56.1：空值是合法真值，语义为普通字符串。
            return ""
        }
        switch trimmed {
        case "2":
            return "2"
        case "base64str", "data", "xml", "json", "html", "filepath":
            return trimmed
        case "text", "string", "plain":
            return ""
        default:
            return trimmed
        }
    }

    private func normalizeSourceType(_ raw: String) -> String {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "text", "comic", "audio", "video", "file":
            // PR-1：file（下载站）必须保留语义，不得回退为 text；
            // 下游未知类型统一按 text 兼容（SiteReplicaType 默认桶行为不变）。
            return normalized
        default:
            return "text"
        }
    }
}

private extension Optional where Wrapped == String {
    var nonEmpty: String? {
        guard let value = self?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }
}

private extension String {
    var nonBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
