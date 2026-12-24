//
//  LegadoWebSocketServer.swift
//  mtsk
//
//  Minimal RFC 6455 WebSocket server used to expose Legado-compatible
//  debug endpoints (e.g. /bookSourceDebug) on a loopback port.
//  Built on Network.framework; no third-party dependencies.
//

import Foundation
import Network

enum WebSocketError: Error {
    case incomplete
    case frameTooLarge(UInt64)
    case unexpected(String)
    case handshakeFailed(String)
}

/// A single accepted WebSocket connection (loopback debug tooling only).
final class LegadoWebSocketConnection: LegadoWebSocketConnectionProtocol, @unchecked Sendable {
    enum Message {
        case text(String)
        case binary(Data)
        case ping(Data)
        case close(code: UInt16?, reason: String?)
    }

    /// Largest client frame payload accepted. Debug requests are small JSON
    /// objects; a bigger frame closes the connection with 1009.
    static let maxFramePayloadLength = 1 << 20

    var path: String?
    private(set) var isOpen: Bool = false

    private let connection: NWConnection
    private let onMessage: @Sendable (LegadoWebSocketConnection, Message) -> Void
    private let onClosed: @Sendable (LegadoWebSocketConnection) -> Void
    private let logger: AppLogger?
    private let lock = NSLock()
    private var sendQueue: [Data] = []
    private var isSending = false
    private var cancelAfterFlush = false
    private var readBuffer = Data()
    private var didHandshake = false
    private var closed = false
    private var didNotifyClosed = false

    private var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    init(
        connection: NWConnection,
        onMessage: @escaping @Sendable (LegadoWebSocketConnection, Message) -> Void,
        onClosed: @escaping @Sendable (LegadoWebSocketConnection) -> Void,
        logger: AppLogger?
    ) {
        self.connection = connection
        self.onMessage = onMessage
        self.onClosed = onClosed
        self.logger = logger
    }

    // MARK: - Lifecycle

    func start() {
        connection.start(queue: Self.queue)
        receiveNext()
    }

    func close(code: UInt16 = 1000, reason: String = "") {
        var payload = Data()
        payload.append(contentsOf: [UInt8(code >> 8), UInt8(code & 0xFF)])
        if let reasonData = reason.data(using: .utf8) {
            payload.append(reasonData)
        }
        let closeFrame = Self.encodeFrame(opcode: 0x8, payload: payload)

        lock.lock()
        guard !closed else {
            lock.unlock()
            return
        }
        closed = true
        let handshakeDone = didHandshake
        var shouldFlush = false
        if handshakeDone {
            // Frames queued before the close (e.g. the session's last log
            // line) go out first, then the close frame, then the TCP teardown.
            sendQueue.append(closeFrame)
            cancelAfterFlush = true
            shouldFlush = !isSending
            isSending = true
        }
        lock.unlock()

        if handshakeDone {
            if shouldFlush {
                flushSendQueue()
            }
            // Don't let a peer that stops reading keep the connection alive.
            let connection = self.connection
            Self.queue.asyncAfter(deadline: .now() + Self.closeFlushTimeout) {
                connection.cancel()
            }
        } else {
            connection.cancel()
        }
        notifyClosed()
    }

    func sendText(_ text: String) {
        guard let data = text.data(using: .utf8) else { return }
        enqueueFrame(opcode: 0x1, payload: data)
    }

    func sendPing() {
        enqueueFrame(opcode: 0x9, payload: Data())
    }

    /// Reports the close to the owner exactly once, whichever side closed first.
    private func notifyClosed() {
        lock.lock()
        let alreadyNotified = didNotifyClosed
        didNotifyClosed = true
        lock.unlock()
        if !alreadyNotified {
            onClosed(self)
        }
    }

    // MARK: - Frame encoding (server → client, unmasked)

    private func enqueueFrame(opcode: UInt8, payload: Data) {
        let frame = Self.encodeFrame(opcode: opcode, payload: payload)
        lock.lock()
        guard !closed else {
            lock.unlock()
            return
        }
        sendQueue.append(frame)
        let shouldFlush = !isSending
        isSending = true
        lock.unlock()
        // Outside the lock: NSLock is not reentrant and flushSendQueue takes it.
        if shouldFlush {
            flushSendQueue()
        }
    }

