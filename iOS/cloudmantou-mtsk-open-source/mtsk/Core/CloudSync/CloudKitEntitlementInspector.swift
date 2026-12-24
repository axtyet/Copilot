import Foundation

enum ObjCExceptionBridge {
    static func execute(_ block: () -> Void) throws {
        try MTSKObjCExceptionGuard.execute(block)
    }
}

enum CloudKitAvailability: Equatable, Sendable {
    case available(containerIdentifier: String)
    case unavailable(reason: String)
}

enum CloudKitEntitlementInspector {
    static let missingEntitlementMessage = String(
        localized: "当前安装签名未包含 iCloud（CloudKit）同步权限，无法开启多设备实时同步。请使用具备 iCloud 权限的签名版本，或改用 WebDAV / 本地备份。"
    )

    static let unverifiedMessage = String(
        localized: "无法确认当前安装包的 CloudKit 权限，多设备实时同步已停用。可使用 WebDAV 或本地备份。"
    )
    static let mismatchedContainerMessage = String(
        localized: "当前签名与应用的 iCloud 容器不匹配，多设备实时同步已停用。请使用已配置对应 CloudKit 容器的签名。"
    )

    private static let icloudServicesKey = "com.apple.developer.icloud-services"
    private static let icloudContainersKey = "com.apple.developer.icloud-container-identifiers"

    private static let fatMagic: UInt32 = 0xcafe_babe
    private static let fatMagic64: UInt32 = 0xcafe_babf
    private static let mhMagic64: UInt32 = 0xfeed_facf
    private static let lcCodeSignature: UInt32 = 0x1d
    private static let csMagicEmbeddedSignature: UInt32 = 0xfade_0cc0
    private static let csMagicEmbeddedEntitlements: UInt32 = 0xfade_7171
    private static let csMagicEmbeddedDEREntitlements: UInt32 = 0xfade_7172

    private static let maxFatArchCount = 32
    private static let maxLoadCommandsSize = 4 * 1024 * 1024
    private static let maxEntitlementsBlobSize = 1 * 1024 * 1024
    private static let maxCodeSignBlobCount = 256

    enum MachOEntitlementResult {
        case plist([String: Any])
        case derOnly
        case signedWithoutEntitlements
        case unsigned
        case unreadable
    }

    static func resolveCurrentProcess(bundle: Bundle = .main) -> CloudKitAvailability {
        guard let bundleID = bundle.bundleIdentifier, !bundleID.isEmpty,
              let executableURL = bundle.executableURL,
              let reader = FileHandleBinaryReader(url: executableURL) else {
            return .unavailable(reason: unverifiedMessage)
        }
        let signature = inspectMachO(reader: reader)
        #if SELF_SIGNED_FULL_ACCESS
        // 重签时，应用内残留的权限声明还必须与这次安装的描述文件一致。
        guard let url = bundle.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<plist".utf8))?.lowerBound,
              let end = data.range(of: Data("</plist>".utf8), options: [], in: start..<data.endIndex)?.upperBound,
              let profile = parsePlistDictionary(Data(data[start..<end])),
              let allowed = profile["Entitlements"] as? [String: Any] else {
            return .unavailable(reason: unverifiedMessage)
        }
        return availability(for: signature, bundleID: bundleID, profile: allowed)
        #else
        return availability(for: signature, bundleID: bundleID)
        #endif
    }

    static func availability(
        for signature: MachOEntitlementResult, bundleID: String, profile: [String: Any]? = nil
    ) -> CloudKitAvailability {
        switch signature {
        case .plist(let entitlements):
            guard let appID = entitlements["application-identifier"] as? String,
                  let dot = appID.firstIndex(of: "."), dot != appID.startIndex,
                  String(appID[appID.index(after: dot)...]) == bundleID else {
                return .unavailable(reason: mismatchedContainerMessage)
            }
            let container = "iCloud." + bundleID
            let signed = evaluate(entitlements: entitlements, preferredContainer: container)
            guard case .available = signed else { return signed }
            if let profile {
                guard profile["application-identifier"] as? String == appID else {
                    return .unavailable(reason: mismatchedContainerMessage)
                }
                return evaluate(entitlements: profile, preferredContainer: container)
            }
            return signed
        case .derOnly, .unreadable:
            // CloudKit 的运行时断言会直接终止进程，不能靠创建容器来试探权限。
            return .unavailable(reason: unverifiedMessage)
        case .signedWithoutEntitlements, .unsigned:
            return .unavailable(reason: missingEntitlementMessage)
        }
    }

