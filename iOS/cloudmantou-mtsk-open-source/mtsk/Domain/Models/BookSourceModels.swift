//
//  BookSourceModels.swift
//  mtsk
//
//  Created by Codex on 2026/3/19.
//

import Foundation

indirect enum SourceScalar: Codable, Hashable, Sendable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case array([SourceScalar])
    case object([String: SourceScalar])
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode(Int.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode([SourceScalar].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: SourceScalar].self) {
            self = .object(value)
        } else if container.decodeNil() {
            self = .null
        } else {
            throw DecodingError.typeMismatch(
                SourceScalar.self,
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Unsupported scalar value")
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value):
            try container.encode(value)
        case .int(let value):
            try container.encode(value)
        case .double(let value):
            try container.encode(value)
        case .bool(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        case .null:
            try container.encodeNil()
        }
    }

    var stringValue: String {
        switch self {
        case .string(let value):
            return value
        case .int(let value):
            return String(value)
        case .double(let value):
            if value == floor(value), let integer = Int(exactly: value) { return String(integer) }
            return String(value)
        case .bool(let value):
            return value ? "true" : "false"
        case .array(let values):
            return jsonString(from: values.map(\.anyValue)) ?? ""
        case .object(let dict):
            return jsonString(from: dict.mapValues(\.anyValue)) ?? ""
        case .null:
            return ""
        }
    }

    var intValue: Int? {
        switch self {
        case .int(let value):
            return value
        case .double(let value):
            // 书源数值不可信：NaN、无穷或超出 Int 的值按无效处理，不崩溃。
            guard value.isFinite, abs(value) < 9.0e18 else { return nil }
            return Int(value)
        case .string(let value):
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let int = Int(trimmed) {
                return int
            }
            if trimmed == "true" {
                return 1
            }
            if trimmed == "false" {
                return 0
            }
            return nil
        case .bool(let value):
            return value ? 1 : 0
        case .array, .object, .null:
            return nil
        }
    }

    var anyValue: Any {
        switch self {
        case .string(let value):
            return value
        case .int(let value):
            return value
        case .double(let value):
            return value
        case .bool(let value):
            return value
        case .array(let values):
            return values.map(\.anyValue)
        case .object(let dict):
            return dict.mapValues(\.anyValue)
        case .null:
            return NSNull()
        }
    }

    private func jsonString(from value: Any) -> String? {
        guard let data = JSONSafeValue.data(from: value, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        return text
    }
}

struct BookSource: Codable, Hashable {
    let sourceName: String
    let sourceUrl: String
    let sourceGroup: String?
    let sourceType: String
    let enable: Int
    let weight: String
    let miniAppVersion: String?
    let lastModifyTime: String?
    let httpHeaders: [String: String]?
    let searchBook: SourceAction
    let bookDetail: SourceAction
    let chapterList: SourceAction
    let chapterContent: SourceAction
    let bookWorld: [String: SourceAction]?
    let legadoSource: LegadoBookSource?
    let loginUrl: String?

    private enum CodingKeys: String, CodingKey {
        case sourceName
        case sourceUrl
        case sourceGroup
        case bookSourceGroup
        case sourceType
        case enable
        case weight
        case miniAppVersion
        case lastModifyTime
        case httpHeaders
        case searchBook
        case bookDetail
        case chapterList
        case chapterContent
        case bookWorld
        case legadoSource
        case loginUrl
    }

