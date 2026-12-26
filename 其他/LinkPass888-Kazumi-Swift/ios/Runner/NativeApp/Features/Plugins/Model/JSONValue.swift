import Foundation

indirect enum JSONValue: Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])
}

extension JSONValue {
    init(any value: Any) {
        switch value {
        case is NSNull:
            self = .null
        case let string as String:
            self = .string(string)
        case let array as [Any]:
            self = .array(array.map(JSONValue.init(any:)))
        case let dictionary as [String: Any]:
            self = .object(dictionary.mapValues(JSONValue.init(any:)))
        case let dictionary as [AnyHashable: Any]:
            var object: [String: JSONValue] = [:]
            for (key, item) in dictionary {
                object[String(describing: key)] = JSONValue(any: item)
            }
            self = .object(object)
        case let number as NSNumber:
            self = JSONValue(number: number)
        default:
            self = .string(String(describing: value))
        }
    }

    private init(number: NSNumber) {
        if CFGetTypeID(number) == CFBooleanGetTypeID() {
            self = .bool(number.boolValue)
            return
        }
        let value = number.doubleValue
        if value == value.rounded(), abs(value) <= 9_007_199_254_740_992 {
            self = .int(number.intValue)
        } else {
            self = .double(value)
        }
    }

    static func dictionary(_ pairs: [(String, JSONValue)]) -> JSONValue {
        .object(Dictionary(pairs, uniquingKeysWith: { _, latest in latest }))
    }

    var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    var toStringValue: String {
        stringValue ?? ""
    }

    var stringValue: String? {
        switch self {
        case .null: nil
        case .bool(let value): value ? "true" : "false"
        case .int(let value): String(value)
        case .double(let value):
            value == value.rounded()
                ? (intValue.map { String($0) } ?? String(value))
                : String(value)
        case .string(let value): value
        case .array, .object:
            JSONValue.serialize(self, pretty: false)
        }
    }

    var intValue: Int? {
        switch self {
        case .int(let value): value
        case .double(let value):
            value.isFinite && value >= -9_223_372_036_854_775_808 && value < 9_223_372_036_854_775_808
                ? Int(value) : nil
        case .string(let value): Int(value)
        case .bool(let value): value ? 1 : 0
        default: nil
        }
    }

    var boolValue: Bool? {
        switch self {
        case .bool(let value): value
        case .int(let value): value != 0
        case .string(let value): value.lowercased() == "true"
        default: nil
        }
    }

    var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    subscript(key: String) -> JSONValue {
        guard case .object(let object) = self, let value = object[key] else { return .null }
        return value
    }

    subscript(index: Int) -> JSONValue {
        guard case .array(let array) = self, array.indices.contains(index) else { return .null }
        return array[index]
    }

    var doubleValue: Double? {
        switch self {
        case .int(let value): Double(value)
        case .double(let value): value
        case .string(let value): Double(value)
        case .bool(let value): value ? 1 : 0
        default: nil
        }
    }

    var exists: Bool {
        if case .null = self { return false }
        return true
    }

    var dictionaryValue: [String: JSONValue] {
        objectValue ?? [:]
    }

    static func decode(_ data: Data) throws -> JSONValue {
        let any = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        return JSONValue(any: any)
    }

    static func decode(_ string: String) throws -> JSONValue {
        guard let data = string.data(using: .utf8) else {
            throw ApiRuleFormatError(message: String(localized: "JSON 文本不是有效 UTF-8"))
        }
        return try decode(data)
    }

    func serialized(pretty: Bool = false) -> String {
        JSONValue.serialize(self, pretty: pretty)
    }

    static func serialize(_ value: JSONValue, pretty: Bool) -> String {
        let options: JSONSerialization.WritingOptions = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.withoutEscapingSlashes]
        let object = value.foundationObject
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: options),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    var foundationObject: Any {
        switch self {
        case .null: NSNull()
        case .bool(let value): value
        case .int(let value): value
        case .double(let value): value
        case .string(let value): value
        case .array(let value): value.map(\.foundationObject)
        case .object(let value): value.mapValues(\.foundationObject)
        }
    }
}


