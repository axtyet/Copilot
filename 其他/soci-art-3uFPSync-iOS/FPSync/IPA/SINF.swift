import Foundation

struct SINFProcessOutcome {
    let data: Data
    let modified: Bool
}

struct SINFDecrypted {
    let clear: [UInt8]
    let user: [UInt8]
    let key: [UInt8]
    let name: String
    let iviv: [UInt8]
    let trailerLength: Int
}

struct SINFAtom {
    var type: String
    var payload: [UInt8]
}

enum SINFAtomCodec {
    /// clear 内（"itun" magic 之后）的 atom 位置；样本最后一个 name atom 会被 8 字节零尾截断。
    struct InnerAtom {
        let type: String
        let payloadOffset: Int
        let payloadLength: Int
        let declaredPayloadLength: Int
        let truncated: Bool
    }

    static func beU32(_ bytes: [UInt8], _ offset: Int) -> Int {
        (Int(bytes[offset]) << 24) | (Int(bytes[offset + 1]) << 16) | (Int(bytes[offset + 2]) << 8) | Int(bytes[offset + 3])
    }

    static func typeString(_ bytes: [UInt8], _ offset: Int) -> String {
        String(decoding: bytes[offset..<(offset + 4)], as: UTF8.self)
    }

    static func parse(_ bytes: [UInt8]) throws -> [SINFAtom] {
        var atoms: [SINFAtom] = []
        var offset = 0
        while offset < bytes.count {
            guard offset + 8 <= bytes.count else {
                throw IPAPersonalizerError.sinfMalformed(String(format: L("atom 头部被截断（偏移 %d）"), Int(offset)))
            }
            let size = beU32(bytes, offset)
            let type = typeString(bytes, offset + 4)
            guard size >= 8, offset + size <= bytes.count else {
                throw IPAPersonalizerError.sinfMalformed(String(format: L("atom %@ 大小无效（偏移 %d，大小 %d）"), String(type), Int(offset), Int(size)))
            }
            atoms.append(SINFAtom(type: type, payload: Array(bytes[(offset + 8)..<(offset + size)])))
            offset += size
        }
        return atoms
    }

    static func serialize(_ atoms: [SINFAtom]) throws -> [UInt8] {
        var out: [UInt8] = []
        for atom in atoms {
            let typeBytes = Array(atom.type.utf8)
            guard typeBytes.count == 4 else {
                throw IPAPersonalizerError.sinfMalformed(String(format: L("atom 类型不是 4 字节：%@"), String(atom.type)))
            }
            let size = atom.payload.count + 8
            guard size <= Int(UInt32.max) else {
                throw IPAPersonalizerError.sinfMalformed(L("atom 过大"))
            }
            let s = UInt32(size)
            out.append(UInt8((s >> 24) & 0xFF))
            out.append(UInt8((s >> 16) & 0xFF))
            out.append(UInt8((s >> 8) & 0xFF))
            out.append(UInt8(s & 0xFF))
            out.append(contentsOf: typeBytes)
            out.append(contentsOf: atom.payload)
        }
        return out
    }

    static func parseInner(_ clear: [UInt8]) throws -> [InnerAtom] {
        guard clear.count >= 4, Array(clear[0..<4]) == Array("itun".utf8) else {
            throw IPAPersonalizerError.sinfNotC1F2
        }
        var atoms: [InnerAtom] = []
        var offset = 4
        while offset < clear.count {
            guard offset + 8 <= clear.count else {
                if clear[offset...].allSatisfy({ $0 == 0 }) { break }
                throw IPAPersonalizerError.sinfMalformed(String(format: L("内部 atom 头部被截断（偏移 %d）"), Int(offset)))
            }
            let size = beU32(clear, offset)
            let type = typeString(clear, offset + 4)
            guard size >= 8 else {
                throw IPAPersonalizerError.sinfMalformed(String(format: L("内部 atom %@ 大小无效（偏移 %d，大小 %d）"), String(type), Int(offset), Int(size)))
            }
            let payloadOffset = offset + 8
            let declaredPayload = size - 8
            if payloadOffset + declaredPayload <= clear.count {
                atoms.append(InnerAtom(type: type, payloadOffset: payloadOffset, payloadLength: declaredPayload, declaredPayloadLength: declaredPayload, truncated: false))
                offset = payloadOffset + declaredPayload
            } else if payloadOffset <= clear.count && type == "name" {
                // 样本 priv 尾部 8 个零被剥出密文，导致 name atom 声明长度比密文内可用的多 8 字节。
                atoms.append(InnerAtom(type: type, payloadOffset: payloadOffset, payloadLength: clear.count - payloadOffset, declaredPayloadLength: declaredPayload, truncated: true))
                offset = clear.count
            } else {
                throw IPAPersonalizerError.sinfMalformed(String(format: L("内部 atom %@ 越界（偏移 %d）"), String(type), Int(offset)))
            }
        }
        return atoms
    }
}

