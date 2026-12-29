import Linkerkit
import NetworkExtension

/// The Packet Tunnel: runs the core (Linkerkit's Tunnel) from the config the
/// app last saved in the App Group. The app drives it over the control
/// socket; this class only starts, stops and reloads it.
final class PacketTunnelProvider: NEPacketTunnelProvider {
    private var tunnel: LinkerkitTunnel?
    private var platform: TunnelPlatform?

    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        let platform = TunnelPlatform(provider: self)
        self.platform = platform
        // StartTunnel calls back into OpenTun, which waits for
        // setTunnelNetworkSettings: keep it off the provider's queue.
        DispatchQueue.global(qos: .userInitiated).async {
            Shared.keepUsageOutOfBackups()
            var error: NSError?
            let tunnel = LinkerkitStartTunnel(Shared.directory.path, platform, &error)
            if let error {
                completionHandler(error)
                return
            }
            self.tunnel = tunnel
            completionHandler(nil)
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            try? self.tunnel?.close()
            self.tunnel = nil
            self.platform?.stopMonitor()
            completionHandler()
        }
    }

    /// The app sends "reload" when it changed the config while the control
    /// socket was not reachable.
    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
        guard String(data: messageData, encoding: .utf8) == "reload" else {
            completionHandler?(nil)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            var reply = "ok"
            do {
                try self.tunnel?.reload()
            } catch {
                reply = error.localizedDescription
            }
            completionHandler?(reply.data(using: .utf8))
        }
    }

    override func sleep(completionHandler: @escaping () -> Void) {
        tunnel?.sleep()
        completionHandler()
    }

    override func wake() {
        tunnel?.wake()
    }
}
