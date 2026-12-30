import Foundation
import Network
import NetworkExtension
import WidgetKit
import os

final class PacketTunnelProvider: NEPacketTunnelProvider, @unchecked Sendable {
    /// In the app: an extension may not carry frameworks of its own.
    private static let tailscaleLibrary = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Frameworks/ConcordTsnet.framework/ConcordTsnet").path

    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tunnel", category: "tunnel")
    private let core = CoreSession()
    private let peak = OSAllocatedUnfairLock(initialState: UInt64(0))
    private var pressure: DispatchSourceMemoryPressure?
    private var sampler: DispatchSourceTimer?
    private var monitor: NWPathMonitor?
    private var lastUplink: Uplink?
    private let pathQueue = DispatchQueue(label: "tunnel.path")
    private var options: TunnelOptions?
    private var coreIPv6 = true
    private var declaresIPv6 = false
    private var settingsUpdate: Task<Void, Never>?
    private var resolver: SystemResolver?
    private var session: [String: Any] = [:]
    private var encodedOptions: String?

    override func startTunnel(options: [String: NSObject]? = nil) async throws {
        do {
            try await boot()
            reloadControl()
            log.notice("tunnel up, footprint \(flc_footprint())")
        } catch {
            log.error("start failed: \(error.localizedDescription, privacy: .public)")
            await shutDown()
            throw error
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason) async {
        log.notice("stopping, reason \(reason.rawValue)")
        await shutDown()
    }

    /// The Core's clock stands still while the phone sleeps, so a cached address may be hours past its time.
    override func wake() {
        tell("network.reset")
        tell("dns.clearCache")
    }

    override func handleAppMessage(_ messageData: Data) async -> Data? {
        let reply: [String: Any]
        switch String(decoding: messageData, as: UTF8.self) {
        case Shared.messageSession:
            reply = await currentSession()
        case Shared.messageMemory:
            reply = [
                "footprint": flc_footprint(),
                "peak": peak.withLock { $0 },
                "available": os_proc_available_memory(),
            ]
        case Shared.messageMode:
            do {
                try await takeMode()
                reply = [:]
            } catch { reply = ["error": error.localizedDescription] }
        default:
            return nil
        }
        return try? JSONSerialization.data(withJSONObject: reply)
    }

    private func boot() async throws {
        let resolver = try SystemResolver()
        self.resolver = resolver
        startSampler()
        setenv("CONCORD_TSNET_LIB", Self.tailscaleLibrary, 1)
        flc_file_memory(FileManager.default.temporaryDirectory.path)
        try core.open()
        startPressure()
        try await core.call("core.hello", [
            "protocol": ["min": 1, "max": 1],
            "client": ["name": "flclash-tunnel", "version": "1"],
        ])
        try await core.call("core.init", ["home": try Shared.home().path])
        try await core.call("network.update", ["dnsServers": [resolver.address]])
        let applied = try await core.call("config.apply", ["source": ["replay": [:] as [String: Any]]], timeout: 45)
        do { try await takeMode() } catch {
            log.error("mode: \(error.localizedDescription, privacy: .public)")
        }
        do {
            try await core.watchEvents { [weak self] event in
                ScriptNotice.post(event)
                self?.followIPv6(event)
            }
        } catch {
            log.error("events: \(error.localizedDescription, privacy: .public)")
        }
        try await core.call("engine.start")
        let options = try readOptions()
        await readCoreIPv6()
        let routed = await Uplink.current()?.routesIPv6 ?? false
        pathQueue.sync {
            self.options = options
            declaresIPv6 = routed && coreIPv6
        }
        try await setTunnelNetworkSettings(networkSettings(options, ipv6: declaresIPv6))
        try await startTun(options)
        try listen(digest: applied["digest"] as? String)
        startMonitor()
    }

    /// The Core keeps it with the profile, for the next replay too.
    private func takeMode() async throws {
        guard let mode = ModeWish.tunnel.take() else { return }
        try await core.call("config.patch", ["mode": mode])
    }

    private func readOptions() throws -> TunnelOptions {
        let settings = protocolConfiguration as? NETunnelProviderProtocol
        encodedOptions = settings?.providerConfiguration?[TunnelOptions.key] as? String
        guard let encodedOptions else {
            // Saved by a version that kept none.
            return TunnelOptions(
                mtu: 1500, congestionController: "cubic", includedRoutes: ["0.0.0.0/0", "::/0"], excludedRoutes: [])
        }
        return try JSONDecoder().decode(TunnelOptions.self, from: Data(encodedOptions.utf8))
    }

    private func startTun(_ options: TunnelOptions) async throws {
        let fd = flc_utun_fd()
        guard fd >= 0 else { throw CoreError("no utun descriptor in this process") }
        // The Core closes the descriptor it adopts, and the system closes its own.
        let owned = dup(fd)
        guard owned >= 0 else { throw CoreError("dup: \(String(cString: strerror(errno)))") }
        let handle = concord_adopt_fd(owned)
        guard handle != 0 else { throw CoreError("the Core did not adopt the descriptor") }
        try await core.call("tun.start", [
            "source": ["kind": "inherited", "handle": handle],
            "mtu": options.mtu,
            "congestionController": options.congestionController,
            "address": ["198.18.0.1/30", "fdfe:dcba:9876::1/126"],
            "dns": ["0.0.0.0"],
        ])
    }

    private func listen(digest: String?) throws {
        var random = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else {
            throw CoreError("no random bytes for the session token")
        }
        let token = random.map { String(format: "%02x", $0) }.joined()
        let path = try Shared.socket().path
        let code = concord_listen(path, token)
        guard code == 0 else { throw CoreError("the Core does not listen: \(code)") }
        session = ["path": path, "token": token, "startedAt": Int(Date().timeIntervalSince1970 * 1000)]
        session["digest"] = digest
        session["options"] = encodedOptions
    }

    /// Without its digest after a listener failed, so that the app applies the profile again: the app's own Core may
    /// have held the port until then.
    private func currentSession() async -> [String: Any] {
        let state = try? await core.call("engine.state", timeout: 5, once: true)["snapshot"] as? [String: Any]
        let failed = (state?["faults"] as? [Any])?.isEmpty == false
        return failed ? session.filter { $0.key != "digest" } : session
    }

    private func shutDown() async {
        monitor?.cancel()
        monitor = nil
        concord_listen_stop()
        // The Core holds the profile's DNS port until another profile, and this process may outlive the tunnel.
        let idle = FileManager.default.temporaryDirectory.appendingPathComponent("idle").path
        let steps: [(String, [String: Any])] = [
            ("tun.stop", [:]), ("engine.stop", [:]), ("core.init", ["home": idle]),
            ("config.apply", ["source": ["fallback": ["reason": "the tunnel has stopped"]]]),
        ]
        for (method, params) in steps {
            do { try await core.call(method, params, timeout: 5) } catch {
                log.error("\(method, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        core.close()
        resolver?.stop()
        pressure?.cancel()
        sampler?.cancel()
        reloadControl()
    }

    /// The app may not be running to do it.
    private func reloadControl() {
        if #available(iOS 18.0, *) { ControlCenter.shared.reloadAllControls() }
    }

    private func networkSettings(_ options: TunnelOptions, ipv6: Bool) -> NEPacketTunnelNetworkSettings {
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        settings.mtu = NSNumber(value: options.mtu)
        let v4 = NEIPv4Settings(addresses: ["198.18.0.1"], subnetMasks: ["255.255.255.252"])
        // The tunnel's own subnet stays in it, whatever the options leave out: its resolver is there.
        v4.includedRoutes = Self.v4Routes(options.includedRoutes + ["198.18.0.0/30"])
        v4.excludedRoutes = Self.v4Routes(options.excludedRoutes)
        settings.ipv4Settings = v4
        if ipv6 {
            let v6 = NEIPv6Settings(addresses: ["fdfe:dcba:9876::1"], networkPrefixLengths: [126])
            v6.includedRoutes = Self.v6Routes(options.includedRoutes + ["fdfe:dcba:9876::/126"])
            v6.excludedRoutes = Self.v6Routes(options.excludedRoutes)
            settings.ipv6Settings = v6
        }
        let dns = NEDNSSettings(servers: ["198.18.0.2"])
        dns.matchDomains = [""]
        settings.dnsSettings = dns
        return settings
    }

    private static func v4Routes(_ cidrs: [String]) -> [NEIPv4Route] {
        split(cidrs, ipv6: false).map { address, prefix in
            let mask = prefix == 0 ? 0 : UInt32.max << (32 - UInt32(prefix))
            let octets = [24, 16, 8, 0].map { String(mask >> $0 & 0xFF) }
            return NEIPv4Route(destinationAddress: address, subnetMask: octets.joined(separator: "."))
        }
    }

    private static func v6Routes(_ cidrs: [String]) -> [NEIPv6Route] {
        split(cidrs, ipv6: true).map {
            NEIPv6Route(destinationAddress: $0, networkPrefixLength: NSNumber(value: $1))
        }
    }

    private static func split(_ cidrs: [String], ipv6: Bool) -> [(String, Int)] {
        cidrs.compactMap { cidr in
            let parts = cidr.split(separator: "/")
            guard parts.count == 2, let prefix = Int(parts[1]), parts[0].contains(":") == ipv6 else { return nil }
            return (String(parts[0]), prefix)
        }
    }

    /// The system warns for the whole device, and the Core answers a level with 60 s without MITM.
    private func startPressure() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global())
        source.setEventHandler { [weak self, weak source] in
            guard let self, let event = source?.data else { return }
            let footprint = flc_footprint()
            self.log.notice("memory pressure \(event.rawValue), footprint \(footprint)")
            if footprint >= CoreSession.memoryArmed {
                concord_memory_pressure(event.contains(.critical) ? 3 : 2)
            } else {
                Task { try? await self.core.call("core.releaseMemory") }
            }
        }
        source.resume()
        pressure = source
    }

    private func startSampler() {
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now(), repeating: .seconds(5), leeway: .seconds(1))
        let (memoryLog, heapRelief) = (MemoryLog(), HeapRelief())
        timer.setEventHandler { [peak] in
            let now = flc_footprint()
            peak.withLock { $0 = max($0, now) }
            memoryLog.sample(now)
            heapRelief.sample(now)
        }
        timer.resume()
        sampler = timer
    }

    private func startMonitor() {
        let monitor = Uplink.monitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self, let network = Uplink(path) else { return }
            defer { self.lastUplink = network }
            self.declareIPv6(through: network)
            guard let last = self.lastUplink else { return }
            let moved = network.replaces(last)
            self.log.notice("network \(last.name, privacy: .public) -> \(network.name, privacy: .public), moved \(moved)")
            self.updateNetwork(moved: moved)
        }
        monitor.start(queue: pathQueue)
        self.monitor = monitor
    }

