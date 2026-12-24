//
//  LegadoImageDecoder.swift
//  mtsk
//
//  Created by Codex on 2026/5/6.
//

import Foundation

struct LegadoImageDecoder: @unchecked Sendable {
    private let javaScriptRuntime: JSRuntime
    private let htmlXPathParser: HTMLXPathParser
    private let jsonPathParser: JSONPathParser
    private let urlNormalizer: URLNormalizer
    private let logger: AppLogger?

    init(
        javaScriptRuntime: JSRuntime,
        htmlXPathParser: HTMLXPathParser = HTMLXPathParser(),
        jsonPathParser: JSONPathParser = JSONPathParser(),
        urlNormalizer: URLNormalizer = URLNormalizer(),
        logger: AppLogger? = nil
    ) {
        self.javaScriptRuntime = javaScriptRuntime
        self.htmlXPathParser = htmlXPathParser
        self.jsonPathParser = jsonPathParser
        self.urlNormalizer = urlNormalizer
        self.logger = logger
    }

    func hasCoverDecodeScript(source: NormalizedBookSource) -> Bool {
        nonBlank(LegadoExecutionSourceFactory.make(from: source).coverDecodeJs) != nil
    }

    func coverCacheSalt(for source: NormalizedBookSource) -> String? {
        let legado = LegadoExecutionSourceFactory.make(from: source)
        guard let script = nonBlank(legado.coverDecodeJs) else { return nil }
        return cacheSalt(sourceKey: legado.bookSourceUrl, script: script)
    }

    func contentImageCacheSalt(source: LegadoBookSource, script: String?) -> String? {
        guard let script = nonBlank(script) else { return nil }
        return cacheSalt(sourceKey: source.bookSourceUrl, script: script)
    }

    func decodeCoverData(
        source: NormalizedBookSource,
        src: String,
        data: Data,
        book: [String: String] = [:]
    ) async -> Data? {
        await decodeCoverData(
            source: LegadoExecutionSourceFactory.make(from: source),
            src: src,
            data: data,
            book: book
        )
    }

    func decodeCoverData(
        source: LegadoBookSource,
        src: String,
        data: Data,
        book: [String: String] = [:]
    ) async -> Data? {
        guard let script = nonBlank(source.coverDecodeJs) else {
            return data
        }
        return await decode(
            script: script,
            source: source,
            src: src,
            data: data,
            isCover: true,
            book: book,
            chapter: [:],
            baseURL: src
        )
    }

    func decodeContentImageData(
        source: LegadoBookSource,
        script: String?,
        src: String,
        data: Data,
        book: [String: String],
        chapter: [String: String],
        baseURL: String
    ) async -> Data? {
        guard let script = nonBlank(script) else {
            return data
        }
        return await decode(
            script: script,
            source: source,
            src: src,
            data: data,
            isCover: false,
            book: book,
            chapter: chapter,
            baseURL: baseURL
        )
    }

    private func decode(
        script: String,
        source: LegadoBookSource,
        src: String,
        data: Data,
        isCover: Bool,
        book: [String: String],
        chapter: [String: String],
        baseURL: String
    ) async -> Data? {
        let analyzer = LegadoRuleAnalyzer(
            htmlXPathParser: htmlXPathParser,
            jsonPathParser: jsonPathParser,
            javaScriptRuntime: javaScriptRuntime,
            urlNormalizer: urlNormalizer
        )
        let params = LegadoRuntimeParams(
            key: nil,
            page: 1,
            baseURL: baseURL,
            book: book,
            chapter: chapter,
            filters: [:],
            source: source,
            extras: [
                "src": src,
                "isCover": isCover
            ]
        )

        do {
            let output = try analyzer.evaluateLegadoJS(
                script: script,
                result: data.map { Int($0) },
                params: params,
                executionContext: .baseSource
            )
            guard let decoded = Self.dataValue(from: output), !decoded.isEmpty else {
                await logDecodeFailure(src: src, reason: "script returned no bytes")
                return nil
            }
            return decoded
        } catch {
            await logDecodeFailure(src: src, reason: error.localizedDescription)
            return nil
        }
    }

    private func cacheSalt(sourceKey: String, script: String) -> String {
        "\(sourceKey)|\(Self.fingerprint(for: script))"
    }

    private func nonBlank(_ value: String?) -> String? {
        guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        return text
    }

    @MainActor
    private func logDecodeFailure(src: String, reason: String) {
        logger?.log(
            "[legado.imageDecode] \(src.prefix(160)) failed: \(reason)",
            category: "engine",
            storeInMemory: false
        )
    }