    init(
        sourceName: String,
        sourceUrl: String,
        sourceGroup: String? = nil,
        sourceType: String,
        enable: Int,
        weight: String,
        miniAppVersion: String?,
        lastModifyTime: String?,
        httpHeaders: [String: String]?,
        searchBook: SourceAction,
        bookDetail: SourceAction,
        chapterList: SourceAction,
        chapterContent: SourceAction,
        bookWorld: [String: SourceAction]?,
        legadoSource: LegadoBookSource? = nil,
        loginUrl: String? = nil
    ) {
        self.sourceName = sourceName
        self.sourceUrl = sourceUrl
        self.sourceGroup = sourceGroup
        self.sourceType = sourceType
        self.enable = enable
        self.weight = weight
        self.miniAppVersion = miniAppVersion
        self.lastModifyTime = lastModifyTime
        self.httpHeaders = httpHeaders
        self.searchBook = searchBook
        self.bookDetail = bookDetail
        self.chapterList = chapterList
        self.chapterContent = chapterContent
        self.bookWorld = bookWorld
        self.legadoSource = legadoSource
        let trimmedLoginUrl = loginUrl?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.loginUrl = trimmedLoginUrl?.isEmpty == false ? trimmedLoginUrl : nil
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sourceName = try container.decode(String.self, forKey: .sourceName)
        sourceUrl = try container.decode(String.self, forKey: .sourceUrl)
        let decodedLegadoSource = try container.decodeIfPresent(LegadoBookSource.self, forKey: .legadoSource)
        let decodedSourceGroup = try container.decodeIfPresent(String.self, forKey: .sourceGroup)
        let decodedBookSourceGroup = try container.decodeIfPresent(String.self, forKey: .bookSourceGroup)
        sourceGroup = decodedSourceGroup ?? decodedBookSourceGroup ?? decodedLegadoSource?.bookSourceGroup
        sourceType = try container.decodeIfPresent(String.self, forKey: .sourceType) ?? "text"
        enable = try container.decodeIfPresent(SourceScalar.self, forKey: .enable)?.intValue ?? 1
        weight = try container.decode(SourceScalar.self, forKey: .weight).stringValue
        miniAppVersion = try container.decodeIfPresent(String.self, forKey: .miniAppVersion)
        lastModifyTime = try container.decodeIfPresent(SourceScalar.self, forKey: .lastModifyTime)?.stringValue
        if let directHeaders = try? container.decodeIfPresent([String: String].self, forKey: .httpHeaders) {
            httpHeaders = directHeaders
        } else if let flexibleHeaders = try? container.decodeIfPresent([String: SourceScalar].self, forKey: .httpHeaders) {
            httpHeaders = flexibleHeaders.mapValues(\.stringValue)
        } else {
            httpHeaders = nil
        }
        searchBook = try container.decode(SourceAction.self, forKey: .searchBook)
        bookDetail = try container.decode(SourceAction.self, forKey: .bookDetail)
        chapterList = try container.decode(SourceAction.self, forKey: .chapterList)
        chapterContent = try container.decode(SourceAction.self, forKey: .chapterContent)
        bookWorld = try container.decodeIfPresent([String: SourceAction].self, forKey: .bookWorld)
        legadoSource = decodedLegadoSource
        if let rawLoginScalar = try? container.decodeIfPresent(SourceScalar.self, forKey: .loginUrl),
           rawLoginScalar != .null {
            let trimmed = rawLoginScalar.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            loginUrl = trimmed.isEmpty ? nil : trimmed
        } else {
            loginUrl = nil
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sourceName, forKey: .sourceName)
        try container.encode(sourceUrl, forKey: .sourceUrl)
        try container.encodeIfPresent(sourceGroup, forKey: .sourceGroup)
        try container.encode(sourceType, forKey: .sourceType)
        try container.encode(enable, forKey: .enable)
        try container.encode(weight, forKey: .weight)
        try container.encodeIfPresent(miniAppVersion, forKey: .miniAppVersion)
        try container.encodeIfPresent(lastModifyTime, forKey: .lastModifyTime)
        try container.encodeIfPresent(httpHeaders, forKey: .httpHeaders)
        try container.encode(searchBook, forKey: .searchBook)
        try container.encode(bookDetail, forKey: .bookDetail)
        try container.encode(chapterList, forKey: .chapterList)
        try container.encode(chapterContent, forKey: .chapterContent)
        try container.encodeIfPresent(bookWorld, forKey: .bookWorld)
        try container.encodeIfPresent(legadoSource, forKey: .legadoSource)
        try container.encodeIfPresent(loginUrl, forKey: .loginUrl)
    }
}

struct SourceAction: Codable, Hashable {
    let actionID: String
    let parserID: String
    private let legacyJavaScriptFields: [String: SourceScalar]?
    private let configMarker: SourceScalar?
    let host: String?
    let httpHeaders: [String: String]?
    var validConfig: String? { configMarker == .null ? nil : configMarker?.stringValue }
    let success: String?
    let responseFormatType: String
    let responseDecryptType: String?
    let jsParser: String?
    let requestInfo: String
    let list: String?
    let bookName: String?
    let title: String?
    let detailUrl: String?
    let url: String?
    let author: String?
    let cover: String?
    let desc: String?
    let cat: String?
    let status: String?
    let lastChapterTitle: String?
    let updateTime: String?
    let chapterListUrl: String?
    let content: String?
    let nextPageUrl: String?
    let moreKeys: [String: SourceScalar]?

