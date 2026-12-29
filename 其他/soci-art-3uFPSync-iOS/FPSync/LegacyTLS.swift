import Foundation
import Security
import Network

/// TLS client identity for classic ATC, built from the pairing record's
/// HostCertificate / HostPrivateKey (same approach as WQGuard/iTimer).
enum LegacyTLS {
    static func makeOptions(pairingData: Data) throws -> NWProtocolTLS.Options {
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
        let identity = try importIdentity(certificate: cert, privateKey: key)
        guard let nwIdentity = sec_identity_create(identity) else {
            throw NSError(domain: "LegacyTLS", code: 4, userInfo: [NSLocalizedDescriptionKey: "无法创建 TLS identity"])
        }
        let tls = NWProtocolTLS.Options()
        let sec = tls.securityProtocolOptions
        sec_protocol_options_set_local_identity(sec, nwIdentity)
        sec_protocol_options_set_min_tls_protocol_version(sec, .TLSv12)
        sec_protocol_options_set_verify_block(sec, { _, trust, done in
            let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
            // Classic ATC uses the pairing record's device certificate; accept the
            // device chain when it differs from our host certificate.
            if let chain = SecTrustCopyCertificateChain(secTrust) as? [SecCertificate], let leaf = chain.first {
                let leafDER = SecCertificateCopyData(leaf) as Data
                let hostDER = SecCertificateCopyData(cert) as Data
                done(leafDER != hostDER)
            } else {
                done(false)
            }
        }, DispatchQueue(label: "fpsync.legacy.tlsverify"))
        return tls
    }

    static func connect(host: String, port: UInt16, pairingData: Data,
                        log: @escaping (String) -> Void) throws -> AtcConnection {
        let options = try makeOptions(pairingData: pairingData)
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 5
        let params = NWParameters(tls: options, tcp: tcp)
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw NSError(domain: "LegacyTLS", code: 8, userInfo: [NSLocalizedDescriptionKey: "无效端口"])
        }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        let queue = DispatchQueue(label: "fpsync.legacy.tls")
        let sema = DispatchSemaphore(value: 0)
        var ready = false
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: ready = true; sema.signal()
            case .failed, .waiting, .cancelled: sema.signal()
            default: break
            }
        }
        connection.start(queue: queue)
        if sema.wait(timeout: .now() + 6.0) == .timedOut || !ready {
            connection.cancel()
            throw NSError(domain: "LegacyTLS", code: 9, userInfo: [NSLocalizedDescriptionKey: "TLS ATC 连接失败"])
        }
        let channel = AtcConnection(
            readChunk: {
                let s = DispatchSemaphore(value: 0)
                var out: Data?
                connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
                    out = data; s.signal()
                }
                if s.wait(timeout: .now() + 8) == .timedOut { return nil }
                return out
            },
            writeChunk: { data in
                let s = DispatchSemaphore(value: 0)
                var errText: String?
                connection.send(content: data, completion: .contentProcessed { err in
                    if let err { errText = "\(err)" }
                    s.signal()
                })
                if s.wait(timeout: .now() + 8) == .timedOut { return "TLS send timeout" }
                return errText
            },
            closeTransport: { connection.cancel() },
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

    private static func importIdentity(certificate: SecCertificate, privateKey: SecKey) throws -> SecIdentity {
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
        var appLabel = (attrs as? [CFString: Any])?[kSecAttrApplicationLabel] as? Data
        if appLabel == nil {
            var f: CFTypeRef?
            if SecItemCopyMatching([kSecClass: kSecClassCertificate, kSecAttrLabel: label,
                                    kSecReturnAttributes: true, kSecMatchLimit: kSecMatchLimitOne] as CFDictionary, &f) == errSecSuccess {
                appLabel = (f as? [CFString: Any])?[kSecAttrApplicationLabel] as? Data
            }
        }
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
        var idRef: CFTypeRef?
        if let appLabel, SecItemCopyMatching([kSecClass: kSecClassIdentity, kSecAttrApplicationLabel: appLabel,
                                             kSecReturnRef: true, kSecMatchLimit: kSecMatchLimitOne] as CFDictionary, &idRef) == errSecSuccess,
           let idRef { return unsafeBitCast(idRef, to: SecIdentity.self) }
        throw NSError(domain: "LegacyTLS", code: 7, userInfo: [NSLocalizedDescriptionKey: "无法取得 SecIdentity"])
    }
}