    static func dataValue(from value: Any?) -> Data? {
        switch value {
        case let data as Data:
            return data
        case let bytes as [UInt8]:
            return Data(bytes)
        case let array as [Any]:
            return dataFromArray(array)
        case let array as NSArray:
            return dataFromArray(array.map { $0 })
        case let dictionary as [String: Any]:
            return dataFromDictionary(dictionary)
        case let dictionary as NSDictionary:
            var object: [String: Any] = [:]
            dictionary.forEach { key, value in
                object[String(describing: key)] = value
            }
            return dataFromDictionary(object)
        case let text as String:
            return dataFromString(text)
        case let number as NSNumber:
            let byte = UInt8(truncatingIfNeeded: number.intValue)
            return Data([byte])
        default:
            return nil
        }
    }

    private static func dataFromDictionary(_ dictionary: [String: Any]) -> Data? {
        for key in ["bytes", "data", "result"] {
            if let data = dataValue(from: dictionary[key]) {
                return data
            }
        }
        for key in ["base64", "bodyBase64", "dataBase64"] {
            guard let text = dictionary[key] as? String,
                  let data = dataFromBase64String(text) else { continue }
            return data
        }
        return nil
    }

    private static func dataFromArray(_ array: [Any]) -> Data? {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(array.count)
        for value in array {
            let intValue: Int?
            switch value {
            case let number as NSNumber:
                intValue = number.intValue
            case let int as Int:
                intValue = int
            case let double as Double:
                intValue = Int(double)
            case let text as String:
                intValue = Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
            default:
                intValue = nil
            }
            guard let intValue else { return nil }
            bytes.append(UInt8(truncatingIfNeeded: intValue))
        }
        return Data(bytes)
    }

