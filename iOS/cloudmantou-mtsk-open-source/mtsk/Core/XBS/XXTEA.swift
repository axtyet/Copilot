//
//  XXTEA.swift
//  mtsk
//
//  Created by Codex on 2026/3/20.
//

import Foundation

enum XXTEA {
    private static let delta: UInt32 = 0x9E3779B9

    static func decrypt(_ data: Data, key: Data) -> Data? {
        guard !data.isEmpty else { return data }
        let blocks = toUInt32Array(data, includeLength: false)
        let keyBlocks = toKeyArray(key)
        guard let decryptedBlocks = decrypt(blocks, key: keyBlocks) else {
            return nil
        }
        return toData(decryptedBlocks, includeLength: false)
    }

    private static func decrypt(_ values: [UInt32], key: [UInt32]) -> [UInt32]? {
        let count = values.count
        guard count >= 2 else { return values }

        var result = values
        let rounds = 6 + 52 / count
        var sum = UInt32(rounds) &* delta
        var y = result[0]
        var z: UInt32

        while sum != 0 {
            let e = (sum >> 2) & 3
            for index in stride(from: count - 1, to: 0, by: -1) {
                z = result[index - 1]
                result[index] = result[index] &- mx(sum: sum, y: y, z: z, p: index, e: Int(e), key: key)
                y = result[index]
            }
            z = result[count - 1]
            result[0] = result[0] &- mx(sum: sum, y: y, z: z, p: 0, e: Int(e), key: key)
            y = result[0]
            sum = sum &- delta
        }

        return result
    }

    private static func mx(sum: UInt32, y: UInt32, z: UInt32, p: Int, e: Int, key: [UInt32]) -> UInt32 {
        let part1 = ((z >> 5) ^ (y << 2)) &+ ((y >> 3) ^ (z << 4))
        let part2 = (sum ^ y) &+ (key[(p & 3) ^ e] ^ z)
        return part1 ^ part2
    }

    private static func toUInt32Array(_ data: Data, includeLength: Bool) -> [UInt32] {
        let count = (data.count + 3) / 4
        var result = Array(repeating: UInt32(0), count: includeLength ? count + 1 : count)

        for (index, byte) in data.enumerated() {
            result[index >> 2] |= UInt32(byte) << ((index & 3) << 3)
        }
        if includeLength {
            result[count] = UInt32(data.count)
        }
        return result
    }

    private static func toKeyArray(_ data: Data) -> [UInt32] {
        var result = toUInt32Array(data, includeLength: false)
        while result.count < 4 {
            result.append(0)
        }
        return Array(result.prefix(4))
    }

    private static func toData(_ values: [UInt32], includeLength: Bool) -> Data {
        let length: Int
        if includeLength, let last = values.last {
            length = Int(last)
        } else {
            length = values.count << 2
        }

        var data = Data(count: values.count << 2)
        data.withUnsafeMutableBytes { bytes in
            guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return
            }
            for (index, value) in values.enumerated() {
                let offset = index << 2
                base[offset] = UInt8(truncatingIfNeeded: value)
                base[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
                base[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
                base[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
            }
        }
        return data.prefix(length)
    }
}