    var fieldMappings: [String: String] {
        [
            "list": list,
            "bookName": bookName,
            "title": title,
            "detailUrl": detailUrl,
            "url": url,
            "author": author,
            "cover": cover,
            "desc": desc,
            "cat": cat,
            "status": status,
            "lastChapterTitle": lastChapterTitle,
            "updateTime": updateTime,
            "chapterListUrl": chapterListUrl,
            "content": content,
            "nextPageUrl": nextPageUrl
        ]
        .compactMapValues { $0 }
    }

    private enum CodingKeys: String, CodingKey {
        case actionID
        case parserID
        case host
        case httpHeaders
        case validConfig
        case success
        case ruleSuccess
        case responseFormatType
        case responseDecryptType
        case jsParser
        case jsParserUpper = "JSParser"
        case requestJavascript
        case requestFunction
        case responseJavascript
        case responseFunction
        case requestInfo
        case list
        case bookName
        case title
        case detailUrl
        case url
        case author
        case cover
        case desc
        case cat
        case status
        case lastChapterTitle
        case updateTime
        case chapterListUrl
        case content
        case nextPageUrl
        case moreKeys
    }

    private static let legacyKeys: [CodingKeys] = [
        .requestFunction, .requestJavascript, .responseFunction, .responseJavascript
    ]

    /// 仅供恢复旧备份时核对当时保存过的字段。正常导入和数据库读取保留完整的旧式 JS 配置。
    static let previousBackupProjection = CodingUserInfoKey(rawValue: "mtsk.previousSourceActionBackupProjection")!

