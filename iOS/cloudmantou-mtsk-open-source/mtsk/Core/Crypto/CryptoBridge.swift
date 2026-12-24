//
//  CryptoBridge.swift
//  mtsk
//
//  Created by Codex on 2026/3/19.
//

import CommonCrypto
import CryptoKit
import Foundation
import Security

struct CryptoBridge {
    func md5(_ text: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func sha1(_ text: String) -> String {
        digest(text, length: Int(CC_SHA1_DIGEST_LENGTH)) { bytes, count, digestBuffer in
            _ = CC_SHA1(bytes, CC_LONG(count), digestBuffer.bindMemory(to: UInt8.self).baseAddress)
        }
    }

    func sha256(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func hmacSHA256(message: String, key: String) -> String {
        let keyData = SymmetricKey(data: Data(key.utf8))
        let signature = HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: keyData)
        return Data(signature).map { String(format: "%02x", $0) }.joined()
    }

    /// 16-bit MD5 (first 16 hex characters of standard 32-char MD5)
    func md5_16(_ text: String) -> String {
        let full = md5(text)
        return String(full.prefix(16))
    }

    /// Compute digest with arbitrary algorithm, returning hex string
    /// Supported algorithms: MD5, SHA1, SHA224, SHA256, SHA384, SHA512
    func digestHex(_ text: String, algorithm: String) -> String {
        let normalized = algorithm.uppercased().trimmingCharacters(in: .whitespaces)
        switch normalized {
        case "MD5":
            return md5(text)
        case "SHA1", "SHA-1":
            return sha1(text)
        case "SHA256", "SHA-256":
            return sha256(text)
        case "SHA224", "SHA-224":
            return digestSHA224(text)
        case "SHA384", "SHA-384":
            return digestSHA384(text)
        case "SHA512", "SHA-512":
            return digestSHA512(text)
        default:
            // Fallback to MD5 for unknown algorithms
            return md5(text)
        }
    }

    /// Compute raw digest Data for arbitrary input data and algorithm.
    /// Supported algorithms: MD5, SHA1, SHA-1, SHA224, SHA-224, SHA256, SHA-256, SHA384, SHA-384, SHA512, SHA-512.
    /// Throws ReaderError.parserFailure if algorithm is unknown.
    func digestData(_ data: Data, algorithm: String) throws -> Data {
        let normalized = algorithm.uppercased().trimmingCharacters(in: .whitespaces)
        switch normalized {
        case "MD5":
            return Data(Insecure.MD5.hash(data: data))
        case "SHA1", "SHA-1":
            return rawDigest(data: data, length: Int(CC_SHA1_DIGEST_LENGTH)) { bytes, count, buf in
                _ = CC_SHA1(bytes, CC_LONG(count), buf.bindMemory(to: UInt8.self).baseAddress)
            }
        case "SHA256", "SHA-256":
            return rawDigest(data: data, length: Int(CC_SHA256_DIGEST_LENGTH)) { bytes, count, buf in
                _ = CC_SHA256(bytes, CC_LONG(count), buf.bindMemory(to: UInt8.self).baseAddress)
            }
        case "SHA224", "SHA-224":
            return rawDigest(data: data, length: Int(CC_SHA224_DIGEST_LENGTH)) { bytes, count, buf in
                _ = CC_SHA224(bytes, CC_LONG(count), buf.bindMemory(to: UInt8.self).baseAddress)
            }
        case "SHA384", "SHA-384":
            return rawDigest(data: data, length: Int(CC_SHA384_DIGEST_LENGTH)) { bytes, count, buf in
                _ = CC_SHA384(bytes, CC_LONG(count), buf.bindMemory(to: UInt8.self).baseAddress)
            }
        case "SHA512", "SHA-512":
            return rawDigest(data: data, length: Int(CC_SHA512_DIGEST_LENGTH)) { bytes, count, buf in
                _ = CC_SHA512(bytes, CC_LONG(count), buf.bindMemory(to: UInt8.self).baseAddress)
            }
        default:
            throw ReaderError.parserFailure("java.security.NoSuchAlgorithmException: \(algorithm) MessageDigest not available")
        }
    }

    /// Compute digest returning Base64 string (Android compatible: digestBase64Str)
    func digestBase64Str(_ text: String, algorithm: String) -> String {
        let data = Data(text.utf8)
        let normalized = algorithm.uppercased().trimmingCharacters(in: .whitespaces)
        let digestData: Data
        switch normalized {
        case "MD5":
            digestData = Data(Insecure.MD5.hash(data: data))
        case "SHA1", "SHA-1":
            digestData = rawDigest(data: data, length: Int(CC_SHA1_DIGEST_LENGTH)) { bytes, count, buf in
                _ = CC_SHA1(bytes, CC_LONG(count), buf.bindMemory(to: UInt8.self).baseAddress)
            }
        case "SHA256", "SHA-256":
            digestData = rawDigest(data: data, length: Int(CC_SHA256_DIGEST_LENGTH)) { bytes, count, buf in
                _ = CC_SHA256(bytes, CC_LONG(count), buf.bindMemory(to: UInt8.self).baseAddress)
            }
        case "SHA224", "SHA-224":
            digestData = rawDigest(data: data, length: Int(CC_SHA224_DIGEST_LENGTH)) { bytes, count, buf in
                _ = CC_SHA224(bytes, CC_LONG(count), buf.bindMemory(to: UInt8.self).baseAddress)
            }
        case "SHA384", "SHA-384":
            digestData = rawDigest(data: data, length: Int(CC_SHA384_DIGEST_LENGTH)) { bytes, count, buf in
                _ = CC_SHA384(bytes, CC_LONG(count), buf.bindMemory(to: UInt8.self).baseAddress)
            }
        case "SHA512", "SHA-512":
            digestData = rawDigest(data: data, length: Int(CC_SHA512_DIGEST_LENGTH)) { bytes, count, buf in
                _ = CC_SHA512(bytes, CC_LONG(count), buf.bindMemory(to: UInt8.self).baseAddress)
            }
        default:
            // Fallback to MD5
            digestData = Data(Insecure.MD5.hash(data: data))
        }
        return digestData.base64EncodedString()
    }

    /// HMAC with arbitrary algorithm
    func hmacHex(message: String, algorithm: String, key: String) -> String {
        let normalized = algorithm.uppercased().trimmingCharacters(in: .whitespaces)
        switch normalized {
        case "MD5":
            return hmacMD5(message: message, key: key)
        case "SHA1", "SHA-1":
            return hmacSHA1(message: message, key: key)
        case "SHA256", "SHA-256":
            return hmacSHA256(message: message, key: key)
        case "SHA224", "SHA-224":
            return hmacSHA224(message: message, key: key)
        case "SHA384", "SHA-384":
            return hmacSHA384(message: message, key: key)
        case "SHA512", "SHA-512":
            return hmacSHA512(message: message, key: key)
        default:
            return hmacSHA256(message: message, key: key)
        }
    }

    func supportsHMACAlgorithm(_ algorithm: String) -> Bool {
        hmacParameters(for: algorithm) != nil
    }

    /// Compute raw HMAC bytes for a supported algorithm.
    func hmacData(_ messageData: Data, algorithm: String, key keyData: Data) -> Data? {
        guard let (ccAlgorithm, digestLength) = hmacParameters(for: algorithm) else { return nil }
        var output = [UInt8](repeating: 0, count: digestLength)
        messageData.withUnsafeBytes { mb in
            keyData.withUnsafeBytes { kb in
                CCHmac(ccAlgorithm, kb.baseAddress, keyData.count, mb.baseAddress, messageData.count, &output)
            }
        }
        return Data(output)
    }

    private func hmacParameters(for algorithm: String) -> (CCHmacAlgorithm, Int)? {
        var normalized = algorithm.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.hasPrefix("HMAC") {
            normalized = String(normalized.dropFirst(4))
        }
        normalized = normalized.replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "_", with: "")
        switch normalized {
        case "MD5": return (CCHmacAlgorithm(kCCHmacAlgMD5), Int(CC_MD5_DIGEST_LENGTH))
        case "SHA1": return (CCHmacAlgorithm(kCCHmacAlgSHA1), Int(CC_SHA1_DIGEST_LENGTH))
        case "SHA224": return (CCHmacAlgorithm(kCCHmacAlgSHA224), Int(CC_SHA224_DIGEST_LENGTH))
        case "SHA256": return (CCHmacAlgorithm(kCCHmacAlgSHA256), Int(CC_SHA256_DIGEST_LENGTH))
        case "SHA384": return (CCHmacAlgorithm(kCCHmacAlgSHA384), Int(CC_SHA384_DIGEST_LENGTH))
        case "SHA512": return (CCHmacAlgorithm(kCCHmacAlgSHA512), Int(CC_SHA512_DIGEST_LENGTH))
        default: return nil
        }
    }

