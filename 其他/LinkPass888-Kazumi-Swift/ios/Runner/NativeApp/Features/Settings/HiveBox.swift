import Foundation

enum HiveBox {
    indirect enum Value {
        case null
        case number(Double)
        case string(String)
        case list([Value])
        case map([(key: Value, value: Value)])
        case object(type: Int, fields: [Int: Value])

        var numberValue: Double? {
            switch self {
            case .number(let value): value
            case .string(let text): Double(text)
            default: nil
            }
        }

        var intValue: Int? { numberValue.map { Int($0) } }

        var stringValue: String? {
            switch self {
            case .string(let text): text
            case .number(let value): String(Int(value))
            default: nil
            }
        }

        var listValue: [Value]? {
            if case .list(let items) = self { return items }
            return nil
        }

        var objectFields: [Int: Value]? {
            if case .object(_, let fields) = self { return fields }
            return nil
        }

        func mapValue(_ key: String) -> Value? {
            guard case .map(let pairs) = self else { return nil }
            for pair in pairs where pair.key.stringValue == key { return pair.value }
            return nil
        }
    }

    struct Entry {
        var key: Int
        var value: Value
    }

    struct DecodeError: Error, CustomStringConvertible {
        var description: String
    }

    static func read(_ data: Data) throws -> [Entry] {
        try data.withUnsafeBytes { rawBuffer in
            var reader = Reader(raw: rawBuffer)
            var entries: [Entry] = []
            while reader.remaining >= 4 {
                let frameStart = reader.offset
                let length = Int(try reader.u32())
                guard length >= 4, reader.offset + length - 4 <= reader.raw.count else {
                    throw DecodeError(description: String(localized: "帧长越界（偏移 \(String(describing: frameStart))，帧长 \(String(describing: length))）"))
                }
                let frameEnd = reader.offset + length - 4
                _ = try reader.u8() // 帧类型，实测恒为 0
                let key = Int(try reader.u32())
                let value = try reader.value()
                entries.append(Entry(key: key, value: value))
                reader.offset = frameEnd
            }
            return entries
        }
    }

    private struct Reader {
        let raw: UnsafeRawBufferPointer
        var offset: Int = 0

        var remaining: Int { raw.count - offset }

        mutating func u8() throws -> UInt8 {
            guard offset < raw.count else { throw DecodeError(description: String(localized: "读越界")) }
            defer { offset += 1 }
            return raw[offset]
        }

        mutating func u32() throws -> UInt32 {
            guard offset + 4 <= raw.count else { throw DecodeError(description: "读越界") }
            let value = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            offset += 4
            return value
        }

        mutating func f64() throws -> Double {
            guard offset + 8 <= raw.count else { throw DecodeError(description: "读越界") }
            let bits = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
            offset += 8
            return Double(bitPattern: bits)
        }

        mutating func text() throws -> String {
            let length = Int(try u32())
            guard length >= 0, offset + length <= raw.count else {
                throw DecodeError(description: String(localized: "字符串越界"))
            }
            if length == 0 { return "" }
            let slice = raw[offset..<(offset + length)]
            offset += length
            return String(decoding: slice, as: UTF8.self)
        }

        mutating func value() throws -> Value {
            let typeOffset = offset
            let type = Int(try u8())
            switch type {
            case 0:
                return .null
            case 1, 2:
                return .number(try f64())
            case 4:
                return .string(try text())
            case 6:
                let count = Int(try u32())
                var items: [Value] = []
                guard count <= remaining else { throw DecodeError(description: "读越界") }
                items.reserveCapacity(count)
                for _ in 0..<count { items.append(.number(try f64())) }
                return .list(items)
            case 9:
                let count = Int(try u32())
                var items: [Value] = []
                guard count <= remaining else { throw DecodeError(description: "读越界") }
                items.reserveCapacity(count)
                for _ in 0..<count { items.append(.string(try text())) }
                return .list(items)
            case 10:
                let count = Int(try u32())
                var items: [Value] = []
                guard count <= remaining else { throw DecodeError(description: "读越界") }
                items.reserveCapacity(count)
                for _ in 0..<count { items.append(try value()) }
                return .list(items)
            case 11:
                let count = Int(try u32())
                var pairs: [(key: Value, value: Value)] = []
                guard count <= remaining else { throw DecodeError(description: "读越界") }
                pairs.reserveCapacity(count)
                for _ in 0..<count {
                    let key = try value()
                    let item = try value()
                    pairs.append((key: key, value: item))
                }
                return .map(pairs)
            case 18:
                let milliseconds = try f64()
                _ = try u8() // 时区标志：原版写的一直是 0
                return .number(milliseconds)
            case let custom where custom >= 32:
                let count = Int(try u8())
                var fields: [Int: Value] = [:]
                for _ in 0..<count {
                    let fieldNumber = Int(try u8())
                    fields[fieldNumber] = try value()
                }
                return .object(type: custom - 32, fields: fields)
            default:
                throw DecodeError(description: String(localized: "没见过的类型编号 \(String(describing: type))（偏移 \(String(describing: typeOffset))）"))
            }
        }
    }
}
