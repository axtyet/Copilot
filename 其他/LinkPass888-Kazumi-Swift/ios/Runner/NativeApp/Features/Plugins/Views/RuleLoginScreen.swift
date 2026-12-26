import SwiftUI
import WebKit

struct RuleLoginScreen: View {
    let plugin: Plugin

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var isLoading = true
    @State private var savedCount = 0

    private var startURL: URL? {
        let raw = plugin.baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        let normalized = EpisodeURL.normalize(baseUrl: raw, raw: raw)
        guard let components = URLComponents(string: normalized) else { return nil }
        var origin = URLComponents()
        origin.scheme = components.scheme
        origin.host = components.host
        origin.port = components.port
        return origin.url ?? URL(string: normalized)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let startURL {
                    RuleLoginWebView(
                        url: startURL,
                        pluginName: plugin.name,
                        userAgent: plugin.userAgent,
                        isLoading: $isLoading,
                        savedCount: $savedCount
                    )
                } else {
                    ContentUnavailableView(
                        "这条规则没有站点地址",
                        systemImage: "globe",
                        description: Text("规则里没写基础地址，没法打开登录页。")
                    )
                }
            }
            .navigationTitle(String(localized: "登录 \(String(describing: plugin.name))"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Text(footer)
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(KazumiPalette.groupedRow(for: colorScheme))
            }
        }
        .overlay {
            if isLoading && startURL != nil {
                ProgressView()
                    .controlSize(.large)
            }
        }
    }

    private var footer: String {
        if savedCount > 0 {
            return String(localized: "已保存 \(String(describing: savedCount)) 个登录凭证，这条规则之后的请求会带上它。")
        }
        return String(localized: "在这里登录站点，登录状态会留给这条规则用；关掉这页不影响播放。")
    }
}

// MARK: - WKWebView

private struct RuleLoginWebView: UIViewRepresentable {
    let url: URL
    let pluginName: String
    let userAgent: String
    @Binding var isLoading: Bool
    @Binding var savedCount: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(
            pluginName: pluginName,
            host: url.host ?? "",
            isLoading: $isLoading,
            savedCount: $savedCount
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        let webView = WKWebView(frame: .zero, configuration: configuration)
        if !userAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            webView.customUserAgent = userAgent
        }
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        context.coordinator.captureBaseline(from: webView)
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.stopLoading()
        webView.navigationDelegate = nil
        coordinator.harvest(from: webView, updateBinding: false)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        private let pluginName: String
        private let host: String
        private let isLoading: Binding<Bool>
        private let savedCount: Binding<Int>
        private var baseline: [String: String]?
        private var isHarvesting = false

        init(pluginName: String, host: String, isLoading: Binding<Bool>, savedCount: Binding<Int>) {
            self.pluginName = pluginName
            self.host = host
            self.isLoading = isLoading
            self.savedCount = savedCount
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoading.wrappedValue = false
            harvest(from: webView)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            isLoading.wrappedValue = false
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            isLoading.wrappedValue = false
        }

        func captureBaseline(from webView: WKWebView) {
            guard baseline == nil else { return }
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                guard self.baseline == nil else { return }
                self.baseline = Dictionary(
                    self.commonCookies(cookies).map { (Self.key($0), $0.value) },
                    uniquingKeysWith: { first, _ in first }
                )
            }
        }

        func harvest(from webView: WKWebView, updateBinding: Bool = true) {
            guard !isHarvesting else { return }
            isHarvesting = true
            let store = webView.configuration.websiteDataStore.httpCookieStore
            store.getAllCookies { cookies in
                defer { self.isHarvesting = false }
                let mine = self.commonCookies(cookies)
                guard let baseline = self.baseline else {
                    self.baseline = Dictionary(
                        mine.map { (Self.key($0), $0.value) },
                        uniquingKeysWith: { first, _ in first }
                    )
                    return
                }
                let changed = mine.filter { cookie in
                    baseline[Self.key(cookie)] != cookie.value
                }
                guard !changed.isEmpty else {
                    KazumiLog.plugin.info(
                        "[RuleLogin] No cookie changed for \(self.pluginName, privacy: .public), skip saving"
                    )
                    return
                }
                let mapped = changed.map {
                    PluginCookieStore.Cookie(
                        name: $0.name,
                        value: $0.value,
                        domain: $0.domain,
                        path: $0.path,
                        isSecure: $0.isSecure,
                        expires: $0.expiresDate
                    )
                }
                let ua = webView.customUserAgent ?? ""
                PluginCookieStore.shared.saveFromLoginWebView(
                    pluginName: self.pluginName,
                    cookies: mapped,
                    userAgent: ua.isEmpty ? nil : ua
                )
                if updateBinding {
                    DispatchQueue.main.async {
                        self.savedCount.wrappedValue = PluginCookieStore.shared
                            .cookies(pluginName: self.pluginName, url: self.urlString)
                            .count
                    }
                }
            }
        }

        private var urlString: String {
            host.isEmpty ? "" : "https://\(host)/"
        }

        private static func key(_ cookie: HTTPCookie) -> String {
            "\(cookie.name)|\(cookie.domain)|\(cookie.path)"
        }

        private func commonCookies(_ cookies: [HTTPCookie]) -> [HTTPCookie] {
            guard !host.isEmpty else { return cookies }
            let site = host.lowercased()
            return cookies.filter { cookie in
                let domain = cookie.domain.lowercased()
                let trimmed = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
                return site == trimmed
                    || site.hasSuffix("." + trimmed)
                    || trimmed.hasSuffix("." + site)
            }
        }
    }
}