    func signData(_ data: Data, algorithm: String, privateKeyDER: Data) -> Data? {
        guard let secKey = makeRSAKey(privateKeyDER.base64EncodedString(), keyClass: kSecAttrKeyClassPrivate) else {
            return nil
        }
        return SecKeyCreateSignature(
            secKey,
            rsaSignatureAlgorithm(algorithm),
            data as CFData,
            nil
        ) as Data?
    }

    func verifyData(_ data: Data, signature: Data, algorithm: String, publicKeyDER: Data) -> Bool {
        guard let secKey = makeRSAKey(publicKeyDER.base64EncodedString(), keyClass: kSecAttrKeyClassPublic) else {
            return false
        }
        return SecKeyVerifySignature(
            secKey,
            rsaSignatureAlgorithm(algorithm),
            data as CFData,
            signature as CFData,
            nil
        )
    }

    func rsaCryptData(
        _ data: Data,
        algorithm: String,
        keyDER: Data,
        encrypt: Bool,
        usePublicKey: Bool
    ) -> Data? {
        guard let secKey = makeRSAKey(
            keyDER.base64EncodedString(),
            keyClass: usePublicKey ? kSecAttrKeyClassPublic : kSecAttrKeyClassPrivate
        ) else {
            return nil
        }
        return secKeyOperation(
            key: secKey,
            operation: encrypt ? .encrypt : .decrypt,
            algorithm: rsaEncryptionAlgorithm(algorithm),
            data: data
        )
    }

