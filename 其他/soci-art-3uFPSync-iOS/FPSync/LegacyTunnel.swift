import Darwin
import Foundation
import IDevice

private final class LegacyInstallProgressBox {
    let progress: (Double) -> Void
    init(_ progress: @escaping (Double) -> Void) { self.progress = progress }
}

private func legacyInstallProgressCallback(_ value: UInt64, _ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    let box = Unmanaged<LegacyInstallProgressBox>.fromOpaque(context).takeUnretainedValue()
    box.progress(LegacySupport.normalizeProgress(percent: value))
}

/// iOS 15/16 loopback path: classic lockdownd over 10.7.0.1:62078, then
/// classic AFC and installation_proxy services (no CoreDeviceProxy/RSD).
final class LegacyTunnel {
    struct Handles {
        let lockdownd: OpaquePointer
        let afc: OpaquePointer
        let installationProxy: OpaquePointer
        let heartbeat: DirectHeartbeat?
        let fds: [Int32]
    }

    private static func take(_ err: UnsafeMutablePointer<IdeviceFfiError>?,
                             _ what: String) -> Error? {
        guard let err else { return nil }
        let detail = "code=\(err.pointee.code) " + (err.pointee.message.map { String(cString: $0) } ?? "")
        idevice_error_free(err)
        return NSError(domain: "LegacyTunnel", code: 1,
                       userInfo: [NSLocalizedDescriptionKey: "\(what)：\(detail)"])
    }

    /// Opens a TCP connection to the device's lockdownd/service port.
    /// `timeoutSeconds` bounds the blocking recv/send of raw sockets we read in
    /// Swift (plain-text classic ATC); idevice-based handles dup the fd and run
    /// non-blocking on their own runtime. 3 s was too tight for ATC replies.
    /// The connect itself is bounded by `connectTimeout` and goes through
    /// `LoopbackRoute`: on iOS 15/16 the system may route the loopback peer out
    /// of Wi-Fi instead of the utun, so the socket is bound to the tunnel.
    private static func connectFD(host: String, port: UInt16,
                                  timeoutSeconds: Int = 10,
                                  connectTimeout: TimeInterval = 4) -> Int32? {
        guard let opened = LoopbackRoute.openConnection(host: host, port: port, timeout: connectTimeout) else {
            return nil
        }
        let fd = opened.fd
        var timeout = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        return fd
    }

    static func classicPairingData(from data: Data) -> Data {
        LegacySupport.classicPairingData(from: data)
    }

