//
//  JSONSafeValue.swift
//  mtsk
//
//  Created by Codex on 2026/5/8.
//

import Foundation

enum JSONSafeValue {
    static func sanitize(_ value: Any?) -> Any {
        guard let value else { return NSNull() }

        switch value {
        case let dictionary as [String: Any]:
            return dictionary.reduce(into: [String: Any]()) { partial, entry in
                partial[entry.key] = sanitize(entry.value)
            }
        case let dictionary as NSDictionary:
            return dictionary.reduce(into: [String: Any]()) { partial, pair in
                partial[String(describing: pair.key)] = sanitize(pair.value)
            }
        case let array as [Any]:
            return array.map(sanitize)
        case let array as NSArray:
            return array.map { sanitize($0) }
        case let date as Date:
            return date.timeIntervalSince1970
        case let data as Data:
            return data.base64EncodedString()
        case let url as URL:
            return url.absoluteString
        case let string as String:
            return string
        case let number as NSNumber:
            if isBooleanNumber(number) {
                return number.boolValue
            }
            return number
        case let bool as Bool:
            return bool
        case is NSNull:
            return NSNull()
        default:
            return String(describing: value)
        }
    }

    static func data(from value: Any, options: JSONSerialization.WritingOptions = []) -> Data? {
        let safe = sanitize(value)
        guard JSONSerialization.isValidJSONObject(safe) else { return nil }
        return try? JSONSerialization.data(withJSONObject: safe, options: options)
    }

    static func string(from value: Any, options: JSONSerialization.WritingOptions = []) -> String? {
        guard let data = data(from: value, options: options) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func isBooleanNumber(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }
}
