//
//  TTSWebSocketBridge.swift
//  mtsk
//
//  Generic synchronous WebSocket bridge for HttpTTS rules (`java.webSocket`).
//  Protocol details (URL, headers, frames, token, framing) stay in the TTS
//  source JSON, so services like Edge Read Aloud can be updated by editing
//  the source instead of shipping an app update.
//

import Foundation

enum TTSWebSocketBridge {

    private static let defaultTimeout: TimeInterval = 30
    private static let defaultMaxFrames = 4000
    private static let defaultMaxBytes = 32 * 1024 * 1024

    private enum BridgeError: LocalizedError {
        case invalidRequest(String)
        case timeout(status: Int)
        case sendFailed(String, status: Int, code: Int)
        case receiveFailed(String, status: Int, code: Int)
        case tooLarge(status: Int)

        var status: Int {
            switch self {
            case .invalidRequest: return 0
            case .timeout(let status), .sendFailed(_, let status, _), .receiveFailed(_, let status, _), .tooLarge(let status):
                return status
            }
        }

        var errorDescription: String? {
            switch self {
            case .invalidRequest(let reason): return reason
            case .timeout: return "WebSocket 请求超时"
            case .sendFailed(let message, _, let code): return "WebSocket 发送失败(\(code)): \(message)"
            case .receiveFailed(let message, _, let code): return "WebSocket 接收失败(\(code)): \(message)"
            case .tooLarge: return "WebSocket 返回数据超过大小上限"
            }
        }
    }

    private enum OutgoingFrame {
        case text(String)
        case binary(Data)
    }

    private struct Request {
        let url: URL
        let headers: [String: String]
        let timeout: TimeInterval
        let frames: [OutgoingFrame]
        let stopOnText: String?
        let maxFrames: Int
        let maxBytes: Int

        init(json: String) throws {
            guard let data = json.data(using: .utf8),
                  let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rawURL = dict["url"] as? String else {
                throw BridgeError.invalidRequest("java.webSocket 参数不是有效 JSON 或缺少 url")
            }
            let trimmedURL = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: trimmedURL),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "ws" || scheme == "wss",
                  url.host?.isEmpty == false else {
                throw BridgeError.invalidRequest("java.webSocket 只支持 ws:// 或 wss:// 地址")
            }
            self.url = url

            var parsedHeaders: [String: String] = [:]
            if let rawHeaders = dict["headers"] as? [String: Any] {
                for (key, value) in rawHeaders {
                    parsedHeaders[key] = String(describing: value)
                }
            }
            self.headers = parsedHeaders

            let rawTimeout = (dict["timeout"] as? NSNumber)?.doubleValue ?? defaultTimeout
            self.timeout = rawTimeout.isFinite ? min(max(rawTimeout, 5), 120) : defaultTimeout

            var outgoing: [OutgoingFrame] = []
            if let rawFrames = dict["send"] as? [[String: Any]] {
                for item in rawFrames {
                    let type = (item["type"] as? String ?? "text").lowercased()
                    let payload = item["data"] as? String ?? ""
                    if type == "binary" {
                        guard let decoded = Data(base64Encoded: payload) else {
                            throw BridgeError.invalidRequest("java.webSocket binary 帧不是有效 base64")
                        }
                        outgoing.append(.binary(decoded))
                    } else {
                        outgoing.append(.text(payload))
                    }
                }
            }
            self.frames = outgoing

            let rawStop = (dict["stopOnText"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.stopOnText = (rawStop?.isEmpty == false) ? rawStop : nil

            let rawMaxFrames = (dict["maxFrames"] as? NSNumber)?.intValue ?? defaultMaxFrames
            self.maxFrames = min(max(rawMaxFrames, 1), 20000)
            let rawMaxBytes = (dict["maxBytes"] as? NSNumber)?.intValue ?? defaultMaxBytes
            self.maxBytes = min(max(rawMaxBytes, 1024), 64 * 1024 * 1024)
        }
    }

    private final class ErrorBox: @unchecked Sendable {
        var error: Error?
    }

    private final class ReceiveBox: @unchecked Sendable {
        var message: URLSessionWebSocketTask.Message?
        var error: Error?
    }