    /// HMAC returning Base64 string (Android compatible: HMacBase64)
    func hmacBase64(message: String, algorithm: String, key: String) -> String {
        let messageData = Data(message.utf8)
        let keyData = Data(key.utf8)
        let normalized = algorithm.uppercased().trimmingCharacters(in: .whitespaces)
        let result: [UInt8]
        switch normalized {
        case "MD5":
            var hmac = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
            messageData.withUnsafeBytes { mb in keyData.withUnsafeBytes { kb in
                CCHmac(CCHmacAlgorithm(kCCHmacAlgMD5), kb.baseAddress, keyData.count, mb.baseAddress, messageData.count, &hmac)
            }}
            result = hmac
        case "SHA1", "SHA-1":
            var hmac = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
            messageData.withUnsafeBytes { mb in keyData.withUnsafeBytes { kb in
                CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA1), kb.baseAddress, keyData.count, mb.baseAddress, messageData.count, &hmac)
            }}
            result = hmac
        case "SHA224", "SHA-224":
            var hmac = [UInt8](repeating: 0, count: Int(CC_SHA224_DIGEST_LENGTH))
            messageData.withUnsafeBytes { mb in keyData.withUnsafeBytes { kb in
                CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA224), kb.baseAddress, keyData.count, mb.baseAddress, messageData.count, &hmac)
            }}
            result = hmac
        case "SHA384", "SHA-384":
            var hmac = [UInt8](repeating: 0, count: Int(CC_SHA384_DIGEST_LENGTH))
            messageData.withUnsafeBytes { mb in keyData.withUnsafeBytes { kb in
                CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA384), kb.baseAddress, keyData.count, mb.baseAddress, messageData.count, &hmac)
            }}
            result = hmac
        case "SHA512", "SHA-512":
            var hmac = [UInt8](repeating: 0, count: Int(CC_SHA512_DIGEST_LENGTH))
            messageData.withUnsafeBytes { mb in keyData.withUnsafeBytes { kb in
                CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA512), kb.baseAddress, keyData.count, mb.baseAddress, messageData.count, &hmac)
            }}
            result = hmac
        default: // SHA256
            var hmac = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
            messageData.withUnsafeBytes { mb in keyData.withUnsafeBytes { kb in
                CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA256), kb.baseAddress, keyData.count, mb.baseAddress, messageData.count, &hmac)
            }}
            result = hmac
        }
        return Data(result).base64EncodedString()
    }

    // MARK: - Legado symmetric crypto

    func encryptSymmetricData(
        _ data: Data,
        transformation: String,
        key: Data,
        iv: Data
    ) throws -> Data {
        if transformation.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "AES/GCM/NOPADDING" {
            guard [16, 24, 32].contains(key.count) else {
                throw ReaderError.parserFailure("Invalid AES-GCM key")
            }
            let nonce = try AES.GCM.Nonce(data: iv)
            let sealed = try AES.GCM.seal(data, using: SymmetricKey(data: key), nonce: nonce)
            return sealed.ciphertext + sealed.tag
        }
        return try cryptSymmetric(
            operation: CCOperation(kCCEncrypt),
            data: data,
            transformation: transformation,
            key: key,
            iv: iv
        )
    }

    func decryptSymmetricData(
        _ data: Data,
        transformation: String,
        key: Data,
        iv: Data
    ) throws -> Data {
        if transformation.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "AES/GCM/NOPADDING" {
            let tagSize = 16
            guard [16, 24, 32].contains(key.count), data.count >= tagSize else {
                throw ReaderError.parserFailure("Invalid AES-GCM key or authentication tag")
            }
            let box = try AES.GCM.SealedBox(
                nonce: AES.GCM.Nonce(data: iv),
                ciphertext: data.dropLast(tagSize),
                tag: data.suffix(tagSize)
            )
            return try AES.GCM.open(box, using: SymmetricKey(data: key))
        }
        return try cryptSymmetric(
            operation: CCOperation(kCCDecrypt),
            data: data,
            transformation: transformation,
            key: key,
            iv: iv
        )
    }

    // MARK: - Legado RSA and signatures

    func asymmetricEncrypt(
        _ input: String,
        algorithm: String,
        key: String,
        usePublicKey: Bool
    ) -> String {
        guard let secKey = makeRSAKey(key, keyClass: usePublicKey ? kSecAttrKeyClassPublic : kSecAttrKeyClassPrivate),
              let encrypted = secKeyOperation(
                key: secKey,
                operation: .encrypt,
                algorithm: rsaEncryptionAlgorithm(algorithm),
                data: Data(input.utf8)
              ) else {
            return ""
        }
        return encrypted.base64EncodedString()
    }

    func asymmetricDecrypt(
        _ input: String,
        algorithm: String,
        key: String,
        usePublicKey: Bool
    ) -> String {
        guard let cipherData = decodeCipherData(input),
              let secKey = makeRSAKey(key, keyClass: usePublicKey ? kSecAttrKeyClassPublic : kSecAttrKeyClassPrivate),
              let decrypted = secKeyOperation(
                key: secKey,
                operation: .decrypt,
                algorithm: rsaEncryptionAlgorithm(algorithm),
                data: cipherData
              ) else {
            return ""
        }
        return String(decoding: decrypted, as: UTF8.self)
    }

    func sign(
        _ input: String,
        algorithm: String,
        privateKey: String
    ) -> String {
        guard let secKey = makeRSAKey(privateKey, keyClass: kSecAttrKeyClassPrivate),
              let signature = SecKeyCreateSignature(
                secKey,
                rsaSignatureAlgorithm(algorithm),
                Data(input.utf8) as CFData,
                nil
              ) as Data? else {
            return ""
        }
        return signature.base64EncodedString()
    }

    func signHex(
        _ input: String,
        algorithm: String,
        privateKey: String
    ) -> String {
        guard let base64 = Data(base64Encoded: sign(input, algorithm: algorithm, privateKey: privateKey)) else {
            return ""
        }
        return base64.map { String(format: "%02x", $0) }.joined()
    }

    func verify(
        _ input: String,
        signature: String,
        algorithm: String,
        publicKey: String
    ) -> Bool {
        guard let secKey = makeRSAKey(publicKey, keyClass: kSecAttrKeyClassPublic),
              let signatureData = decodeCipherData(signature) else {
            return false
        }
        return SecKeyVerifySignature(
            secKey,
            rsaSignatureAlgorithm(algorithm),
            Data(input.utf8) as CFData,
            signatureData as CFData,
            nil
        )
    }

    // MARK: - Private helpers

    private func cryptSymmetric(
        operation: CCOperation,
        data: Data,
        transformation: String,
        key: Data,
        iv: Data
    ) throws -> Data {
        let parts = transformation
            .uppercased()
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        let algorithmName = parts.first ?? "AES"
        let mode = parts.count > 1 ? parts[1] : "CBC"
        let padding = parts.count > 2 ? parts[2] : "PKCS7PADDING"

        let algorithm: CCAlgorithm
        let keyLength: Int
        let blockSize: Int
        switch algorithmName {
        case "AES":
            algorithm = CCAlgorithm(kCCAlgorithmAES)
            keyLength = [16, 24, 32].first(where: { key.count <= $0 }) ?? 32
            blockSize = kCCBlockSizeAES128
        case "DES":
            algorithm = CCAlgorithm(kCCAlgorithmDES)
            keyLength = kCCKeySizeDES
            blockSize = kCCBlockSizeDES
        case "DESEDE", "3DES", "TRIPLEDES":
            algorithm = CCAlgorithm(kCCAlgorithm3DES)
            keyLength = kCCKeySize3DES
            blockSize = kCCBlockSizeDES
        default:
            throw ReaderError.parserFailure("不支持的对称加密算法：\(algorithmName)")
        }

        let keyData = normalizedSymmetricKey(key, algorithm: algorithmName, length: keyLength)
        let ivData = mode == "ECB" ? nil : normalizedSymmetricIV(iv, length: blockSize)
        var options = CCOptions()
        if mode == "ECB" {
            options |= CCOptions(kCCOptionECBMode)
        }
        if padding != "NOPADDING" && padding != "NO_PADDING" {
            options |= CCOptions(kCCOptionPKCS7Padding)
        }

        var output = Data(count: data.count + blockSize)
        let outputCapacity = output.count
        var outputLength = 0
        let status: CCCryptorStatus = output.withUnsafeMutableBytes { outputBuffer in
            data.withUnsafeBytes { dataBuffer in
                keyData.withUnsafeBytes { keyBuffer in
                    if let ivData {
                        return ivData.withUnsafeBytes { ivBuffer in
                            CCCrypt(
                                operation,
                                algorithm,
                                options,
                                keyBuffer.baseAddress,
                                keyData.count,
                                ivBuffer.baseAddress,
                                dataBuffer.baseAddress,
                                data.count,
                                outputBuffer.baseAddress,
                                outputCapacity,
                                &outputLength
                            )
                        }
                    }
                    return CCCrypt(
                        operation,
                        algorithm,
                        options,
                        keyBuffer.baseAddress,
                        keyData.count,
                        nil,
                        dataBuffer.baseAddress,
                        data.count,
                        outputBuffer.baseAddress,
                        outputCapacity,
                        &outputLength
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw ReaderError.parserFailure("对称加密操作失败：\(status)")
        }
        output.count = outputLength
        return output
    }

    private func normalizedSymmetricKey(_ key: Data, algorithm: String, length: Int) -> Data {
        if algorithm == "DESEDE" || algorithm == "3DES" || algorithm == "TRIPLEDES" {
            if key.count == 8 {
                return key + key + key
            }
            if key.count == 16 {
                return key + key.prefix(8)
            }
        }
        if key.count >= length {
            return Data(key.prefix(length))
        }
        return key + Data(repeating: 0, count: length - key.count)
    }

    private func normalizedSymmetricIV(_ iv: Data, length: Int) -> Data {
        if iv.count >= length {
            return Data(iv.prefix(length))
        }
        return iv + Data(repeating: 0, count: length - iv.count)
    }

    private func decodeCipherData(_ input: String) -> Data? {
        if let base64 = Data(base64Encoded: input, options: [.ignoreUnknownCharacters]) {
            return base64
        }
        let hex = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hex.count.isMultiple(of: 2),
              !hex.isEmpty,
              hex.unicodeScalars.allSatisfy({
                  ($0.value >= 48 && $0.value <= 57)
                      || ($0.value >= 65 && $0.value <= 70)
                      || ($0.value >= 97 && $0.value <= 102)
              }) else {
            return nil
        }
        var data = Data()
        data.reserveCapacity(hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }

    private func rsaEncryptionAlgorithm(_ transformation: String) -> SecKeyAlgorithm {
        let normalized = transformation.uppercased()
        if normalized.contains("OAEP") {
            if normalized.contains("SHA512") { return .rsaEncryptionOAEPSHA512 }
            if normalized.contains("SHA256") { return .rsaEncryptionOAEPSHA256 }
            if normalized.contains("SHA384") { return .rsaEncryptionOAEPSHA384 }
            return .rsaEncryptionOAEPSHA1
        }
        if normalized.contains("NOPADDING") {
            return .rsaEncryptionRaw
        }
        return .rsaEncryptionPKCS1
    }

    private func rsaSignatureAlgorithm(_ algorithm: String) -> SecKeyAlgorithm {
        let normalized = algorithm.uppercased()
        if normalized.contains("SHA512") { return .rsaSignatureMessagePKCS1v15SHA512 }
        if normalized.contains("SHA384") { return .rsaSignatureMessagePKCS1v15SHA384 }
        if normalized.contains("SHA1") || normalized.contains("SHA-1") {
            return .rsaSignatureMessagePKCS1v15SHA1
        }
        return .rsaSignatureMessagePKCS1v15SHA256
    }

    private enum SecKeyOperation {
        case encrypt
        case decrypt
    }

    private func secKeyOperation(
        key: SecKey,
        operation: SecKeyOperation,
        algorithm: SecKeyAlgorithm,
        data: Data
    ) -> Data? {
        guard SecKeyIsAlgorithmSupported(key, operation == .encrypt ? .encrypt : .decrypt, algorithm) else {
            return nil
        }
        var error: Unmanaged<CFError>?
        switch operation {
        case .encrypt:
            return SecKeyCreateEncryptedData(key, algorithm, data as CFData, &error) as Data?
        case .decrypt:
            return SecKeyCreateDecryptedData(key, algorithm, data as CFData, &error) as Data?
        }
    }

    private func makeRSAKey(_ material: String, keyClass: CFString) -> SecKey? {
        let data = decodeKeyMaterial(material)
        let candidates = rsaKeyCandidates(data, isPrivate: keyClass == kSecAttrKeyClassPrivate)
        let sizes = [512, 768, 1024, 1280, 1536, 2048, 3072, 4096]
        for candidate in candidates {
            for size in sizes {
                let attributes: [CFString: Any] = [
                    kSecAttrKeyType: kSecAttrKeyTypeRSA,
                    kSecAttrKeyClass: keyClass,
                    kSecAttrKeySizeInBits: size
                ]
                var error: Unmanaged<CFError>?
                if let key = SecKeyCreateWithData(candidate as CFData, attributes as CFDictionary, &error) {
                    return key
                }
            }
        }
        return nil
    }

    private func decodeKeyMaterial(_ material: String) -> Data {
        let trimmed = material.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = trimmed
            .replacingOccurrences(of: "-----BEGIN RSA PRIVATE KEY-----", with: "")
            .replacingOccurrences(of: "-----END RSA PRIVATE KEY-----", with: "")
            .replacingOccurrences(of: "-----BEGIN PRIVATE KEY-----", with: "")
            .replacingOccurrences(of: "-----END PRIVATE KEY-----", with: "")
            .replacingOccurrences(of: "-----BEGIN PUBLIC KEY-----", with: "")
            .replacingOccurrences(of: "-----END PUBLIC KEY-----", with: "")
            .replacingOccurrences(of: "-----BEGIN RSA PUBLIC KEY-----", with: "")
            .replacingOccurrences(of: "-----END RSA PUBLIC KEY-----", with: "")
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
        return Data(base64Encoded: body, options: [.ignoreUnknownCharacters]) ?? Data(trimmed.utf8)
    }

    private func rsaKeyCandidates(_ data: Data, isPrivate: Bool) -> [Data] {
        var candidates = [data]
        guard let root = derElement(in: data, offset: 0), root.tag == 0x30 else {
            return candidates
        }
        let children = derChildren(in: data, range: root.contentRange)
        if isPrivate, children.count >= 3, children[2].tag == 0x04 {
            candidates.append(Data(data[children[2].contentRange]))
        } else if !isPrivate, children.count >= 2, children[1].tag == 0x03 {
            let bitString = Data(data[children[1].contentRange])
            if bitString.first == 0 {
                candidates.append(Data(bitString.dropFirst()))
            }
        }
        return candidates
    }

    private struct DERElement {
        let tag: UInt8
        let contentRange: Range<Int>
        let nextOffset: Int
    }

    private func derElement(in data: Data, offset: Int) -> DERElement? {
        let bytes = [UInt8](data)
        guard offset + 2 <= bytes.count else { return nil }
        let tag = bytes[offset]
        let lengthByte = bytes[offset + 1]
        let contentLength: Int
        let headerLength: Int
        if lengthByte & 0x80 == 0 {
            contentLength = Int(lengthByte)
            headerLength = 2
        } else {
            let count = Int(lengthByte & 0x7f)
            guard count > 0, count <= 4, offset + 2 + count <= bytes.count else { return nil }
            contentLength = bytes[(offset + 2)..<(offset + 2 + count)]
                .reduce(0) { ($0 << 8) | Int($1) }
            headerLength = 2 + count
        }
        let contentStart = offset + headerLength
        let nextOffset = contentStart + contentLength
        guard nextOffset <= bytes.count else { return nil }
        return DERElement(
            tag: tag,
            contentRange: contentStart..<nextOffset,
            nextOffset: nextOffset
        )
    }

    private func derChildren(in data: Data, range: Range<Int>) -> [DERElement] {
        var children: [DERElement] = []
        var offset = range.lowerBound
        while offset < range.upperBound, let child = derElement(in: data, offset: offset) {
            children.append(child)
            offset = child.nextOffset
        }
        return children
    }

    private func digestSHA224(_ text: String) -> String {
        digest(text, length: Int(CC_SHA224_DIGEST_LENGTH)) { bytes, count, digestBuffer in
            _ = CC_SHA224(bytes, CC_LONG(count), digestBuffer.bindMemory(to: UInt8.self).baseAddress)
        }
    }

    private func digestSHA384(_ text: String) -> String {
        digest(text, length: Int(CC_SHA384_DIGEST_LENGTH)) { bytes, count, digestBuffer in
            _ = CC_SHA384(bytes, CC_LONG(count), digestBuffer.bindMemory(to: UInt8.self).baseAddress)
        }
    }

    private func digestSHA512(_ text: String) -> String {
        digest(text, length: Int(CC_SHA512_DIGEST_LENGTH)) { bytes, count, digestBuffer in
            _ = CC_SHA512(bytes, CC_LONG(count), digestBuffer.bindMemory(to: UInt8.self).baseAddress)
        }
    }

    private func hmacMD5(message: String, key: String) -> String {
        var hmac = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        let messageData = Data(message.utf8)
        let keyData = Data(key.utf8)
        messageData.withUnsafeBytes { messageBytes in
            keyData.withUnsafeBytes { keyBytes in
                CCHmac(CCHmacAlgorithm(kCCHmacAlgMD5), keyBytes.baseAddress, keyData.count, messageBytes.baseAddress, messageData.count, &hmac)
            }
        }
        return hmac.map { String(format: "%02x", $0) }.joined()
    }

    private func hmacSHA1(message: String, key: String) -> String {
        var hmac = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        let messageData = Data(message.utf8)
        let keyData = Data(key.utf8)
        messageData.withUnsafeBytes { messageBytes in
            keyData.withUnsafeBytes { keyBytes in
                CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA1), keyBytes.baseAddress, keyData.count, messageBytes.baseAddress, messageData.count, &hmac)
            }
        }
        return hmac.map { String(format: "%02x", $0) }.joined()
    }

    private func hmacSHA224(message: String, key: String) -> String {
        var hmac = [UInt8](repeating: 0, count: Int(CC_SHA224_DIGEST_LENGTH))
        let messageData = Data(message.utf8)
        let keyData = Data(key.utf8)
        messageData.withUnsafeBytes { messageBytes in
            keyData.withUnsafeBytes { keyBytes in
                CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA224), keyBytes.baseAddress, keyData.count, messageBytes.baseAddress, messageData.count, &hmac)
            }
        }
        return hmac.map { String(format: "%02x", $0) }.joined()
    }

    private func hmacSHA384(message: String, key: String) -> String {
        var hmac = [UInt8](repeating: 0, count: Int(CC_SHA384_DIGEST_LENGTH))
        let messageData = Data(message.utf8)
        let keyData = Data(key.utf8)
        messageData.withUnsafeBytes { messageBytes in
            keyData.withUnsafeBytes { keyBytes in
                CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA384), keyBytes.baseAddress, keyData.count, messageBytes.baseAddress, messageData.count, &hmac)
            }
        }
        return hmac.map { String(format: "%02x", $0) }.joined()
    }

    private func hmacSHA512(message: String, key: String) -> String {
        var hmac = [UInt8](repeating: 0, count: Int(CC_SHA512_DIGEST_LENGTH))
        let messageData = Data(message.utf8)
        let keyData = Data(key.utf8)
        messageData.withUnsafeBytes { messageBytes in
            keyData.withUnsafeBytes { keyBytes in
                CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA512), keyBytes.baseAddress, keyData.count, messageBytes.baseAddress, messageData.count, &hmac)
            }
        }
        return hmac.map { String(format: "%02x", $0) }.joined()
    }

    func aesDecryptCBC(base64Cipher: String, key: String, iv: String) throws -> String {
        guard let data = Data(base64Encoded: base64Cipher) else {
            throw ReaderError.parserFailure("AES 密文不是 base64")
        }
        let plain = try crypt(operation: CCOperation(kCCDecrypt), data: data, key: Data(key.utf8), iv: Data(iv.utf8))
        return String(decoding: plain, as: UTF8.self)
    }

    func aesEncryptCBC(plain: String, key: String, iv: String) throws -> String {
        let encrypted = try crypt(operation: CCOperation(kCCEncrypt), data: Data(plain.utf8), key: Data(key.utf8), iv: Data(iv.utf8))
        return encrypted.base64EncodedString()
    }

    // MARK: - Symmetric Crypto (legado-style)

    /// Creates a symmetric crypto object that can be used from JS
    /// Returns an object with encrypt/decrypt methods
    func createSymmetricCrypto(trans: String, key: String, iv: String) throws -> SymmetricCryptoObject {
        // Parse transformation string like "AES/ECB/PKCS5Padding"
        let parts = trans.uppercased().split(separator: "/")
        let algorithm = String(parts.first ?? "")
        let mode = parts.count > 1 ? String(parts[1]) : "CBC"
        let padding = parts.count > 2 ? String(parts[2]) : "PKCS5PADDING"

        return SymmetricCryptoObject(
            algorithm: algorithm,
            mode: mode,
            padding: padding,
            key: key,
            iv: iv
        )
    }

    /// Creates an asymmetric crypto object for RSA operations
    func createAsymmetricCrypto(trans: String) -> AsymmetricCryptoObject {
        return AsymmetricCryptoObject(algorithm: trans)
    }

    /// Creates a sign object for signature operations
    func createSign(algorithm: String) -> SignObject {
        return SignObject(algorithm: algorithm)
    }

    private func digest(_ text: String, length: Int, using body: (_ bytes: UnsafeRawPointer, _ count: Int, _ digestBuffer: UnsafeMutableRawBufferPointer) -> Void) -> String {
        let data = Data(text.utf8)
        var digest = Data(count: length)
        data.withUnsafeBytes { inputBuffer in
            digest.withUnsafeMutableBytes { outputBuffer in
                body(inputBuffer.baseAddress!, inputBuffer.count, outputBuffer)
            }
        }
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Raw digest returning Data (for Base64 encoding)
    private func rawDigest(data: Data, length: Int, using body: (_ bytes: UnsafeRawPointer, _ count: Int, _ digestBuffer: UnsafeMutableRawBufferPointer) -> Void) -> Data {
        var digest = Data(count: length)
        data.withUnsafeBytes { inputBuffer in
            digest.withUnsafeMutableBytes { outputBuffer in
                body(inputBuffer.baseAddress!, inputBuffer.count, outputBuffer)
            }
        }
        return digest
    }

    private func crypt(operation: CCOperation, data: Data, key: Data, iv: Data) throws -> Data {
        let keyData = normalized(data: key, length: kCCKeySizeAES128)
        let ivData = normalized(data: iv, length: kCCBlockSizeAES128)
        var outLength = Int(0)
        var outData = Data(count: data.count + kCCBlockSizeAES128)
        let outDataCount = outData.count

        let status = outData.withUnsafeMutableBytes { outBuffer in
            data.withUnsafeBytes { dataBuffer in
                keyData.withUnsafeBytes { keyBuffer in
                    ivData.withUnsafeBytes { ivBuffer in
                        CCCrypt(
                            operation,
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyBuffer.baseAddress,
                            keyData.count,
                            ivBuffer.baseAddress,
                            dataBuffer.baseAddress,
                            data.count,
                            outBuffer.baseAddress,
                            outDataCount,
                            &outLength
                        )
                    }
                }
            }
        }

        guard status == kCCSuccess else {
            throw ReaderError.parserFailure("AES 操作失败：\(status)")
        }
        outData.count = outLength
        return outData
    }

    private func normalized(data: Data, length: Int) -> Data {
        if data.count == length {
            return data
        }
        if data.count > length {
            return Data(data.prefix(length))
        }
        return data + Data(repeating: 0, count: length - data.count)
    }
}

