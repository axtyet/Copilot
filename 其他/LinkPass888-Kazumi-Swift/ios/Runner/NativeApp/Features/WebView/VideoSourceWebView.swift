//
//  VideoSourceWebView.swift
//  Kazumi
//
//  1:1 翻译 lib/webview/video/{video_webview_controller,impl/video_webview_apple_impl}.dart。
//
//  用隐藏的 WKWebView 加载播放页，通过注入脚本嗅探真实媒体地址：
//   * 旧版解析器（useLegacyParser）：收集 iframe src，命中中转页时用
//     MediaUtility.decodeVideoSource 还原 m3u8/mp4；
//   * 新版解析器：拦截 fetch / XHR 响应体（#EXTM3U）、观察 video/source 标签；
//   * 加载结束 4 秒仍无结果时重试一次（与原实现的重试计数一致）。
//

import Foundation
import WebKit

struct VideoParserEvent: Sendable {
    var url: String
    var offset: Int
    var format: VideoSourceFormat
    /// 这一次 `load()` 的代号：换集 / 重试后旧页面迟到的回调靠它丢掉。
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
    /// 新一次加载的代号，**在导航之前**就发出去（LP 2026-11-08）。
    ///
    /// `load(url:)` 是 async：调用方要等它返回才拿得到 `loadID`。可它内部要先
    /// 卸旧页、写 Cookie 才 `webView.load`，这段等待里旧页面迟到的回调照样会进
    /// `notifyVideoSourceResolved`，并被贴上**新的**代号——调用方那时手上还是 -1，
    /// 事件就被当成「不是这一次的」丢掉，界面留在「正在解析播放地址」。
    /// 现在代号一生成就通知调用方，先对上号再看事件。
    var onLoadStarted: ((Int) -> Void)?
    /// 网页真的加载完了一次（`didFinish`，含它自己那次重试）。
    /// 下载解析靠它判断「完了却没有地址」——`load(url:)` 那个 await 在请求
    /// 刚发出时就返回了，拿它当「加载完」会让解析秒退（无地址就直接判失败）。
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
    /// 每次 `load()` 自增：解析事件带上它，页面换掉之后旧事件就失效。
    private var loadGeneration = 0

    private let userAgent = HTTPHeaders.randomUserAgent()

    /// 规则登录留下的 Cookie 与 UA（LP 5447）：
    /// 播放页要登录才给真地址，这个 WebView 原来是一次性会话、自己的随机 UA，
    /// 登录态永远到不了这儿，页面停在登录墙，解析就一直「正在解析播放地址」。
    private var sessionCookies: [HTTPCookie] = []
    private var sessionUserAgent: String?
    /// 这条规则登录过就用 App 那个持久仓库：登录态不只在 Cookie 里，
    /// 播放页常常把 token 放在 localStorage / IndexedDB，一次性仓库是空的，
    /// 光塞 Cookie 页面还是当没登录（LP 5476 仍然卡在解析）。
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

        // 与原实现一致：图片与广告 document 直接阻断。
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