    static func evaluate(
        entitlements: [String: Any],
        preferredContainer: String = ICloudBackupStore.containerIdentifier
    ) -> CloudKitAvailability {
        guard let services = entitlements[icloudServicesKey] as? [String], services.contains("CloudKit") else {
            return .unavailable(reason: missingEntitlementMessage)
        }
        guard let containers = entitlements[icloudContainersKey] as? [String],
              containers.contains(preferredContainer) else {
            return .unavailable(reason: mismatchedContainerMessage)
        }
        return .available(containerIdentifier: preferredContainer)
    }

    static func inspectMachO(data: Data) -> MachOEntitlementResult {
        inspectMachO(reader: DataBinaryReader(data: data))
    }

    private static func inspectMachO(reader: BinaryReader) -> MachOEntitlementResult {
        guard let sliceOffset = resolveMachOSliceOffset(reader: reader) else {
            return .unreadable
        }
        guard let header = reader.read(offset: sliceOffset, count: 32),
              readUInt32LE(header, at: 0) == mhMagic64 else {
            return .unreadable
        }

        let ncmds = Int(readUInt32LE(header, at: 16))
        let sizeofcmds = Int(readUInt32LE(header, at: 20))
        guard sizeofcmds >= 0, sizeofcmds <= maxLoadCommandsSize,
              let commandsData = reader.read(offset: sliceOffset + 32, count: sizeofcmds) else {
            return .unreadable
        }

        var cursor = 0
        var codeSignLocation: (offset: UInt64, size: Int)?

        for _ in 0..<ncmds {
            guard cursor + 8 <= commandsData.count else { break }
            let cmd = readUInt32LE(commandsData, at: cursor)
            let cmdsize = Int(readUInt32LE(commandsData, at: cursor + 4))
            guard cmdsize >= 8, cursor + cmdsize <= commandsData.count else { break }

            if cmd == lcCodeSignature, cmdsize >= 16 {
                let dataoff = UInt64(readUInt32LE(commandsData, at: cursor + 8))
                let datasize = Int(readUInt32LE(commandsData, at: cursor + 12))
                let (resolvedOffset, overflow) = sliceOffset.addingReportingOverflow(dataoff)
                if datasize > 0, !overflow {
                    codeSignLocation = (resolvedOffset, datasize)
                }
            }

            cursor += cmdsize
        }

        if let codeSign = codeSignLocation {
            switch inspectCodeSignature(reader: reader, offset: codeSign.offset, size: codeSign.size) {
            case .plist(let dict):
                return .plist(dict)
            case .derOnly:
                return .derOnly
            case .signedWithoutEntitlements:
                return .signedWithoutEntitlements
            case .unreadable:
                return .unreadable
            }
        }

        return .unsigned
    }

    private enum CodeSignatureInspection {
        case plist([String: Any])
        case derOnly
        case signedWithoutEntitlements
        case unreadable
    }

    private static func inspectCodeSignature(
        reader: BinaryReader,
        offset: UInt64,
        size: Int
    ) -> CodeSignatureInspection {
        guard size >= 12, let superHeader = reader.read(offset: offset, count: 12) else {
            return .unreadable
        }
        guard readUInt32BE(superHeader, at: 0) == csMagicEmbeddedSignature else {
            return .unreadable
        }
        let count = Int(readUInt32BE(superHeader, at: 8))
        guard count >= 0, count <= maxCodeSignBlobCount else {
            return .unreadable
        }
        let indexBytes = count * 8
        guard 12 + indexBytes <= size,
              let indexData = reader.read(offset: offset + 12, count: indexBytes) else {
            return .unreadable
        }

        var sawDER = false
        for i in 0..<count {
            let blobOffset = UInt64(readUInt32BE(indexData, at: i * 8 + 4))
            let (blobStart, overflow) = offset.addingReportingOverflow(blobOffset)
            guard !overflow,
                  blobOffset + 8 <= UInt64(size),
                  let blobHeader = reader.read(offset: blobStart, count: 8) else {
                continue
            }
            let magic = readUInt32BE(blobHeader, at: 0)
            let length = Int(readUInt32BE(blobHeader, at: 4))
            if magic == csMagicEmbeddedEntitlements,
               length > 8,
               length <= maxEntitlementsBlobSize,
               blobOffset + UInt64(length) <= UInt64(size),
               let payload = reader.read(offset: blobStart + 8, count: length - 8),
               let dict = parsePlistDictionary(payload) {
                return .plist(dict)
            }
            if magic == csMagicEmbeddedDEREntitlements, length >= 8 {
                sawDER = true
            }
        }

        return sawDER ? .derOnly : .signedWithoutEntitlements
    }

