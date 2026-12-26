import Foundation
import WebKit

struct VideoParserEvent: Sendable {
    var url: String
    var offset: Int
    var format: VideoSourceFormat
    var loadID: Int

    init(url: String, offset: Int = 0, format: VideoSourceFormat = .auto, loadID: Int = 0) {
        self.url = url
        self.offset = offset
        self.format = format
        self.loadID = loadID
    }
}

enum VideoSourceFormat: Sendable {
    case auto
    case hls
}

@MainActor
final class VideoSourceWebView: NSObject {
    private static let logBridge = "LogBridge"
    private static let legacyBridge = "JSBridgeDebug"
    private static let modernBridge = "VideoBridgeDebug"

    var onLog: ((String) -> Void)?
    var onVideoLoading: ((Bool) -> Void)?
    var onVideoURLParser: ((VideoParserEvent) -> Void)?
    var onLoadStarted: ((Int) -> Void)?
    var onPageLoaded: (() -> Void)?

    private var webView: WKWebView?
    private var injectedLegacyParserMode: Bool?
    private var retryCount = 0
    private var retryTask: Task<Void, Never>?
    private var offset = 0
    private var isIframeLoaded = false
    private var isVideoSourceLoaded = false
    private var useLegacyParser = false
    private var isLoading = false
    private var loadGeneration = 0

    private let userAgent = HTTPHeaders.randomUserAgent()

    private var sessionCookies: [HTTPCookie] = []
    private var sessionUserAgent: String?
    private var usesPersistentStore = false

    func initialize() async {
        guard webView == nil else { return }
        let configuration = WKWebViewConfiguration()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.websiteDataStore = usesPersistentStore ? .default() : .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false

        let controller = WKUserContentController()
        let proxy = WeakScriptMessageHandler(self)
        for name in [Self.logBridge, Self.legacyBridge, Self.modernBridge] {
            controller.add(proxy, name: name)
        }
        installBaseScripts(on: controller)
        configuration.userContentController = controller

        if let rules = await WebViewContentRules.ruleList() {
            configuration.userContentController.add(rules)
        }
        guard webView == nil else { return }

        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self
        view.customUserAgent = userAgent
        webView = view
        injectedLegacyParserMode = nil
        emit("WebView: created")
    }

    func configureSession(pluginName: String, url: String) {
        let store = PluginCookieStore.shared
        let wantsPersistent = store.hasCookies(pluginName: pluginName)
            || store.userAgent(for: pluginName) != nil
        if wantsPersistent != usesPersistentStore {
            usesPersistentStore = wantsPersistent
            if webView != nil { dispose() }
        }
        sessionCookies = store.cookies(pluginName: pluginName, url: url).compactMap { cookie in
            HTTPCookie(properties: [
                .name: cookie.name,
                .value: cookie.value,
                .domain: cookie.domain,
                .path: cookie.path
            ])
        }
        let storedUA = store.userAgent(for: pluginName)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        sessionUserAgent = (storedUA?.isEmpty ?? true) ? nil : storedUA
    }