    private func followIPv6(_ event: [String: Any]) {
        guard event["type"] as? String == "stateChanged", let change = event["change"] as? [String: Any],
              ["general", "applied"].contains(change["type"] as? String) else { return }
        Task { await readCoreIPv6() }
    }

    private func readCoreIPv6() async {
        guard let ipv6 = try? await core.call("config.general")["ipv6"] as? Bool else { return }
        pathQueue.sync {
            coreIPv6 = ipv6
            if let lastUplink { declareIPv6(through: lastUplink) }
        }
    }

    /// Apps try IPv6 wherever the tunnel offers it, and some never fall back to IPv4.
    private func declareIPv6(through network: Uplink) {
        let ipv6 = network.routesIPv6 && coreIPv6
        guard let options, ipv6 != declaresIPv6 else { return }
        declaresIPv6 = ipv6
        settingsUpdate = Task { [previous = settingsUpdate] in
            await previous?.value
            do {
                try await setTunnelNetworkSettings(networkSettings(options, ipv6: ipv6))
                log.notice("IPv6 \(ipv6 ? "on" : "off", privacy: .public)")
            } catch {
                log.error("network settings: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Only another network strands the open connections; otherwise they are the Core's to judge.
    private func updateNetwork(moved: Bool) {
        tell("network.update", ["interfaceChanged": moved])
    }

    private func tell(_ method: String, _ params: [String: Any] = [:]) {
        Task {
            do { try await core.call(method, params) } catch {
                log.error("\(method, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
