//
//  CustomTTSEngineConfiguration.swift
//  mtsk
//
//  Created by Codex on 2026/5/10.
//

import Foundation

enum CustomTTSHTTPMethod: String, CaseIterable, Identifiable {
    case post = "POST"
    case get = "GET"

    var id: String { rawValue }
}

enum CustomTTSEnginePreset: String, CaseIterable, Identifiable {
    case genericJSON
    case azureCompatible
    case queryGET

    var id: String { rawValue }

    var title: String {
        switch self {
        case .genericJSON:
            return "通用 JSON POST"
        case .azureCompatible:
            return "Azure 兼容"
        case .queryGET:
            return "Query GET"
        }
    }

    var method: CustomTTSHTTPMethod {
        switch self {
        case .genericJSON, .azureCompatible:
            return .post
        case .queryGET:
            return .get
        }
    }

    var contentType: String {
        switch self {
        case .genericJSON, .queryGET:
            return "application/json; charset=utf-8"
        case .azureCompatible:
            return "application/ssml+xml; charset=utf-8"
        }
    }

    var authTemplate: String {
        switch self {
        case .genericJSON, .queryGET:
            return "Authorization: Bearer {{token}}"
        case .azureCompatible:
            return "Ocp-Apim-Subscription-Key: {{token}}"
        }
    }

    var bodyTemplate: String {
        switch self {
        case .genericJSON:
            return #"{"text":"{{text}}","rate":{{rate}},"pitch":{{pitch}},"voice":"{{voice}}"}"#
        case .azureCompatible:
            return #"<speak version="1.0" xml:lang="zh-CN"><voice name="{{voice}}"><prosody rate="{{ratePercent}}%" pitch="{{pitchPercent}}%">{{text}}</prosody></voice></speak>"#
        case .queryGET:
            return ""
        }
    }
}

struct CustomTTSVoice: Codable, Hashable, Identifiable {
    let id: String
    let name: String

    var title: String {
        name == id ? id : "\(name) · \(id)"
    }
}

struct CustomTTSEngineConfiguration: Equatable {
    var endpoint: String
    var method: CustomTTSHTTPMethod
    var contentType: String
    var authTemplate: String
    var authToken: String
    var voice: String
    var bodyTemplate: String

    var isUsable: Bool {
        URL(string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines)) != nil
    }

    func makeRequest(text: String, rate: Float, pitch: Float) throws -> URLRequest {
        let endpointText = replacePlaceholders(
            in: endpoint,
            text: text,
            rate: rate,
            pitch: pitch,
            escapeForJSON: false
        )
        guard var components = URLComponents(string: endpointText) else {
            throw ReaderError.networkFailure("自定义 TTS 接口地址无效")
        }

        if method == .get, !endpointText.contains("{{text}}") {
            var items = components.queryItems ?? []
            items.append(URLQueryItem(name: "text", value: text))
            items.append(URLQueryItem(name: "rate", value: String(rate)))
            items.append(URLQueryItem(name: "pitch", value: String(pitch)))
            if !voice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                items.append(URLQueryItem(name: "voice", value: voice))
            }
            components.queryItems = items
        }
        guard let url = components.url else {
            throw ReaderError.networkFailure("自定义 TTS 接口地址无效")
        }

        var request = URLRequest(url: url)
        request.httpMethod = method.rawValue
        request.timeoutInterval = 45
        applyHeaders(to: &request)

        if method == .post {
            let resolvedContentType = contentType.trimmingCharacters(in: .whitespacesAndNewlines)
            if !resolvedContentType.isEmpty {
                request.setValue(resolvedContentType, forHTTPHeaderField: "Content-Type")
            }
            let body = bodyTemplate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? CustomTTSEnginePreset.genericJSON.bodyTemplate
                : bodyTemplate
            request.httpBody = replacePlaceholders(
                in: body,
                text: text,
                rate: rate,
                pitch: pitch,
                escapeForJSON: !resolvedContentType.lowercased().contains("xml")
            ).data(using: .utf8)
        }
        return request
    }

    private func applyHeaders(to request: inout URLRequest) {
        for line in authTemplate.components(separatedBy: .newlines) {
            let resolved = line.replacingOccurrences(of: "{{token}}", with: authToken)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !resolved.isEmpty,
                  let separator = resolved.firstIndex(of: ":") else {
                continue
            }
            let name = String(resolved[..<separator]).trimmingCharacters(in: .whitespacesAndNewlines)
            let value = String(resolved[resolved.index(after: separator)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !value.isEmpty else { continue }
            request.setValue(value, forHTTPHeaderField: name)
        }
    }

    private func replacePlaceholders(
        in template: String,
        text: String,
        rate: Float,
        pitch: Float,
        escapeForJSON: Bool
    ) -> String {
        let escapedText = escapeForJSON ? text.jsonEscaped : text.xmlEscaped
        let escapedVoice = escapeForJSON ? voice.jsonEscaped : voice.xmlEscaped
        let ratePercent = Int((Double(rate) - 0.45) * 200)
        let pitchPercent = Int((Double(pitch) - 1.0) * 100)
        return template
            .replacingOccurrences(of: "{{text}}", with: escapedText)
            .replacingOccurrences(of: "{{rate}}", with: String(rate))
            .replacingOccurrences(of: "{{pitch}}", with: String(pitch))
            .replacingOccurrences(of: "{{ratePercent}}", with: String(ratePercent))
            .replacingOccurrences(of: "{{pitchPercent}}", with: String(pitchPercent))
            .replacingOccurrences(of: "{{voice}}", with: escapedVoice)
    }
}

private extension String {
    var jsonEscaped: String {
        let data = try? JSONEncoder().encode(self)
        let encoded = data.flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
        return String(encoded.dropFirst().dropLast())
    }

    var xmlEscaped: String {
        replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
