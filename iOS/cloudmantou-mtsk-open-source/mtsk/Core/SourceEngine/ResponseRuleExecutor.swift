//
//  ResponseRuleExecutor.swift
//  mtsk
//
//  Created by Codex on 2026/4/20.
//

import Foundation
import zlib

struct ResponseRuleExecutor {
    private enum ValidationResult {
        case pass
        case fail
        case unknown
    }

    private let javaScriptRuntime: JSRuntime

    // MARK: - Static compiled regex
    private static let unicodeEscapeRegex = try! NSRegularExpression(pattern: #"\\u([0-9a-fA-F]{4})"#)
    private static let hexEscapeRegex = try! NSRegularExpression(pattern: #"\\x([0-9a-fA-F]{2})"#)
    fileprivate static let whitespaceCompactRegex = try! NSRegularExpression(pattern: "\\s+")

    // MARK: - Regex cache for dynamic patterns (e.g. validConfig)
    /// Boxed in a class so the struct can mutate the cache from non-mutating methods.
    private let dynamicRegexCache = RegexCache()

    init(javaScriptRuntime: JSRuntime) {
        self.javaScriptRuntime = javaScriptRuntime
    }

    func apply(
        response: LoadedResponse,
        action: NormalizedSourceAction,
        runtimeParams: RuleRuntimeParams?
    ) throws -> LoadedResponse {
        let decrypted = try decryptIfNeeded(response: response, action: action, runtimeParams: runtimeParams)
        try validateIfNeeded(response: decrypted, action: action, runtimeParams: runtimeParams)
        return decrypted
    }

    private func decryptIfNeeded(
        response: LoadedResponse,
        action: NormalizedSourceAction,
        runtimeParams: RuleRuntimeParams?
    ) throws -> LoadedResponse {
        let rawStrategy = action.responseDecryptType?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !rawStrategy.isEmpty else {
            return response
        }

        if rawStrategy.lowercased().hasPrefix("@js:") {
            let output = try javaScriptRuntime.evaluateSync(
                script: rawStrategy,
                config: makeJSConfig(action: action),
                params: makeJSParams(runtimeParams: runtimeParams, response: response),
                result: response.text ?? ""
            )
            return materializeResponse(from: output, original: response) ?? response
        }

        var data = response.rawData
        var text = response.text ?? LoadedResponse.decodeText(from: response.rawData) ?? String(decoding: response.rawData, as: UTF8.self)
        var changed = false
        for step in decryptSteps(from: rawStrategy) {
            if applyDecryptStep(
                step,
                data: &data,
                text: &text,
                action: action,
                runtimeParams: runtimeParams,
                response: response
            ) {
                changed = true
            }
        }

        guard changed else {
            return response
        }
        return LoadedResponse(
            finalURL: response.finalURL,
            statusCode: response.statusCode,
            headers: response.headers,
            rawData: data,
            text: text,
            runtimeEngine: response.runtimeEngine
        )
    }

    private func validateIfNeeded(
        response: LoadedResponse,
        action: NormalizedSourceAction,
        runtimeParams: RuleRuntimeParams?
    ) throws {
        let rawConfig = action.validConfig?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !rawConfig.isEmpty else {
            return
        }

        let text = response.text ?? LoadedResponse.decodeText(from: response.rawData) ?? ""
        let result = try evaluateValidConfig(rawConfig, text: text, response: response, action: action, runtimeParams: runtimeParams)
        if result == .fail {
            throw ReaderError.parserFailure("validConfig 校验未通过：\(rawConfig)")
        }
    }

    private func evaluateValidConfig(
        _ rawConfig: String,
        text: String,
        response: LoadedResponse,
        action: NormalizedSourceAction,
        runtimeParams: RuleRuntimeParams?
    ) throws -> ValidationResult {
        let trimmed = rawConfig.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .unknown
        }

        if trimmed.lowercased().hasPrefix("@js:") {
            let output = try javaScriptRuntime.evaluateSync(
                script: trimmed,
                config: makeJSConfig(action: action),
                params: makeJSParams(runtimeParams: runtimeParams, response: response),
                result: text
            )
            return isTruthy(output) ? .pass : .fail
        }

        if let data = trimmed.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data),
           let dictionary = object as? [String: Any] {
            return evaluateJSONValidConfig(dictionary, text: text)
        }

        let orTerms = trimmed
            .split(separator: "|", omittingEmptySubsequences: true)
            .map(String.init)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { part -> [String] in
                if part.contains("||") {
                    return part
                        .components(separatedBy: "||")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                }
                return [part]
            }
            .filter { !$0.isEmpty }

        if orTerms.isEmpty {
            return evaluateExpressionTerm(trimmed, text: text)
        }

        var hasUnknown = false
        for orTerm in orTerms {
            let andTerms = orTerm
                .components(separatedBy: "&&")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if andTerms.isEmpty { continue }

            var andUnknown = false
            var andFailed = false
            for andTerm in andTerms {
                let termResult = evaluateExpressionTerm(andTerm, text: text)
                switch termResult {
                case .pass:
                    break
                case .fail:
                    andFailed = true
                case .unknown:
                    andUnknown = true
                }
                if andFailed { break }
            }

            if !andFailed && !andUnknown {
                return .pass
            }
            if andUnknown {
                hasUnknown = true
            }
        }

        return hasUnknown ? .unknown : .fail
    }

