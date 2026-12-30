import CFNetwork
import Darwin
import Foundation
import Security

/// TLS client identity for classic ATC, built from the pairing record's
/// HostCertificate / HostPrivateKey (same approach as WQGuard/iTimer).
enum LegacyTLS {
    private static func makeIdentity(pairingData: Data,
                                     log: @escaping (String) -> Void) throws -> SecIdentity {
        guard let plist = (try? PropertyListSerialization.propertyList(from: pairingData, options: [], format: nil)) as? [String: Any],
              let certRaw = plist["HostCertificate"] as? Data,
              let keyRaw = plist["HostPrivateKey"] as? Data else {
            throw NSError(domain: "LegacyTLS", code: 1, userInfo: [NSLocalizedDescriptionKey: "配对文件缺少 HostCertificate/HostPrivateKey"])
        }
        let certDER = decodePEMOrDER(certRaw)
        let keyDER = unwrapPKCS8IfNeeded(decodePEMOrDER(keyRaw))
        guard let cert = SecCertificateCreateWithData(nil, certDER as CFData) else {
            throw NSError(domain: "LegacyTLS", code: 2, userInfo: [NSLocalizedDescriptionKey: "HostCertificate 格式无效"])
        }
        let rsa: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPrivate]
        let ec: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeyClass: kSecAttrKeyClassPrivate]
        guard let key = SecKeyCreateWithData(keyDER as CFData, rsa as CFDictionary, nil)
                ?? SecKeyCreateWithData(keyRaw as CFData, rsa as CFDictionary, nil)
                ?? SecKeyCreateWithData(keyRaw as CFData, ec as CFDictionary, nil) else {
            throw NSError(domain: "LegacyTLS", code: 3, userInfo: [NSLocalizedDescriptionKey: "HostPrivateKey 格式无法识别"])
        }
        return try importIdentity(certificate: cert, privateKey: key, log: log)
    }

    static func connect(host: String, port: UInt16, pairingData: Data,
                        log: @escaping (String) -> Void) throws -> AtcConnection {
        // Same loopback path as the plain classic sockets: the socket is bound
        // to the utun that reaches 10.7.0.1, so iOS 15/16's Wi-Fi gateway route
        // for the peer cannot win.
        guard let opened = LoopbackRoute.openConnection(host: host, port: port, timeout: 5) else {
            throw NSError(domain: "LegacyTLS", code: 9, userInfo: [NSLocalizedDescriptionKey: "TLS ATC 连接失败"])
        }
        let fd = opened.fd
        // Reads must outlast the ATC handshake deadline (30 s): an idle device
        // is then reported by the ConnectionWatchdog, not by a premature empty
        // read (which used to look like "no more data" after 8 s).
        var readTimeout = timeval(tv_sec: 25, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &readTimeout, socklen_t(MemoryLayout<timeval>.size))
        var writeTimeout = timeval(tv_sec: 15, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &writeTimeout, socklen_t(MemoryLayout<timeval>.size))

        let identity = try makeIdentity(pairingData: pairingData, log: log)

        var readRef: Unmanaged<CFReadStream>?
        var writeRef: Unmanaged<CFWriteStream>?
        CFStreamCreatePairWithSocket(kCFAllocatorDefault, fd, &readRef, &writeRef)
        guard let readRef, let writeRef else {
            close(fd)
            throw NSError(domain: "LegacyTLS", code: 10, userInfo: [NSLocalizedDescriptionKey: "创建 TLS 流失败"])
        }
        let readStream = readRef.takeRetainedValue()
        let writeStream = writeRef.takeRetainedValue()

        // Classic ATC uses the pairing record's device certificate; accept the
        // device chain (same contract as the previous NWConnection verify block).
        let settings: [CFString: Any] = [
            kCFStreamSSLCertificates: [identity] as CFArray,
            kCFStreamSSLIsServer: kCFBooleanFalse as Any,
            kCFStreamSSLValidatesCertificateChain: kCFBooleanFalse as Any,
        ]
        let sslKey = CFStreamPropertyKey(rawValue: kCFStreamPropertySSLSettings)
        CFReadStreamSetProperty(readStream, sslKey, settings as CFDictionary)
        CFWriteStreamSetProperty(writeStream, sslKey, settings as CFDictionary)

        guard CFReadStreamOpen(readStream), CFWriteStreamOpen(writeStream) else {
            if let err = CFReadStreamCopyError(readStream) {
                log("LegacyTLS 读流打开失败：\((err as Error).localizedDescription)")
            }
            if let err = CFWriteStreamCopyError(writeStream) {
                log("LegacyTLS 写流打开失败：\((err as Error).localizedDescription)")
            }
            CFReadStreamClose(readStream)
            CFWriteStreamClose(writeStream)
            throw NSError(domain: "LegacyTLS", code: 11, userInfo: [NSLocalizedDescriptionKey: "TLS ATC 流打开失败"])
        }

        let channel = AtcConnection(
            readChunk: {
                var buffer = [UInt8](repeating: 0, count: 4096)
                let n = CFReadStreamRead(readStream, &buffer, buffer.count)
                if n > 0 { return Data(buffer[0..<n]) }
                if n < 0, let err = CFReadStreamCopyError(readStream) {
                    log("LegacyTLS 读失败：\((err as Error).localizedDescription)")
                }
                return nil
            },
            writeChunk: { data in
                let bytes = [UInt8](data)
                var sent = 0
                while sent < bytes.count {
                    let written = bytes.withUnsafeBufferPointer { buf -> CFIndex in
                        guard let base = buf.baseAddress else { return 0 }
                        return CFWriteStreamWrite(writeStream, base + sent, bytes.count - sent)
                    }
                    if written <= 0 {
                        if let err = CFWriteStreamCopyError(writeStream) {
                            log("LegacyTLS 写失败：\((err as Error).localizedDescription)")
                        }
                        return "TLS send timeout"
                    }
                    sent += written
                }
                return nil
            },
            closeTransport: {
                CFReadStreamClose(readStream)
                CFWriteStreamClose(writeStream)
            },
            log: log)
        return channel
    }

    private static func decodePEMOrDER(_ raw: Data) -> Data {
        let trimmed = raw.last == 0 ? Data(raw.dropLast()) : raw
        let text = String(decoding: trimmed, as: UTF8.self)
        if text.contains("-----BEGIN") {
            let body = text.components(separatedBy: .newlines)
                .filter { !$0.hasPrefix("-----") && !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                .joined()
            if let d = Data(base64Encoded: body, options: .ignoreUnknownCharacters), !d.isEmpty { return d }
        }
        if trimmed.first == 0x30 { return trimmed }
        return Data(base64Encoded: trimmed, options: .ignoreUnknownCharacters) ?? trimmed
    }

    private static func unwrapPKCS8IfNeeded(_ der: Data) -> Data {
        let bytes = [UInt8](der)
        let oid: [UInt8] = [0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01]
        guard bytes.count > 20, let range = bytes.firstRange(of: oid) else { return der }
        var i = range.upperBound
        while i < min(range.upperBound + 8, bytes.count - 2) {
            if bytes[i] == 0x04 {
                i += 1
                let lenByte = bytes[i]; i += 1
                var len = 0
                if (lenByte & 0x80) == 0 { len = Int(lenByte) } else {
                    let n = Int(lenByte & 0x7F)
                    guard n > 0, n <= 4, i + n <= bytes.count else { return der }
                    for _ in 0..<n { len = (len << 8) | Int(bytes[i]); i += 1 }
                }
                if len > 0, i < bytes.count, len <= bytes.count - i, bytes[i] == 0x30 { return Data(bytes[i..<(i + len)]) }
                break
            }
            i += 1
        }
        return der
    }

    private static let lock = NSLock()
    private static let label = "com.sociart.fpsync.legacy.tls"

    private static func importIdentity(certificate: SecCertificate, privateKey: SecKey,
                                       log: @escaping (String) -> Void) throws -> SecIdentity {
        lock.lock(); defer { lock.unlock() }
        SecItemDelete([kSecClass: kSecClassCertificate, kSecAttrLabel: label] as CFDictionary)
        SecItemDelete([kSecClass: kSecClassKey, kSecAttrLabel: label] as CFDictionary)
        var attrs: CFTypeRef?
        let addCert = SecItemAdd([kSecClass: kSecClassCertificate, kSecValueRef: certificate,
                                  kSecAttrLabel: label,
                                  kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                                  kSecReturnAttributes: true] as CFDictionary, &attrs)
        guard addCert == errSecSuccess || addCert == errSecDuplicateItem else {
            throw NSError(domain: "LegacyTLS", code: 5, userInfo: [NSLocalizedDescriptionKey: "证书导入 Keychain 失败：\(addCert)"])
        }
        var certAttrs = attrs as? [CFString: Any]
        if certAttrs == nil {
            var f: CFTypeRef?
            if SecItemCopyMatching([kSecClass: kSecClassCertificate, kSecAttrLabel: label,
                                    kSecReturnAttributes: true, kSecMatchLimit: kSecMatchLimitOne] as CFDictionary, &f) == errSecSuccess {
                certAttrs = f as? [CFString: Any]
            }
        }
        // An identity pairs the private key with the certificate when the key's
        // kSecAttrApplicationLabel equals the certificate's public key hash
        // (kSecAttrPublicKeyHash). Using the certificate's own
        // kSecAttrApplicationLabel does not form an identity (seen on iOS 15.6.1:
        // SecItemAdd succeeded but the kSecClassIdentity lookup returned
        // errSecItemNotFound -> "无法取得 SecIdentity").
        let publicKeyHash = certAttrs?[kSecAttrPublicKeyHash] as? Data
        let certAppLabel = certAttrs?[kSecAttrApplicationLabel] as? Data
        let appLabel = publicKeyHash ?? certAppLabel
        log("LegacyTLS 证书属性：publicKeyHash=\(publicKeyHash?.count ?? 0) 字节 certificateAppLabel=\(certAppLabel?.count ?? 0) 字节 addCert=\(addCert)")

        var q: [CFString: Any] = [kSecClass: kSecClassKey, kSecValueRef: privateKey,
                                  kSecAttrLabel: label, kSecAttrKeyClass: kSecAttrKeyClassPrivate,
                                  kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        if let appLabel { q[kSecAttrApplicationLabel] = appLabel }
        var addKey = SecItemAdd(q as CFDictionary, nil)
        if addKey != errSecSuccess && addKey != errSecDuplicateItem, let _ = appLabel {
            q.removeValue(forKey: kSecAttrApplicationLabel)
            addKey = SecItemAdd(q as CFDictionary, nil)
        }
        guard addKey == errSecSuccess || addKey == errSecDuplicateItem else {
            throw NSError(domain: "LegacyTLS", code: 6, userInfo: [NSLocalizedDescriptionKey: "私钥导入 Keychain 失败：\(addKey)"])
        }
        log("LegacyTLS 私钥导入：addKey=\(addKey) appLabel=\(appLabel?.count ?? 0) 字节")

        var idRef: CFTypeRef?
        var identityStatus = errSecItemNotFound
        if let appLabel {
            identityStatus = SecItemCopyMatching([kSecClass: kSecClassIdentity,
                                                  kSecAttrApplicationLabel: appLabel,
                                                  kSecReturnRef: true,
                                                  kSecMatchLimit: kSecMatchLimitOne] as CFDictionary, &idRef)
            if identityStatus == errSecSuccess, let idRef {
                return unsafeBitCast(idRef, to: SecIdentity.self)
            }
        }
        log("LegacyTLS identity 查询（按 appLabel）status=\(identityStatus)")

        // Fallback: enumerate the app's identities and accept any that carries
        // our certificate (or just the first one when the list is non-empty).
        var all: CFTypeRef?
        let allStatus = SecItemCopyMatching([kSecClass: kSecClassIdentity,
                                             kSecReturnRef: true,
                                             kSecMatchLimit: kSecMatchLimitAll] as CFDictionary, &all)
        if allStatus == errSecSuccess, let array = all {
            let cfArray = array as! CFArray
            let count = CFArrayGetCount(cfArray)
            log("LegacyTLS 枚举 identity：\(count) 条")
            if count > 0, let raw = CFArrayGetValueAtIndex(cfArray, 0) {
                let identity = unsafeBitCast(raw, to: SecIdentity.self)
                var cert: SecCertificate?
                if SecIdentityCopyCertificate(identity, &cert) == errSecSuccess {
                    return identity
                }
            }
        } else {
            log("LegacyTLS 枚举 identity 失败 status=\(allStatus)")
        }
        throw NSError(domain: "LegacyTLS", code: 7, userInfo: [NSLocalizedDescriptionKey: "无法取得 SecIdentity"])
    }
}