    /// 执行一次同步 WebSocket 往返，返回 JSON 字符串：
    /// 成功 `{"ok":true,"status":101,"frames":[{"type":"text","data":"..."},{"type":"binary","data":"<base64>"}]}`
    /// 失败 `{"ok":false,"status":429,"error":"..."}`
    static func performSync(requestJSON: String, urlSession: URLSession) -> String {
        do {
            let request = try Request(json: requestJSON)
            let result = try execute(request: request, urlSession: urlSession)
            let payload: [String: Any] = [
                "ok": true,
                "status": result.status,
                "frames": result.frames
            ]
            return jsonString(payload)
        } catch {
            let status = (error as? BridgeError)?.status ?? 0
            let payload: [String: Any] = [
                "ok": false,
                "status": status,
                "error": error.localizedDescription
            ]
            return jsonString(payload)
        }
    }

    private static func execute(
        request: Request,
        urlSession: URLSession
    ) throws -> (status: Int, frames: [[String: String]]) {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.timeoutInterval = request.timeout
        for (key, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: key)
        }

        let task = urlSession.webSocketTask(with: urlRequest)
        defer { task.cancel(with: .goingAway, reason: nil) }
        task.resume()

        let deadline = Date().addingTimeInterval(request.timeout)
        func remaining() throws -> TimeInterval {
            let value = deadline.timeIntervalSinceNow
            if value <= 0 { throw BridgeError.timeout(status: httpStatus(of: task)) }
            return value
        }

        for frame in request.frames {
            let semaphore = DispatchSemaphore(value: 0)
            let box = ErrorBox()
            switch frame {
            case .text(let text):
                task.send(.string(text)) { error in
                    box.error = error
                    semaphore.signal()
                }
            case .binary(let data):
                task.send(.data(data)) { error in
                    box.error = error
                    semaphore.signal()
                }
            }
            let wait = semaphore.wait(timeout: .now() + (try remaining()))
            if wait == .timedOut {
                throw BridgeError.timeout(status: httpStatus(of: task))
            }
            if let error = box.error {
                let ns = error as NSError
                throw BridgeError.sendFailed(error.localizedDescription, status: errorStatus(task: task, error: error), code: ns.code)
            }
        }

        var frames: [[String: String]] = []
        var totalBytes = 0

        while frames.count < request.maxFrames {
            let semaphore = DispatchSemaphore(value: 0)
            let box = ReceiveBox()
            task.receive { result in
                switch result {
                case .success(let message): box.message = message
                case .failure(let error): box.error = error
                }
                semaphore.signal()
            }
            let wait = semaphore.wait(timeout: .now() + (try remaining()))
            if wait == .timedOut {
                throw BridgeError.timeout(status: httpStatus(of: task))
            }
            if let error = box.error {
                let ns = error as NSError
                throw BridgeError.receiveFailed(error.localizedDescription, status: errorStatus(task: task, error: error), code: ns.code)
            }
            guard let message = box.message else { continue }
            switch message {
            case .string(let text):
                frames.append(["type": "text", "data": text])
                totalBytes += text.utf8.count
                if let stop = request.stopOnText, text.contains(stop) {
                    return (httpStatus(of: task), frames)
                }
            case .data(let data):
                frames.append(["type": "binary", "data": data.base64EncodedString()])
                totalBytes += data.count
            @unknown default:
                break
            }
            if totalBytes > request.maxBytes {
                throw BridgeError.tooLarge(status: httpStatus(of: task))
            }
        }
        if frames.count >= request.maxFrames {
            throw BridgeError.invalidRequest("WebSocket 帧数超过上限(\(request.maxFrames))")
        }
        return (httpStatus(of: task), frames)
    }

    private static func httpStatus(of task: URLSessionWebSocketTask) -> Int {
        (task.response as? HTTPURLResponse)?.statusCode ?? 0
    }

    private static func errorStatus(task: URLSessionWebSocketTask, error: Error) -> Int {
        let status = httpStatus(of: task)
        if status != 0 { return status }
        let ns = error as NSError
        if ns.code == 429 { return 429 }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError, underlying.code == 429 {
            return 429
        }
        let description = ns.localizedDescription.lowercased()
        return (description.contains("429") || description.contains("too many requests")) ? 429 : 0
    }

    private static func jsonString(_ object: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let string = String(data: data, encoding: .utf8) else {
            return "{\"ok\":false,\"status\":0,\"error\":\"WebSocket 结果序列化失败\"}"
        }
        return string
    }
}