    /// Classic lockdown path is isolated to iOS 15/16. iOS 17/18/26/27
    /// must keep using the existing RSD/RemotePairing path untouched.
    static var isLegacyOS: Bool {
        LegacySupport.isLegacyOS(major: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
    }

    static func isReachable(host: String, port: UInt16 = 62078) -> Bool {
        guard let fd = connectFD(host: host, port: port) else { return false }
        close(fd)
        return true
    }

    static func open(host: String, pairingData: Data,
                     log: @escaping (String) -> Void) throws -> Handles {
        let classicData = classicPairingData(from: pairingData)
        var pairRecord: OpaquePointer?
        let parse = classicData.withUnsafeBytes { buf in
            idevice_pairing_file_from_bytes(buf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                            UInt(classicData.count), &pairRecord)
        }
        if let err = take(parse, "解析 classic 配对文件失败") { throw err }
        guard let pairRecord else { throw NSError(domain: "LegacyTunnel", code: 2,
                                                 userInfo: [NSLocalizedDescriptionKey: "配对文件为空"]) }
        defer { idevice_pairing_file_free(pairRecord) }

        guard let lockFD = connectFD(host: host, port: 62078) else {
            throw NSError(domain: "LegacyTunnel", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "无法连接 \(host):62078"])
        }
        var fds: [Int32] = [lockFD]
        // An IdeviceHandle is consumed by lockdownd_new / afc_client_new /
        // installation_proxy_new (Box::from_raw) — the client owns it and
        // *_client_free releases it. Freeing such a handle again here is a
        // double free (SIGABRT in malloc) — only a device not yet handed to
        // a client may be released on the failure path.
        var pendingDevice: OpaquePointer?
        var lockdowndForCleanup: OpaquePointer?
        var heartbeat: DirectHeartbeat?
        var opened = false
        defer {
            if !opened {
                heartbeat?.stop()
                if let lockdowndForCleanup { lockdownd_client_free(lockdowndForCleanup) }
                if let pendingDevice { idevice_free(pendingDevice) }
                for fd in fds { close(fd) }
            }
        }
        func makeDevice(_ fd: Int32, label: String) throws -> OpaquePointer {
            var device: OpaquePointer?
            var err: UnsafeMutablePointer<IdeviceFfiError>?
            label.withCString { err = idevice_from_fd(fd, $0, &device) }
            if let err = take(err, "idevice_from_fd 失败") { throw err }
            guard let device else { throw NSError(domain: "LegacyTunnel", code: 4,
                                                 userInfo: [NSLocalizedDescriptionKey: "idevice 句柄为空"]) }
            pendingDevice = device
            return device
        }

        let lockDevice = try makeDevice(lockFD, label: "3uFPSync-legacy")
        var lockdownd: OpaquePointer?
        // Ownership of lockDevice moves into the client handle.
        pendingDevice = nil
        if let err = take(lockdownd_new(lockDevice, &lockdownd), "lockdownd_new 失败") { throw err }
        guard let lockdownd else { throw NSError(domain: "LegacyTunnel", code: 5,
                                                 userInfo: [NSLocalizedDescriptionKey: "lockdownd 句柄为空"]) }
        lockdowndForCleanup = lockdownd
        if let err = take(lockdownd_start_session(lockdownd, pairRecord), "classic lockdown 会话失败") {
            throw err
        }

        func startService(_ name: String) throws -> OpaquePointer {
            var port: UInt16 = 0
            var tls = false
            var err: UnsafeMutablePointer<IdeviceFfiError>?
            name.withCString { err = lockdownd_start_service(lockdownd, $0, &port, &tls) }
            if let err = take(err, "启动 \(name) 失败") { throw err }
            guard let fd = connectFD(host: host, port: port) else {
                throw NSError(domain: "LegacyTunnel", code: 6,
                              userInfo: [NSLocalizedDescriptionKey: "无法连接 \(name) 端口 \(port)"])
            }
            fds.append(fd)
            let device = try makeDevice(fd, label: "3uFPSync-\(name)")
            if tls, let err = take(idevice_start_session(device, pairRecord, false),
                                    "\(name) TLS 会话失败") { throw err }
            log(String(format: LD("Legacy %@ 端口=%d TLS=%@"), name, Int(port), String(describing: tls)))
            return device
        }

        // Network lockdown (the 10.7.0.1 loopback path): lockdownd hands each
        // service socket to heartbeatd, which drops the client right after its
        // TLS handshake unless the host holds a live
        // `com.apple.mobile.heartbeat` session (Marco/Polo). Start it before
        // any other service.
        var hbClient: OpaquePointer?
        let hbDevice = try startService("com.apple.mobile.heartbeat")
        // heartbeat_new consumes the device handle.
        pendingDevice = nil
        if let err = take(heartbeat_new(hbDevice, &hbClient), "heartbeat_new 失败") { throw err }
        guard let hbClient else {
            throw NSError(domain: "LegacyTunnel", code: 16,
                          userInfo: [NSLocalizedDescriptionKey: "classic heartbeat 句柄为空"])
        }
        let startedHeartbeat = DirectHeartbeat(client: hbClient, log: log, label: "classic",
                                               unblockFD: fds.last)
        let answered = startedHeartbeat.waitUntilAnswered(timeout: 10)
        log("classic heartbeat 已建立 answered=\(answered)")
        if !answered {
            startedHeartbeat.stop()
            throw NSError(domain: "LegacyTunnel", code: 17,
                          userInfo: [NSLocalizedDescriptionKey: "classic heartbeat 无响应（iOS 15/16 网络 lockdown 需要 heartbeat）"])
        }
        heartbeat = startedHeartbeat

        let afcDevice = try startService("com.apple.afc")
        var afc: OpaquePointer?
        // Ownership of afcDevice moves into the AFC client handle.
        pendingDevice = nil
        if let err = take(afc_client_new(afcDevice, &afc), "AFC 创建失败") { throw err }
        guard let afc else { throw NSError(domain: "LegacyTunnel", code: 7,
                                           userInfo: [NSLocalizedDescriptionKey: "AFC 句柄为空"]) }

        let proxyDevice = try startService("com.apple.mobile.installation_proxy")
        var proxy: OpaquePointer?
        // Ownership of proxyDevice moves into the installation_proxy client handle.
        pendingDevice = nil
        if let err = take(installation_proxy_new(proxyDevice, &proxy), "installation_proxy 创建失败") { throw err }
        guard let proxy else { throw NSError(domain: "LegacyTunnel", code: 8,
                                             userInfo: [NSLocalizedDescriptionKey: "installation_proxy 句柄为空"]) }
        opened = true
        return Handles(lockdownd: lockdownd, afc: afc, installationProxy: proxy,
                       heartbeat: heartbeat, fds: fds)
    }