    func legacyJavaScriptAction(_ id: XBSActionID) -> XBSActionConfig? {
        legacyJavaScriptFields.map { XBSActionConfig(actionID: id, raw: $0) }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        actionID = try container.decodeIfPresent(String.self, forKey: .actionID) ?? ""
        parserID = try container.decodeIfPresent(String.self, forKey: .parserID) ?? "DOM"
        host = try container.decodeIfPresent(String.self, forKey: .host)
        if let directHeaders = try? container.decodeIfPresent([String: String].self, forKey: .httpHeaders) {
            httpHeaders = directHeaders
        } else if let flexibleHeaders = try? container.decodeIfPresent([String: SourceScalar].self, forKey: .httpHeaders) {
            httpHeaders = flexibleHeaders.mapValues(\.stringValue)
        } else {
            httpHeaders = nil
        }
        let previousProjection = decoder.userInfo[Self.previousBackupProjection] as? Bool == true
        if previousProjection {
            configMarker = try container.decodeIfPresent(String.self, forKey: .validConfig).map(SourceScalar.string)
        } else {
            configMarker = container.contains(.validConfig) ? try container.decode(SourceScalar.self, forKey: .validConfig) : nil
        }
        if parserID == "JS" {
            var fields: [String: SourceScalar] = ["parserID": .string(parserID)]
            fields["validConfig"] = configMarker
            if !previousProjection {
                for key in Self.legacyKeys where container.contains(key) {
                    fields[key.rawValue] = try container.decode(SourceScalar.self, forKey: key)
                }
            }
            legacyJavaScriptFields = fields
        } else {
            legacyJavaScriptFields = nil
        }
        success = try container.decodeIfPresent(String.self, forKey: .success)
            ?? (try? container.decodeIfPresent(String.self, forKey: .ruleSuccess))
        let decodedResponseType = try container.decodeIfPresent(String.self, forKey: .responseFormatType)
        if let decodedResponseType,
           decodedResponseType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
            responseFormatType = decodedResponseType
        } else {
            // 2.56.1 兼容：空值表示“普通字符串”，不能在解码阶段强行改为 html。
            responseFormatType = ""
        }
        responseDecryptType = try container.decodeIfPresent(String.self, forKey: .responseDecryptType)
        let parserFromLower = try? container.decodeIfPresent(String.self, forKey: .jsParser)
        let parserFromUpper = try? container.decodeIfPresent(String.self, forKey: .jsParserUpper)
        let parserFromResponseJavascript = try? container.decodeIfPresent(String.self, forKey: .responseJavascript)
        let parserFromResponseFunction = try? container.decodeIfPresent(String.self, forKey: .responseFunction)
        jsParser = parserFromLower
            ?? parserFromUpper
            ?? parserFromResponseJavascript
            ?? parserFromResponseFunction
        requestInfo = try container.decodeIfPresent(String.self, forKey: .requestInfo) ?? ""
        list = try container.decodeIfPresent(String.self, forKey: .list)
        bookName = try container.decodeIfPresent(String.self, forKey: .bookName)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        detailUrl = try container.decodeIfPresent(String.self, forKey: .detailUrl)
        url = try container.decodeIfPresent(String.self, forKey: .url)
        author = try container.decodeIfPresent(String.self, forKey: .author)
        cover = try container.decodeIfPresent(String.self, forKey: .cover)
        desc = try container.decodeIfPresent(String.self, forKey: .desc)
        cat = try container.decodeIfPresent(String.self, forKey: .cat)
        status = try container.decodeIfPresent(String.self, forKey: .status)
        lastChapterTitle = try container.decodeIfPresent(String.self, forKey: .lastChapterTitle)
        updateTime = try container.decodeIfPresent(String.self, forKey: .updateTime)
        chapterListUrl = try container.decodeIfPresent(String.self, forKey: .chapterListUrl)
        content = try container.decodeIfPresent(String.self, forKey: .content)
        nextPageUrl = try container.decodeIfPresent(String.self, forKey: .nextPageUrl)
        moreKeys = try container.decodeIfPresent([String: SourceScalar].self, forKey: .moreKeys)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(actionID, forKey: .actionID)
        try container.encode(parserID, forKey: .parserID)
        try container.encodeIfPresent(host, forKey: .host)
        try container.encodeIfPresent(httpHeaders, forKey: .httpHeaders)
        try container.encodeIfPresent(configMarker, forKey: .validConfig)
        if let legacyJavaScriptFields {
            for key in Self.legacyKeys {
                try container.encodeIfPresent(legacyJavaScriptFields[key.rawValue], forKey: key)
            }
        }
        try container.encodeIfPresent(success, forKey: .success)
        try container.encode(responseFormatType, forKey: .responseFormatType)
        try container.encodeIfPresent(responseDecryptType, forKey: .responseDecryptType)
        try container.encodeIfPresent(jsParser, forKey: .jsParser)
        try container.encode(requestInfo, forKey: .requestInfo)
        try container.encodeIfPresent(list, forKey: .list)
        try container.encodeIfPresent(bookName, forKey: .bookName)
        try container.encodeIfPresent(title, forKey: .title)
        try container.encodeIfPresent(detailUrl, forKey: .detailUrl)
        try container.encodeIfPresent(url, forKey: .url)
        try container.encodeIfPresent(author, forKey: .author)
        try container.encodeIfPresent(cover, forKey: .cover)
        try container.encodeIfPresent(desc, forKey: .desc)
        try container.encodeIfPresent(cat, forKey: .cat)
        try container.encodeIfPresent(status, forKey: .status)
        try container.encodeIfPresent(lastChapterTitle, forKey: .lastChapterTitle)
        try container.encodeIfPresent(updateTime, forKey: .updateTime)
        try container.encodeIfPresent(chapterListUrl, forKey: .chapterListUrl)
        try container.encodeIfPresent(content, forKey: .content)
        try container.encodeIfPresent(nextPageUrl, forKey: .nextPageUrl)
        try container.encodeIfPresent(moreKeys, forKey: .moreKeys)
    }

    init(
        actionID: String,
        parserID: String,
        host: String?,
        httpHeaders: [String: String]?,
        validConfig: String?,
        success: String? = nil,
        responseFormatType: String,
        responseDecryptType: String?,
        jsParser: String?,
        requestInfo: String,
        list: String?,
        bookName: String?,
        title: String?,
        detailUrl: String?,
        url: String?,
        author: String?,
        cover: String?,
        desc: String?,
        cat: String?,
        status: String?,
        lastChapterTitle: String?,
        updateTime: String?,
        chapterListUrl: String?,
        content: String?,
        nextPageUrl: String?,
        moreKeys: [String: SourceScalar]?
    ) {
        self.actionID = actionID
        self.parserID = parserID
        if parserID == "JS" {
            var fields: [String: SourceScalar] = ["parserID": .string(parserID)]
            fields["validConfig"] = validConfig.map(SourceScalar.string)
            legacyJavaScriptFields = fields
        } else {
            legacyJavaScriptFields = nil
        }
        self.host = host
        self.httpHeaders = httpHeaders
        self.configMarker = validConfig.map(SourceScalar.string)
        self.success = success
        self.responseFormatType = responseFormatType
        self.responseDecryptType = responseDecryptType
        self.jsParser = jsParser
        self.requestInfo = requestInfo
        self.list = list
        self.bookName = bookName
        self.title = title
        self.detailUrl = detailUrl
        self.url = url
        self.author = author
        self.cover = cover
        self.desc = desc
        self.cat = cat
        self.status = status
        self.lastChapterTitle = lastChapterTitle
        self.updateTime = updateTime
        self.chapterListUrl = chapterListUrl
        self.content = content
        self.nextPageUrl = nextPageUrl
        self.moreKeys = moreKeys
    }
}

