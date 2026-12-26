import Foundation

enum JsonBodyEncoder {
    static func encode(_ value: JSONValue) throws -> Data {
        let text = value.serialized(pretty: false)
        guard let data = text.data(using: .utf8) else {
            throw NetworkError.decoding(String(localized: "请求体无法编码为 UTF-8"))
        }
        return data
    }
}

enum FormBodyEncoder {
    private static let formComponentAllowed: CharacterSet = {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~*!'()")
        return allowed
    }()

    static func encode(_ value: JSONValue) -> String {
        var pairs: [String] = []
        switch value {
        case .object(let object):
            for key in object.keys.sorted() {
                guard let item = object[key] else { continue }
                append(name: key, value: item, into: &pairs)
            }
        case .array(let array):
            for item in array {
                append(name: "", value: item, into: &pairs)
            }
        case .null:
            break
        default:
            pairs.append(scalar(value, name: nil))
        }
        return pairs.joined(separator: "&")
    }

    private static func append(name: String, value: JSONValue, into pairs: inout [String]) {
        switch value {
        case .array(let items):
            for item in items {
                pairs.append(scalar(item, name: name))
            }
        case .object, .null, .bool, .int, .double, .string:
            pairs.append(scalar(value, name: name))
        }
    }

    private static func scalar(_ value: JSONValue, name: String?) -> String {
        let text = value.stringValue ?? value.serialized(pretty: false)
        let encoded = encodeComponent(text)
        guard let name else { return encoded }
        return "\(encodeComponent(name))=\(encoded)"
    }

    private static func encodeComponent(_ value: String) -> String {
        let encoded = value.addingPercentEncoding(withAllowedCharacters: formComponentAllowed) ?? value
        return encoded.replacingOccurrences(of: "%20", with: "+")
    }
}
