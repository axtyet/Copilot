import CoolapkKit
import SwiftUI
import UIKit
import WebKit

public struct WebLoginSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    public init() {}

    public var body: some View {
        NavigationStack {
            WebLoginRepresentable(parameters: appState.settings.protocolParameters) { uid, username, token, sessid in
                Task {
                    await appState.settings.syncProtocolToClient()
                    try? await appState.accounts.saveLogin(
                        uid: uid,
                        username: username,
                        token: token,
                        sessid: sessid
                    )
                    appState.notifyAccountSessionChanged()
                    appState.showToast("登录成功")
                    dismiss()
                }
            }
            .navigationTitle("网页登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

private struct WebLoginRepresentable: UIViewRepresentable {
    let parameters: ProtocolParameters
    let onCapturedCredentials: (String, String, String, String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parameters: parameters, onCapturedCredentials: onCapturedCredentials)
    }

    func makeUIView(context: Context) -> WKWebView {
        let params = parameters.normalized()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()

        let escapedUA = params.userAgent
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
        let spoofScript = """
        (function() {
            var ua = '\(escapedUA)';
            var appVer = ua.indexOf('Dalvik/') === 0 ? ua.substring('Dalvik/'.length) : ua;
            try {
                Object.defineProperty(navigator, 'userAgent', { get: function() { return ua; }, configurable: true });
                Object.defineProperty(navigator, 'appVersion', { get: function() { return appVer; }, configurable: true });
                Object.defineProperty(navigator, 'platform', { get: function() { return 'Linux armv8l'; }, configurable: true });
                Object.defineProperty(navigator, 'vendor', { get: function() { return 'Google Inc.'; }, configurable: true });
                Object.defineProperty(navigator, 'maxTouchPoints', { get: function() { return 5; }, configurable: true });
                Object.defineProperty(navigator, 'userAgentData', {
                    get: function() {
                        return {
                            brands: [
                                { brand: 'Android WebView', version: '117' },
                                { brand: 'Not;A=Brand', version: '8' },
                                { brand: 'Chromium', version: '117' }
                            ],
                            mobile: true,
                            platform: 'Android',
                            getHighEntropyValues: function() {
                                return Promise.resolve({
                                    platform: 'Android',
                                    model: '\(params.deviceModel)',
                                    uaFullVersion: '117.0.0.0'
                                });
                            }
                        };
                    },
                    configurable: true
                });
            } catch (e) {}
        })();
        """
        let userContentController = WKUserContentController()
        userContentController.addUserScript(
            WKUserScript(source: spoofScript, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        )
        config.userContentController = userContentController

        let web = WKWebView(frame: .zero, configuration: config)
        web.customUserAgent = params.userAgent
        web.navigationDelegate = context.coordinator

        Task { @MainActor in
            let cookieStore = web.configuration.websiteDataStore.httpCookieStore
            var seedCookies: [(String, String)] = [
                ("forward", "https://www.coolapk.com"),
                ("displayVersion", "v16")
            ]
            if !params.szlmID.isEmpty {
                seedCookies.append(("DID", params.szlmID))
            }
            for (name, value) in seedCookies {
                for domain in [".coolapk.com", "account.coolapk.com", "www.coolapk.com"] {
                    if let cookie = HTTPCookie(properties: [
                        .domain: domain,
                        .path: "/",
                        .name: name,
                        .value: value,
                        .secure: "TRUE"
                    ]) {
                        await cookieStore.setCookie(cookie)
                    }
                }
            }
            if let url = URL(string: "https://account.coolapk.com/auth/login?type=mobile") {
                var request = URLRequest(url: url)
                request.setValue(CoolapkToken.packageName, forHTTPHeaderField: "X-Requested-With")
                request.setValue(params.userAgent, forHTTPHeaderField: "User-Agent")
                request.setValue("\"Android WebView\";v=\"117\", \"Not;A=Brand\";v=\"8\", \"Chromium\";v=\"117\"", forHTTPHeaderField: "sec-ch-ua")
                request.setValue("?1", forHTTPHeaderField: "sec-ch-ua-mobile")
                request.setValue("\"Android\"", forHTTPHeaderField: "sec-ch-ua-platform")
                web.load(request)
            }
        }
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        let ua = parameters.normalized().userAgent
        if uiView.customUserAgent != ua {
            uiView.customUserAgent = ua
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let parameters: ProtocolParameters
        let onCapturedCredentials: (String, String, String, String) -> Void
        private var finished = false

        init(parameters: ProtocolParameters, onCapturedCredentials: @escaping (String, String, String, String) -> Void) {
            self.parameters = parameters
            self.onCapturedCredentials = onCapturedCredentials
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            let url = navigationAction.request.url
            let scheme = url?.scheme?.lowercased() ?? ""
            if !scheme.isEmpty && scheme != "http" && scheme != "https" && scheme != "about" && scheme != "blob" && scheme != "data" {
                return .cancel
            }

            await captureCookiesIfReady(from: webView)
            if finished {
                return .cancel
            }

            let abs = url?.absoluteString.lowercased() ?? ""
            let host = url?.host?.lowercased() ?? ""
            let path = url?.path.lowercased() ?? ""
            let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
            let isAppHandoff =
                abs.contains("openapp")
                || abs.contains("coolmarket")
                || host == "apps.apple.com"
                || host == "itunes.apple.com"
                || (isMainFrame && host.contains("coolapk.com") && (path.hasPrefix("/dl") || path.hasPrefix("/apk")))
            return isAppHandoff ? .cancel : .allow
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse
        ) async -> WKNavigationResponsePolicy {
            await captureCookiesIfReady(from: webView)
            return finished ? .cancel : .allow
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor [weak self] in
                await self?.captureCookiesIfReady(from: webView)
            }
        }

        private func captureCookiesIfReady(from webView: WKWebView) async {
            guard !finished else { return }
            let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
            var map: [String: String] = [:]
            for cookie in cookies where cookie.domain.contains("coolapk.com") {
                map[cookie.name] = cookie.value
            }
            let currentHost = webView.url?.host?.lowercased() ?? ""
            let settledPostLogin = currentHost == "www.coolapk.com" || (!webView.isLoading && !currentHost.contains("account.coolapk.com"))
            if settledPostLogin,
               let uid = map["uid"], !uid.isEmpty,
               let token = map["token"], !token.isEmpty {
                finished = true
                let rawName = map["username"] ?? uid
                let username = rawName.removingPercentEncoding ?? rawName
                let sessid = map["SESSID"] ?? ""
                onCapturedCredentials(uid, username, token, sessid)
            }
        }
    }
}