    private func evaluateJSONValidConfig(_ dictionary: [String: Any], text: String) -> ValidationResult {
        if let contains = dictionary["contains"] as? String {
            return text.contains(contains) ? .pass : .fail
        }
        if let notContains = dictionary["notContains"] as? String {
            return text.contains(notContains) ? .fail : .pass
        }
        if let regex = dictionary["regex"] as? String {
            return matchesRegex(regex, in: text) ? .pass : .fail
        }
        if let notRegex = dictionary["notRegex"] as? String {
            return matchesRegex(notRegex, in: text) ? .fail : .pass
        }
        if let all = dictionary["all"] as? [String] ?? dictionary["and"] as? [String] {
            let hasUnknown = all.contains { evaluateExpressionTerm($0, text: text) == .unknown }
            let allPass = all.allSatisfy { evaluateExpressionTerm($0, text: text) == .pass }
            if allPass { return .pass }
            return hasUnknown ? .unknown : .fail
        }
        if let any = dictionary["any"] as? [String] ?? dictionary["or"] as? [String] {
            let results = any.map { evaluateExpressionTerm($0, text: text) }
            if results.contains(.pass) {
                return .pass
            }
            if results.contains(.unknown) {
                return .unknown
            }
            return .fail
        }
        return .unknown
    }