enum SINFProcessor {
    /// 再個性化のターゲット口座。user/key は SINF の外層 selector、buyer は name、
    /// credentialHex はその口座の 16 バイト鍵（hex）。priv は K=credential^0x30 で再暗号化する。
    struct Target {
        let user: [UInt8]
        let key: [UInt8]
        let buyer: String
        let credentialHex: String

        /// 3uTools/公開 c1f2 口座（selector e3cfae50 / key 00000002）。鍵は公開。
        static let c1f2 = Target(user: [0xE3, 0xCF, 0xAE, 0x50], key: [0x00, 0x00, 0x00, 0x02],
                                 buyer: "Anonymous", credentialHex: "c1f2fa8a9545286ebdc7dc59efc4ca3e")
        /// 爱思助手 i4 の a775 共有口座（selector a775eea7 / key 00000005）。
        /// 鍵は実機キーバッグから fairplay-decrypt(credential-retrieval) で抽出したもの。
        static let a775 = Target(user: [0xA7, 0x75, 0xEE, 0xA7], key: [0x00, 0x00, 0x00, 0x05],
                                 buyer: "Anonymous", credentialHex: "336660d56462b2f36acbe995da0d07de")

        /// 復号時に総当たりする内蔵口座（どちらで暗号化された包でも開けるように）。
        static let builtins: [Target] = [c1f2, a775]
    }

    // Backward-compatible names used by existing tests.
    static let targetUser: [UInt8] = Target.c1f2.user
    static let targetKey: [UInt8] = Target.c1f2.key
    static let targetBuyer: String = Target.c1f2.buyer

    private struct Parsed {
        let rootChildren: [SINFAtom]
        let schiIndex: Int
        let schiAtoms: [SINFAtom]
        let userIndex: Int
        let keyIndex: Int
        let ivivIndex: Int
        let nameIndex: Int
        let privIndex: Int
    }

    /// 解析并解密 SINF；校验 c1f2 明文布局。失败时抛出中文可读错误。
    /// Read only the outer selector / buyer name without decrypting `priv`.
    /// Used to classify c1f2 (3uTools) packages vs aid-native packages.
    static func outerIdentity(sinfData: Data) throws -> (user: Data, key: Data, name: String) {
        let parsed = try parseStructure([UInt8](sinfData))
        return (Data(parsed.schiAtoms[parsed.userIndex].payload),
                Data(parsed.schiAtoms[parsed.keyIndex].payload),
                String(decoding: cString(parsed.schiAtoms[parsed.nameIndex].payload), as: UTF8.self))
    }

    static func decrypt(sinfData: Data, credentialHex: String) throws -> SINFDecrypted {
        let parsed = try parseStructure([UInt8](sinfData))
        return try decrypt(parsed: parsed, credentialHex: credentialHex)
    }

    /// Backward-compatible c1f2 entry point used by existing tests.
    static func process(sinfData: Data,
                        credentialHex: String,
                        sourceCredentialHex: String? = nil,
                        log: (String) -> Void) throws -> SINFProcessOutcome {
        let target = Target(user: [0xE3, 0xCF, 0xAE, 0x50], key: [0x00, 0x00, 0x00, 0x02],
                            buyer: "Anonymous", credentialHex: credentialHex)
        return try process(sinfData: sinfData, target: target,
                           sourceCredentialHex: sourceCredentialHex,
                           includeBuiltins: false, log: log)
    }

