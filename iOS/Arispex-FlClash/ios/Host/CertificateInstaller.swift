import Network
import UIKit

/// Hands Safari the MITM certificate: only Safari can offer iOS a profile to install. Served from here
/// because a Dart server stopped answering in the simulator once Safari was in front.
@MainActor
final class CertificateInstaller {
    private static let served: TimeInterval = 25
    private var listener: NWListener?
    private var task = UIBackgroundTaskIdentifier.invalid

    func open(_ certificate: Data) async throws {
        stop()
        let address = try await listen(certificate)
        task = UIApplication.shared.beginBackgroundTask { [weak self] in
            MainActor.assumeIsolated { self?.stop() }
        }
        guard await UIApplication.shared.open(address) else {
            stop()
            throw CoreError("Safari did not open")
        }
        let current = listener
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.served) { [weak self] in
            if let self, self.listener === current { self.stop() }
        }
    }

    private func stop() {
        listener?.cancel()
        listener = nil
        if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
        task = .invalid
    }

    private func listen(_ certificate: Data) async throws -> URL {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        let head = "HTTP/1.1 200 OK\r\nContent-Type: application/x-x509-ca-cert\r\n"
            + "Content-Length: \(certificate.count)\r\nConnection: close\r\n\r\n"
        let reply = Data(head.utf8) + certificate
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16 << 10) { _, _, _, _ in
                connection.send(content: reply, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        let states = AsyncStream<NWListener.State> { continuation in
            listener.stateUpdateHandler = { continuation.yield($0) }
        }
        listener.start(queue: .global())
        for await state in states {
            switch state {
            case .ready:
                guard let port = listener.port, let url = URL(string: "http://127.0.0.1:\(port.rawValue)/ca.crt")
                else { throw CoreError("the certificate has no address") }
                return url
            case .failed(let error): throw error
            case .cancelled: throw CoreError("the certificate is not served")
            default: continue
            }
        }
        throw CoreError("the certificate is not served")
    }
}
