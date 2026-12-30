import Flutter
import Network
import NetworkExtension
import WidgetKit

/// What lib/core/ios/tunnel.dart calls: the Core in this process and the packet tunnel's lifecycle.
@MainActor
final class CorePlugin {
    private static let startTimeout: TimeInterval = 60
    private static let stopTimeout: TimeInterval = 15
    private(set) static weak var current: CorePlugin?
    private let channel: FlutterMethodChannel
    private let monitor = NWPathMonitor()
    private let installer = CertificateInstaller()
    private var manager: NETunnelProviderManager?
    private var observer: NSObjectProtocol?

    init(messenger: FlutterBinaryMessenger) {
        channel = FlutterMethodChannel(name: "com.follow.clash/ios_core", binaryMessenger: messenger)
        channel.setMethodCallHandler { [weak self] call, result in
            Task { @MainActor in
                do { result(try await self?.handle(call.method, call.arguments)) } catch {
                    result(FlutterError(code: "ios_core", message: error.localizedDescription, details: nil))
                }
            }
        }
        Self.current = self
    }

    /// To an app that is open; another one looks for the mode as it opens.
    func tellMode() {
        BackgroundTime.take()
        channel.invokeMethod("mode", arguments: [String: Any]())
    }

    private func handle(_ method: String, _ arguments: Any?) async throws -> Any? {
        switch method {
        case "homePath": return try Shared.home().path
        case "startCore": try startCore()
        case "systemDns": return Shared.systemDNS()
        case "watch": watch()
        case "certificateTrust": return try await certificateTrust(arguments)
        case "installCertificate":
            guard let certificate = arguments as? FlutterStandardTypedData else { throw CoreError("no certificate") }
            try await installer.open(certificate.data)
        case "status": return Self.name(try await loaded()?.connection.status ?? .invalid)
        case "start": try await start(options: arguments as? String)
        case "stop": try await stop()
        case "alwaysOn": return OnDemand.isWanted
        case "setAlwaysOn":
            manager = nil
            try await OnDemand.want(arguments as? Bool ?? false, loaded())
        case "setStyle": WindowStyle.set(arguments as? String)
        case "askNotifications": try await ScriptNoticeCenter.shared.ask()
        case "keepAwake": BackgroundTime.take()
        case "takeMode":
            guard let mode = ModeWish.app.take() else { return nil }
            // A shortcut may have started the app, which is suspended once the shortcut is done.
            BackgroundTime.take()
            return mode
        case "modeChanged": ModeWish.tunnel.drop(unless: arguments as? String)
        case "unpackData": try await RuleData.unpack(arguments)
        case Shared.messageSession, Shared.messageMemory: return try await Self.ask(method, loaded())
        default: return FlutterMethodNotImplemented
        }
        return nil
    }

    /// The name of a Dart `MitmTrust`. An installed root passes the basic policy at once, and the SSL one only
    /// after the user turns on full trust.
    private func certificateTrust(_ arguments: Any?) async throws -> String {
        guard let map = arguments as? [String: Any], let host = map["host"] as? String,
              let leaf = map["leaf"] as? FlutterStandardTypedData, let ca = map["ca"] as? FlutterStandardTypedData
        else { throw CoreError("certificateTrust: bad arguments") }
        let chain = [leaf.data, ca.data]
        return try await Task.detached {
            let certificates = chain.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
            guard certificates.count == chain.count else { throw CoreError("the certificate cannot be read") }
            func passes(_ policy: SecPolicy) throws -> Bool {
                var trust: SecTrust?
                guard SecTrustCreateWithCertificates(certificates as CFArray, policy, &trust) == errSecSuccess,
                      let trust
                else { throw CoreError("the certificate cannot be checked") }
                return SecTrustEvaluateWithError(trust, nil)
            }
            if try passes(SecPolicyCreateSSL(true, host as CFString)) { return "ready" }
            return try passes(SecPolicyCreateBasicX509()) ? "untrusted" : "notInstalled"
        }.value
    }

    private func startCore() throws {
        // The app has no 50 MiB limit, unlike the extension the Core's defaults are for.
        var options = ConcordIosOptions(worker_threads: 4, memory_limit: 1 << 30, memory_safety_margin: 128 << 20)
        ScriptHost.install()
        guard concord_start(&options) == 0 else { throw CoreError("the Core did not start") }
    }