    static func process(sinfData: Data,
                        target: Target = .c1f2,
                        sourceCredentialHex: String? = nil,
                        includeBuiltins: Bool = true,
                        log: (String) -> Void) throws -> SINFProcessOutcome {
        let originalBytes = [UInt8](sinfData)
        let parsed = try parseStructure(originalBytes)
        let targetCredentialHex = target.credentialHex

        // 復号候補: ①ターゲット鍵 ②内蔵(c1f2/a775) ③利用者の源凭証。
        // どれかで "itun" 明文が出れば成功。ターゲットを先頭にして「既にターゲット口座か」を優先判定。
        var candidateHexes: [String] = [targetCredentialHex]
        func addCandidate(_ hex: String) {
            if !candidateHexes.contains(where: { $0.caseInsensitiveCompare(hex) == .orderedSame }) {
                candidateHexes.append(hex)
            }
        }
        if includeBuiltins {
            for b in Target.builtins { addCandidate(b.credentialHex) }
        }
        let trimmedSource = sourceCredentialHex?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let candidate = trimmedSource, !candidate.isEmpty {
            if (try? credentialBytes(candidate)) != nil {
                addCandidate(candidate)
            } else {
                log(L("提供的源凭证格式无效（需 32 位十六进制），已忽略"))
            }
        }

        // 候補を順に試す。"itun" で開けなければ次へ。構造破損等はそのまま投げる。
        var decrypted: SINFDecrypted?
        var usedHex: String?
        var notMatchError: Error?
        for hex in candidateHexes {
            do {
                decrypted = try decrypt(parsed: parsed, credentialHex: hex)
                usedHex = hex
                break
            } catch let error as IPAPersonalizerError {
                if case .sinfNotC1F2 = error { notMatchError = error; continue }
                throw error
            }
        }
        guard let decrypted, let usedHex else {
            // 源凭証を渡されたのに解けなかった → c1f2/源凭証で復号不可。
            // 源凭証なしで内蔵鍵でも解けない → c1f2(内蔵)凭証で暗号化されていない。
            let hadValidSource = (trimmedSource.map { !$0.isEmpty && (try? credentialBytes($0)) != nil }) ?? false
            if hadValidSource {
                throw IPAPersonalizerError.sourceCredentialMismatch
            }
            throw notMatchError ?? IPAPersonalizerError.sinfNotC1F2
        }
        let usedTargetCredential = usedHex.caseInsensitiveCompare(targetCredentialHex) == .orderedSame
        let clear = decrypted.clear
        let innerAtoms = try SINFAtomCodec.parseInner(clear)

        let outerNamePayload = parsed.schiAtoms[parsed.nameIndex].payload
        let outerNameC = cString(outerNamePayload)
        let outerUser = parsed.schiAtoms[parsed.userIndex].payload
        let outerKey = parsed.schiAtoms[parsed.keyIndex].payload
        let targetNameBytes = Array(target.buyer.utf8)
        let outerIsTarget = outerUser == target.user && outerKey == target.key && outerNameC == targetNameBytes

        var innerIsTarget = true
        for atom in innerAtoms {
            let payload = Array(clear[atom.payloadOffset..<(atom.payloadOffset + atom.payloadLength)])
            if atom.type == "name" {
                if cString(payload) != targetNameBytes { innerIsTarget = false }
            } else if atom.type == "user" || atom.type == "key " {
                // 4 字节的是 selector；16 字节的 key 是 work key，必须保留。
                if atom.payloadLength == 4 {
                    let wanted = atom.type == "user" ? target.user : target.key
                    if payload != wanted { innerIsTarget = false }
                }
            }
        }

        if usedTargetCredential && outerIsTarget && innerIsTarget {
            log(L("外层 selector/name 已是目标值，解密校验通过，跳过修改"))
            return SINFProcessOutcome(data: sinfData, modified: false)
        }
        if !usedTargetCredential {
            log(LD("目标凭证无法解开 priv，已用其它内置/源凭证解密后重包"))
        }

        let credential = try credentialBytes(targetCredentialHex)
        let credKey = Data(SINFKeybagCrypto.xorCredential(credential))
        let iviv = parsed.schiAtoms[parsed.ivivIndex].payload
        guard iviv.count == 16 else {
            throw IPAPersonalizerError.sinfMalformed(String(format: L("iviv 长度不是 16 字节（%d）"), Int(iviv.count)))
        }

        // 重建 clear：保留原顺序、work key/iviv/tmpr/righ/vers，仅改 user/key selector 与 name。
        var newClear: [UInt8] = Array("itun".utf8)
        for atom in innerAtoms {
            let oldPayload = Array(clear[atom.payloadOffset..<(atom.payloadOffset + atom.payloadLength)])
            var newPayload = oldPayload
            if atom.type == "name" {
                newPayload = makeNamePayload(oldLength: oldPayload.count, buyer: target.buyer)
            } else if (atom.type == "user" || atom.type == "key "), oldPayload.count == 4 {
                newPayload = atom.type == "user" ? target.user : target.key
            }
            let atomType = Array(atom.type.utf8)
            guard atomType.count == 4 else {
                throw IPAPersonalizerError.sinfMalformed(String(format: L("内部 atom 类型无效：%@"), String(atom.type)))
            }
            // 保留原 atom 声明的 payload 长度（含被 8 字节零尾截断的 name），只在长度变化时调整。
            let delta = newPayload.count - atom.payloadLength
            let declaredPayloadLength = max(atom.declaredPayloadLength + delta, newPayload.count)
            let size = UInt32(declaredPayloadLength + 8)
            newClear.append(UInt8((size >> 24) & 0xFF))
            newClear.append(UInt8((size >> 16) & 0xFF))
            newClear.append(UInt8((size >> 8) & 0xFF))
            newClear.append(UInt8(size & 0xFF))
            newClear.append(contentsOf: atomType)
            newClear.append(contentsOf: newPayload)
        }
        while newClear.count % 16 != 0 { newClear.append(0) }

        // 新 IV 使用新的 outer name C 字符串 + 原 outer iviv。
        let newIV = Array(try SINFKeybagCrypto.md5(Data(targetNameBytes + iviv)))
        let newCipherData = try SINFKeybagCrypto.aes128CBC(Data(newClear), key: credKey, iv: Data(newIV), encrypt: true)
        var newPriv = Array(newCipherData)
        if decrypted.trailerLength == 8 {
            newPriv.append(contentsOf: [UInt8](repeating: 0, count: 8))
        }

        var newSchiAtoms = parsed.schiAtoms
        newSchiAtoms[parsed.userIndex].payload = target.user
        newSchiAtoms[parsed.keyIndex].payload = target.key
        newSchiAtoms[parsed.nameIndex].payload = makeNamePayload(oldLength: outerNamePayload.count, buyer: target.buyer)
        newSchiAtoms[parsed.privIndex].payload = newPriv

        var newRootChildren = parsed.rootChildren
        newRootChildren[parsed.schiIndex].payload = try SINFAtomCodec.serialize(newSchiAtoms)
        let finalBytes = try SINFAtomCodec.serialize([SINFAtom(type: "sinf", payload: try SINFAtomCodec.serialize(newRootChildren))])
        let finalData = Data(finalBytes)

        // 自校验：重新解析并用新 outer 字段解密，明文必须逐字节一致。
        let checkParsed = try parseStructure(finalBytes)
        let checkDecrypted = try decrypt(parsed: checkParsed, credentialHex: targetCredentialHex)
        guard checkDecrypted.clear == newClear else {
            throw IPAPersonalizerError.cryptoFailed(L("priv 重新加密后的自校验明文不一致"))
        }
        guard checkParsed.schiAtoms[checkParsed.userIndex].payload == target.user,
              checkParsed.schiAtoms[checkParsed.keyIndex].payload == target.key,
              cString(checkParsed.schiAtoms[checkParsed.nameIndex].payload) == targetNameBytes else {
            throw IPAPersonalizerError.cryptoFailed(L("重新个性化后的 selector 自校验失败"))
        }
        log(String(format: LD("已重新个性化 selector=%@ key=%@ name=%@，priv 自校验通过"),
                   hexString(target.user), hexString(target.key), String(target.buyer)))
        return SINFProcessOutcome(data: finalData, modified: true)
    }

