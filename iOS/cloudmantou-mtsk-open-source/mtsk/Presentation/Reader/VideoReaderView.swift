//
//  VideoReaderView.swift
//  mtsk
//

import SwiftUI
import WebKit

struct VideoReaderRoute: Identifiable, Hashable {
    let title: String
    let sourceURL: URL
    let coverURL: String?
    let sourceKey: String?

    struct ID: Hashable {
        let sourceURL: URL
        let sourceKey: String?
    }

    var id: ID { ID(sourceURL: sourceURL, sourceKey: sourceKey) }

    /// - Parameter baseURL: 书源地址。香色书源的详情地址常是站内相对路径（`/v/29615.html`），按它补全；
    ///   本来就是完整地址的不受影响。
    init?(title: String, sourceURL: String?, baseURL: String? = nil, coverURL: String? = nil, sourceKey: String? = nil) {
        let base = baseURL.flatMap { URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        guard let sourceURL,
              let url = URL(string: sourceURL.trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: base)?.absoluteURL,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            return nil
        }
        self.title = title
        self.sourceURL = url
        self.coverURL = coverURL
        self.sourceKey = sourceKey
    }

    @MainActor
    func websiteDataStore(using provider: SourceWebsiteDataStoreProvider) -> WKWebsiteDataStore {
        provider.dataStore(for: CookieOwner(sourceKey: sourceKey))
    }
}

struct VideoReaderView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: DependencyContainer
    let route: VideoReaderRoute
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var reloadID = UUID()

    var body: some View {
        VStack(spacing: 0) {
            AppTopBar(
                title: route.title,
                leading: {
                    AppBackButton(title: nil) {
                        dismiss()
                    }
                },
                trailing: {
                    AppTopBarIconButton(
                        systemImage: "arrow.clockwise",
                        accessibilityLabel: "重新加载视频页面",
                        tint: .primary
                    ) {
                        loadError = nil
                        isLoading = true
                        reloadID = UUID()
                    }
                }
            )

            ZStack {
                Color.black
                VideoWebView(
                    route: route,
                    provider: container.webDataStores,
                    runner: container.webViewRunner,
                    reloadID: reloadID,
                    isLoading: $isLoading,
                    loadError: $loadError
                )
                .id(route.id)

                if isLoading {
                    ProgressView("正在加载视频页面…")
                        .tint(.white)
                        .foregroundStyle(.white)
                        .padding(14)
                        .appBlurBackground(in: RoundedRectangle(cornerRadius: AppRadius.medium))
                } else if let loadError {
                    VStack(spacing: 10) {
                        Image(systemName: "video.slash")
                            .appChromeFont(size: 30)
                        Text("视频页面加载失败")
                            .font(.headline)
                        Text(loadError)
                            .font(.caption)
                            .multilineTextAlignment(.center)
                        Button("重试") {
                            self.loadError = nil
                            isLoading = true
                            reloadID = UUID()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .foregroundStyle(.white)
                    .padding(AppSpacing.extraLarge)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
        }
        .background(InkPaper.pageCanvas)
        .navigationBarBackButtonHidden(true)
        .hidesNavigationBarCompat()
        .hidesTabBarOnPush()
        .pageLifecycleLog("VideoReaderView") {
            "url=\(route.sourceURL.absoluteString) loading=\(isLoading)"
        }
    }
}

private struct VideoWebView: UIViewRepresentable {
    let route: VideoReaderRoute
    let provider: SourceWebsiteDataStoreProvider
    let runner: WebViewRunner
    let reloadID: UUID
    @Binding var isLoading: Bool
    @Binding var loadError: String?

    func makeCoordinator() -> Coordinator {
        Coordinator(isLoading: $isLoading, loadError: $loadError)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = route.websiteDataStore(using: provider)
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        context.coordinator.lastReloadID = reloadID
        context.coordinator.load(route: route, in: webView, runner: runner)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.isLoading = $isLoading
        context.coordinator.loadError = $loadError
        guard context.coordinator.lastReloadID != reloadID else { return }
        context.coordinator.lastReloadID = reloadID
        context.coordinator.load(route: route, in: webView, runner: runner)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.loadTask?.cancel()
        webView.stopLoading()
        webView.navigationDelegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var isLoading: Binding<Bool>
        var loadError: Binding<String?>
        var lastReloadID: UUID?
        var loadTask: Task<Void, Never>?
        private var route: VideoReaderRoute?
        private var runner: WebViewRunner?

        init(isLoading: Binding<Bool>, loadError: Binding<String?>) {
            self.isLoading = isLoading
            self.loadError = loadError
        }

        func load(route: VideoReaderRoute, in webView: WKWebView, runner: WebViewRunner) {
            self.route = route
            self.runner = runner
            loadTask?.cancel()
            loadTask = Task { @MainActor [weak webView] in
                guard let webView else { return }
                // WebView 必须先创建；首次加载和手动重试都等原生分区 Cookie 注入后再导航。
                let owner = CookieOwner(sourceKey: route.sourceKey)
                if case .source = owner {
                    await runner.syncCookiesToWebViewStore(
                        for: route.sourceURL,
                        dataStore: webView.configuration.websiteDataStore,
                        owner: owner
                    )
                }
                guard !Task.isCancelled else { return }
                webView.load(URLRequest(url: route.sourceURL))
            }
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            isLoading.wrappedValue = true
            loadError.wrappedValue = nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoading.wrappedValue = false
            storeCookies(from: webView)
        }

        /// 与登录页、书源浏览器一致：页面新写或刷新的 Cookie 收回本书源的原生分区，
        /// 原生请求能用上，iOS 15/16 的 nonPersistent store 重启后也能再注入回来。
        private func storeCookies(from webView: WKWebView) {
            guard let route, let runner else { return }
            let owner = CookieOwner(sourceKey: route.sourceKey)
            guard case .source = owner else { return }
            var urls = [route.sourceURL]
            if let current = webView.url,
               let scheme = current.scheme?.lowercased(),
               scheme == "http" || scheme == "https",
               current != route.sourceURL {
                urls.append(current)
            }
            let dataStore = webView.configuration.websiteDataStore
            Task { @MainActor in
                await runner.storeCookiesFromWebViewStore(for: urls, dataStore: dataStore, owner: owner)
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            fail(with: error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            fail(with: error)
        }

        private func fail(with error: Error) {
            isLoading.wrappedValue = false
            loadError.wrappedValue = error.localizedDescription
        }
    }
}
