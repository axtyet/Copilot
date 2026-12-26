import WebKit
import os

/// Runs module scripts in web views, whose processes do not count toward the packet tunnel's 50 MiB.
/// The pages ask for everything under `swiftflclash://`, which `ios/Core/web_script.rs` answers.
@MainActor
final class ScriptHost: NSObject, WKURLSchemeHandler, WKNavigationDelegate {
    private static let workers = ScriptHost(documents: false)
    private static let documents = ScriptHost(documents: true)
    private static var endless: Set<UInt64> = []
    private static let scheme = "swiftflclash"
    /// A page that takes longer leaves its scripts to the Core's own engine.
    private static let patience: TimeInterval = 3
    private static let documentPatience: TimeInterval = 10
    private static let silence: TimeInterval = 2
    private static let pause: TimeInterval = 0.03
    /// Scripts reach the network through the Core alone.
    private static let policy =
        "default-src 'none'; script-src \(scheme): 'unsafe-inline' 'unsafe-eval'; "
        + "worker-src \(scheme):; frame-src \(scheme):; connect-src \(scheme):"

    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "app", category: "scripts")
    private let documents: Bool
    private var web: WKWebView?
    private var ready = false
    private var running: [UInt64: UInt64] = [:]
    private var open: [ObjectIdentifier: any WKURLSchemeTask] = [:]
    private var shown: Set<UInt64> = []
    private var waiting: Set<UInt64> = []
    private var beats = 0
    private var lastProgram: UInt64 = 0

    private init(documents: Bool) {
        self.documents = documents
    }

    /// Before the Core loads a profile: a script keeps what its engine needs from then on.
    nonisolated static func install() {
        flc_script_host(
            { run, program in DispatchQueue.main.async { ScriptHost.start(run, program) } },
            { run in
                DispatchQueue.main.async {
                    ScriptHost.workers.stop(run)
                    ScriptHost.documents.stop(run)
                }
            })
    }

    private static func start(_ run: UInt64, _ program: UInt64) {
        let host = program == 0 || endless.contains(program) ? workers : documents
        if host.web == nil { host.load() }
        guard run != 0 else { return }
        host.running[run] = program
        if host.ready { host.begin(run) }
    }

    private func begin(_ run: UInt64) {
        guard documents else {
            web?.callAsyncJavaScript("await start(run)", arguments: ["run": String(run)], in: nil, in: .page)
            return
        }
        waiting.insert(run)
        if shown.isEmpty { tell() }
    }

    private func stop(_ run: UInt64) {
        guard running.removeValue(forKey: run) != nil, ready, let web else { return }
        guard documents else {
            web.evaluateJavaScript("stop('\(run)')")
            return
        }
        if waiting.remove(run) == nil { watch(web, run) }
    }

    /// Only when the page has no frames or has just beaten: a call left without an answer keeps its process running.
    private func tell() {
        let ended = shown.subtracting(running.keys)
        let orders = ended.map { "stop('\($0)')" } + waiting.map { "show('\($0)')" } + ["0"]
        shown = shown.subtracting(ended).union(waiting)
        waiting = []
        web?.evaluateJavaScript(orders.joined(separator: ";"))
    }

    private func beat(_ task: any WKURLSchemeTask) {
        beats += 1
        tell()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pause) { [self] in
            answer(task, 200, UnsafeBufferPointer(start: nil, count: 0), UnsafeBufferPointer(start: nil, count: 0))
        }
    }

    private func watch(_ view: WKWebView, _ run: UInt64) {
        let before = beats
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.silence) { [weak self, weak view] in
            guard let self, let view, view === web, beats == before, shown.contains(run) else { return }
            Self.endless.insert(lastProgram)
            let unseen = running.filter { self.waiting.contains($0.key) }
            for run in unseen.keys { running[run] = nil }
            lose(view, "a script does not end")
            unseen.forEach(Self.start)
        }
    }

    private func load() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(self, forURLScheme: Self.scheme)
        if #available(iOS 17.0, macOS 14.0, *) { configuration.preferences.inactiveSchedulingPolicy = .none }
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self
        view.load(URLRequest(url: URL(string: "\(Self.scheme)://scripts/")!))
        web = view
        let patience = documents ? Self.documentPatience : Self.patience
        DispatchQueue.main.asyncAfter(deadline: .now() + patience) { [weak self, weak view] in
            guard let self, let view, !ready else { return }
            lose(view, "the page did not load")
        }
    }

    private func lose(_ view: WKWebView, _ reason: String) {
        guard view === web else { return }
        log.error("scripts stopped: \(reason, privacy: .public)")
        let runs = running.keys
        web = nil
        ready = false
        running = [:]
        shown = []
        waiting = []
        open = [:]
        runs.forEach(flc_script_lost)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready = true
        running.keys.forEach(begin)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        lose(webView, error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        lose(webView, error.localizedDescription)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        lose(webView, "the web process ended")
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        open[ObjectIdentifier(task)] = task
        let path = task.request.url?.path.split(separator: "/") ?? []
        let run = path.count > 1 ? UInt64(path[1]) ?? 0 : 0
        if path.first == "beat" { return beat(task) }
        lastProgram = running[run] ?? lastProgram
        let context = Unmanaged.passRetained(Asked(task, self)).toOpaque()
        Self.body(of: task.request).withUnsafeBytes { data in
            flc_script_call(
                path.first.map(String.init) ?? "", run,
                data.bindMemory(to: UInt8.self).baseAddress, data.count, context,
                Self.answered)
        }
    }

    private static func body(of request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 << 10)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
            data.append(contentsOf: buffer[..<count])
        }
        return data
    }

    /// Outside the main actor, as the Core also answers from its own threads.
    private nonisolated static let answered: FlcScriptAnswer = { context, status, head, headCount, body, bodyCount in
        let asked = Unmanaged<Asked>.fromOpaque(context!).takeRetainedValue()
        nonisolated(unsafe) let head = UnsafeBufferPointer(start: head, count: headCount)
        nonisolated(unsafe) let body = UnsafeBufferPointer(start: body, count: bodyCount)
        if Thread.isMainThread {
            MainActor.assumeIsolated { asked.host.answer(asked.task, status, head, body) }
            return
        }
        let (kept, rest) = (Data(buffer: head), Data(buffer: body))
        DispatchQueue.main.async {
            kept.withUnsafeBytes { head in
                rest.withUnsafeBytes { body in
                    asked.host.answer(asked.task, status, head.bindMemory(to: UInt8.self), body.bindMemory(to: UInt8.self))
                }
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        open[ObjectIdentifier(task)] = nil
    }

    /// WebKit throws at an answer to a task it has stopped.
    private func answer(
        _ task: any WKURLSchemeTask, _ status: UInt16, _ head: UnsafeBufferPointer<UInt8>,
        _ body: UnsafeBufferPointer<UInt8>
    ) {
        guard open.removeValue(forKey: ObjectIdentifier(task)) != nil, let url = task.request.url else { return }
        let headers = [
            "Content-Type": ["/", "/frame"].contains(url.path) ? "text/html; charset=utf-8" : "text/javascript; charset=utf-8",
            "Content-Security-Policy": Self.policy,
            "Cache-Control": "no-store",
            "X-Head": String(head.count),
            "Access-Control-Allow-Origin": "*",
            "Access-Control-Expose-Headers": "X-Head",
        ]
        task.didReceive(
            HTTPURLResponse(url: url, statusCode: Int(status), httpVersion: "HTTP/1.1", headerFields: headers)!)
        for part in [head, body] where !part.isEmpty { task.didReceive(Data(buffer: part)) }
        task.didFinish()
    }
}

private final class Asked: @unchecked Sendable {
    let task: any WKURLSchemeTask
    let host: ScriptHost
    init(_ task: any WKURLSchemeTask, _ host: ScriptHost) { (self.task, self.host) = (task, host) }
}