    private static func parseStructure(_ bytes: [UInt8]) throws -> Parsed {
        let roots = try SINFAtomCodec.parse(bytes)
        guard roots.count == 1, roots[0].type == "sinf" else {
            throw IPAPersonalizerError.sinfMalformed(L("缺少 sinf 根 atom"))
        }
        let rootChildren = try SINFAtomCodec.parse(roots[0].payload)
        let schiIndices = rootChildren.indices.filter { rootChildren[$0].type == "schi" }
        guard schiIndices.count == 1 else {
            throw IPAPersonalizerError.sinfMalformed(String(format: L("sinf 内应有且仅有一个 schi（实际 %d）"), Int(schiIndices.count)))
        }
        let schiIndex = schiIndices[0]
        let schiAtoms = try SINFAtomCodec.parse(rootChildren[schiIndex].payload)
        func uniqueIndex(_ type: String) throws -> Int {
            let matches = schiAtoms.indices.filter { schiAtoms[$0].type == type }
            guard matches.count == 1 else {
                throw IPAPersonalizerError.sinfMalformed(String(format: L("schi 内应有且仅有一个 %@ atom（实际 %d）"), String(type), Int(matches.count)))
            }
            return matches[0]
        }
        return Parsed(
            rootChildren: rootChildren,
            schiIndex: schiIndex,
            schiAtoms: schiAtoms,
            userIndex: try uniqueIndex("user"),
            keyIndex: try uniqueIndex("key "),
            ivivIndex: try uniqueIndex("iviv"),
            nameIndex: try uniqueIndex("name"),
            privIndex: try uniqueIndex("priv")
        )
    }

