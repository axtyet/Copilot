import Darwin
import Foundation
import IDevice

// Full install flow: pairing tunnel → device info → 3u step2 → ATC
// RequestingSync/ReadyForSync → AFC afsync.rq/.sig → 3u step3 → AFC write
// afsync.rs/.sig → FinishedSyncingMetadata → IPA repersonalize (for imported
// IPAs) → upload to /PublicStaging → InstallationProxy install.

private struct InstallFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private struct DeviceInfo {
    var udid: String?
    var productVersion: String?
    var productType: String?
    var buildVersion: String?
    var fairPlayCertificate: Data?
    var fairPlayDeviceType: UInt64?
    var keyTypeSupportVersion: UInt64?
}

/// Closes the tunnel adapter when an AFC write makes no progress for `timeout`
/// seconds. The FFI's global timeout only covers TCP connect, so without this
/// a stalled `afc_file_write` blocks the upload stage forever.
private final class UploadStallWatchdog {
    private let lock = NSLock()
    private let adapter: OpaquePointer
    private let timeout: TimeInterval
    private let group = DispatchGroup()
    private var lastActivity = ProcessInfo.processInfo.systemUptime
    private var sentBytes = 0
    private var stopped = false
    private var stalledAtBytes: Int?

    init(adapter: OpaquePointer, timeout: TimeInterval) {
        self.adapter = adapter
        self.timeout = timeout
    }

    func start() {
        group.enter()
        let group = self.group
        DispatchQueue.global(qos: .utility).async { [weak self] in
            defer { group.leave() }
            while true {
                guard let self else { return }
                self.lock.lock()
                if self.stopped || self.stalledAtBytes != nil {
                    self.lock.unlock()
                    return
                }
                let idle = ProcessInfo.processInfo.systemUptime - self.lastActivity
                let sent = self.sentBytes
                if idle >= self.timeout {
                    self.stalledAtBytes = sent
                    self.lock.unlock()
                    _ = adapter_close(self.adapter)
                    return
                }
                self.lock.unlock()
                usleep(100_000)
            }
        }
    }

    func noteProgress(_ sent: Int) {
        lock.lock()
        sentBytes = sent
        lastActivity = ProcessInfo.processInfo.systemUptime
        lock.unlock()
    }

    /// Stops watching and blocks until the watchdog thread exits.
    func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
        group.wait()
    }

    var stalledAt: Int? {
        lock.lock()
        defer { lock.unlock() }
        return stalledAtBytes
    }
}