    /// Sends queued frames one at a time, in order. Call without `lock` held.
    private func flushSendQueue() {
        lock.lock()
        guard let next = sendQueue.first else {
            isSending = false
            let shouldCancel = cancelAfterFlush
            lock.unlock()
            if shouldCancel {
                connection.cancel()
            }
            return
        }
        lock.unlock()
        // Captures self strongly: an in-flight send keeps this connection
        // alive, so a graceful close finishes even after the server has
        // dropped its reference. Completions always fire (with an error once
        // the connection is cancelled), which releases it.
        connection.send(content: next, completion: .contentProcessed { _ in
            self.lock.lock()
            if !self.sendQueue.isEmpty {
                self.sendQueue.removeFirst()
            }
            self.lock.unlock()
            self.flushSendQueue()
        })
    }

    static func encodeFrame(opcode: UInt8, payload: Data) -> Data {
        var frame = Data()
        frame.append(0x80 | opcode)
        let length = payload.count
        if length < 126 {
            frame.append(UInt8(length))
        } else if length <= 0xFFFF {
            frame.append(126)
            frame.append(UInt8((length >> 8) & 0xFF))
            frame.append(UInt8(length & 0xFF))
        } else {
            frame.append(127)
            for shift in stride(from: 56, through: 0, by: -8) {
                frame.append(UInt8((UInt64(length) >> shift) & 0xFF))
            }
        }
        frame.append(payload)
        return frame
    }

    // MARK: - Frame decoding (client → server, masked)