    /// A classic ATC connection plus the handles that have to be released
    /// after it is closed.
    struct ATCStream {
        let connection: AtcConnection
        let stream: OpaquePointer?
        let fds: [Int32]
        func close() {
            connection.close()
            if let stream { idevice_stream_free(stream) }
            for fd in fds { Darwin.close(fd) }
        }
    }

    static func startATCConnection(handles: Handles, host: String, pairingData: Data,
                                   log: @escaping (String) -> Void) throws -> ATCStream {
        var port: UInt16 = 0
        var tls = false
        var err: UnsafeMutablePointer<IdeviceFfiError>?
        "com.apple.atc".withCString { err = lockdownd_start_service(handles.lockdownd, $0, &port, &tls) }
        if let err = take(err, "启动 com.apple.atc 失败") { throw err }
        switch LegacySupport.atcTransport(usesTLS: tls) {
        case .tls:
            log("classic ATC 使用 TLS")
            return try startATCTLS(host: host, port: port, pairingData: pairingData, log: log)
        case .plain:
            break
        }
        guard let fd = connectFD(host: host, port: port) else {
            throw NSError(domain: "LegacyTunnel", code: 11,
                          userInfo: [NSLocalizedDescriptionKey: "无法连接 com.apple.atc 端口 \(port)"])
        }
        return ATCStream(connection: AtcConnection(socket: fd, log: log), stream: nil, fds: [fd])
    }

    /// Classic `com.apple.atc` over TLS using the vendored idevice TLS session
    /// (`idevice_start_session` — the same call that already works for classic
    /// AFC / installation_proxy). The hand-rolled CFStream TLS opened but the
    /// device closed the stream right away (0 bytes read, send timeout), so it
    /// is not used for ATC anymore.
    private static func startATCTLS(host: String, port: UInt16, pairingData: Data,
                                    log: @escaping (String) -> Void) throws -> ATCStream {
        let classicData = classicPairingData(from: pairingData)
        var pairRecord: OpaquePointer?
        let parse = classicData.withUnsafeBytes { buf in
            idevice_pairing_file_from_bytes(buf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                            UInt(classicData.count), &pairRecord)
        }
        if let err = take(parse, "解析 classic 配对文件失败") { throw err }
        guard let pairRecord else {
            throw NSError(domain: "LegacyTunnel", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "配对文件为空"])
        }
        defer { idevice_pairing_file_free(pairRecord) }