    @discardableResult
    func load(url: String, useLegacyParser: Bool, offset: Int = 0) async -> Int {
        loadGeneration &+= 1
        let generation = loadGeneration
        onLoadStarted?(generation)
        await initialize()
        guard loadGeneration == generation, let webView else { return generation }
        retryTask?.cancel()
        retryTask = nil
        if webView.url != nil {
            webView.stopLoading()
        }
        self.useLegacyParser = useLegacyParser
        if injectedLegacyParserMode != useLegacyParser {
            injectScripts(useLegacyParser: useLegacyParser)
            injectedLegacyParserMode = useLegacyParser
        }
        retryCount = 0
        self.offset = offset
        isIframeLoaded = false
        isVideoSourceLoaded = false
        isLoading = true
        onVideoLoading?(true)
        guard let target = URL(string: url) else {
            emit("Invalid URL: \(url)")
            return generation
        }
        webView.customUserAgent = sessionUserAgent ?? userAgent
        if !sessionCookies.isEmpty {
            let cookieStore = webView.configuration.websiteDataStore.httpCookieStore
            let cookies = sessionCookies
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let group = DispatchGroup()
                for cookie in cookies {
                    group.enter()
                    cookieStore.setCookie(cookie) { group.leave() }
                }
                group.notify(queue: .main) { continuation.resume() }
            }
            guard loadGeneration == generation else { return generation }
            emit("applied \(cookies.count) login cookies")
        }
        emit("started loading: \(url)")
        webView.load(URLRequest(url: target))
        return generation
    }

    func pauseMediaPlayback() {
        guard let webView else { return }
        if #available(iOS 15.0, *) {
            webView.pauseAllMediaPlayback()
            webView.closeAllMediaPresentations(completionHandler: nil)
        }
    }

    func unloadPage() async {
        retryTask?.cancel()
        retryTask = nil
        guard let webView, let blank = URL(string: "about:blank") else { return }
        isLoading = false
        webView.load(URLRequest(url: blank))
    }

    func releaseMedia() {
        guard let webView else { return }
        if #available(iOS 15.0, *) {
            webView.pauseAllMediaPlayback()
            webView.closeAllMediaPresentations(completionHandler: nil)
        }
        let generation = loadGeneration
        Task { @MainActor [weak self] in
            guard let self, self.loadGeneration == generation else { return }
            await self.unloadPage()
            guard self.loadGeneration == generation else { return }
            self.dispose()
        }
    }

    func dispose() {
        retryTask?.cancel()
        retryTask = nil
        if let webView {
            webView.stopLoading()
            webView.navigationDelegate = nil
            let controller = webView.configuration.userContentController
            for name in [Self.logBridge, Self.legacyBridge, Self.modernBridge] {
                controller.removeScriptMessageHandler(forName: name)
            }
            controller.removeAllUserScripts()
        }
        webView = nil
        injectedLegacyParserMode = nil
    }
    // MARK: - 脚本

    private func installBaseScripts(on controller: WKUserContentController) {
        controller.addUserScript(WKUserScript(
            source: VideoSourceWebView.callHandlerShim,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))
        controller.addUserScript(WKUserScript(
            source: VideoSourceWebView.removeLazyLoadingScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false
        ))
        controller.addUserScript(WKUserScript(
            source: VideoSourceWebView.muteMediaScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))
    }

    private func injectScripts(useLegacyParser: Bool) {
        guard let webView else { return }
        let controller = webView.configuration.userContentController
        controller.removeAllUserScripts()
        installBaseScripts(on: controller)
        if useLegacyParser {
            emit("Adding JSBridgeDebug UserScript")
            controller.addUserScript(WKUserScript(
                source: Self.legacyParserScript,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: false
            ))
        } else {
            emit("Adding VideoBridgeDebug UserScripts")
            controller.addUserScript(WKUserScript(
                source: Self.blobParserScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            ))
            controller.addUserScript(WKUserScript(
                source: Self.videoTagParserScript,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: false
            ))
        }
    }

    private func emit(_ message: String) {
        onLog?(message)
    }

    private func resolveWebSourceURL(_ message: String) -> String {
        if message.contains("://") { return message }
        if let base = webView?.url, let url = URL(string: message, relativeTo: base) {
            return url.absoluteURL.absoluteString
        }
        return message
    }

    private func handleLegacyMessage(_ message: String) {
        emit("Callback received: \(message)")
        emit("If there is audio but no video, please report it to the rule developer.")
        let isCandidate = message.contains("http") || message.hasPrefix("//")
        guard isCandidate else { return }
        let blocked = ["googleads", "googlesyndication.com", "prestrain.html", "prestrain%2Ehtml", "adtrafficquality"]
        guard !blocked.contains(where: { message.contains($0) }) else { return }

        emit("Parsing video source \(message)")
        let encodedUrl = MediaUtility.encodeFull(message)
        let decoded = MediaUtility.decodeVideoSource(encodedUrl)
        guard decoded != encodedUrl else { return }
        isIframeLoaded = true
        isVideoSourceLoaded = true
        isLoading = false
        onVideoLoading?(false)
        emit("Loading video source \(decoded)")
        let generation = loadGeneration
        Task { @MainActor [weak self] in
            guard let self, self.loadGeneration == generation else { return }
            await self.unloadPage()
        }
        onVideoURLParser?(VideoParserEvent(url: decoded, offset: offset, loadID: loadGeneration))
    }

    private func handleModernMessage(_ url: String, method: String? = nil, body: String? = nil) {
        emit("Callback received: \(url)")
        guard !url.isEmpty, !isVideoSourceLoaded else { return }
        emit("Loading video source: \(url)")
        notifySniffedSource(url, method: method, body: body)
    }

    private func notifySniffedSource(_ url: String, method: String?, body: String?) {
        let resolved = resolveWebSourceURL(url)
        guard let method, !method.isEmpty, method.uppercased() != "GET",
              let body, !body.isEmpty else {
            notifyVideoSourceResolved(resolved)
            return
        }
        guard let baseURL = URL(string: resolved),
              let scheme = baseURL.scheme?.lowercased(), scheme == "http" || scheme == "https",
              baseURL.host() != nil else {
            emit("非 GET 播放列表缺少可用的原始地址，无法补全相对 URI")
            return
        }

        do {
            let file = try HLSPlaylist.writeSniffedFile(body, baseURL: baseURL)
            notifyVideoSourceResolved(file.path, format: .hls)
        } catch {
            emit("写入临时播放列表失败：\(error.localizedDescription)")
        }
    }

    private func notifyVideoSourceResolved(_ url: String, format: VideoSourceFormat = .auto) {
        isIframeLoaded = true
        isVideoSourceLoaded = true
        isLoading = false
        let generation = loadGeneration
        Task { @MainActor [weak self] in
            guard let self, self.loadGeneration == generation else { return }
            await self.unloadPage()
        }
        onVideoLoading?(false)
        onVideoURLParser?(VideoParserEvent(url: url, offset: offset, format: format, loadID: generation))
    }

    // MARK: - JS 资源

    private static let callHandlerShim = """
    window.flutter_inappwebview = window.flutter_inappwebview || {};
    window.flutter_inappwebview.callHandler = function(name, ...args) {
      var value = args.length > 0 && args[0] != null ? String(args[0]) : '';
      try {
        var payload = name === 'VideoBridgeDebug' ? {
          url: value,
          method: args[1] != null ? String(args[1]) : '',
          body: typeof args[2] === 'string' ? args[2] : ''
        } : value;
        window.webkit.messageHandlers[name].postMessage(payload);
      } catch(e) {}
    };
    """

    private static let muteMediaScript = """
    (function () {
      try {
        var desc = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'muted');
        if (desc && desc.set) {
          Object.defineProperty(HTMLMediaElement.prototype, 'muted', {
            configurable: true,
            get: desc.get,
            set: function () { desc.set.call(this, true); }
          });
        }
      } catch (e) {}
      function quiet(el) {
        try { el.muted = true; if (el.volume !== 0) el.volume = 0; } catch (e) {}
      }
      function quietAll() {
        var list = document.querySelectorAll('video, audio');
        for (var i = 0; i < list.length; i++) { quiet(list[i]); }
      }
      try {
        var play = HTMLMediaElement.prototype.play;
        HTMLMediaElement.prototype.play = function () {
          quiet(this);
          return play.apply(this, arguments);
        };
      } catch (e) {}
      document.addEventListener('play', function (e) { quiet(e.target); }, true);
      document.addEventListener('playing', function (e) { quiet(e.target); }, true);
      document.addEventListener('DOMContentLoaded', quietAll, true);
      setInterval(quietAll, 1000);
    })();
    """

    private static let removeLazyLoadingScript = """
    function removeLazyLoading() {
      document.querySelectorAll('iframe[loading="lazy"]').forEach(iframe => {
        console.log('Removing lazy loading from:', iframe.src);
        iframe.removeAttribute('loading');
      });
    }
    if (document.readyState === 'loading') {
      document.addEventListener('DOMContentLoaded', removeLazyLoading);
    } else {
      removeLazyLoading();
    }
    """

    private static let legacyParserScript = """
    window.flutter_inappwebview.callHandler('LogBridge', 'JSBridgeDebug script loaded: ' + window.location.href);
    var iframes = document.getElementsByTagName('iframe');
    window.flutter_inappwebview.callHandler('LogBridge', 'The number of iframe tags is ' + iframes.length);
    for (var i = 0; i < iframes.length; i++) {
        var iframe = iframes[i];
        var src = iframe.getAttribute('src');
        if (src) {
          window.flutter_inappwebview.callHandler('JSBridgeDebug', src);
        }
    }
    """

    private static let blobParserScript = """
    (function () {
        window.flutter_inappwebview.callHandler('LogBridge', 'BlobParser script loaded: ' + window.location.href);
        const fetchMethods = new WeakMap();
        const fetch = window.fetch;
        if (fetch) {
            window.fetch = function (input, init) {
                const method = String((init && init.method) || (input && input.method) || 'GET').toUpperCase();
                return fetch.apply(window, arguments).then((response) => {
                    fetchMethods.set(response, method);
                    return response;
                });
            };
        }

        const clone = window.Response.prototype.clone;
        window.Response.prototype.clone = function () {
            const copy = clone.call(this);
            const method = fetchMethods.get(this);
            if (method) fetchMethods.set(copy, method);
            return copy;
        };

        const text = window.Response.prototype.text;
        window.Response.prototype.text = function () {
            return new Promise((resolve, reject) => {
                text.call(this).then((content) => {
                    resolve(content);
                    if (typeof content === 'string' && content.slice(0, 64).trimStart().startsWith('#EXTM3U')) {
                        window.flutter_inappwebview.callHandler('LogBridge', 'M3U8 source found: ' + this.url);
                        window.flutter_inappwebview.callHandler('VideoBridgeDebug', this.url, fetchMethods.get(this) || 'GET', content);
                    }
                }).catch(reject);
            });
        };

        const xhrRequests = new WeakMap();
        const open = window.XMLHttpRequest.prototype.open;
        window.XMLHttpRequest.prototype.open = function (...args) {
            if (!xhrRequests.has(this)) {
                this.addEventListener('load', () => {
                    try {
                        if (this.responseType !== '' && this.responseType !== 'text') return;
                        const content = this.responseText;
                        if (typeof content === 'string' && content.slice(0, 64).trimStart().startsWith('#EXTM3U')) {
                            const { method, url } = xhrRequests.get(this);
                            const source = String(method).toUpperCase() !== 'GET' && this.responseURL ? this.responseURL : url;
                            window.flutter_inappwebview.callHandler('LogBridge', 'M3U8 source found: ' + source);
                            window.flutter_inappwebview.callHandler('VideoBridgeDebug', source, method, content);
                        }
                    } catch {}
                });
            }
            xhrRequests.set(this, { method: args[0], url: args[1] });
            return open.apply(this, args);
        };
    })();
    """

    private static let videoTagParserScript = """
    window.flutter_inappwebview.callHandler('LogBridge', 'VideoTagParser script loaded: ' + window.location.href);
    let _found = false;
    let _observer = null;

    function _stopObserver() {
      _found = true;
      if (_observer) {
        _observer.disconnect();
        _observer = null;
      }
    }

    function processVideoElement(video) {
      if (_found) return true;
      window.flutter_inappwebview.callHandler('LogBridge', 'Scanning video element for source URL');
      let src = video.getAttribute('src');
      if (src && src.trim() !== '' && !src.startsWith('blob:') && !src.includes('googleads')) {
        window.flutter_inappwebview.callHandler('LogBridge', 'VIDEO source found: ' + src);
        window.flutter_inappwebview.callHandler('VideoBridgeDebug', src);
        _stopObserver();
        return true;
      }
      const sources = video.getElementsByTagName('source');
      for (let source of sources) {
        src = source.getAttribute('src');
        if (src && src.trim() !== '' && !src.startsWith('blob:') && !src.includes('googleads')) {
          window.flutter_inappwebview.callHandler('LogBridge', 'VIDEO source found (source tag): ' + src);
          window.flutter_inappwebview.callHandler('VideoBridgeDebug', src);
          _stopObserver();
          return true;
        }
      }
      return false;
    }

    document.querySelectorAll('video').forEach(processVideoElement);

    if (!_found) {
      _observer = new MutationObserver((mutations) => {
        if (_found) return;
        for (const mutation of mutations) {
          if (_found) return;
          if (mutation.type === 'attributes' && mutation.target.nodeName === 'VIDEO') {
            if (processVideoElement(mutation.target)) return;
          }
          for (const node of mutation.addedNodes) {
            if (_found) return;
            if (node.nodeType !== 1) continue;
            if (node.nodeName === 'VIDEO' && processVideoElement(node)) return;
            if (node.querySelectorAll) {
              const videos = node.querySelectorAll('video');
              for (const video of videos) {
                if (processVideoElement(video)) return;
              }
            }
          }
        }
      });

      const _observeTarget = document.body || document.documentElement;
      if (_observeTarget) {
        _observer.observe(_observeTarget, {
          childList: true,
          subtree: true,
          attributes: true,
          attributeFilter: ['src']
        });
      }
    }
    """
}
// MARK: - WKNavigationDelegate