    private func receiveNext() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            // Bytes arriving after a close are dropped rather than buffered.
            if let data, !data.isEmpty, !self.isClosed {
                self.readBuffer.append(data)
                if !self.didHandshake {
                    self.tryHandshake()
                } else {
                    self.drainReadBuffer()
                }
            }
            if isComplete || error != nil {
                self.lock.lock()
                self.closed = true
                self.lock.unlock()
                self.connection.cancel()
                self.notifyClosed()
                return
            }
            self.receiveNext()
        }
    }

    // MARK: - HTTP Upgrade handshake

    private func tryHandshake() {
        guard !didHandshake else { return }
        guard let headerEnd = readBuffer.range(of: Data("\r\n\r\n".utf8)) else {
            if readBuffer.count > 16 * 1024 {
                failHandshake("handshake too large")
            }
            return
        }
        let headerData = readBuffer.subdata(in: readBuffer.startIndex..<headerEnd.upperBound)
        // removeFirst takes a count, not an index.
        readBuffer.removeFirst(headerEnd.upperBound - readBuffer.startIndex)
        guard let request = String(data: headerData, encoding: .utf8) else {
            failHandshake("handshake not utf8")
            return
        }
        guard let (path, key, origin) = Self.parseHandshake(request) else {
            failHandshake("invalid websocket upgrade request")
            return
        }
        guard Self.isAllowedOrigin(origin) else {
            failHandshake("origin not allowed: \(origin ?? "")")
            return
        }
        self.path = path
        let accept = Self.websocketAccept(for: key)
        let response = [
            "HTTP/1.1 101 Switching Protocols",
            "Upgrade: websocket",
            "Connection: Upgrade",
            "Sec-WebSocket-Accept: \(accept)",
            "",
            ""
        ].joined(separator: "\r\n")
        // Open as soon as the 101 is handed to the connection: NWConnection
        // sends in order, so every later frame (including a close) follows it,
        // and bytes arriving meanwhile are frames, not another handshake.
        lock.lock()
        didHandshake = true
        isOpen = true
        lock.unlock()
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in })
        drainReadBuffer()
    }

    private func failHandshake(_ reason: String) {
        lock.lock()
        closed = true
        lock.unlock()
        logger?.logRuntime("WebSocket handshake failed: \(reason)", category: "debug")
        connection.cancel()
        notifyClosed()
    }

    static func parseHandshake(_ request: String) -> (path: String, key: String, origin: String?)? {
        let lines = request.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2, parts[0].uppercased() == "GET" else { return nil }
        var key: String?
        var origin: String?
        var hasUpgrade = false
        for line in lines.dropFirst() {
            let lower = line.lowercased()
            if lower.hasPrefix("sec-websocket-key:") {
                key = line.split(separator: ":", maxSplits: 1).last?
                    .trimmingCharacters(in: .whitespaces)
            } else if lower.hasPrefix("upgrade:") {
                hasUpgrade = line.split(separator: ":", maxSplits: 1).last?
                    .trimmingCharacters(in: .whitespaces)
                    .lowercased() == "websocket"
            } else if lower.hasPrefix("origin:") {
                origin = String(line.dropFirst("origin:".count))
                    .trimmingCharacters(in: .whitespaces)
            }
        }
        guard hasUpgrade, let key, !key.isEmpty else { return nil }
        return (String(parts[1]), key, origin)
    }

    /// Browsers always send `Origin` on a WebSocket upgrade, so this keeps web
    /// pages from other sites (including DNS-rebinding ones) from driving the
    /// debug server. Only pages served from this machine are allowed; `null`
    /// (sandboxed frames, file://) is refused. Non-browser clients such as
    /// websocat send no Origin and are allowed.
    static func isAllowedOrigin(_ origin: String?) -> Bool {
        guard let origin else { return true }
        guard let host = URLComponents(string: origin)?.host?.lowercased() else { return false }
        return ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
    }

    static func websocketAccept(for key: String) -> String {
        let guid = key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        return Self.sha1Base64(guid)
    }

    private static func sha1Base64(_ text: String) -> String {
        var digest = [UInt8](repeating: 0, count: 20)
        let data = Data(text.utf8)
        data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            sha1_legacy(baseAddress.assumingMemoryBound(to: UInt8.self), data.count, &digest)
        }
        return Data(digest).base64EncodedString()
    }

    // MARK: - Frame decoding

    private func drainReadBuffer() {
        while !isClosed {
            let frame: Message
            do {
                frame = try Self.decodeFrame(from: &readBuffer)
            } catch WebSocketError.frameTooLarge(let length) {
                logger?.logRuntime("WebSocket frame too large (\(length) bytes), closing", category: "debug")
                readBuffer.removeAll()
                close(code: 1009, reason: "frame too large")
                return
            } catch {
                return
            }
            handleFrame(frame)
        }
    }

    static func decodeFrame(from buffer: inout Data) throws -> Message {
        // `buffer` rarely starts at index 0: the handshake and every decoded
        // frame are removed from its front, which moves `startIndex`. All
        // subscripts are therefore relative to `base`.
        let base = buffer.startIndex
        guard buffer.count >= 2 else { throw WebSocketError.incomplete }
        let byte0 = buffer[base]
        let byte1 = buffer[base + 1]
        let fin = (byte0 & 0x80) != 0
        let opcode = byte0 & 0x0F
        let masked = (byte1 & 0x80) != 0
        var declaredLength = UInt64(byte1 & 0x7F)
        var offset = 2
        if declaredLength == 126 {
            guard buffer.count >= offset + 2 else { throw WebSocketError.incomplete }
            declaredLength = UInt64(buffer[base + offset]) << 8 | UInt64(buffer[base + offset + 1])
            offset += 2
        } else if declaredLength == 127 {
            guard buffer.count >= offset + 8 else { throw WebSocketError.incomplete }
            declaredLength = 0
            for i in 0..<8 {
                declaredLength = declaredLength << 8 | UInt64(buffer[base + offset + i])
            }
            offset += 8
        }
        // Rejected from the header alone, before waiting for the payload, so a
        // hostile length can neither overflow `Int` nor grow the read buffer.
        guard declaredLength <= UInt64(maxFramePayloadLength) else {
            throw WebSocketError.frameTooLarge(declaredLength)
        }
        let payloadLength = Int(declaredLength)
        var maskKey: [UInt8] = []
        if masked {
            guard buffer.count >= offset + 4 else { throw WebSocketError.incomplete }
            maskKey = Array(buffer[(base + offset)..<(base + offset + 4)])
            offset += 4
        }
        guard buffer.count >= offset + payloadLength else { throw WebSocketError.incomplete }

        var payload = Data(buffer[(base + offset)..<(base + offset + payloadLength)])
        buffer.removeFirst(offset + payloadLength)

        if masked {
            for i in 0..<payload.count {
                payload[payload.startIndex + i] ^= maskKey[i % 4]
            }
        }
        guard fin else {
            throw WebSocketError.unexpected("fragmented frames not supported")
        }
        switch opcode {
        case 0x1:
            guard let text = String(data: payload, encoding: .utf8) else {
                throw WebSocketError.unexpected("invalid utf8 text frame")
            }
            return .text(text)
        case 0x2:
            return .binary(payload)
        case 0x8:
            var code: UInt16?
            var reason: String?
            if payload.count >= 2 {
                code = UInt16(payload[payload.startIndex]) << 8 | UInt16(payload[payload.startIndex + 1])
                if payload.count > 2 {
                    reason = String(data: payload.dropFirst(2), encoding: .utf8)
                }
            }
            return .close(code: code, reason: reason)
        case 0x9:
            return .ping(payload)
        case 0xA:
            return .binary(payload)
        default:
            throw WebSocketError.unexpected("unsupported opcode \(opcode)")
        }
    }

    private func handleFrame(_ message: Message) {
        switch message {
        case .ping(let payload):
            // RFC 6455 §5.5.3: a pong echoes the ping's application data.
            enqueueFrame(opcode: 0xA, payload: payload)
        case .close:
            close(code: 1000)
        default:
            onMessage(self, message)
        }
    }

    private static let closeFlushTimeout: TimeInterval = 2
    private static let queue = DispatchQueue(label: "mtsk.legado.ws.connection", qos: .userInitiated)
}