    private static func decrypt(parsed: Parsed, credentialHex: String) throws -> SINFDecrypted {
        let user = parsed.schiAtoms[parsed.userIndex].payload
        let key = parsed.schiAtoms[parsed.keyIndex].payload
        let iviv = parsed.schiAtoms[parsed.ivivIndex].payload
        let namePayload = parsed.schiAtoms[parsed.nameIndex].payload
        let privPayload = parsed.schiAtoms[parsed.privIndex].payload
        guard iviv.count == 16 else {
            throw IPAPersonalizerError.sinfMalformed(String(format: L("iviv 长度不是 16 字节（%d）"), Int(iviv.count)))
        }
        guard user.count == 4, key.count == 4 else {
            throw IPAPersonalizerError.sinfMalformed(L("user/key selector 长度不是 4 字节"))
        }
        let credential = try credentialBytes(credentialHex)
        let credKey = Data(SINFKeybagCrypto.xorCredential(credential))
        let nameC = cString(namePayload)
        let iv = try SINFKeybagCrypto.md5(Data(nameC + iviv))
        let (cipher, trailer) = try splitPriv(privPayload)
        let clearData = try SINFKeybagCrypto.aes128CBC(cipher, key: credKey, iv: iv, encrypt: false)
        let clear = Array(clearData)
        let innerAtoms = try SINFAtomCodec.parseInner(clear)
        try validateInnerAtoms(innerAtoms)
        return SINFDecrypted(
            clear: clear,
            user: user,
            key: key,
            name: String(decoding: nameC, as: UTF8.self),
            iviv: iviv,
            trailerLength: trailer
        )
    }

    /// Validates the decrypted inner atom layout by name rather than fixed offsets,
    /// so SINF records with a different atom order or version still work.
    private static func validateInnerAtoms(_ atoms: [SINFAtomCodec.InnerAtom]) throws {
        // `key ` 可能同时出现 4 字节 selector 和 16 字节 work key，必须按长度找后者。
        guard atoms.contains(where: { $0.type == "key " && $0.payloadLength == 16 }) else {
            throw IPAPersonalizerError.sinfMalformed(L("priv 明文缺少 16 字节 key atom"))
        }
        guard atoms.contains(where: { $0.type == "iviv" && $0.payloadLength == 16 }) else {
            throw IPAPersonalizerError.sinfMalformed(L("priv 明文缺少 16 字节 iviv atom"))
        }
        guard atoms.contains(where: { $0.type == "name" && $0.payloadLength > 0 }) else {
            throw IPAPersonalizerError.sinfMalformed(L("priv 明文缺少 name atom"))
        }
    }

    private static func splitPriv(_ payload: [UInt8]) throws -> (cipher: Data, trailer: Int) {
        if payload.count > 0 && payload.count % 16 == 0 {
            return (Data(payload), 0)
        }
        if payload.count > 8 && (payload.count - 8) % 16 == 0 {
            guard payload.suffix(8).allSatisfy({ $0 == 0 }) else {
                throw IPAPersonalizerError.sinfMalformed(L("priv 尾部 8 字节不是零填充"))
            }
            return (Data(payload.prefix(payload.count - 8)), 8)
        }
        throw IPAPersonalizerError.sinfMalformed(String(format: L("priv 长度不受支持（%d 字节）"), Int(payload.count)))
    }

    private static func cString(_ bytes: [UInt8]) -> [UInt8] {
        if let zero = bytes.firstIndex(of: 0) { return Array(bytes[..<zero]) }
        return bytes
    }

    private static func makeNamePayload(oldLength: Int, buyer: String) -> [UInt8] {
        let name = Array(buyer.utf8)
        if oldLength <= name.count { return name }
        return name + [UInt8](repeating: 0, count: oldLength - name.count)
    }

    private static func hexString(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func credentialBytes(_ hex: String) throws -> Data {
        let chars = Array(hex.utf8)
        guard chars.count == 32 else {
            throw IPAPersonalizerError.cryptoFailed(L("credential 必须是 32 位十六进制"))
        }
        func nibble(_ c: UInt8) -> UInt8? {
            switch c {
            case 48...57: return c - 48
            case 65...70: return c - 55
            case 97...102: return c - 87
            default: return nil
            }
        }
        var out: [UInt8] = []
        out.reserveCapacity(16)
        var i = 0
        while i < chars.count {
            guard let hi = nibble(chars[i]), let lo = nibble(chars[i + 1]) else {
                throw IPAPersonalizerError.cryptoFailed(L("credential 含非十六进制字符"))
            }
            out.append((hi << 4) | lo)
            i += 2
        }
        return Data(out)
    }
}