    private func evaluateExpressionTerm(_ rawTerm: String, text: String) -> ValidationResult {
        var term = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else {
            return .unknown
        }

        var inverted = false
        if term.hasPrefix("!") {
            inverted = true
            term.removeFirst()
            term = term.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if term.lowercased().hasPrefix("not:") {
            inverted = true
            term = String(term.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let baseResult: ValidationResult
        let lowered = term.lowercased()
        if lowered.hasPrefix("regex:") {
            let pattern = String(term.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
            baseResult = pattern.isEmpty ? .unknown : (matchesRegex(pattern, in: text) ? .pass : .fail)
        } else if lowered.hasPrefix("re:") {
            let pattern = String(term.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
            baseResult = pattern.isEmpty ? .unknown : (matchesRegex(pattern, in: text) ? .pass : .fail)
        } else if lowered.hasPrefix("contains:") {
            let expected = String(term.dropFirst(9))
            baseResult = expected.isEmpty ? .unknown : (text.contains(expected) ? .pass : .fail)
        } else if lowered.hasPrefix("startswith:") {
            let expected = String(term.dropFirst(11))
            baseResult = expected.isEmpty ? .unknown : (text.hasPrefix(expected) ? .pass : .fail)
        } else if lowered.hasPrefix("endswith:") {
            let expected = String(term.dropFirst(9))
            baseResult = expected.isEmpty ? .unknown : (text.hasSuffix(expected) ? .pass : .fail)
        } else if term.hasPrefix("/") && term.count >= 2 {
            baseResult = matchesSlashRegex(term, in: text) ? .pass : .fail
        } else {
            baseResult = term.isEmpty ? .unknown : (text.contains(term) ? .pass : .fail)
        }

        guard inverted else {
            return baseResult
        }
        switch baseResult {
        case .pass:
            return .fail
        case .fail:
            return .pass
        case .unknown:
            return .unknown
        }
    }

    private func matchesSlashRegex(_ token: String, in text: String) -> Bool {
        guard token.hasPrefix("/") else { return false }
        guard let endSlash = token.lastIndex(of: "/"), endSlash > token.startIndex else {
            return false
        }
        let bodyStart = token.index(after: token.startIndex)
        let pattern = String(token[bodyStart ..< endSlash])
        let flags = String(token[token.index(after: endSlash)...])
        var options: NSRegularExpression.Options = []
        if flags.contains("i") {
            options.insert(.caseInsensitive)
        }
        let cacheKey = "\(pattern)|\(flags)"
        let regex: NSRegularExpression
        if let cached = dynamicRegexCache.get(cacheKey, orCompile: pattern, options: options) {
            regex = cached
        } else {
            return false
        }
        let range = NSRange(text.startIndex ..< text.endIndex, in: text)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }

    private func decryptSteps(from strategy: String) -> [String] {
        let expanded = strategy
            .replacingOccurrences(of: "->", with: "|")
            .replacingOccurrences(of: "=>", with: "|")
            .replacingOccurrences(of: "\r\n", with: "|")
            .replacingOccurrences(of: "\r", with: "|")
            .replacingOccurrences(of: "\n", with: "|")
            .replacingOccurrences(of: ";", with: "|")
            .replacingOccurrences(of: ",", with: "|")
            .replacingOccurrences(of: "+", with: "|")
        let parts = expanded
            .components(separatedBy: "|")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? [strategy] : parts
    }

    private func applyDecryptStep(
        _ step: String,
        data: inout Data,
        text: inout String,
        action: NormalizedSourceAction,
        runtimeParams: RuleRuntimeParams?,
        response: LoadedResponse
    ) -> Bool {
        let lowered = step.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lowered.isEmpty else { return false }

        switch lowered {
        case "none", "nil", "null", "0":
            return false
        case "base64", "base64decode", "decodebase64", "b64", "base64str":
            guard let decoded = base64Data(from: text) else { return false }
            data = decoded
            text = LoadedResponse.decodeText(from: decoded) ?? String(decoding: decoded, as: UTF8.self)
            return true
        case "url", "urldecode", "decodeurl", "percentdecode", "url_decode":
            let plusNormalized = text.replacingOccurrences(of: "+", with: "%20")
            guard let decoded = plusNormalized.removingPercentEncoding else { return false }
            text = decoded
            data = Data(decoded.utf8)
            return true
        case "unicode", "unicodeescape", "unicode_decode", "decodeunicode", "unescape":
            let decoded = decodeUnicodeEscapes(text)
            guard decoded != text else { return false }
            text = decoded
            data = Data(decoded.utf8)
            return true
        case "hex", "hexdecode", "decodehex":
            guard let decoded = Data(hexString: text) else { return false }
            data = decoded
            text = LoadedResponse.decodeText(from: decoded) ?? String(decoding: decoded, as: UTF8.self)
            return true
        case "gzip", "gunzip", "ungzip", "inflate", "zlib":
            guard let inflated = gunzip(data) ?? gunzip(Data(text.utf8)) else { return false }
            data = inflated
            text = LoadedResponse.decodeText(from: inflated) ?? String(decoding: inflated, as: UTF8.self)
            return true
        case "trim":
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed != text else { return false }
            text = trimmed
            data = Data(trimmed.utf8)
            return true
        case "encrypttype1":
            guard let decrypted = decryptEncryptType1(data: data, text: text) else { return false }
            data = decrypted
            text = LoadedResponse.decodeText(from: decrypted) ?? String(decoding: decrypted, as: UTF8.self)
            return true
        default:
            if lowered.hasPrefix("@js:") {
                guard let jsOutput = try? javaScriptRuntime.evaluateSync(
                    script: step,
                    config: makeJSConfig(action: action),
                    params: makeJSParams(runtimeParams: runtimeParams, response: response),
                    result: text
                ), let transformed = materializeResponse(from: jsOutput, original: response) else {
                    return false
                }
                data = transformed.rawData
                text = transformed.text ?? text
                return true
            }
            return false
        }
    }

    private func materializeResponse(from output: Any, original: LoadedResponse) -> LoadedResponse? {
        if output is NSNull {
            return nil
        }
        if let string = output as? String {
            return LoadedResponse(
                finalURL: original.finalURL,
                statusCode: original.statusCode,
                headers: original.headers,
                rawData: Data(string.utf8),
                text: string,
                runtimeEngine: original.runtimeEngine
            )
        }
        if let dictionary = output as? [String: Any] {
            return materializeDictionaryResponse(dictionary, original: original)
        }
        if let dictionary = output as? NSDictionary {
            let bridged = dictionary.reduce(into: [String: Any]()) { partial, pair in
                partial[String(describing: pair.key)] = pair.value
            }
            return materializeDictionaryResponse(bridged, original: original)
        }
        return nil
    }

    private func materializeDictionaryResponse(
        _ dictionary: [String: Any],
        original: LoadedResponse
    ) -> LoadedResponse? {
        if let text = dictionary["text"] as? String ?? dictionary["result"] as? String {
            return LoadedResponse(
                finalURL: original.finalURL,
                statusCode: original.statusCode,
                headers: original.headers,
                rawData: Data(text.utf8),
                text: text,
                runtimeEngine: original.runtimeEngine
            )
        }

        if let base64 = dictionary["base64"] as? String ?? dictionary["data"] as? String,
           let decoded = Data(base64Encoded: base64) {
            return LoadedResponse(
                finalURL: original.finalURL,
                statusCode: original.statusCode,
                headers: original.headers,
                rawData: decoded,
                text: LoadedResponse.decodeText(from: decoded) ?? String(decoding: decoded, as: UTF8.self),
                runtimeEngine: original.runtimeEngine
            )
        }
        return nil
    }

    private func decryptEncryptType1(data: Data, text: String) -> Data? {
        if let decoded = base64Data(from: text), let inflated = gunzip(decoded) {
            return inflated
        }
        if let inflated = gunzip(data) {
            return inflated
        }
        if let decoded = base64Data(from: text) {
            return decoded
        }
        return nil
    }

    private func makeJSConfig(action: NormalizedSourceAction) -> [String: Any] {
        [
            "actionID": action.actionID,
            "parserID": action.parserID,
            "host": action.host,
            "httpHeaders": action.httpHeaders,
            "moreKeys": action.moreKeys
        ]
    }

    private func makeJSParams(runtimeParams: RuleRuntimeParams?, response: LoadedResponse) -> [String: Any] {
        var params = runtimeParams?.dictionaryValue ?? [:]
        params["responseUrl"] = params["responseUrl"] ?? response.finalURL
        params["requestInfo"] = params["requestInfo"] ?? response.finalURL
        params["statusCode"] = response.statusCode as Any
        params["headers"] = response.headers
        params["rawDataBase64"] = response.rawData.base64EncodedString()
        return params
    }

    private func isTruthy(_ value: Any) -> Bool {
        switch value {
        case let bool as Bool:
            return bool
        case let number as NSNumber:
            return number.doubleValue != 0
        case let text as String:
            let lowered = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !lowered.isEmpty
                && lowered != "0"
                && lowered != "false"
                && lowered != "nil"
                && lowered != "null"
                && lowered != "undefined"
        case let array as [Any]:
            return !array.isEmpty
        case let dictionary as [String: Any]:
            return !dictionary.isEmpty
        case is NSNull:
            return false
        default:
            return true
        }
    }

    private func matchesRegex(_ pattern: String, in text: String) -> Bool {
        guard let regex = dynamicRegexCache.get(pattern, orCompile: pattern) else {
            return false
        }
        let range = NSRange(text.startIndex ..< text.endIndex, in: text)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }

    private func decodeUnicodeEscapes(_ text: String) -> String {
        var decoded = text
        let ns1 = decoded as NSString
        for match in Self.unicodeEscapeRegex.matches(in: decoded, range: NSRange(location: 0, length: ns1.length)).reversed() {
            guard match.numberOfRanges == 2 else { continue }
            let hex = ns1.substring(with: match.range(at: 1))
            guard let scalar = UInt32(hex, radix: 16).flatMap(UnicodeScalar.init) else { continue }
            decoded = (decoded as NSString).replacingCharacters(in: match.range, with: String(Character(scalar)))
        }
        let ns2 = decoded as NSString
        for match in Self.hexEscapeRegex.matches(in: decoded, range: NSRange(location: 0, length: ns2.length)).reversed() {
            guard match.numberOfRanges == 2 else { continue }
            let hex = ns2.substring(with: match.range(at: 1))
            guard let scalar = UInt8(hex, radix: 16).flatMap({ UnicodeScalar(Int($0)) }) else { continue }
            decoded = (decoded as NSString).replacingCharacters(in: match.range, with: String(Character(scalar)))
        }
        return decoded
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\r", with: "\r")
            .replacingOccurrences(of: "\\t", with: "\t")
    }

    private func base64Data(from text: String) -> Data? {
        let ns = text.trimmingCharacters(in: .whitespacesAndNewlines) as NSString
        let range = NSRange(location: 0, length: ns.length)
        let compact = Self.whitespaceCompactRegex.stringByReplacingMatches(in: text.trimmingCharacters(in: .whitespacesAndNewlines), range: range, withTemplate: "")
        return Data(base64Encoded: compact)
    }

    private func gunzip(_ data: Data) -> Data? {
        inflate(data: data, windowBits: 47)
    }

    private func inflate(data: Data, windowBits: Int32) -> Data? {
        guard !data.isEmpty else { return nil }

        var stream = z_stream()
        var status = inflateInit2_(
            &stream,
            windowBits,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard status == Z_OK else {
            return nil
        }
        defer {
            inflateEnd(&stream)
        }

        return data.withUnsafeBytes { rawBuffer -> Data? in
            guard let sourcePtr = rawBuffer.bindMemory(to: Bytef.self).baseAddress else {
                return nil
            }

            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: sourcePtr)
            stream.avail_in = uInt(rawBuffer.count)

            let chunkSize = 64 * 1024
            var output = Data()
            repeat {
                var chunk = [UInt8](repeating: 0, count: chunkSize)
                status = chunk.withUnsafeMutableBufferPointer { buffer in
                    stream.next_out = buffer.baseAddress
                    stream.avail_out = uInt(buffer.count)
                    let result = zlib.inflate(&stream, Z_SYNC_FLUSH)
                    let produced = buffer.count - Int(stream.avail_out)
                    if produced > 0, let base = buffer.baseAddress {
                        output.append(base, count: produced)
                    }
                    return result
                }

                if status == Z_STREAM_END {
                    break
                }
                if status != Z_OK {
                    return nil
                }
            } while true

            return output
        }
    }
}

private final class RegexCache {
    var storage: [String: NSRegularExpression] = [:]

    func get(_ key: String, orCompile pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression? {
        if let cached = storage[key] { return cached }
        guard let compiled = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        storage[key] = compiled
        return compiled
    }

    func set(_ key: String, regex: NSRegularExpression) {
        storage[key] = regex
    }
}

private extension Data {
    init?(hexString: String) {
        let trimmed = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "0x", with: "")
        let ns = trimmed as NSString
        let compact = ResponseRuleExecutor.whitespaceCompactRegex.stringByReplacingMatches(in: trimmed, range: NSRange(location: 0, length: ns.length), withTemplate: "")
        guard !compact.isEmpty, compact.count % 2 == 0 else {
            return nil
        }

        var data = Data(capacity: compact.count / 2)
        var index = compact.startIndex
        while index < compact.endIndex {
            let next = compact.index(index, offsetBy: 2)
            let byteString = compact[index ..< next]
            guard let byte = UInt8(byteString, radix: 16) else {
                return nil
            }
            data.append(byte)
            index = next
        }
        self = data
    }
}
