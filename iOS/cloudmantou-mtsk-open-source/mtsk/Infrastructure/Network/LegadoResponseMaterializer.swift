import Foundation

/// Converts the single HTTP response boundary into the representation used by
/// Legado rules.  Keeping this step separate prevents each bridge (normal
/// requests, `java.ajax`, WebView fallbacks) from making a different charset or
/// binary decision.
struct LegadoResponseMaterializer {
    static func materialize(
        response: LegadoHTTPResponse,
        charset: String? = nil,
        binaryResponse: Bool = false,
        omitBinaryText: Bool = false,
        runtimeEngine: RuntimeEngine = .http
    ) -> LoadedResponse {
        let text: String?
        if binaryResponse {
            text = omitBinaryText ? nil : hexString(response.data)
        } else {
            text = materializedLossyText(
                data: response.data,
                headers: response.headers,
                charset: charset
            )
        }
        var loaded = LoadedResponse(
            finalURL: response.finalURL,
            statusCode: response.statusCode,
            headers: response.headers,
            rawData: response.data,
            text: text,
            runtimeEngine: runtimeEngine
        )
        loaded.requestPrivacy = response.requestPrivacy
        loaded.directHTTP401ForFormatting = response.directHTTP401ForFormatting
        return loaded
    }

    static func materializedText(
        data: Data,
        headers: [String: String],
        charset: String? = nil
    ) -> String? {
        guard let text = LoadedResponse.decodeText(from: data, headers: headers, charset: charset) else {
            return nil
        }
        return postProcess(text, headers: headers)
    }

    /// ★ 对标 Android `ResponseBody.text()`：解码永不失败，非法字节变 U+FFFD。
    /// 走文本路径的响应一律能拿到字符串，规则是否真的用到响应体交给规则自己决定。
    static func materializedLossyText(
        data: Data,
        headers: [String: String],
        charset: String? = nil
    ) -> String {
        postProcess(
            LoadedResponse.decodeTextLossy(from: data, headers: headers, charset: charset),
            headers: headers
        )
    }

    private static func postProcess(_ raw: String, headers: [String: String]) -> String {
        var text = strippingBOM(from: raw)
        if isXML(headers: headers), !text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<?xml") {
            text = "<?xml version=\"1.0\"?>" + text
        }
        return text
    }

    static func hexString(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    private static func strippingBOM(from text: String) -> String {
        text.first == "\u{FEFF}" ? String(text.dropFirst()) : text
    }

    private static func isXML(headers: [String: String]) -> Bool {
        guard let contentType = headers.first(where: {
            $0.key.caseInsensitiveCompare("Content-Type") == .orderedSame
        })?.value.lowercased() else {
            return false
        }
        return contentType.contains("xml")
    }
}
