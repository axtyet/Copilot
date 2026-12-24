//
//  XBSDecoder.swift
//  mtsk
//
//  Created by Codex on 2026/3/20.
//

import Foundation

struct XBSDecoder {
    private let key = Data([0xe5, 0x87, 0xbc, 0xe8, 0xa4, 0x86, 0xe6, 0xbb, 0xbf, 0xe9, 0x87, 0x91, 0xe6, 0xba, 0xa1, 0xe5])

    func decode(_ data: Data) throws -> Data {
        if Self.isJSONObject(data) {
            return data
        }

        guard let decrypted = XXTEA.decrypt(data, key: key), decrypted.count >= 4 else {
            throw ReaderError.invalidXBS
        }

        if let jsonData = Self.trimmedJSONPayload(from: decrypted) {
            return jsonData
        }

        let payloadLengthOffset = decrypted.count - 4
        guard payloadLengthOffset >= 0, decrypted.count > payloadLengthOffset else {
            throw ReaderError.invalidXBS
        }

        let payloadLength = decrypted.withUnsafeBytes { rawBuffer -> UInt32 in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            let start = payloadLengthOffset
            let end = start + 4
            guard end <= bytes.count else { return 0 }
            return UInt32(bytes[start])
                | (UInt32(bytes[start + 1]) << 8)
                | (UInt32(bytes[start + 2]) << 16)
                | (UInt32(bytes[start + 3]) << 24)
        }

        let payloadCount = Int(payloadLength)
        guard payloadCount >= 0, payloadCount <= payloadLengthOffset else {
            throw ReaderError.invalidXBS
        }

        return decrypted.prefix(payloadCount)
    }

    private static func trimmedJSONPayload(from data: Data) -> Data? {
        var end = data.endIndex
        while end > data.startIndex {
            let byte = data[data.index(before: end)]
            guard byte == 0 || byte == 9 || byte == 10 || byte == 13 || byte == 32 else {
                break
            }
            end = data.index(before: end)
        }

        let trimmed = data[..<end]
        guard isJSONObject(trimmed) else { return nil }
        return Data(trimmed)
    }

    private static func isJSONObject<D: DataProtocol>(_ data: D) -> Bool {
        guard !data.isEmpty else { return false }
        return (try? JSONSerialization.jsonObject(with: Data(data))) != nil
    }
}