    private func watch() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: .NEVPNStatusDidChange, object: nil, queue: .main
        ) { [weak self] note in
            guard let connection = note.object as? NEVPNConnection else { return }
            Task { @MainActor in await self?.report(connection) }
        }
        monitor.pathUpdateHandler = { [weak self] path in
            let state: [String: Any] = [
                "wifi": path.usesInterfaceType(.wifi) || path.availableInterfaces.contains { $0.type == .wifi },
                "vpn": path.usesInterfaceType(.other),
            ]
            Task { @MainActor in self?.channel.invokeMethod("network", arguments: state) }
        }
        monitor.start(queue: .main)
    }

    private func report(_ connection: NEVPNConnection) async {
        let status = connection.status
        let error = status == .disconnected ? await Self.lastError(connection) : nil
        channel.invokeMethod("status", arguments: [
            "status": Self.name(status), "error": error?.localizedDescription ?? NSNull(),
        ])
        if #available(iOS 18.0, *) { ControlCenter.shared.reloadAllControls() }
    }

    private func loaded() async throws -> NETunnelProviderManager? {
        // The simulator has no VPN service to ask.
        #if !targetEnvironment(simulator)
        if manager == nil { manager = try await NETunnelProviderManager.loadAllFromPreferences().first }
        #endif
        return manager
    }

    private func start(options: String?) async throws {
        manager = nil
        let manager = try await loaded() ?? NETunnelProviderManager()
        if manager.connection.status == .connected { return await OnDemand.resume(manager) }
        let settings = NETunnelProviderProtocol()
        settings.providerBundleIdentifier = Bundle.main.bundleIdentifier! + ".tunnel"
        settings.serverAddress = "SwiftFlClash"
        settings.providerConfiguration = options.map { [TunnelOptions.key: $0] }
        manager.protocolConfiguration = settings
        manager.localizedDescription = "SwiftFlClash"
        manager.isEnabled = true
        manager.onDemandRules = OnDemand.rules
        manager.isOnDemandEnabled = false
        try await manager.saveToPreferences()
        // A manager saved for the first time starts only after it is loaded again.
        try await manager.loadFromPreferences()
        self.manager = manager
        try manager.connection.startVPNTunnel()
        var began = false
        let deadline = Date().addingTimeInterval(Self.startTimeout)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
            switch manager.connection.status {
            case .connected: return await OnDemand.resume(manager)
            case .connecting: began = true
            case .disconnected where began:
                throw await Self.lastError(manager.connection) ?? CoreError("the tunnel ended while starting")
            default: break
            }
        }
        manager.connection.stopVPNTunnel()
        throw CoreError("the tunnel did not start in \(Int(Self.startTimeout))s")
    }

    private func stop() async throws {
        manager = nil
        guard let manager = try await loaded() else { return }
        try await OnDemand.pause(manager)
        let connection = manager.connection
        connection.stopVPNTunnel()
        let deadline = Date().addingTimeInterval(Self.stopTimeout)
        while connection.status != .disconnected && connection.status != .invalid {
            guard Date() < deadline else { throw CoreError("the tunnel did not stop in \(Int(Self.stopTimeout))s") }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    static func ask(_ message: String, _ manager: NETunnelProviderManager?) async throws -> Any? {
        guard let session = manager?.connection as? NETunnelProviderSession else {
            throw CoreError("no tunnel is configured")
        }
        let reply: Data? = try await withCheckedThrowingContinuation { continuation in
            do {
                try session.sendProviderMessage(Data(message.utf8)) { continuation.resume(returning: $0) }
            } catch { continuation.resume(throwing: error) }
        }
        guard let reply else { throw CoreError("the tunnel did not answer") }
        return try JSONSerialization.jsonObject(with: reply)
    }

    private static func lastError(_ connection: NEVPNConnection) async -> Error? {
        await withCheckedContinuation { continuation in
            connection.fetchLastDisconnectError { continuation.resume(returning: $0) }
        }
    }

    private static func name(_ status: NEVPNStatus) -> String {
        switch status {
        case .connected, .reasserting: return "connected"
        case .connecting: return "connecting"
        case .disconnecting: return "disconnecting"
        default: return "disconnected"
        }
    }
}