    /// 把某条规则的登录态交给解析用的 WebView：Cookie 按目标地址的域和路径筛，
    /// UA 用登录时那个（站点把 Cookie 绑 UA 时才对得上）。
    func configureSession(pluginName: String, url: String) {
        let store = PluginCookieStore.shared
        let wantsPersistent = store.hasCookies(pluginName: pluginName)
            || store.userAgent(for: pluginName) != nil
        if wantsPersistent != usesPersistentStore {
            usesPersistentStore = wantsPersistent
            // 仓库种类变了就得重建：配置定好之后改不了。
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
        // 代号在 await initialize() 之前先递增并通知调用方，防止首次初始化挂起期间
        // 快速切集时旧调用醒来覆盖新集数的页面加载与 activeParseLoadID。
        onLoadStarted?(generation)
        await initialize()
        guard loadGeneration == generation, let webView else { return generation }
        retryTask?.cancel()
        retryTask = nil
        // 复用已有 WebView 时直接中断旧导航，省去多余的 about:blank 往返。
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
        // 登录态要在导航之前就位：Cookie 先落进这个会话，UA 跟登录时一致。
        // 没有登录态的规则要显式回到原来那个随机 UA：不然换一条不用登录的规则，
        // 会继承上一条登录规则的 UA。
        webView.customUserAgent = sessionUserAgent ?? userAgent
        if !sessionCookies.isEmpty {
            let cookieStore = webView.configuration.websiteDataStore.httpCookieStore
            let cookies = sessionCookies
            // 并发注入：WKHTTPCookieStore 内部自己串行化写入，N 条 Cookie 不必逐条
            // 等一轮 IPC 往返，整体只等最慢的一条。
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

    /// 解析失败 / 离开这一集时把页面里的媒体停掉。
    ///
    /// 只跳 `about:blank` 不够：旧页面在导航完成前还要跑一会儿，视频照旧在解码，
    /// 「卡在解析、声音还在放」就是这么来的（LP 2026-11-08 第 1 条）。
    /// 解析途中**不**调这个：不少规则要靠页面自己把 m3u8 请求发出去才嗅得到地址。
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

    /// 起播后把页面里的媒体全停掉，再把 WebView 拆了（LP 4938 Step 2）。
    ///
    /// 只跳一次 `about:blank` 不够：WKWebView 只要还活着，WebContent 子进程就还在，
    /// 它可以继续认领系统的 NowPlaying / 音频路由。所以停媒体、关演示、跳空白页、
    /// 拆视图一起做。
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
        // 解析页只用来嗅探地址，**不许出声**（LP 2026-11-08 第 1 条）。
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

    /// 旧版解析器：iframe src 可能是中转页，需要还原出真正的媒体地址。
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

    /// 新版解析器：接受绝对或相对地址，且尚未解析过。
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
            // 本地绝对路径直接抛出去；只有网页提供的 /path 才按网页地址补全。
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

    /// 兼容上游的 callHandler。只有新版媒体桥用结构化消息；日志和旧版 iframe 桥仍收字符串。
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

    /// 解析页静音：把 `HTMLMediaElement` 的 `muted` 钉成 true，顺带把音量压到 0
    /// （有些播放器走 WebAudio，`muted` 管不到，音量归零能盖住 `<audio>` 那条）。
    /// 只拦 setter、保留 getter——站点读 `video.muted` 仍得到 true，不会以为出了异常。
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
      // 页面自己会反复解静音，隔一秒再压一次；解析页只有一个主框架，开销可忽略。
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
            // 网页可能先克隆再读正文，克隆的响应也要带上原请求的方法。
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
            // XHR 可以复用：只监听一次，避免把这次的正文配给上次 open 的方法和地址。
            if (!xhrRequests.has(this)) {
                this.addEventListener('load', () => {
                    try {
                        if (this.responseType !== '' && this.responseType !== 'text') return;
                        const content = this.responseText;
                        if (typeof content === 'string' && content.slice(0, 64).trimStart().startsWith('#EXTM3U')) {
                            const { method, url } = xhrRequests.get(this);
                            // 重定向后要按响应的地址补全 URI；GET 仍交回原来的请求地址。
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
        // 这里原来每收到一批 DOM 变更就往 LogBridge 打一行「Scanning for video elements...」。
        // 那种页面一秒能改几十上百次，等于把主线程按满；而这行日志对排查没帮助，删掉。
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
        // 与原实现一致：加载完成仍无结果时重试一次，避免 iframe 延迟注入。
        guard retryCount < 1 else { return }
        retryCount += 1
        let message = "No video source found, retrying (\(retryCount))"
        emit(message)
        let generation = loadGeneration
        retryTask?.cancel()
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            // 不捕获参数里的 WKWebView（非 Sendable），统一走自身的 webView 引用。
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

    /// 剥离 query、fragment 与账号凭据后的页面主路径，仅用于日志排查。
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
            // about:blank 的日志是卸载页面产生的噪声。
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

/// 弱引用转发桥：避免 `WKUserContentController.add(_:name:)` 强持有 WebView 控制器形成泄漏环。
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