extension InstallEngine {
    static func flowRun(configuration: Configuration, source: InstallSource,
                        cancelToken: CancelToken,
                        onEvent: @escaping (InstallEvent) -> Void) {
        var stage: InstallStage = .prepare
        var bundleID: String?
        var appName = source.displayName

        func log(_ line: String) { onEvent(.log(line)) }
        func stageEvent(_ next: InstallStage, _ message: String) {
            stage = next
            onEvent(.stage(next, message))
        }
        func checkCancelled() throws {
            if cancelToken.isCancelled {
                throw InstallFailure(message: L("已取消"))
            }
        }
        func finishFailure(_ error: Error) {
            let message = error.localizedDescription
            log(String(format: L("安装失败：%@"), String(message)))
            onEvent(.finished(InstallReport(appName: appName, bundleIdentifier: bundleID,
                                            installed: false, message: message)))
        }

        let uploadStallTimeout: TimeInterval = 10
        var uploadWatchdog: UploadStallWatchdog?
        var uploadTotalBytes = 0
        var uploadPcapURL: URL?
        defer { uploadWatchdog?.stop() }
        defer { if let url = uploadPcapURL { try? FileManager.default.removeItem(at: url) } }

        do {
            idevice_set_global_timeout(60)
            guard isValidIPv4(configuration.peerIP) else {
                throw InstallFailure(message: String(format: L("对端地址不是 IPv4：%@"), String(configuration.peerIP)))
            }
            guard configuration.pairingKind.hasRPPairing || configuration.pairingKind.hasLockdown else {
                throw InstallFailure(message: "配对文件不支持安装")
            }
            log(String(format: LD("配对文件：类型=%@ hasLockdown=%@ hasRPPairing=%@ bytes=%d"), String(configuration.pairingKind.displayName), String(describing: configuration.pairingKind.hasLockdown), String(describing: configuration.pairingKind.hasRPPairing), Int(configuration.pairingData.count)))

            // iOS 15/16: classic lockdown over any loopback provider (built-in,
            // LocalDevVPN, reflector). Requires a classic/composite pairing file.
            // Covers install and reauthorize alike. CoreDeviceProxy/RSD only
            // exists from iOS 17, so on iOS 15/16 never fall through to it.
            if LegacyTunnel.isLegacyOS {
                guard configuration.pairingKind.hasLockdown else {
                    throw InstallFailure(message: L("iOS 15/16 需要传统或复合配对文件：当前配对文件缺少 classic lockdown 字段"))
                }
                guard LegacyTunnel.isReachable(host: configuration.peerIP, port: 62078) else {
                    throw InstallFailure(message: String(format: L("无法连接配对端口 %@:%d。iOS 15/16 请先开启内置回环或 LocalDevVPN，并保持 Wi-Fi 连接"), String(configuration.peerIP), Int(62078)))
                }
                try runLegacyLoopbackInstall(configuration: configuration, source: source,
                                             cancelToken: cancelToken, onEvent: onEvent,
                                             appName: &appName, bundleID: &bundleID)
                return
            }

            func openTunnel() throws -> (adapter: OpaquePointer, handshake: OpaquePointer,
                                         heartbeat: DirectHeartbeat?, description: String) {
                var adapter: OpaquePointer? = nil
                var handshake: OpaquePointer? = nil
                var directHeartbeat: DirectHeartbeat? = nil
                var tunnelDescription = ""

                // Classic/composite pairing file: try the VPN-free direct lockdown
                // route first. It uses Wi-Fi or the Personal Hotspot bridge and
                // needs no LocalDevVPN. RPPairing files skip this branch.
                // The ldprobe/CoreDeviceProxy direct route only works on
                // iOS 26.4+; older systems need remote pairing + loopback, so a
                // classic-only pairing file has no route there.
                if configuration.pairingKind.hasLockdown {
                    if LegacySupport.isDirectTunnelSupported {
                        stageEvent(.prepare, L("正在建立配对隧道…"))
                        log(LD("配对方式=直连（免 VPN）"))
                        do {
                            let direct = try DirectTunnel.open(pairingData: configuration.pairingData, log: log)
                            adapter = direct.adapter
                            handshake = direct.handshake
                            directHeartbeat = direct.heartbeat
                            tunnelDescription = "直连（免 VPN）"
                            log(LD("直连配对隧道与 RSD 握手已建立"))
                        } catch {
                            log(String(format: LD("直连配对失败：%@"), error.localizedDescription))
                            if !configuration.pairingKind.hasRPPairing {
                                log(LD("直连失败且配对文件无 RPPairing，不回退"))
                                throw InstallFailure(message: error.localizedDescription)
                            }
                            log(LD("直连失败，回退到远程配对 / 内置回环"))
                        }
                    } else if configuration.pairingKind.hasRPPairing {
                        log(LD("当前系统不支持免 VPN 直连，改用远程配对 / 回环"))
                    } else {
                        throw InstallFailure(message: L("安装需要远程配对（或 iOS 27 无线配对）记录；传统 lockdown 配对不支持完整授权流程"))
                    }
                }

                if adapter == nil || handshake == nil {
                    var pairingFile: OpaquePointer? = nil
                    let parseErr = configuration.pairingData.withUnsafeBytes { buf in
                        rp_pairing_file_from_bytes(buf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                                   UInt(configuration.pairingData.count), &pairingFile)
                    }
                    if let parseErr { throw ffiFailure(parseErr) }
                    guard let pairingFile else { throw InstallFailure(message: L("配对文件句柄为空")) }
                    defer { rp_pairing_file_free(pairingFile) }

                    stageEvent(.prepare, L("正在建立配对隧道…"))
                    log(String(format: L("配对方式=远程配对 peer=%@ remotePairingPort=%d"), String(configuration.peerIP), Int(configuration.remotePairingPort)))

                    let portResolution = RemotePairingPortResolver.resolve(
                        preferred: configuration.remotePairingPort,
                        host: configuration.peerIP,
                        timeout: 3)
                    let effectivePort = portResolution.port
                    log(String(format: L("配对端口解析：配置=%d 实际=%d 来源=%@ Wi-Fi=%@ 可达=%@"), Int(configuration.remotePairingPort), Int(effectivePort), String(portResolution.source), String(portResolution.hasWiFi ? L("已连接") : L("未连接")), String(portResolution.reachable ? L("是") : L("否"))))

                    var lastTunnelFailure: String?
                    for attempt in 1...3 {
                        try checkCancelled()
                        var newAdapter: OpaquePointer? = nil
                        var newHandshake: OpaquePointer? = nil
                        var tunnelErr: UnsafeMutablePointer<IdeviceFfiError>? = nil
                        withSockaddr(ip: configuration.peerIP, port: effectivePort) { ptr, len in
                            tunnelErr = "3uFPSync".withCString { host in
                                tunnel_create_rppairing(ptr, len, host, pairingFile, nil, nil,
                                                        &newAdapter, &newHandshake)
                            }
                        }
                        if let tunnelErr {
                            lastTunnelFailure = AfcIO.describe(tunnelErr)
                            idevice_error_free(tunnelErr)
                            log(String(format: L("配对隧道连接失败（第 %d/3 次）：%@"), Int(attempt), String(lastTunnelFailure ?? "")))
                        } else if let newAdapter, let newHandshake {
                            adapter = newAdapter
                            handshake = newHandshake
                            break
                        } else {
                            lastTunnelFailure = L("配对隧道句柄为空")
                            log(String(format: L("配对隧道连接失败（第 %d/3 次）：句柄为空"), Int(attempt)))
                        }
                        if attempt < 3 { usleep(800_000) }
                    }
                    guard let adapter, let handshake else {
                        let raw = lastTunnelFailure ?? L("未知错误")
                        if !portResolution.hasWiFi {
                            throw InstallFailure(message: String(format: L("无法连接配对端口 %@:%d（%@）。当前未连接 Wi-Fi，iOS 在仅使用蜂窝数据时会关闭远程配对端口，请连接 Wi-Fi 后重试"), String(configuration.peerIP), Int(effectivePort), String(raw)))
                        }
                        if !portResolution.reachable {
                            throw InstallFailure(message: String(format: L("无法连接配对端口 %@:%d（%@）。端口不可达，请确认内置回环或 LocalDevVPN 等外部回环已真正连通，并保持 Wi-Fi 连接"), String(configuration.peerIP), Int(effectivePort), String(raw)))
                        }
                        throw InstallFailure(message: String(format: L("配对隧道连接失败（端口 %d，已重试 3 次）：%@"), Int(effectivePort), String(raw)))
                    }
                    UserDefaults.standard.set(Int(effectivePort), forKey: "effectiveRemotePairingPort")
                    tunnelDescription = "远程配对（回环）"
                    log(String(format: L("配对隧道与 RSD 握手已建立（端口 %d）"), Int(effectivePort)))
                }

                guard let adapter, let handshake else {
                    throw InstallFailure(message: L("配对隧道句柄为空"))
                }
                return (adapter, handshake, directHeartbeat, tunnelDescription)
            }

            let firstTunnel = try openTunnel()
            var currentAdapter = firstTunnel.adapter
            var currentHandshake = firstTunnel.handshake
            var currentHeartbeat = firstTunnel.heartbeat
            let tunnelDescription = firstTunnel.description

            cancelToken.setAbortHandler {
                _ = adapter_close(currentAdapter)
            }
            defer {
                cancelToken.clearAbortHandler()
                currentHeartbeat?.stop()
                rsd_handshake_free(currentHandshake)
                adapter_free(currentAdapter)
            }
            try checkCancelled()
            log(String(format: LD("配对隧道与 RSD 握手已建立：%@"), tunnelDescription))
            onEvent(.progress(0.5))

            // Device info via RSD lockdown.
            stageEvent(.prepare, L("正在读取设备信息…"))
            let info = try readDeviceInfo(adapter: currentAdapter, handshake: currentHandshake, log: log)
            guard let udid = info.udid, !udid.isEmpty else {
                throw InstallFailure(message: L("没有读到设备 UDID"))
            }
            let fpCert = info.fairPlayCertificate ?? Data()
            let fpDeviceType = UInt32(info.fairPlayDeviceType ?? 0)
            let keyTypeSupport = UInt32(info.keyTypeSupportVersion ?? 0)
            log(String(format: L("设备：%@ iOS %@ UDID %@ FairPlay 证书 %d 字节 设备类型 %d KeyType %d"), String(info.productType ?? "?"), String(info.productVersion ?? "?"), String(ThreeUPack.maskedUDID(udid)), Int(fpCert.count), Int(fpDeviceType), Int(keyTypeSupport)))
            onEvent(.progress(1.0))
            try checkCancelled()

            // AFC connection is kept for auth files and IPA staging.
            var afcRaw: OpaquePointer? = nil
            if let err = afc_client_connect_rsd(currentAdapter, currentHandshake, &afcRaw) {
                throw ffiFailure(err)
            }
            guard let afcInitial = afcRaw else { throw InstallFailure(message: L("AFC 句柄为空")) }
            var currentAfc = afcInitial
            defer { afc_client_free(currentAfc) }

            // MARK: - Authorize
            let skipAuth = source != .reauthorize && configuration.skipAuthorization
            if skipAuth {
                stageEvent(.authorize, L("使用已保存的设备授权"))
                log(String(format: LD("已授权，跳过 step2 / ATC / step3 在线认证（授权服务=%@）"), configuration.authProvider.displayName))
                onEvent(.progress(1.0))
                try checkCancelled()
            } else {
                try performAuthorization(adapter: currentAdapter, handshake: currentHandshake, afc: currentAfc,
                                         udid: udid, fpCert: fpCert, fpDeviceType: fpDeviceType,
                                         keyTypeSupport: keyTypeSupport,
                                         authProvider: configuration.authProvider,
                                         cancelToken: cancelToken,
                                         announceProgress: true, stageEvent: stageEvent,
                                         log: log, onEvent: onEvent)
                try checkCancelled()
            }

            // MARK: - Reauthorize / Repackage
            if case .reauthorize = source {
                stageEvent(.finished, L("授权已重新写入"))
                log(L("重新授权完成（未安装任何应用）"))
                onEvent(.finished(InstallReport(appName: L("设备授权"), bundleIdentifier: nil,
                                                installed: true, message: L("设备授权已重新写入"))))
                return
            }

            stageEvent(.repackage, L("正在准备 IPA…"))
            let workDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("3uFPSync-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: workDir) }

            let ipaToInstall: URL
            switch source {
            case .localDevVPN:
                guard let bundled = Bundle.main.url(forResource: configuration.authProvider.bundledLocalDevVPNResource,
                                                    withExtension: "ipa") else {
                    throw InstallFailure(message: L("内置 LocalDevVPN IPA 缺失"))
                }
                ipaToInstall = bundled
                appName = "LocalDevVPN"
                bundleID = "com.jkcoxson.LocalDevVPN"
                let size = (try? bundled.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                log(String(format: LD("使用内置 LocalDevVPN IPA（%d 字节，已针对 %@ 授权重新个性化）"), Int(size), configuration.authProvider.displayName))
                onEvent(.progress(1.0))
            case .reauthorize:
                throw InstallFailure(message: L("重新授权流程不应进入 IPA 处理阶段"))
            case .ipaFile(let url):
                stageEvent(.repackage, L("正在读取 IPA 文件…"))
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let inputCopy = workDir.appendingPathComponent("input.ipa")
                try FileManager.default.copyItem(at: url, to: inputCopy)
                let output = workDir.appendingPathComponent("personalized.ipa")
                stageEvent(.repackage, L("正在检查并重新个性化 SINF…"))
                let result = try IPAPersonalizer.personalize(ipaURL: inputCopy,
                                                             outputURL: output,
                                                             target: configuration.authProvider.personalizeTarget,
                                                             sourceCredentialHex: configuration.sourceCredentialHex,
                                                             stripMetadata: false,
                                                             log: log)
                ipaToInstall = output
                appName = result.displayName ?? source.displayName
                bundleID = result.bundleIdentifier
                log(String(format: L("IPA 处理完成：SINF 修改 %d 个，跳过 %d 个（共 %d 个）"), Int(result.modifiedSINFs), Int(result.skippedSINFs), Int(result.totalSINFs)))
                onEvent(.progress(1.0))
            }
            try checkCancelled()

            // MARK: - Upload
            stageEvent(.upload, L("正在上传安装包…"))
            // jktcp can capture the inner TCP packets while the upload runs; the
            // summary is logged when the upload fails so a stall can be told
            // apart (device stops ACKing vs advertised window drops to zero).
            let pcapURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("3uFPSync-upload-\(UUID().uuidString.prefix(8)).pcap")
            let pcapError = pcapURL.path.withCString { adapter_pcap(currentAdapter, $0) }
            if let pcapError {
                let detail = AfcIO.describe(pcapError)
                idevice_error_free(pcapError)
                log(String(format: L("抓包启动失败：%@"), detail))
            } else {
                uploadPcapURL = pcapURL
            }
            AfcIO.makeDirectory(client: currentAfc, path: "/PublicStaging")
            // 固定文件名：先删掉上次异常退出可能留下的同名包，再上传。
            let stagingDir = "/PublicStaging"
            let stagingEntries = AfcIO.listDirectory(client: currentAfc, path: stagingDir) ?? []
            let staleStaging = stagingEntries.filter {
                $0 == "fpsync-staging.ipa" || ($0.hasPrefix("fpsync-staging-") && $0.hasSuffix(".ipa"))
            }
            log(String(format: LD("发现旧 staging：%d 个"), staleStaging.count))
            var stagingCleanupFailed: [String] = []
            for name in staleStaging {
                let removed = AfcIO.remove(client: currentAfc, path: stagingDir + "/" + name)
                log(String(format: LD("清理 staging %@：%@"), name, removed ? LD("成功") : LD("失败")))
                if !removed { stagingCleanupFailed.append(name) }
            }
            if !stagingCleanupFailed.isEmpty {
                throw InstallFailure(message: String(format: LD("清理旧 staging 失败：%@，请重启设备后重试"), stagingCleanupFailed.joined(separator: ", ")))
            }
            let remotePath = "/PublicStaging/fpsync-staging-\(UUID().uuidString.prefix(8)).ipa"
            log(String(format: LD("本次 staging：%@"), remotePath))
            defer {
                let fileName = URL(fileURLWithPath: remotePath).lastPathComponent
                let cleaned = AfcIO.remove(client: currentAfc, path: remotePath)
                if cleaned {
                    log(LD("清理本次 staging：成功"))
                } else if let entries = AfcIO.listDirectory(client: currentAfc, path: stagingDir) {
                    log(LD(entries.contains(fileName)
                           ? "清理本次 staging：失败（文件仍存在）"
                           : "清理本次 staging：文件已由系统清理"))
                } else {
                    log(LD("清理本次 staging：未能确认（连接已断开）"))
                }
            }

            let fileHandle = try FileHandle(forReadingFrom: ipaToInstall)
            defer { try? fileHandle.close() }
            let total = (try? ipaToInstall.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            uploadTotalBytes = total
            var sent = 0
            var resumeCount = 0
            let maxResumeCount = 3
            var uploadCompleted = false

            while !uploadCompleted {
                let watchdog = UploadStallWatchdog(adapter: currentAdapter, timeout: uploadStallTimeout)
                uploadWatchdog = watchdog
                watchdog.start()
                do {
                    let writeHandle: AfcIO.WriteHandle
                    if sent == 0 {
                        writeHandle = try AfcIO.openWrite(client: currentAfc, path: remotePath)
                        log(LD("AFC 上传文件打开成功"))
                    } else {
                        writeHandle = try AfcIO.openAppend(client: currentAfc, path: remotePath)
                        try fileHandle.seek(toOffset: UInt64(sent))
                        log(String(format: L("AFC 续传打开成功（偏移 %d）"), Int(sent)))
                    }
                    var closed = false
                    defer { if !closed { AfcIO.close(handle: writeHandle) } }
                    var lastLoggedMB = -1
                    var lastProgressSent = 0
                    log(String(format: LD("开始上传：%d 字节 → %@"), Int(total), String(remotePath)))
                    while true {
                        try checkCancelled()
                        let chunk = try fileHandle.read(upToCount: 64 * 1024) ?? Data()
                        if chunk.isEmpty { break }
                        let chunkStart = ProcessInfo.processInfo.systemUptime
                        try AfcIO.write(handle: writeHandle, data: chunk, checkCancelled: checkCancelled)
                        let chunkMs = Int((ProcessInfo.processInfo.systemUptime - chunkStart) * 1000)
                        if chunkMs >= 500 {
                            log(String(format: L("写入偏移 %d 耗时 %d ms"), Int(sent), Int(chunkMs)))
                        }
                        sent += chunk.count
                        watchdog.noteProgress(sent)
                        if total > 0, sent - lastProgressSent >= 256 * 1024 || sent == total {
                            lastProgressSent = sent
                            onEvent(.progress(min(1, Double(sent) / Double(total))))
                        }
                        let mb = sent / (1024 * 1024)
                        if mb != lastLoggedMB {
                            lastLoggedMB = mb
                            log(String(format: L("已上传 %d MB / %d MB"), Int(mb), Int(max(1, total / (1024 * 1024)))))
                        }
                    }
                    log(String(format: LD("上传数据发送完成：%d 字节，准备关闭文件"), Int(sent)))
                    AfcIO.close(handle: writeHandle)
                    closed = true
                    log(LD("上传文件关闭完成"))
                    uploadCompleted = true
                } catch {
                    watchdog.stop()
                    guard watchdog.stalledAt != nil, !cancelToken.isCancelled,
                          resumeCount < maxResumeCount else {
                        throw error
                    }
                    resumeCount += 1
                    log(String(format: L("上传在 %d / %d 字节处中断，重建隧道续传（第 %d 次）"),
                               Int(sent), Int(total), Int(resumeCount)))
                    let fresh = try openTunnel()
                    currentHeartbeat?.stop()
                    rsd_handshake_free(currentHandshake)
                    adapter_free(currentAdapter)
                    currentAdapter = fresh.adapter
                    currentHandshake = fresh.handshake
                    currentHeartbeat = fresh.heartbeat
                    cancelToken.setAbortHandler {
                        _ = adapter_close(currentAdapter)
                    }
                    log(String(format: LD("配对隧道与 RSD 握手已建立：%@"), String(fresh.description)))
                    stageEvent(.upload, L("正在上传安装包…"))
                    var newAfcRaw: OpaquePointer? = nil
                    if let err = afc_client_connect_rsd(currentAdapter, currentHandshake, &newAfcRaw) {
                        throw ffiFailure(err)
                    }
                    guard let newAfc = newAfcRaw else {
                        throw InstallFailure(message: L("AFC 句柄为空"))
                    }
                    afc_client_free(currentAfc)
                    currentAfc = newAfc
                    _ = pcapURL.path.withCString { adapter_pcap(currentAdapter, $0) }
                    if let deviceSize = AfcIO.fileSize(client: currentAfc, path: remotePath),
                       deviceSize >= 0, deviceSize <= total {
                        sent = deviceSize
                    }
                }
                watchdog.stop()
            }
            log(String(format: L("上传完成：%d 字节 → %@"), Int(sent), String(remotePath)))
            onEvent(.progress(1.0))
            try checkCancelled()


            // MARK: - Install
            stageEvent(.install, L("正在安装…"))
            let ipaSizeBytes = (try? ipaToInstall.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            let ipaSizeMB = Double(max(1, ipaSizeBytes)) / (1024 * 1024)
            let installTimeout = min(900, max(180, 180 + ipaSizeMB * 0.5))
            log(String(format: L("安装阶段超时 %d 秒（IPA %d MB）"), Int(installTimeout), Int(ipaSizeMB)))
            func runInstall() throws -> Bool {
                try installPackageRaw(adapter: currentAdapter, handshake: currentHandshake,
                                      remotePath: remotePath, bundleIdentifier: bundleID,
                                      timeout: installTimeout, cancelToken: cancelToken, log: log,
                                      onProgress: { onEvent(.progress($0)) })
            }
            var skipped = false
            do {
                skipped = try runInstall()
            } catch let failure as InstallFailure where skipAuth && isKeybagMismatch(failure.message) {
                log(L("安装提示 keybag 授权不匹配，回退完整授权同步后重试"))
                stageEvent(.install, L("授权失效，正在重新授权并重试…"))
                try performAuthorization(adapter: currentAdapter, handshake: currentHandshake, afc: currentAfc,
                                         udid: udid, fpCert: fpCert, fpDeviceType: fpDeviceType,
                                         keyTypeSupport: keyTypeSupport,
                                         authProvider: configuration.authProvider,
                                         cancelToken: cancelToken,
                                         announceProgress: false, stageEvent: stageEvent,
                                         log: log, onEvent: onEvent)
                try checkCancelled()
                stageEvent(.install, L("正在安装…"))
                skipped = try runInstall()
            }
            if skipped {
                log(String(format: L("设备上已安装 %@，跳过重复安装"), String(appName)))
            } else {
                log(L("installd 安装完成"))
            }
            if skipAuth && !skipped {
                onEvent(.authorized(udid: udid))
            }

            stageEvent(.finished, skipped ? L("已安装") : L("安装完成"))
            onEvent(.finished(InstallReport(appName: appName, bundleIdentifier: bundleID,
                                            installed: true,
                                            message: skipped
                                                ? String(format: L("%@ 已安装，已跳过重复安装"), appName)
                                                : String(format: L("%@ 已安装"), appName))))
        } catch {
            if let pcapURL = uploadPcapURL,
               let summary = UploadPcapSummary.summarize(url: pcapURL) {
                log(String(format: L("抓包摘要：%@"), summary))
            }
            var reported: Error = error
            if stage == .upload, let stalledAt = uploadWatchdog?.stalledAt {
                reported = InstallFailure(message: String(format: L("上传在 %d / %d 字节处 %d 秒无响应"),
                                                          Int(stalledAt), Int(uploadTotalBytes), Int(uploadStallTimeout)))
            } else if cancelToken.isCancelled,
                      (error as? LocalizedError)?.errorDescription != L("已取消") {
                // Cancelling closes the adapter, which makes the blocked AFC
                // write fail with BrokenPipe. Report it as a plain cancel.
                reported = InstallFailure(message: L("已取消"))
            }
            if !(reported is InstallFailure) || (reported as? InstallFailure)?.message != L("已取消") {
                log(String(format: L("阶段 %d 出错：%@"), Int(stage.rawValue), String(reported.localizedDescription)))
            }
            finishFailure(reported)
        }
    }

    // MARK: - Authorization

    /// Runs the 3u AirFair sync (step2 → ATC → step3 → FinishedSyncingMetadata)
    /// and writes the device keybag authorization. `announceProgress` is false
    /// when retrying from inside the install stage after a stale-keybag error.
    private static func performAuthorization(adapter: OpaquePointer, handshake: OpaquePointer,
                                             afc: OpaquePointer, udid: String,
                                             fpCert: Data, fpDeviceType: UInt32,
                                             keyTypeSupport: UInt32,
                                             authProvider: InstallEngine.AuthProvider,
                                             cancelToken: CancelToken,
                                             announceProgress: Bool,
                                             stageEvent: (InstallStage, String) -> Void,
                                             log: @escaping (String) -> Void,
                                             onEvent: @escaping (InstallEvent) -> Void) throws {
        func checkCancelled() throws {
            if cancelToken.isCancelled { throw InstallFailure(message: L("已取消")) }
        }
        func progress(_ value: Double) {
            if announceProgress { onEvent(.progress(value)) }
        }
        if announceProgress { stageEvent(.authorize, String(format: LD("正在向 %@ 验证设备…"), authProvider.displayName)) }
        let threeU = ThreeUClient(server: authProvider == .i4 ? .i4 : .threeU)
        let step2 = try threeU.step2(udid: udid, log: log)
        log(String(format: L("step2 通过：value=0x%08x Grappa %d 字节"), step2.value, step2.grappa.count))
        progress(0.25)
        try checkCancelled()

        guard let atcPort = rsdServicePort(handshake: handshake,
                                           name: "com.apple.atc.shim.remote", log: log) else {
            throw InstallFailure(message: L("RSD 没有公布 com.apple.atc.shim.remote"))
        }
        var atcStreamRaw: OpaquePointer? = nil
        if let err = adapter_connect(adapter, atcPort, &atcStreamRaw) {
            throw ffiFailure(err)
        }
        guard let atcStream = atcStreamRaw else { throw InstallFailure(message: L("ATC 流句柄为空")) }
        defer { if let atcStreamRaw { idevice_stream_free(atcStreamRaw) } }

        let atcConnection = AtcConnection(adapterStream: atcStream, log: log)
        let atcResult = AtcHandshake.run(connection: atcConnection, grappa: step2.grappa,
                                         timeout: 30, cancelToken: cancelToken,
                                         rsdCheckinLabel: "3uFPSync", log: log)
        let outcome: AtcHandshake.Outcome
        switch atcResult {
        case .success(let value): outcome = value
        case .failure(let failure): throw InstallFailure(message: failure.message)
        }
        guard let readyGrappa = outcome.readyGrappa, !readyGrappa.isEmpty else {
            throw InstallFailure(message: L("ReadyForSync 里没有 DeviceInfo.Grappa"))
        }
        log(String(format: L("ReadyForSync 完成，DeviceInfo.Grappa=%d 字节"), Int(readyGrappa.count)))
        progress(0.5)
        try checkCancelled()

        let rq = try AfcIO.readFile(client: afc, path: "/AirFair/sync/afsync.rq")
        let rqSig = try AfcIO.readFile(client: afc, path: "/AirFair/sync/afsync.rq.sig")
        log(String(format: L("读取 afsync.rq=%d 字节，afsync.rq.sig=%d 字节"), Int(rq.count), Int(rqSig.count)))
        progress(0.65)

        if announceProgress { stageEvent(.authorize, L("正在提交 step3 授权…")) }
        let step3 = try threeU.step3(deviceType: fpDeviceType, keyTypeSupport: keyTypeSupport,
                                     step2Value: step2.value, udid: udid,
                                     certificate: fpCert, readyGrappa: readyGrappa,
                                     rq: rq, rqSig: rqSig, log: log)
        if !step3.crcMatches { log(L("警告：step3 响应 CRC 不匹配（继续）")) }
        log(String(format: L("step3 通过：afsync.rs=%d 字节，afsync.rs.sig=%d 字节"), Int(step3.rs.count), Int(step3.rsSig.count)))
        progress(0.8)

        log(String(format: LD("开始写入 /AirFair/sync/afsync.rs（%d 字节）"), step3.rs.count))
        try AfcIO.writeFile(client: afc, path: "/AirFair/sync/afsync.rs", data: step3.rs, log: log)
        log(LD("afsync.rs 写入完成"))
        log(String(format: LD("开始写入 /AirFair/sync/afsync.rs.sig（%d 字节）"), step3.rsSig.count))
        try AfcIO.writeFile(client: afc, path: "/AirFair/sync/afsync.rs.sig", data: step3.rsSig, log: log)
        log(LD("afsync.rs.sig 写入完成"))
        log(LD("准备发送 FinishedSyncingMetadata"))

        switch AtcHandshake.finishSync(connection: atcConnection, cancelToken: cancelToken, log: log) {
        case .success:
            log(L("FinishedSyncingMetadata 已发送"))
        case .failure(let failure):
            throw InstallFailure(message: failure.message)
        }
        log(L("授权同步完成") + (step3.numbers.isEmpty ? ""
            : "（auth numbers: \(String(decoding: step3.numbers, as: UTF8.self))）"))
        progress(1.0)
        onEvent(.authorized(udid: udid))
        idevice_stream_free(atcStream)
        atcStreamRaw = nil
    }

    private static func runLegacyLoopbackInstall(configuration: Configuration,
                                                  source: InstallSource,
                                                  cancelToken: CancelToken,
                                                  onEvent: @escaping (InstallEvent) -> Void,
                                                  appName: inout String,
                                                  bundleID: inout String?) throws {
        let log: (String) -> Void = { onEvent(.log($0)) }
        var authorizedUDID: String?
        if configuration.skipAuthorization {
            // Already authorized: the offline install uses the device keybag and
            // skips step2 / ATC / step3 (same as the RSD path).
            onEvent(.stage(.authorize, L("使用已保存的设备授权")))
            log(String(format: LD("已授权，跳过 step2 / ATC / step3 在线认证（授权服务=%@）"), configuration.authProvider.displayName))
        } else {
            onEvent(.stage(.authorize, LD("正在验证设备授权…")))
            let udid = try LegacyTunnel.authorize(host: configuration.peerIP,
                                                  pairingData: configuration.pairingData,
                                                  provider: configuration.authProvider,
                                                  cancelToken: cancelToken,
                                                  progress: { onEvent(.progress($0)) },
                                                  log: log)
            onEvent(.authorized(udid: udid))
            log(String(format: LD("classic ATC 授权完成：%@"), ThreeUPack.maskedUDID(udid)))
            authorizedUDID = udid
        }
        // Reauthorize stops here: the authorization was just rewritten and no
        // IPA is involved (same contract as the RSD path).
        if case .reauthorize = source {
            onEvent(.stage(.finished, L("授权已重新写入")))
            log(L("重新授权完成（未安装任何应用）"))
            onEvent(.finished(InstallReport(appName: L("设备授权"), bundleIdentifier: nil,
                                            installed: true, message: L("设备授权已重新写入"))))
            return
        }
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("3uFPSync-legacy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }
        onEvent(.stage(.repackage, L("正在准备 IPA…")))
        let ipaToInstall: URL
        switch source {
        case .localDevVPN:
            guard let bundled = Bundle.main.url(forResource: configuration.authProvider.bundledLocalDevVPNResource,
                                                withExtension: "ipa") else {
                throw InstallFailure(message: L("内置 LocalDevVPN IPA 缺失"))
            }
            ipaToInstall = bundled
            appName = "LocalDevVPN"
            bundleID = "com.jkcoxson.LocalDevVPN"
        case .ipaFile(let url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let inputCopy = workDir.appendingPathComponent("input.ipa")
            try FileManager.default.copyItem(at: url, to: inputCopy)
            let output = workDir.appendingPathComponent("personalized.ipa")
            let result = try IPAPersonalizer.personalize(ipaURL: inputCopy, outputURL: output,
                                                         target: configuration.authProvider.personalizeTarget,
                                                         sourceCredentialHex: configuration.sourceCredentialHex,
                                                         stripMetadata: false, log: log)
            ipaToInstall = output
            appName = result.displayName ?? source.displayName
            bundleID = result.bundleIdentifier
        case .reauthorize:
            throw InstallFailure(message: L("重新授权流程不应进入 IPA 处理阶段"))
        }
        if cancelToken.isCancelled { throw InstallFailure(message: L("已取消")) }
        onEvent(.stage(.upload, L("正在上传安装包…")))
        if cancelToken.isCancelled { throw InstallFailure(message: L("已取消")) }
        func runClassicInstall() throws -> String? {
            try LegacyTunnel.install(host: configuration.peerIP,
                                     pairingData: configuration.pairingData,
                                     ipaURL: ipaToInstall,
                                     progress: { onEvent(.progress($0)) },
                                     cancelToken: cancelToken,
                                     log: log)
        }
        do {
            let installUDID = try runClassicInstall()
            if authorizedUDID == nil { authorizedUDID = installUDID }
        } catch let error where configuration.skipAuthorization && isKeybagMismatch(error.localizedDescription) {
            // Keybag is stale (or the device was never authorized): run the full
            // online authorization sync once, then install again.
            log(L("安装提示 keybag 授权不匹配，回退完整授权同步后重试"))
            onEvent(.stage(.install, L("授权失效，正在重新授权并重试…")))
            let udid = try LegacyTunnel.authorize(host: configuration.peerIP,
                                                  pairingData: configuration.pairingData,
                                                  provider: configuration.authProvider,
                                                  cancelToken: cancelToken,
                                                  progress: { onEvent(.progress($0)) },
                                                  log: log)
            onEvent(.authorized(udid: udid))
            log(String(format: LD("classic ATC 授权完成：%@"), ThreeUPack.maskedUDID(udid)))
            authorizedUDID = udid
            if cancelToken.isCancelled { throw InstallFailure(message: L("已取消")) }
            _ = try runClassicInstall()
        } catch {
            // A cancel aborts the classic sockets mid-transfer; report "已取消"
            // instead of the raw socket/AFC error (same as the RSD path).
            if cancelToken.isCancelled { throw InstallFailure(message: L("已取消")) }
            throw error
        }
        if configuration.skipAuthorization, let udid = authorizedUDID {
            // Install skipped online authorization; record the UDID so the UI
            // reflects the keybag authorization that just proved valid.
            onEvent(.authorized(udid: udid))
        }
        onEvent(.stage(.install, LD("正在安装应用…")))
        onEvent(.progress(1.0))
        onEvent(.finished(InstallReport(appName: appName, bundleIdentifier: bundleID,
                                        installed: true, message: L("安装完成"))))
    }

    private static func isKeybagMismatch(_ message: String) -> Bool {
        LegacySupport.isKeybagMismatchMessage(message)
    }

    // MARK: - Raw InstallationProxy

    /// Own InstallationProxy client over the RSD shim so progress, errors and
    /// timeouts are visible (the FFI's blocking install hides all of them).
    /// Returns true when the app was already installed and installation was skipped.
    private static func installPackageRaw(adapter: OpaquePointer, handshake: OpaquePointer,
                                          remotePath: String, bundleIdentifier: String?,
                                          timeout: TimeInterval,
                                          cancelToken: CancelToken,
                                          log: @escaping (String) -> Void,
                                          onProgress: @escaping (Double) -> Void) throws -> Bool {
        let candidateNames = ["com.apple.mobile.installation_proxy.shim.remote",
                              "com.apple.mobile.installation_proxy"]
        var port: UInt16? = nil
        for name in candidateNames {
            if let found = silentRSDServicePort(handshake: handshake, name: name) {
                port = found
                log(String(format: LD("RSD %@ port=%d"), name, Int(found)))
                break
            }
        }
        guard let port else { throw InstallFailure(message: L("RSD 没有公布 installation_proxy 服务")) }

        var streamRaw: OpaquePointer? = nil
        if let err = adapter_connect(adapter, port, &streamRaw) {
            throw ffiFailure(err)
        }
        guard let stream = streamRaw else { throw InstallFailure(message: L("InstallationProxy 流句柄为空")) }
        defer { idevice_stream_free(stream) }

        let connection = AtcConnection(adapterStream: stream, log: log)
        switch AtcHandshake.performRSDCheckin(connection: connection, label: "3uFPSync",
                                              cancelToken: cancelToken, timeout: 15, log: log) {
        case .failure(let failure):
            throw InstallFailure(message: failure.message)
        case .success:
            break
        }

        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        let watchdog = ConnectionWatchdog(connection: connection, cancelToken: cancelToken,
                                          deadline: deadline)
        defer { watchdog.stop() }

        func readReply(deadline: TimeInterval) throws -> [String: Any] {
            while true {
                if cancelToken.isCancelled { throw InstallFailure(message: L("已取消")) }
                if ProcessInfo.processInfo.systemUptime >= deadline || connection.wasForceClosed {
                    throw InstallFailure(message: L("等待 installd 回复超时"))
                }
                switch connection.nextBigEndianFrame() {
                case .failure(let message):
                    if cancelToken.isCancelled { throw InstallFailure(message: L("已取消")) }
                    if ProcessInfo.processInfo.systemUptime >= deadline || connection.wasForceClosed {
                        throw InstallFailure(message: L("等待 installd 回复超时"))
                    }
                    throw InstallFailure(message: String(format: L("读取 installd 回复失败：%@"), String(message)))
                case .frame(let reply):
                    return reply
                }
            }
        }

        // Lookup first: avoid Install failing on an already-present bundle.
        var alreadyInstalled = false
        if let bundleID = bundleIdentifier, !bundleID.isEmpty {
            let lookup: [String: Any] = [
                "Command": "Lookup",
                "ClientOptions": [
                    "ApplicationType": "Any",
                    "BundleIDs": [bundleID],
                ],
            ]
            if let error = connection.sendBigEndianPlist(lookup) {
                log(String(format: L("发送 Lookup 失败（继续按未安装处理）：%@"), String(describing: error)))
            } else {
                do {
                    let reply = try readReply(deadline: deadline)
                    if let result = reply["LookupResult"] as? [String: Any],
                       let installed = result[bundleID] as? [String: Any] {
                        alreadyInstalled = true
                        let version = installed["CFBundleShortVersionString"] as? String ?? "?"
                        let path = installed["Path"] as? String ?? ""
                        log(String(format: L("设备已安装 %@ 版本 %@ %@"), String(bundleID), String(version), String(path)))
                    } else {
                        log(String(format: L("设备未安装 %@"), String(bundleID)))
                    }
                } catch {
                    log(String(format: L("Lookup 失败（继续按未安装处理）：%@"), String(error.localizedDescription)))
                }
            }
        }

        if alreadyInstalled {
            // Built-in LocalDevVPN: keep the existing installation untouched.
            if bundleIdentifier == "com.jkcoxson.LocalDevVPN" {
                onProgress(1)
                return true
            }
            log(String(format: L("改用 Upgrade 命令覆盖已安装的 %@"), String(bundleIdentifier ?? L("应用"))))
        }

        let command = alreadyInstalled ? "Upgrade" : "Install"
        let commandPlist: [String: Any] = [
            "Command": command,
            "ClientOptions": [String: Any](),
            "PackagePath": remotePath,
        ]
        if let error = connection.sendBigEndianPlist(commandPlist) {
            throw InstallFailure(message: String(format: L("发送 %@ 命令失败：%@"), String(command), String(describing: error)))
        }
        log(String(format: L("已发送 %@ 命令，等待 installd 返回…"), String(command)))

        while true {
            let reply: [String: Any]
            do {
                reply = try readReply(deadline: deadline)
            } catch {
                if ProcessInfo.processInfo.systemUptime >= deadline || connection.wasForceClosed {
                    throw InstallFailure(message: String(format: L("安装超时（%d 秒）"), Int(timeout)))
                }
                throw error
            }
            log(String(format: LD("installd ← %@"), reply))
            if let description = reply["ErrorDescription"] as? String {
                throw InstallFailure(message: String(format: L("安装失败：%@"), String(description)))
            }
            if let error = reply["Error"], !(error is NSNull) {
                let text = (reply["ErrorString"] as? String) ?? "\(error)"
                throw InstallFailure(message: String(format: L("安装失败：%@"), String(text)))
            }
            let status = reply["Status"] as? String
            if let percent = (reply["PercentComplete"] as? NSNumber)?.doubleValue {
                onProgress(min(1, max(0, percent / 100.0)))
            }
            if status == "Complete" {
                onProgress(1)
                return false
            }
        }
    }

    private static func silentRSDServicePort(handshake: OpaquePointer, name: String) -> UInt16? {
        var info: UnsafeMutablePointer<CRsdService>? = nil
        let err = name.withCString { rsd_get_service_info(handshake, $0, &info) }
        if let err {
            idevice_error_free(err)
            return nil
        }
        guard let info else { return nil }
        defer { rsd_free_service(info) }
        return info.pointee.port
    }

    // MARK: - Device info

    private static func readDeviceInfo(adapter: OpaquePointer, handshake: OpaquePointer,
                                       log: @escaping (String) -> Void) throws -> DeviceInfo {
        var client: OpaquePointer? = nil
        if let err = lockdownd_connect_rsd(adapter, handshake, &client) {
            throw ffiFailure(err)
        }
        guard let client else { throw InstallFailure(message: L("lockdown 句柄为空")) }
        defer { lockdownd_client_free(client) }

        var info = DeviceInfo()
        info.productVersion = lockdownString(client: client, key: "ProductVersion", domain: nil, log: log)
        info.udid = lockdownString(client: client, key: "UniqueDeviceID", domain: nil, log: log)
        info.productType = lockdownString(client: client, key: "ProductType", domain: nil, log: log)
        info.buildVersion = lockdownString(client: client, key: "BuildVersion", domain: nil, log: log)
        let domain = "com.apple.mobile.iTunes"
        info.fairPlayCertificate = lockdownData(client: client, key: "FairPlayCertificate",
                                                domain: domain, log: log)
        info.fairPlayDeviceType = lockdownUInt(client: client, key: "FairPlayDeviceType",
                                               domain: domain, log: log)
        info.keyTypeSupportVersion = lockdownUInt(client: client, key: "KeyTypeSupportVersion",
                                                  domain: domain, log: log)
        return info
    }

    private static func lockdownString(client: OpaquePointer, key: String, domain: String?,
                                       log: @escaping (String) -> Void) -> String? {
        var value: plist_t? = nil
        let err = fetchLockdownValue(client: client, key: key, domain: domain, value: &value)
        if let err { log(String(format: L("lockdownd_get_value %@ 失败：%@"), String(key), String(AfcIO.describe(err)))); idevice_error_free(err); return nil }
        guard let value else { return nil }
        defer { plist_free(value) }
        var stringPtr: UnsafeMutablePointer<CChar>? = nil
        plist_get_string_val(value, &stringPtr)
        guard let stringPtr else { return nil }
        let result = String(cString: stringPtr)
        plist_mem_free(stringPtr)
        return result
    }

    private static func lockdownData(client: OpaquePointer, key: String, domain: String?,
                                     log: @escaping (String) -> Void) -> Data? {
        var value: plist_t? = nil
        let err = fetchLockdownValue(client: client, key: key, domain: domain, value: &value)
        if let err { log(String(format: L("lockdownd_get_value %@ 失败：%@"), String(key), String(AfcIO.describe(err)))); idevice_error_free(err); return nil }
        guard let value else { return nil }
        defer { plist_free(value) }
        var dataPtr: UnsafeMutablePointer<CChar>? = nil
        var length: UInt64 = 0
        plist_get_data_val(value, &dataPtr, &length)
        guard let dataPtr else { return nil }
        let result = Data(bytes: dataPtr, count: Int(length))
        plist_mem_free(dataPtr)
        return result
    }

    private static func lockdownUInt(client: OpaquePointer, key: String, domain: String?,
                                     log: @escaping (String) -> Void) -> UInt64? {
        var value: plist_t? = nil
        let err = fetchLockdownValue(client: client, key: key, domain: domain, value: &value)
        if let err { log(String(format: L("lockdownd_get_value %@ 失败：%@"), String(key), String(AfcIO.describe(err)))); idevice_error_free(err); return nil }
        guard let value else { return nil }
        defer { plist_free(value) }
        var number: UInt64 = 0
        plist_get_uint_val(value, &number)
        return number
    }

    private static func fetchLockdownValue(client: OpaquePointer, key: String, domain: String?,
                                           value: inout plist_t?) -> UnsafeMutablePointer<IdeviceFfiError>? {
        key.withCString { keyPtr in
            if let domain {
                return domain.withCString { domainPtr in
                    lockdownd_get_value(client, keyPtr, domainPtr, &value)
                }
            }
            return lockdownd_get_value(client, keyPtr, nil, &value)
        }
    }

    // MARK: - FFI helpers

    static func isValidIPv4(_ ip: String) -> Bool {
        var addr = in_addr()
        return inet_pton(AF_INET, ip, &addr) == 1
    }

    private static func rsdServicePort(handshake: OpaquePointer, name: String,
                                       log: @escaping (String) -> Void) -> UInt16? {
        var info: UnsafeMutablePointer<CRsdService>? = nil
        let err = name.withCString { rsd_get_service_info(handshake, $0, &info) }
        if let err {
            log(String(format: L("rsd_get_service_info %@ 失败：%@"), String(name), String(AfcIO.describe(err))))
            idevice_error_free(err)
            return nil
        }
        guard let info else { return nil }
        defer { rsd_free_service(info) }
        log(String(format: LD("RSD %@ port=%d usesRemoteXPC=%@"), name, Int(info.pointee.port), String(describing: info.pointee.uses_remote_xpc)))
        return info.pointee.port
    }

    private static func ffiFailure(_ err: UnsafeMutablePointer<IdeviceFfiError>) -> InstallFailure {
        let detail = AfcIO.describe(err)
        idevice_error_free(err)
        return InstallFailure(message: detail)
    }

    private static func withSockaddr(ip: String, port: UInt16,
                                     _ body: (UnsafePointer<sockaddr>, socklen_t) -> Void) {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        inet_pton(AF_INET, ip, &addr.sin_addr)
        withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                body($0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }
}