struct NormalizedBookSource: Codable, Identifiable, Hashable, Sendable {
    var id: String { alias }

    let alias: String
    let sourceName: String
    let sourceUrl: String
    let sourceType: String
    let isEnabled: Bool
    let weight: Int
    let miniAppVersion: String?
    let lastModifyTime: String?
    let httpHeaders: [String: String]
    let searchBook: NormalizedSourceAction
    let bookDetail: NormalizedSourceAction
    let chapterList: NormalizedSourceAction
    let chapterContent: NormalizedSourceAction
    let bookWorld: [String: NormalizedSourceAction]
    let ruleEngine: String?
    let legadoSource: LegadoBookSource?

    init(
        alias: String,
        sourceName: String,
        sourceUrl: String,
        sourceType: String,
        isEnabled: Bool,
        weight: Int,
        miniAppVersion: String?,
        lastModifyTime: String?,
        httpHeaders: [String: String],
        searchBook: NormalizedSourceAction,
        bookDetail: NormalizedSourceAction,
        chapterList: NormalizedSourceAction,
        chapterContent: NormalizedSourceAction,
        bookWorld: [String: NormalizedSourceAction],
        ruleEngine: String? = nil,
        legadoSource: LegadoBookSource? = nil
    ) {
        self.alias = alias
        self.sourceName = sourceName
        self.sourceUrl = sourceUrl
        self.sourceType = sourceType
        self.isEnabled = isEnabled
        self.weight = weight
        self.miniAppVersion = miniAppVersion
        self.lastModifyTime = lastModifyTime
        self.httpHeaders = httpHeaders
        self.searchBook = searchBook
        self.bookDetail = bookDetail
        self.chapterList = chapterList
        self.chapterContent = chapterContent
        self.bookWorld = bookWorld
        self.ruleEngine = ruleEngine
        self.legadoSource = legadoSource
    }

    /// Rebuilds with an explicit enabled flag (see `BookSource.withEnabled`).
    func withEnabled(_ enabled: Bool) -> NormalizedBookSource {
        NormalizedBookSource(
            alias: alias,
            sourceName: sourceName,
            sourceUrl: sourceUrl,
            sourceType: sourceType,
            isEnabled: enabled,
            weight: weight,
            miniAppVersion: miniAppVersion,
            lastModifyTime: lastModifyTime,
            httpHeaders: httpHeaders,
            searchBook: searchBook,
            bookDetail: bookDetail,
            chapterList: chapterList,
            chapterContent: chapterContent,
            bookWorld: bookWorld,
            ruleEngine: ruleEngine,
            legadoSource: legadoSource
        )
    }
}

struct NormalizedSourceAction: Codable, Hashable, Sendable {
    let actionID: String
    let parserID: String
    let host: String
    let httpHeaders: [String: String]
    let validConfig: String?
    let success: String?
    let responseFormatType: String
    let responseDecryptType: String?
    let jsParser: String?
    let requestInfo: String
    let list: String?
    let bookName: String?
    let title: String?
    let detailUrl: String?
    let url: String?
    let author: String?
    let cover: String?
    let desc: String?
    let cat: String?
    let status: String?
    let lastChapterTitle: String?
    let updateTime: String?
    let chapterListUrl: String?
    let content: String?
    let nextPageUrl: String?
    let moreKeys: [String: String]

    private enum CodingKeys: String, CodingKey {
        case actionID
        case parserID
        case host
        case httpHeaders
        case validConfig
        case success
        case responseFormatType
        case responseDecryptType
        case jsParser
        case requestInfo
        case list
        case bookName
        case title
        case detailUrl
        case url
        case author
        case cover
        case desc
        case cat
        case status
        case lastChapterTitle
        case updateTime
        case chapterListUrl
        case content
        case nextPageUrl
        case moreKeys
    }