private func sha1_legacy(_ input: UnsafePointer<UInt8>, _ length: Int, _ output: UnsafeMutablePointer<UInt8>) {
    // SHA-1 implementation (RFC 3174) used only for the WebSocket handshake.
    var h0: UInt32 = 0x67452301
    var h1: UInt32 = 0xEFCDAB89
    var h2: UInt32 = 0x98BADCFE
    var h3: UInt32 = 0x10325476
    var h4: UInt32 = 0xC3D2E1F0

    let ml = UInt64(length) * 8
    var msg = Data(bytes: input, count: length)
    msg.append(0x80)
    while msg.count % 64 != 56 {
        msg.append(0)
    }
    for shift in stride(from: 56, through: 0, by: -8) {
        msg.append(UInt8((ml >> shift) & 0xFF))
    }

    msg.withUnsafeBytes { rawBuffer in
        guard let base = rawBuffer.baseAddress else { return }
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        let chunkCount = msg.count / 64
        for chunkIndex in 0..<chunkCount {
            var w = [UInt32](repeating: 0, count: 80)
            let chunkBase = bytes.advanced(by: chunkIndex * 64)
            for i in 0..<16 {
                let offset = i * 4
                w[i] = UInt32(chunkBase[offset]) << 24
                    | UInt32(chunkBase[offset + 1]) << 16
                    | UInt32(chunkBase[offset + 2]) << 8
                    | UInt32(chunkBase[offset + 3])
            }
            for i in 16..<80 {
                w[i] = rotateLeft(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], by: 1)
            }

            var a = h0, b = h1, c = h2, d = h3, e = h4
            for i in 0..<80 {
                let (f, k): (UInt32, UInt32)
                switch i {
                case 0..<20:
                    f = (b & c) | ((~b) & d)
                    k = 0x5A827999
                case 20..<40:
                    f = b ^ c ^ d
                    k = 0x6ED9EBA1
                case 40..<60:
                    f = (b & c) | (b & d) | (c & d)
                    k = 0x8F1BBCDC
                default:
                    f = b ^ c ^ d
                    k = 0xCA62C1D6
                }
                let temp = rotateLeft(a, by: 5) &+ f &+ e &+ k &+ w[i]
                e = d
                d = c
                c = rotateLeft(b, by: 30)
                b = a
                a = temp
            }
            h0 &+= a
            h1 &+= b
            h2 &+= c
            h3 &+= d
            h4 &+= e
        }
    }

    let result = [h0, h1, h2, h3, h4]
    for (index, value) in result.enumerated() {
        output[index * 4] = UInt8((value >> 24) & 0xFF)
        output[index * 4 + 1] = UInt8((value >> 16) & 0xFF)
        output[index * 4 + 2] = UInt8((value >> 8) & 0xFF)
        output[index * 4 + 3] = UInt8(value & 0xFF)
    }
}

private func rotateLeft(_ value: UInt32, by amount: UInt32) -> UInt32 {
    (value << amount) | (value >> (32 - amount))
}

/// WebSocket debug server bound to 127.0.0.1, exposing Legado-compatible endpoints.
final class LegadoWebSocketServer: @unchecked Sendable {
    struct RouteHandler {
        let onText: @Sendable (LegadoWebSocketConnection, String) -> Void
        let onClosed: @Sendable (LegadoWebSocketConnection) -> Void
    }

