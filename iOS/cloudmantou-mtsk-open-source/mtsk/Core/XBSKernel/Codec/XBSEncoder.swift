//
//  XBSEncoder.swift
//  mtsk
//
//  把香色书源写回 `.xbs`：`XBSDecoder`（冻结）的逆过程，导出给官方 App 与本 App 导入。
//
//  格式：JSON 字节补零到 4 字节对齐，后面跟一个 32 位小端的原始长度，整体 XXTEA 加密，密钥与解码相同。
//  这正是 `XBSDecoder` 解密后读末尾 4 字节作长度的那种布局，也就是常见 xxtea 库带长度加密的结果。
//  `XXTEA.swift` 冻结且只有解密，加密写在这里。
//

import Foundation

enum XBSEncoder {
    /// 与 `XBSDecoder` 相同的密钥。
    private static let key = Data([0xe5, 0x87, 0xbc, 0xe8, 0xa4, 0x86, 0xe6, 0xbb, 0xbf, 0xe9, 0x87, 0x91, 0xe6, 0xba, 0xa1, 0xe5])
    private static let delta: UInt32 = 0x9E3779B9

    /// - Parameter json: 书源包的 JSON（「书源名 → 书源」的字典，与 `sourceModelList.xbs` 相同）。
    static func encode(_ json: Data) -> Data {
        var values = words(json)
        values.append(UInt32(json.count))
        return bytes(encrypt(values, key: words(key)))
    }

    /// 香色书源（各自的原始字典）合成一个 `.xbs`：按书源名作键，同名的后者覆盖前者（与官方导入一致）。
    static func package(_ sources: [[String: Any]]) throws -> Data {
        var container: [String: Any] = [:]
        for source in sources {
            let name = (source["sourceName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !name.isEmpty else { continue }
            container[name] = source
        }
        let json = try JSONSerialization.data(withJSONObject: container, options: [.sortedKeys, .withoutEscapingSlashes])
        return encode(json)
    }

    private static func encrypt(_ input: [UInt32], key: [UInt32]) -> [UInt32] {
        var values = input
        let count = values.count
        guard count >= 2 else { return values }
        var rounds = 6 + 52 / count
        var sum: UInt32 = 0
        var z = values[count - 1]
        while rounds > 0 {
            rounds -= 1
            sum = sum &+ delta
            let e = Int((sum >> 2) & 3)
            for index in 0..<(count - 1) {
                let y = values[index + 1]
                values[index] = values[index] &+ mx(sum: sum, y: y, z: z, p: index, e: e, key: key)
                z = values[index]
            }
            let y = values[0]
            values[count - 1] = values[count - 1] &+ mx(sum: sum, y: y, z: z, p: count - 1, e: e, key: key)
            z = values[count - 1]
        }
        return values
    }

    private static func mx(sum: UInt32, y: UInt32, z: UInt32, p: Int, e: Int, key: [UInt32]) -> UInt32 {
        (((z >> 5) ^ (y << 2)) &+ ((y >> 3) ^ (z << 4))) ^ ((sum ^ y) &+ (key[(p & 3) ^ e] ^ z))
    }

    /// 小端，不足 4 字节的尾部补零。
    private static func words(_ data: Data) -> [UInt32] {
        var result = [UInt32](repeating: 0, count: (data.count + 3) / 4)
        for (index, byte) in data.enumerated() {
            result[index >> 2] |= UInt32(byte) << ((index & 3) << 3)
        }
        return result
    }

    private static func bytes(_ values: [UInt32]) -> Data {
        var data = Data(capacity: values.count * 4)
        for value in values {
            data.append(UInt8(truncatingIfNeeded: value))
            data.append(UInt8(truncatingIfNeeded: value >> 8))
            data.append(UInt8(truncatingIfNeeded: value >> 16))
            data.append(UInt8(truncatingIfNeeded: value >> 24))
        }
        return data
    }
}