    init(
        actionID: String,
        parserID: String,
        host: String,
        httpHeaders: [String: String],
        validConfig: String?,
        success: String? = nil,
        responseFormatType: String,
        responseDecryptType: String?,
        jsParser: String?,
        requestInfo: String,
        list: String?,
        bookName: String?,
        title: String?,
        detailUrl: String?,
        url: String?,
        author: String?,
        cover: String?,
        desc: String?,
        cat: String?,
        status: String?,
        lastChapterTitle: String?,
        updateTime: String?,
        chapterListUrl: String?,
        content: String?,
        nextPageUrl: String?,
        moreKeys: [String: String]
    ) {
        self.actionID = actionID
        self.parserID = parserID
        self.host = host
        self.httpHeaders = httpHeaders
        self.validConfig = validConfig
        self.success = success
        self.responseFormatType = responseFormatType
        self.responseDecryptType = responseDecryptType
        self.jsParser = jsParser
        self.requestInfo = requestInfo
        self.list = list
        self.bookName = bookName
        self.title = title
        self.detailUrl = detailUrl
        self.url = url
        self.author = author
        self.cover = cover
        self.desc = desc
        self.cat = cat
        self.status = status
        self.lastChapterTitle = lastChapterTitle
        self.updateTime = updateTime
        self.chapterListUrl = chapterListUrl
        self.content = content
        self.nextPageUrl = nextPageUrl
        self.moreKeys = moreKeys
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        actionID = try container.decode(String.self, forKey: .actionID)
        parserID = try container.decode(String.self, forKey: .parserID)
        host = try container.decode(String.self, forKey: .host)
        httpHeaders = try container.decodeIfPresent([String: String].self, forKey: .httpHeaders) ?? [:]
        validConfig = try container.decodeIfPresent(SourceScalar.self, forKey: .validConfig)?.stringValue
        success = try container.decodeIfPresent(String.self, forKey: .success)
        responseFormatType = try container.decode(String.self, forKey: .responseFormatType)
        responseDecryptType = try container.decodeIfPresent(String.self, forKey: .responseDecryptType)
        jsParser = try container.decodeIfPresent(String.self, forKey: .jsParser)
        requestInfo = try container.decodeIfPresent(String.self, forKey: .requestInfo) ?? ""
        list = try container.decodeIfPresent(String.self, forKey: .list)
        bookName = try container.decodeIfPresent(String.self, forKey: .bookName)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        detailUrl = try container.decodeIfPresent(String.self, forKey: .detailUrl)
        url = try container.decodeIfPresent(String.self, forKey: .url)
        author = try container.decodeIfPresent(String.self, forKey: .author)
        cover = try container.decodeIfPresent(String.self, forKey: .cover)
        desc = try container.decodeIfPresent(String.self, forKey: .desc)
        cat = try container.decodeIfPresent(String.self, forKey: .cat)
        status = try container.decodeIfPresent(String.self, forKey: .status)
        lastChapterTitle = try container.decodeIfPresent(String.self, forKey: .lastChapterTitle)
        updateTime = try container.decodeIfPresent(String.self, forKey: .updateTime)
        chapterListUrl = try container.decodeIfPresent(String.self, forKey: .chapterListUrl)
        content = try container.decodeIfPresent(String.self, forKey: .content)
        nextPageUrl = try container.decodeIfPresent(String.self, forKey: .nextPageUrl)
        moreKeys = try container.decodeIfPresent([String: String].self, forKey: .moreKeys) ?? [:]
    }

    var fieldMappings: [String: String] {
        [
            "list": list,
            "bookName": bookName,
            "title": title,
            "detailUrl": detailUrl,
            "url": url,
            "author": author,
            "cover": cover,
            "desc": desc,
            "cat": cat,
            "status": status,
            "lastChapterTitle": lastChapterTitle,
            "updateTime": updateTime,
            "chapterListUrl": chapterListUrl,
            "content": content,
            "nextPageUrl": nextPageUrl
        ]
        .compactMapValues { $0 }
    }
}

struct StoredSource: Identifiable, Codable, Hashable, Sendable {
    var id: String { alias }
    var bookSourceUrl: String { source.sourceUrl }

