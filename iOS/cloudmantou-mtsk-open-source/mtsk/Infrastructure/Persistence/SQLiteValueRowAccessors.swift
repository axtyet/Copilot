//
//  SQLiteValueRowAccessors.swift
//  mtsk
//
//  PR-13（2026-09-23 结构债清偿）：自 Repositories.swift 按顶层声明切分。
//  行内容逐字节搬移（除注明的 lint 整形），豁免注释已随原文件移除。
//

import Foundation
extension Dictionary where Key == String, Value == SQLiteValue {
    func integer(_ key: String) -> Int64 {
        switch self[key] {
        case .integer(let value):
            return value
        case .double(let value):
            return Int64(value)
        case .text(let value):
            return Int64(value) ?? 0
        default:
            return 0
        }
    }

    func string(_ key: String) -> String {
        switch self[key] {
        case .text(let value):
            return value
        case .integer(let value):
            return String(value)
        case .double(let value):
            return String(value)
        default:
            return ""
        }
    }

    func optionalString(_ key: String) -> String? {
        let value = string(key)
        return value.isEmpty ? nil : value
    }

    /// 保留空文本：nil 表示没有值，空串表示用户明确清空。
    func optionalRawText(_ key: String) -> String? {
        guard let raw = self[key], case .text(let value) = raw else { return nil }
        return value
    }

    func double(_ key: String) -> Double {
        switch self[key] {
        case .double(let value):
            return value
        case .integer(let value):
            return Double(value)
        case .text(let value):
            return Double(value) ?? 0
        default:
            return 0
        }
    }

    func optionalDouble(_ key: String) -> Double? {
        switch self[key] {
        case .none, .null:
            return nil
        default:
            return double(key)
        }
    }

    func optionalInteger(_ key: String) -> Int64? {
        guard self[key] != nil else { return nil }
        return integer(key)
    }
}