// MARK: - Crypto Objects for legado JS bridge

/// Symmetric crypto object exposed to JS (e.g., AES)
struct SymmetricCryptoObject {
    let algorithm: String
    let mode: String
    let padding: String
    let key: String
    let iv: String

    /// Encrypt data (accepts string or base64)
    func encrypt(_ input: String) -> String {
        encryptBase64(input)
    }

    func encryptBase64(_ input: String) -> String {
        let data = Data(input.utf8)
        return (try? CryptoBridge().encryptSymmetricData(
            data,
            transformation: "\(algorithm)/\(mode)/\(padding)",
            key: Data(key.utf8),
            iv: Data(iv.utf8)
        ))?.base64EncodedString() ?? ""
    }

    func encryptHex(_ input: String) -> String {
        guard let encrypted = try? CryptoBridge().encryptSymmetricData(
            Data(input.utf8),
            transformation: "\(algorithm)/\(mode)/\(padding)",
            key: Data(key.utf8),
            iv: Data(iv.utf8)
        ) else {
            return ""
        }
        return encrypted.map { String(format: "%02x", $0) }.joined()
    }

    /// Decrypt data (returns string)
    func decrypt(_ input: String) -> String {
        guard let data = Data(base64Encoded: input, options: [.ignoreUnknownCharacters]) else {
            return ""
        }
        guard let decrypted = try? CryptoBridge().decryptSymmetricData(
            data,
            transformation: "\(algorithm)/\(mode)/\(padding)",
            key: Data(key.utf8),
            iv: Data(iv.utf8)
        ) else {
            return ""
        }
        return String(decoding: decrypted, as: UTF8.self)
    }
}