    private var listener: NWListener?
    private let handlersLock = NSLock()
    private var routeHandlers: [String: RouteHandler] = [:]
    private let logger: AppLogger?
    private let port: UInt16

    var boundPort: UInt16? {
        listener?.port?.rawValue
    }

    init(port: UInt16, logger: AppLogger?) {
        self.port = port
        self.logger = logger
    }

    func start() throws {
        guard let port = NWEndpoint.Port(rawValue: port) else {
            throw WebSocketError.handshakeFailed("invalid port")
        }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        // Loopback only. The server has no authentication and runs debug
        // requests with the user's source logins, so it must not be reachable
        // from the LAN. (Android Legado listens on every interface because it
        // also serves its web UI to other machines; mtsk serves no web UI.)
        parameters.requiredInterfaceType = .loopback
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .failed(let error):
                self.logger?.logRuntime("LegadoWebSocketServer failed: \(error.localizedDescription)", category: "debug")
            case .ready:
                self.logger?.logRuntime("LegadoWebSocketServer listening on \(self.boundPort ?? port.rawValue)", category: "debug")
            default:
                break
            }
        }
        listener.start(queue: Self.queue)
        self.listener = listener
    }

    /// Stops listening and closes every open connection. Don't call this while
    /// holding a lock that a route's `onClosed` handler takes.
    func stop() {
        listener?.cancel()
        listener = nil
        activeConnectionsLock.lock()
        let connections = Array(activeConnections.values)
        activeConnections.removeAll()
        activeConnectionsLock.unlock()
        for connection in connections {
            connection.close(code: 1001, reason: "server stopped")
        }
    }

    func register(path: String, handler: RouteHandler) {
        handlersLock.lock()
        routeHandlers[path] = handler
        handlersLock.unlock()
    }

    func register(path: String, onText: @escaping @Sendable (LegadoWebSocketConnection, String) -> Void, onClosed: @escaping @Sendable (LegadoWebSocketConnection) -> Void) {
        register(path: path, handler: RouteHandler(onText: onText, onClosed: onClosed))
    }

    func unregister(path: String) {
        handlersLock.lock()
        routeHandlers[path] = nil
        handlersLock.unlock()
    }

    // MARK: - Connection handling

    private func accept(_ connection: NWConnection) {
        // Belt and braces on top of the loopback-only listener parameters.
        guard Self.isLoopback(connection.endpoint) else {
            logger?.logRuntime("LegadoWebSocketServer rejected non-loopback peer \(connection.endpoint)", category: "debug")
            connection.cancel()
            return
        }
        let wrapper = LegadoWebSocketConnection(
            connection: connection,
            onMessage: { [weak self] wsConnection, message in
                guard let self else { return }
                if case .text(let text) = message {
                    self.handleText(wsConnection, text)
                }
            },
            onClosed: { [weak self] wsConnection in
                guard let self else { return }
                self.handleClosed(wsConnection)
            },
            logger: logger
        )
        // The server owns open connections; the wrapper's NWConnection
        // callbacks only hold it weakly.
        activeConnectionsLock.lock()
        activeConnections[ObjectIdentifier(wrapper)] = wrapper
        activeConnectionsLock.unlock()
        wrapper.start()
    }

    static func isLoopback(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let address):
            return address.isLoopback
        case .ipv6(let address):
            return address.isLoopback || (address.asIPv4?.isLoopback ?? false)
        default:
            return false
        }
    }

    private func handleText(_ connection: LegadoWebSocketConnection, _ text: String) {
        guard let path = connection.path else { return }
        handlersLock.lock()
        let handler = routeHandlers[path]
        handlersLock.unlock()
        handler?.onText(connection, text)
    }

    private func handleClosed(_ connection: LegadoWebSocketConnection) {
        if let path = connection.path {
            handlersLock.lock()
            let handler = routeHandlers[path]
            handlersLock.unlock()
            handler?.onClosed(connection)
        }
        activeConnectionsLock.lock()
        activeConnections[ObjectIdentifier(connection)] = nil
        activeConnectionsLock.unlock()
    }

    private var activeConnections: [ObjectIdentifier: LegadoWebSocketConnection] = [:]
    private let activeConnectionsLock = NSLock()

    private static let queue = DispatchQueue(label: "mtsk.legado.ws.server", qos: .userInitiated)
}