        guard let fd = connectFD(host: host, port: port) else {
            throw NSError(domain: "LegacyTunnel", code: 11,
                          userInfo: [NSLocalizedDescriptionKey: "无法连接 com.apple.atc 端口 \(port)"])
        }
        var device: OpaquePointer?
        var err: UnsafeMutablePointer<IdeviceFfiError>?
        "3uFPSync-atc".withCString { err = idevice_from_fd(fd, $0, &device) }
        if let err = take(err, "idevice_from_fd 失败") {
            Darwin.close(fd)
            throw err
        }
        guard let device else {
            Darwin.close(fd)
            throw NSError(domain: "LegacyTunnel", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "idevice 句柄为空"])
        }
        if let err = take(idevice_start_session(device, pairRecord, false), "classic ATC TLS 会话失败") {
            idevice_free(device)
            Darwin.close(fd)
            throw err
        }
        var streamRaw: OpaquePointer?
        if let err = take(idevice_to_stream(device, &streamRaw), "idevice_to_stream 失败") {
            // idevice_to_stream consumes the device handle.
            Darwin.close(fd)
            throw err
        }
        guard let streamRaw else {
            Darwin.close(fd)
            throw NSError(domain: "LegacyTunnel", code: 10,
                          userInfo: [NSLocalizedDescriptionKey: "classic ATC TLS 流句柄为空"])
        }
        log("classic ATC TLS 会话已建立（idevice_start_session）")
        return ATCStream(connection: AtcConnection(tlsStream: streamRaw, fd: fd, log: log),
                         stream: streamRaw, fds: [fd])
    }

    private static func value(_ h: Handles, key: String, domain: String? = nil) -> plist_t? {
        var value: plist_t?
        let err = key.withCString { k in
            if let domain { return domain.withCString { d in lockdownd_get_value(h.lockdownd, k, d, &value) } }
            return lockdownd_get_value(h.lockdownd, k, nil, &value)
        }
        if let err { idevice_error_free(err) }
        return value
    }
    private static func stringValue(_ h: Handles, _ key: String, domain: String? = nil) -> String? {
        guard let v = value(h, key: key, domain: domain) else { return nil }
        defer { plist_free(v) }
        var p: UnsafeMutablePointer<CChar>?
        plist_get_string_val(v, &p)
        guard let p else { return nil }
        defer { plist_mem_free(p) }
        return String(cString: p)
    }
    private static func dataValue(_ h: Handles, _ key: String, domain: String? = nil) -> Data? {
        guard let v = value(h, key: key, domain: domain) else { return nil }
        defer { plist_free(v) }
        var p: UnsafeMutablePointer<CChar>?
        var n: UInt64 = 0
        plist_get_data_val(v, &p, &n)
        guard let p else { return nil }
        defer { plist_mem_free(p) }
        return Data(bytes: p, count: Int(n))
    }
    private static func uintValue(_ h: Handles, _ key: String, domain: String? = nil) -> UInt64? {
        guard let v = value(h, key: key, domain: domain) else { return nil }
        defer { plist_free(v) }
        var n: UInt64 = 0
        plist_get_uint_val(v, &n)
        return n
    }

    /// First authorization on iOS 15/16 over classic ATC.
    static func authorize(host: String, pairingData: Data, provider: InstallEngine.AuthProvider,
                          cancelToken: CancelToken = CancelToken(),
                          progress: ((Double) -> Void)? = nil,
                          log: @escaping (String) -> Void) throws -> String {
        let h = try open(host: host, pairingData: pairingData, log: log)
        defer {
            h.heartbeat?.stop()
            afc_client_free(h.afc)
            installation_proxy_client_free(h.installationProxy)
            lockdownd_client_free(h.lockdownd)
            for fd in h.fds { close(fd) }
        }
        guard let udid = stringValue(h, "UniqueDeviceID"), !udid.isEmpty else {
            throw NSError(domain: "LegacyTunnel", code: 12, userInfo: [NSLocalizedDescriptionKey: "没有读到设备 UDID"])
        }
        let fpCert = dataValue(h, "FairPlayCertificate", domain: "com.apple.mobile.iTunes") ?? Data()
        let fpType = UInt32(uintValue(h, "FairPlayDeviceType", domain: "com.apple.mobile.iTunes") ?? 0)
        let keyType = UInt32(uintValue(h, "KeyTypeSupportVersion", domain: "com.apple.mobile.iTunes") ?? 0)
        log(String(format: "classic FairPlay 证书 %d 字节 设备类型 %d KeyType %d", Int(fpCert.count), Int(fpType), Int(keyType)))
        let client = ThreeUClient(server: provider == .i4 ? .i4 : .threeU)
        let step2 = try client.step2(udid: udid, log: log)
        progress?(0.25)
        let atc = try startATCConnection(handles: h, host: host,
                                         pairingData: pairingData, log: log)
        defer { atc.close() }
        // Classic com.apple.atc speaks the ATC plist protocol straight away:
        // no RSDCheckin (that is only for the iOS 17+ .shim.remote service;
        // sending one here desyncs the little-endian ATC framing).
        let result = AtcHandshake.run(connection: atc.connection, grappa: step2.grappa, timeout: 30,
                                      cancelToken: cancelToken, rsdCheckinLabel: nil, log: log)
        let outcome: AtcHandshake.Outcome
        switch result {
        case .success(let v): outcome = v
        case .failure(let f): throw NSError(domain: "LegacyTunnel", code: 13, userInfo: [NSLocalizedDescriptionKey: f.message])
        }
        guard let ready = outcome.readyGrappa, !ready.isEmpty else {
            throw NSError(domain: "LegacyTunnel", code: 14, userInfo: [NSLocalizedDescriptionKey: "ReadyForSync 缺少 Grappa"])
        }
        progress?(0.5)
        let rq = try AfcIO.readFile(client: h.afc, path: "/AirFair/sync/afsync.rq")
        let rqSig = try AfcIO.readFile(client: h.afc, path: "/AirFair/sync/afsync.rq.sig")
        let step3 = try client.step3(deviceType: fpType, keyTypeSupport: keyType, step2Value: step2.value,
                                     udid: udid, certificate: fpCert, readyGrappa: ready,
                                     rq: rq, rqSig: rqSig, log: log)
        progress?(0.75)
        try AfcIO.writeFile(client: h.afc, path: "/AirFair/sync/afsync.rs", data: step3.rs, log: log)
        try AfcIO.writeFile(client: h.afc, path: "/AirFair/sync/afsync.rs.sig", data: step3.rsSig, log: log)
        switch AtcHandshake.finishSync(connection: atc.connection, cancelToken: cancelToken, log: log) {
        case .success: break
        case .failure(let f): throw NSError(domain: "LegacyTunnel", code: 15, userInfo: [NSLocalizedDescriptionKey: f.message])
        }
        progress?(1.0)
        log(LD("classic ATC 首次授权完成"))
        return udid
    }

    /// Uploads and installs one IPA through classic AFC/installation_proxy.
    /// Returns the device UDID read from the same lockdown session.
    @discardableResult
    static func install(host: String, pairingData: Data, ipaURL: URL,
                        progress: ((Double) -> Void)? = nil,
                        cancelToken: CancelToken? = nil,
                        installTimeout: TimeInterval = 180,
                        log: @escaping (String) -> Void) throws -> String? {
        let h = try open(host: host, pairingData: pairingData, log: log)
        cancelToken?.setAbortHandler { for fd in h.fds { shutdown(fd, SHUT_RDWR) } }
        defer {
            cancelToken?.clearAbortHandler()
            h.heartbeat?.stop()
            afc_client_free(h.afc)
            installation_proxy_client_free(h.installationProxy)
            lockdownd_client_free(h.lockdownd)
            for fd in h.fds { close(fd) }
        }
        let name = "fpsync-legacy-\(UUID().uuidString.prefix(8)).ipa"
        let remote = "/PublicStaging/" + name
        AfcIO.makeDirectory(client: h.afc, path: "/PublicStaging")
        let handle = try AfcIO.openWrite(client: h.afc, path: remote)
        var closed = false
        defer {
            if !closed { AfcIO.close(handle: handle) }
            _ = AfcIO.remove(client: h.afc, path: remote)
        }
        do {
            let fh = try FileHandle(forReadingFrom: ipaURL)
            defer { try? fh.close() }
            while true {
                let chunk = try fh.read(upToCount: 128 * 1024) ?? Data()
                if chunk.isEmpty { break }
                try AfcIO.write(handle: handle, data: chunk)
            }
            AfcIO.close(handle: handle)
            closed = true
        } catch {
            throw NSError(domain: "LegacyTunnel", code: 20,
                          userInfo: [NSLocalizedDescriptionKey: "Legacy upload failed: \(error.localizedDescription)"])
        }
        log(String(format: LD("Legacy 上传完成：%@"), remote))
        // The blocking installation_proxy call has no timeout of its own: if
        // installd never answers it hangs forever. Shut the sockets down after
        // `installTimeout` so the FFI call returns and we can report it.
        let installDeadline = ProcessInfo.processInfo.systemUptime + installTimeout
        let installTimeoutWork = DispatchWorkItem { [fds = h.fds] in
            for fd in fds { shutdown(fd, SHUT_RDWR) }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + installTimeout,
                                                       execute: installTimeoutWork)
        defer { installTimeoutWork.cancel() }
        var installError: UnsafeMutablePointer<IdeviceFfiError>?
        if let progress {
            var lastBucket = -1
            let box = LegacyInstallProgressBox { value in
                let bucket = Int((value * 10).rounded(.down))
                if bucket != lastBucket {
                    lastBucket = bucket
                    log(String(format: "installd %d%%", Int((value * 100).rounded())))
                }
                progress(value)
            }
            let context = Unmanaged.passUnretained(box).toOpaque()
            remote.withCString { path in
                installError = installation_proxy_install_with_callback(h.installationProxy, path, nil,
                                                                         legacyInstallProgressCallback, context)
            }
        } else {
            remote.withCString { installError = installation_proxy_install(h.installationProxy, $0, nil) }
        }
        if let err = installError {
            let detail = AfcIO.describe(err)
            idevice_error_free(err)
            log("classic installation_proxy 失败原文：\(detail)")
            if ProcessInfo.processInfo.systemUptime >= installDeadline {
                throw NSError(domain: "LegacyTunnel", code: 21,
                              userInfo: [NSLocalizedDescriptionKey:
                                String(format: "classic installation_proxy 安装超时（%d 秒）", Int(installTimeout))])
            }
            throw NSError(domain: "LegacyTunnel", code: 9,
                          userInfo: [NSLocalizedDescriptionKey: "classic installation_proxy 安装失败：\(detail)"])
        }
        if ProcessInfo.processInfo.systemUptime >= installDeadline {
            throw NSError(domain: "LegacyTunnel", code: 21,
                          userInfo: [NSLocalizedDescriptionKey:
                            String(format: "classic installation_proxy 安装超时（%d 秒）", Int(installTimeout))])
        }
        log(LD("Legacy classic 安装完成"))
        return stringValue(h, "UniqueDeviceID")
    }
}