/// Asymmetric crypto object for RSA operations
struct AsymmetricCryptoObject {
    let algorithm: String

    func encrypt(_ input: String, key: String, usePublicKey: Bool = true) -> String {
        CryptoBridge().asymmetricEncrypt(
            input,
            algorithm: algorithm,
            key: key,
            usePublicKey: usePublicKey
        )
    }

    func encryptBase64(_ input: String, key: String, usePublicKey: Bool = true) -> String {
        encrypt(input, key: key, usePublicKey: usePublicKey)
    }

    func encryptHex(_ input: String, key: String, usePublicKey: Bool = true) -> String {
        guard let base64 = Data(base64Encoded: encrypt(input, key: key, usePublicKey: usePublicKey)) else {
            return ""
        }
        return base64.map { String(format: "%02x", $0) }.joined()
    }

    func decrypt(_ input: String, key: String, usePublicKey: Bool = true) -> String {
        CryptoBridge().asymmetricDecrypt(
            input,
            algorithm: algorithm,
            key: key,
            usePublicKey: usePublicKey
        )
    }
}

/// Sign object for signature operations
struct SignObject {
    let algorithm: String

    func sign(_ input: String, privateKey: String) -> String {
        CryptoBridge().sign(input, algorithm: algorithm, privateKey: privateKey)
    }

    func signHex(_ input: String, privateKey: String) -> String {
        CryptoBridge().signHex(input, algorithm: algorithm, privateKey: privateKey)
    }

    func verify(_ input: String, signature: String, publicKey: String) -> Bool {
        CryptoBridge().verify(
            input,
            signature: signature,
            algorithm: algorithm,
            publicKey: publicKey
        )
    }
}