extension VideoSourceWebView: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        emit("started loading: \(webView.url?.absoluteString ?? "")")
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView.url?.absoluteString == "about:blank" { return }
        emit("loading completed: \(webView.url?.absoluteString ?? "")")
        onPageLoaded?()
        guard isLoading, !isVideoSourceLoaded else { return }
        guard retryCount < 1 else { return }
        retryCount += 1
        let message = "No video source found, retrying (\(retryCount))"
        emit(message)
        let generation = loadGeneration
        retryTask?.cancel()
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled,
                  let self,
                  self.loadGeneration == generation,
                  self.isLoading,
                  !self.isVideoSourceLoaded,
                  let target = self.webView?.url else { return }
            self.isLoading = true
            self.onVideoLoading?(true)
            self.webView?.load(URLRequest(url: target))
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        logNavigationFailure("WebView 页面加载失败", webView: webView, error: error)
        emit("WebView: error: \(error.localizedDescription)")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        logNavigationFailure("WebView 预加载失败", webView: webView, error: error)
        emit("WebView: error: \(error.localizedDescription)")
    }

    private func logNavigationFailure(_ label: String, webView: WKWebView, error: Error) {
        let failingURL = (error as NSError).userInfo[NSURLErrorFailingURLErrorKey] as? URL ?? webView.url
        let location = Self.sanitizedLogURL(failingURL).map { "（\($0)）" } ?? ""
        KazumiLogBuffer.network("\(label)\(location)：\(error.localizedDescription)")
    }

    private static func sanitizedLogURL(_ url: URL?) -> String? {
        guard let url else { return nil }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.scheme.map { "\($0)://\(url.host ?? "")\(url.path)" }
        }
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        return components.string
    }
}

// MARK: - WKScriptMessageHandler

extension VideoSourceWebView: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        let payload = message.body as? String ?? ""
        switch message.name {
        case Self.logBridge:
            guard !payload.contains("about:blank"), !payload.isEmpty else { return }
            emit(payload)
        case Self.legacyBridge:
            handleLegacyMessage(payload)
        case Self.modernBridge:
            if let source = message.body as? [String: Any], let url = source["url"] as? String {
                handleModernMessage(url, method: source["method"] as? String, body: source["body"] as? String)
            } else {
                handleModernMessage(payload)
            }
        default:
            break
        }
    }
}

final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(_ target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        target?.userContentController(userContentController, didReceive: message)
    }
}