    private static func dataFromString(_ text: String) -> Data? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let parsed = dataFromJSONText(trimmed) {
            return parsed
        }
        if let base64 = dataFromBase64String(trimmed) {
            return base64
        }
        if let hex = dataFromHexString(trimmed) {
            return hex
        }
        let scalarBytes = trimmed.unicodeScalars.map(\.value)
        if scalarBytes.allSatisfy({ $0 <= UInt8.max }) {
            return Data(scalarBytes.map { UInt8($0) })
        }
        return Data(trimmed.utf8)
    }

    private static func dataFromJSONText(_ text: String) -> Data? {
        guard let jsonData = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: jsonData) else {
            return nil
        }
        return dataValue(from: object)
    }

    private static func dataFromBase64String(_ text: String) -> Data? {
        let payload: String
        if let comma = text.range(of: ","),
           text[..<comma.lowerBound].lowercased().contains(";base64") {
            payload = String(text[comma.upperBound...])
        } else {
            payload = text
        }
        let compact = payload
            .replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
        return Data(base64Encoded: compact)
    }

    private static func dataFromHexString(_ text: String) -> Data? {
        let compact = text
            .replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
            .lowercased()
        guard compact.count >= 2, compact.count.isMultiple(of: 2),
              compact.unicodeScalars.allSatisfy({
                  (48 ... 57).contains($0.value) || (97 ... 102).contains($0.value)
              }) else {
            return nil
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(compact.count / 2)
        var index = compact.startIndex
        while index < compact.endIndex {
            let next = compact.index(index, offsetBy: 2)
            guard let byte = UInt8(compact[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return Data(bytes)
    }

    private static func fingerprint(for text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        let prime: UInt64 = 0x100000001b3
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= prime
        }
        return "\(text.utf8.count)-\(String(hash, radix: 16))"
    }
}

enum LegadoExecutionSourceFactory {
    static func make(from source: NormalizedBookSource) -> LegadoBookSource {
        if let legado = source.legadoSource {
            return legado
        }
        func moreKey(_ key: String) -> String? {
            for map in [
                source.searchBook.moreKeys,
                source.bookDetail.moreKeys,
                source.chapterList.moreKeys,
                source.chapterContent.moreKeys
            ] {
                let value = map[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !value.isEmpty {
                    return value
                }
            }
            return nil
        }
        return LegadoBookSource(
            bookSourceUrl: source.sourceUrl,
            bookSourceName: source.sourceName,
            bookSourceType: .string(source.sourceType),
            bookUrlPattern: moreKey("bookUrlPattern"),
            enabled: .bool(source.isEnabled),
            enabledExplore: moreKey("enabledExplore").map(SourceScalar.string),
            concurrentRate: moreKey("concurrentRate"),
            jsLib: moreKey("jsLib"),
            header: headersJSON(source.httpHeaders),
            loginUrl: moreKey("loginUrl"),
            loginUi: moreKey("loginUi"),
            loginCheckJs: moreKey("loginCheckJs"),
            coverDecodeJs: moreKey("coverDecodeJs"),
            weight: .int(source.weight),
            exploreUrl: source.bookWorld.values.first?.requestInfo,
            ruleExplore: source.bookWorld.values.first.map {
                LegadoExploreRule(
                    bookList: $0.list,
                    name: $0.bookName ?? $0.title,
                    author: $0.author,
                    intro: $0.desc,
                    kind: $0.cat,
                    lastChapter: $0.lastChapterTitle,
                    updateTime: $0.updateTime,
                    bookUrl: $0.detailUrl ?? $0.url,
                    coverUrl: $0.cover,
                    wordCount: $0.moreKeys["wordCount"]
                )
            },
            searchUrl: source.searchBook.requestInfo,
            ruleSearch: LegadoSearchRule(
                checkKeyWord: source.searchBook.moreKeys["checkKeyWord"],
                bookList: source.searchBook.list,
                name: source.searchBook.bookName ?? source.searchBook.title,
                author: source.searchBook.author,
                intro: source.searchBook.desc,
                kind: source.searchBook.cat,
                lastChapter: source.searchBook.lastChapterTitle,
                updateTime: source.searchBook.updateTime,
                bookUrl: source.searchBook.detailUrl ?? source.searchBook.url,
                coverUrl: source.searchBook.cover,
                wordCount: source.searchBook.moreKeys["wordCount"]
            ),
            ruleBookInfo: LegadoBookInfoRule(
                init: source.bookDetail.moreKeys["init"],
                name: source.bookDetail.bookName ?? source.bookDetail.title,
                author: source.bookDetail.author,
                intro: source.bookDetail.desc,
                kind: source.bookDetail.cat,
                lastChapter: source.bookDetail.lastChapterTitle,
                updateTime: source.bookDetail.updateTime,
                coverUrl: source.bookDetail.cover,
                tocUrl: source.bookDetail.chapterListUrl,
                wordCount: source.bookDetail.moreKeys["wordCount"],
                canReName: source.bookDetail.moreKeys["canReName"],
                downloadUrls: source.bookDetail.moreKeys["downloadUrls"]
            ),
            ruleToc: LegadoTocRule(
                preUpdateJs: source.chapterList.moreKeys["preUpdateJs"],
                chapterList: source.chapterList.list,
                chapterName: source.chapterList.title,
                chapterUrl: source.chapterList.url ?? source.chapterList.detailUrl,
                formatJs: source.chapterList.moreKeys["formatJs"],
                isVolume: source.chapterList.moreKeys["isVolume"],
                isVip: source.chapterList.moreKeys["isVip"],
                isPay: source.chapterList.moreKeys["isPay"],
                updateTime: source.chapterList.updateTime,
                nextTocUrl: source.chapterList.nextPageUrl
            ),
            ruleContent: LegadoContentRule(
                content: source.chapterContent.content,
                title: source.chapterContent.title,
                nextContentUrl: source.chapterContent.nextPageUrl,
                webJs: source.chapterContent.moreKeys["webJs"],
                sourceRegex: source.chapterContent.moreKeys["sourceRegex"],
                replaceRegex: source.chapterContent.moreKeys["replaceRegex"],
                imageStyle: source.chapterContent.moreKeys["imageStyle"],
                imageDecode: source.chapterContent.moreKeys["imageDecode"],
                payAction: source.chapterContent.moreKeys["payAction"]
            ),
            ruleReview: LegadoReviewRule(
                reviewUrl: source.chapterContent.moreKeys["reviewUrl"],
                avatarRule: source.chapterContent.moreKeys["reviewAvatarRule"],
                contentRule: source.chapterContent.moreKeys["reviewContentRule"],
                postTimeRule: source.chapterContent.moreKeys["reviewPostTimeRule"],
                reviewQuoteUrl: source.chapterContent.moreKeys["reviewQuoteUrl"],
                voteUpUrl: source.chapterContent.moreKeys["reviewVoteUpUrl"],
                voteDownUrl: source.chapterContent.moreKeys["reviewVoteDownUrl"],
                postReviewUrl: source.chapterContent.moreKeys["reviewPostReviewUrl"],
                postQuoteUrl: source.chapterContent.moreKeys["reviewPostQuoteUrl"],
                deleteUrl: source.chapterContent.moreKeys["reviewDeleteUrl"]
            )
        )
    }

    private static func headersJSON(_ headers: [String: String]) -> String? {
        guard !headers.isEmpty,
              let data = JSONSafeValue.data(from: headers, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        return text
    }
}