    let alias: String
    let rawJSON: String
    let importedAt: Date
    let updatedAt: Date
    let source: BookSource
    let normalized: NormalizedBookSource

    /// 只比身份与版本：alias、两个时间戳、启用状态、rawJSON 的字节。
    ///
    /// 合成的 `==` 会逐字段比完整的解码模型（BookSource、NormalizedBookSource 与全部规则）。iOS 15 的
    /// `JSONDecoder` 建在 `NSJSONSerialization` 上，解出来的字符串是桥接的 NSString，比较时逐字符走
    /// `CFStringGetCharacterAtIndex`：SwiftUI 比较切换书源页的书源列表（668 个），iPhone SE 上主线程卡 10 秒
    /// （卡顿时抓到的栈：AttributeGraph → Array.== → StoredSource.__derived_struct_equals → _foreignIndex）。
    /// iOS 17 起的 JSONDecoder 产出原生字符串，模拟器上同样的比较只要 30 毫秒，所以只在老系统真机上卡。
    ///
    /// 一行书源完全由 alias、raw_json、normalized_json、created_at、updated_at、enable 决定，
    /// 而写 raw_json、normalized_json、enable 时都会刷新 updated_at（`SQLiteSourceRepository`），这几项相同即两者相同。
    static func == (lhs: StoredSource, rhs: StoredSource) -> Bool {
        lhs.updatedAt == rhs.updatedAt
            && lhs.importedAt == rhs.importedAt
            && lhs.normalized.isEnabled == rhs.normalized.isEnabled
            && sameUTF8Bytes(lhs.alias, rhs.alias)
            && sameUTF8Bytes(lhs.rawJSON, rhs.rawJSON)
    }

    /// 与 `==` 一致：相等的两者 alias 与 updatedAt 必然相同。
    func hash(into hasher: inout Hasher) {
        hasher.combine(alias)
        hasher.combine(updatedAt)
    }

    /// 整块 memcmp。数据库读出来的 rawJSON 是原生 UTF-8 字符串；`withUTF8` 遇到桥接字符串会先转成连续存储。
    /// 不用 `utf8.elementsEqual`：逐字节迭代，86 个源的 JSON 在 SE 的 Debug 构建上要 1.3 秒。
    static func sameUTF8Bytes(_ lhs: String, _ rhs: String) -> Bool {
        var lhs = lhs
        var rhs = rhs
        return lhs.withUTF8 { left in
            rhs.withUTF8 { right in
                left.count == right.count
                    && (left.count == 0 || memcmp(left.baseAddress!, right.baseAddress!, left.count) == 0)
            }
        }
    }
}

extension BookSource {
    func withSourceGroup(_ sourceGroup: String?) -> BookSource {
        BookSource(
            sourceName: sourceName,
            sourceUrl: sourceUrl,
            sourceGroup: sourceGroup,
            sourceType: sourceType,
            enable: enable,
            weight: weight,
            miniAppVersion: miniAppVersion,
            lastModifyTime: lastModifyTime,
            httpHeaders: httpHeaders,
            searchBook: searchBook,
            bookDetail: bookDetail,
            chapterList: chapterList,
            chapterContent: chapterContent,
            bookWorld: bookWorld,
            legadoSource: legadoSource,
            loginUrl: loginUrl
        )
    }

    /// Rebuilds with an explicit enabled flag. Used by the repository to
    /// overlay the authoritative database `enable` column: raw/normalized
    /// JSON may predate the last enable change and must never win.
    func withEnabled(_ enabled: Bool) -> BookSource {
        BookSource(
            sourceName: sourceName,
            sourceUrl: sourceUrl,
            sourceGroup: sourceGroup,
            sourceType: sourceType,
            enable: enabled ? 1 : 0,
            weight: weight,
            miniAppVersion: miniAppVersion,
            lastModifyTime: lastModifyTime,
            httpHeaders: httpHeaders,
            searchBook: searchBook,
            bookDetail: bookDetail,
            chapterList: chapterList,
            chapterContent: chapterContent,
            bookWorld: bookWorld,
            legadoSource: legadoSource,
            loginUrl: loginUrl
        )
    }
}

extension StoredSource {
    func withSourceGroup(_ sourceGroup: String?) -> StoredSource {
        StoredSource(
            alias: alias,
            rawJSON: "",
            importedAt: importedAt,
            updatedAt: Date(),
            source: source.withSourceGroup(sourceGroup),
            normalized: normalized
        )
    }
}