    private static func resolveMachOSliceOffset(reader: BinaryReader) -> UInt64? {
        guard let head = reader.read(offset: 0, count: 8) else { return nil }
        let magicLE = readUInt32LE(head, at: 0)
        if magicLE == mhMagic64 {
            return 0
        }

        let magicBE = readUInt32BE(head, at: 0)
        let nfatArch = Int(readUInt32BE(head, at: 4))
        guard nfatArch > 0, nfatArch <= maxFatArchCount else { return nil }

        let preferredCPU: UInt32 = {
            #if arch(arm64)
            return 0x0100_000c
            #elseif arch(x86_64)
            return 0x0100_0007
            #else
            return 0x0100_000c
            #endif
        }()

        if magicBE == fatMagic {
            guard let table = reader.read(offset: 8, count: nfatArch * 20) else { return nil }
            var fallback: UInt64?
            for i in 0..<nfatArch {
                let base = i * 20
                let cpuType = readUInt32BE(table, at: base)
                let sliceOffset = UInt64(readUInt32BE(table, at: base + 8))
                if fallback == nil { fallback = sliceOffset }
                if cpuType == preferredCPU { return sliceOffset }
            }
            return fallback
        }

        if magicBE == fatMagic64 {
            guard let table = reader.read(offset: 8, count: nfatArch * 32) else { return nil }
            var fallback: UInt64?
            for i in 0..<nfatArch {
                let base = i * 32
                let cpuType = readUInt32BE(table, at: base)
                let sliceOffset = readUInt64BE(table, at: base + 8)
                if fallback == nil { fallback = sliceOffset }
                if cpuType == preferredCPU { return sliceOffset }
            }
            return fallback
        }

        return nil
    }

    private static func parsePlistDictionary(_ data: Data) -> [String: Any]? {
        try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        return UInt32(data[base])
            | (UInt32(data[base + 1]) << 8)
            | (UInt32(data[base + 2]) << 16)
            | (UInt32(data[base + 3]) << 24)
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        return (UInt32(data[base]) << 24)
            | (UInt32(data[base + 1]) << 16)
            | (UInt32(data[base + 2]) << 8)
            | UInt32(data[base + 3])
    }

    private static func readUInt64BE(_ data: Data, at offset: Int) -> UInt64 {
        let hi = UInt64(readUInt32BE(data, at: offset))
        let lo = UInt64(readUInt32BE(data, at: offset + 4))
        return (hi << 32) | lo
    }
}

private protocol BinaryReader {
    func read(offset: UInt64, count: Int) -> Data?
}

private struct DataBinaryReader: BinaryReader {
    let data: Data

    func read(offset: UInt64, count: Int) -> Data? {
        guard count >= 0, offset <= UInt64(data.count), UInt64(count) <= UInt64(data.count) - offset else {
            return nil
        }
        let start = data.startIndex + Int(offset)
        return data[start..<(start + count)]
    }
}

private final class FileHandleBinaryReader: BinaryReader {
    private let handle: FileHandle
    private let fileSize: UInt64

    init?(url: URL) {
        guard let handle = try? FileHandle(forReadingFrom: url),
              let size = try? handle.seekToEnd() else {
            return nil
        }
        self.handle = handle
        self.fileSize = size
    }

    deinit {
        try? handle.close()
    }

    func read(offset: UInt64, count: Int) -> Data? {
        guard count >= 0, offset <= fileSize, UInt64(count) <= fileSize - offset else {
            return nil
        }
        if count == 0 { return Data() }
        do {
            try handle.seek(toOffset: offset)
            guard let chunk = try handle.read(upToCount: count), chunk.count == count else {
                return nil
            }
            return chunk
        } catch {
            return nil
        }
    }
}
