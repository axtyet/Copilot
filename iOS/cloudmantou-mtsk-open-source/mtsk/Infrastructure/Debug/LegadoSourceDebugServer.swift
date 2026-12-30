//
//  LegadoSourceDebugServer.swift
//  mtsk
//
//  Owns the loopback WebSocket server and routes /bookSourceDebug
//  connections to per-connection LegadoSourceDebugSession instances.
//

import Foundation
import Combine

/// Observable facade for the Legado-compatible WebSocket debug server.
final class LegadoSourceDebugServer: ObservableObject, @unchecked Sendable {
    @Published private(set) var isRunning = false
    @Published private(set) var boundPort: UInt16?
    @Published private(set) var activeSessionCount = 0
    @Published private(set) var lastError: String?

    private let port: UInt16
    private let logger: AppLogger?
    private let repository: SourceRepositoryProtocol
    private let workflow: SourceReadingWorkflow

    private var server: LegadoWebSocketServer?
    private let stateLock = NSLock()
    private var activeSessions: [ObjectIdentifier: LegadoSourceDebugSession] = [:]
    private var sessionCount = 0

    var endpointDescription: String {
        let port = boundPort ?? self.port
        return "ws://127.0.0.1:\(port)/bookSourceDebug"
    }

    init(
        port: UInt16,
        logger: AppLogger?,
        repository: SourceRepositoryProtocol,
        workflow: SourceReadingWorkflow
    ) {
        self.port = port
        self.logger = logger
        self.repository = repository
        self.workflow = workflow
    }

    func start() {
        stateLock.lock()
        guard server == nil else {
            stateLock.unlock()
            return
        }
        stateLock.unlock()

        let server = LegadoWebSocketServer(port: port, logger: logger)
        server.register(path: "/bookSourceDebug", onText: { [weak self] connection, text in
            self?.handleMessage(connection: connection, text: text)
        }, onClosed: { [weak self] connection in
            self?.handleClosed(connection: connection)
        })
        do {
            try server.start()
            stateLock.lock()
            self.server = server
            stateLock.unlock()
            publish {
                $0.isRunning = true
                $0.boundPort = server.boundPort ?? self.port
                $0.lastError = nil
            }
            logger?.logRuntime("书源调试服务已启动: \(endpointDescription)", category: "debug")
        } catch {
            publish { $0.lastError = error.localizedDescription }
            logger?.logRuntime("书源调试服务启动失败: \(error.localizedDescription)", category: "debug")
        }
    }

    func stop() {
        stateLock.lock()
        let server = self.server
        self.server = nil
        activeSessions.removeAll()
        sessionCount = 0
        stateLock.unlock()
        // Outside stateLock: stopping closes open connections, whose onClosed
        // handler (handleClosed) takes stateLock, and NSLock is not reentrant.
        server?.stop()
        publish {
            $0.isRunning = false
            $0.boundPort = nil
            $0.activeSessionCount = 0
        }
        logger?.logRuntime("书源调试服务已停止", category: "debug")
    }

    // MARK: - Connection routing

    private func handleMessage(connection: LegadoWebSocketConnection, text: String) {
        session(for: connection).handle(text)
    }

    private func handleClosed(connection: LegadoWebSocketConnection) {
        stateLock.lock()
        activeSessions[ObjectIdentifier(connection)] = nil
        sessionCount = max(sessionCount - 1, 0)
        let count = sessionCount
        stateLock.unlock()
        publish { $0.activeSessionCount = count }
    }

    private func session(for connection: LegadoWebSocketConnection) -> LegadoSourceDebugSession {
        stateLock.lock()
        if let existing = activeSessions[ObjectIdentifier(connection)] {
            stateLock.unlock()
            return existing
        }
        let session = LegadoSourceDebugSession(
            connection: connection,
            repository: repository,
            workflow: workflow,
            logger: logger
        )
        activeSessions[ObjectIdentifier(connection)] = session
        sessionCount += 1
        let count = sessionCount
        stateLock.unlock()
        publish { $0.activeSessionCount = count }
        return session
    }

    private func publish(_ mutate: @escaping (LegadoSourceDebugServer) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            MainActor.assumeIsolated {
                mutate(self)
            }
        }
    }
}
