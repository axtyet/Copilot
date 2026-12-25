import CoolapkKit
import SwiftUI
#if canImport(Translation)
import Translation
#endif
import UIKit
@preconcurrency import WebKit

public struct InAppWebView: View {
    public let url: URL
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var currentURL: URL
    @State private var pageTitle: String
    @State private var isLoading = true
    @State private var estimatedProgress: Double = 0
    @State private var canGoBack = false
    @State private var canGoForward = false
    @State private var hasOnlySecureContent = false
    @State private var autoThemeColorEnabled = true
    @State private var useDesktopMode = false
    @State private var darkWebMode = false
    @State private var pageZoomScale: CGFloat = 1.0
    @State private var sampledNavColor: Color?
    @State private var sampledNavIsDark: Bool?
    @State private var commandToken = 0
    @State private var pendingCommand: WebCommand?
    @State private var showSecurityAlert = false
    @State private var showTranslationSheet = false
    @State private var translationSourceText = ""

    fileprivate enum WebCommand {
        case goBack
        case goForward
        case reload
        case stop
        case findInPage
        case extractTextForTranslation
    }

    public init(url: URL) {
        self.url = url
        self._currentURL = State(initialValue: url)
        self._pageTitle = State(initialValue: url.host ?? "网页")
        self._hasOnlySecureContent = State(initialValue: url.scheme?.lowercased() == "https")
    }

    public var body: some View {
        ZStack(alignment: .top) {
            WebViewRepresentable(
                initialURL: url,
                userAgent: appState.settings.protocolParameters.userAgent,
                useDesktopMode: useDesktopMode,
                darkWebMode: darkWebMode,
                pageZoomScale: pageZoomScale,
                autoThemeColorEnabled: autoThemeColorEnabled,
                commandToken: commandToken,
                pendingCommand: pendingCommand,
                onStateChange: { state in
                    currentURL = state.url ?? currentURL
                    if let title = state.title, !title.isEmpty {
                        pageTitle = title
                    } else if let host = (state.url ?? currentURL).host, !host.isEmpty {
                        pageTitle = host
                    }
                    isLoading = state.isLoading
                    estimatedProgress = state.estimatedProgress
                    canGoBack = state.canGoBack
                    canGoForward = state.canGoForward
                    hasOnlySecureContent = state.hasOnlySecureContent
                },
                onThemeColorSampled: { color, isDark in
                    withAnimation(.easeInOut(duration: 0.22)) {
                        sampledNavColor = color
                        sampledNavIsDark = isDark
                    }
                },
                onExtractedTranslationText: { text in
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        appState.showToast("当前页面暂无可翻译文本")
                    } else {
                        translationSourceText = String(trimmed.prefix(4000))
                        showTranslationSheet = true
                    }
                }
            )
            .ignoresSafeArea(.container, edges: .bottom)

            if isLoading && estimatedProgress < 0.99 {
                ProgressView(value: max(0.05, estimatedProgress))
                    .progressViewStyle(.linear)
                    .tint(.accentColor)
            }
        }
        .navigationTitle(pageTitle)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbarBackground(
            autoThemeColorEnabled ? (sampledNavColor ?? Color(.systemBackground)) : Color(.systemBackground),
            for: .navigationBar
        )
        .toolbarBackgroundVisibility(
            autoThemeColorEnabled && sampledNavColor != nil ? .visible : .automatic,
            for: .navigationBar
        )
        .toolbarColorScheme(
            autoThemeColorEnabled ? (sampledNavIsDark.map { $0 ? .dark : .light }) : nil,
            for: .navigationBar
        )
        .toolbar {
            ToolbarItemGroup(placement: .topBarLeading) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel("关闭")

                if canGoBack {
                    Button {
                        send(.goBack)
                    } label: {
                        Image(systemName: "chevron.backward")
                    }
                    .accessibilityLabel("后退")
                }

                if canGoForward {
                    Button {
                        send(.goForward)
                    } label: {
                        Image(systemName: "chevron.forward")
                    }
                    .accessibilityLabel("前进")
                }
            }

            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Section {
                        Button {
                            send(.findInPage)
                        } label: {
                            Label("在页面中查找", systemImage: "magnifyingglass")
                        }

                        #if canImport(Translation)
                        Button {
                            send(.extractTextForTranslation)
                        } label: {
                            Label("翻译网页", systemImage: "translate")
                        }
                        #endif

                        Button {
                            send(isLoading ? .stop : .reload)
                        } label: {
                            Label(isLoading ? "停止加载" : "重新加载", systemImage: isLoading ? "xmark" : "arrow.clockwise")
                        }
                    }

                    Section("页面显示与网站设置") {
                        Menu {
                            ForEach([0.85, 1.0, 1.15, 1.3], id: \.self) { scale in
                                let isSelected = abs(pageZoomScale - scale) < 0.01
                                Button {
                                    pageZoomScale = scale
                                } label: {
                                    Text("\(Int(round(scale * 100)))%")
                                        .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                                }
                                .tint(isSelected ? Color.accentColor : nil)
                            }
                        } label: {
                            let isCustomZoom = abs(pageZoomScale - 1.0) > 0.01
                            Label("页面缩放 (\(Int(round(pageZoomScale * 100)))%)", systemImage: "textformat.size")
                                .foregroundStyle(isCustomZoom ? Color.accentColor : Color.primary)
                        }
                        .tint(abs(pageZoomScale - 1.0) > 0.01 ? Color.accentColor : nil)

                        Button {
                            darkWebMode.toggle()
                        } label: {
                            Label("深色网页模式", systemImage: "moon.stars")
                                .foregroundStyle(darkWebMode ? Color.accentColor : Color.primary)
                        }
                        .tint(darkWebMode ? Color.accentColor : nil)

                        Button {
                            useDesktopMode.toggle()
                        } label: {
                            Label("请求桌面版网站", systemImage: "desktopcomputer")
                                .foregroundStyle(useDesktopMode ? Color.accentColor : Color.primary)
                        }
                        .tint(useDesktopMode ? Color.accentColor : nil)

                        Button {
                            autoThemeColorEnabled.toggle()
                        } label: {
                            Label("顶栏自动取色", systemImage: "paintpalette")
                                .foregroundStyle(autoThemeColorEnabled ? Color.accentColor : Color.primary)
                        }
                        .tint(autoThemeColorEnabled ? Color.accentColor : nil)
                    }

                    Section {
                        Button {
                            showSecurityAlert = true
                        } label: {
                            Label(
                                hasOnlySecureContent ? "连接安全性：安全 (HTTPS)" : "连接安全性：非加密连接",
                                systemImage: hasOnlySecureContent ? "lock.shield" : "exclamationmark.shield"
                            )
                        }
                    }

                    Section {
                        Button {
                            UIPasteboard.general.string = currentURL.absoluteString
                            appState.showToast("已复制网页链接")
                        } label: {
                            Label("复制链接", systemImage: "doc.on.doc")
                        }

                        ShareLink(item: currentURL) {
                            Label("分享网页", systemImage: "square.and.arrow.up")
                        }

                        Button {
                            UIApplication.shared.open(currentURL)
                        } label: {
                            Label("在 Safari 中打开", systemImage: "safari")
                        }
                    }
                } label: {
                    Label("页面设置", systemImage: "ellipsis")
                }
                .accessibilityLabel("页面设置")
            }
        }
        .animation(.snappy(duration: 0.2), value: canGoBack)
        .animation(.snappy(duration: 0.2), value: canGoForward)
        .alert("连接安全性", isPresented: $showSecurityAlert) {
            Button("好", role: .cancel) {}
        } message: {
            let host = currentURL.host ?? currentURL.absoluteString
            if hasOnlySecureContent {
                Text("与「\(host)」的连接已通过 HTTPS 加密，所有资源均通过安全通道传输。")
            } else {
                Text("当前页面「\(host)」未使用完整 HTTPS 加密，请勿在不信任的网络中输入敏感信息。")
            }
        }
        #if canImport(Translation)
        .translationPresentation(isPresented: $showTranslationSheet, text: translationSourceText)
        #endif
        .onChange(of: autoThemeColorEnabled) { _, enabled in
            if !enabled {
                withAnimation(.easeInOut(duration: 0.18)) {
                    sampledNavColor = nil
                    sampledNavIsDark = nil
                }
            } else {
                send(.reload)
            }
        }
    }

    private func send(_ command: WebCommand) {
        pendingCommand = command
        commandToken &+= 1
    }
}

private struct WebViewStateSnapshot {
    let url: URL?
    let title: String?
    let isLoading: Bool
    let estimatedProgress: Double
    let canGoBack: Bool
    let canGoForward: Bool
    let hasOnlySecureContent: Bool
}

private struct WebViewRepresentable: UIViewRepresentable {
    let initialURL: URL
    let userAgent: String
    let useDesktopMode: Bool
    let darkWebMode: Bool
    let pageZoomScale: CGFloat
    let autoThemeColorEnabled: Bool
    let commandToken: Int
    let pendingCommand: InAppWebView.WebCommand?
    let onStateChange: @MainActor (WebViewStateSnapshot) -> Void
    let onThemeColorSampled: @MainActor (Color?, Bool?) -> Void
    let onExtractedTranslationText: @MainActor (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onStateChange: onStateChange,
            onThemeColorSampled: onThemeColorSampled,
            onExtractedTranslationText: onExtractedTranslationText
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        let web = WKWebView(frame: .zero, configuration: config)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.contentInsetAdjustmentBehavior = .automatic
        web.allowsBackForwardNavigationGestures = true
        web.isFindInteractionEnabled = true
        if !userAgent.isEmpty && !useDesktopMode {
            web.customUserAgent = userAgent
        }
        web.pageZoom = pageZoomScale
        web.navigationDelegate = context.coordinator
        context.coordinator.attachObservers(to: web)
        context.coordinator.autoThemeColorEnabled = autoThemeColorEnabled
        context.coordinator.lastDesktopMode = useDesktopMode
        context.coordinator.lastDarkWebMode = darkWebMode
        web.load(URLRequest(url: initialURL))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        let coord = context.coordinator
        coord.onStateChange = onStateChange
        coord.onThemeColorSampled = onThemeColorSampled
        coord.onExtractedTranslationText = onExtractedTranslationText
        coord.autoThemeColorEnabled = autoThemeColorEnabled

        if abs(uiView.pageZoom - pageZoomScale) > 0.005 {
            uiView.pageZoom = pageZoomScale
        }

        if coord.lastDarkWebMode != darkWebMode {
            coord.lastDarkWebMode = darkWebMode
            coord.applyDarkWebMode(darkWebMode, to: uiView)
        }

        if coord.lastDesktopMode != useDesktopMode {
            coord.lastDesktopMode = useDesktopMode
            if useDesktopMode {
                uiView.customUserAgent = nil
                uiView.configuration.defaultWebpagePreferences.preferredContentMode = .desktop
            } else {
                uiView.customUserAgent = userAgent.isEmpty ? nil : userAgent
                uiView.configuration.defaultWebpagePreferences.preferredContentMode = .mobile
            }
            uiView.reload()
        }

        if coord.lastCommandToken != commandToken, let cmd = pendingCommand {
            coord.lastCommandToken = commandToken
            switch cmd {
            case .goBack:
                if uiView.canGoBack { uiView.goBack() }
            case .goForward:
                if uiView.canGoForward { uiView.goForward() }
            case .reload:
                uiView.reload()
            case .stop:
                uiView.stopLoading()
            case .findInPage:
                uiView.isFindInteractionEnabled = true
                uiView.findInteraction?.presentFindNavigator(showingReplace: false)
            case .extractTextForTranslation:
                coord.extractPageText(from: uiView)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var onStateChange: @MainActor (WebViewStateSnapshot) -> Void
        var onThemeColorSampled: @MainActor (Color?, Bool?) -> Void
        var onExtractedTranslationText: @MainActor (String) -> Void
        var autoThemeColorEnabled = true
        var lastDesktopMode = false
        var lastDarkWebMode = false
        var lastCommandToken = 0
        private var observations: [NSKeyValueObservation] = []

        init(
            onStateChange: @escaping @MainActor (WebViewStateSnapshot) -> Void,
            onThemeColorSampled: @escaping @MainActor (Color?, Bool?) -> Void,
            onExtractedTranslationText: @escaping @MainActor (String) -> Void
        ) {
            self.onStateChange = onStateChange
            self.onThemeColorSampled = onThemeColorSampled
            self.onExtractedTranslationText = onExtractedTranslationText
        }

        private func emitState(from wv: WKWebView) {
            onStateChange(WebViewStateSnapshot(
                url: wv.url,
                title: wv.title,
                isLoading: wv.isLoading,
                estimatedProgress: wv.estimatedProgress,
                canGoBack: wv.canGoBack,
                canGoForward: wv.canGoForward,
                hasOnlySecureContent: wv.hasOnlySecureContent
            ))
        }

        func attachObservers(to webView: WKWebView) {
            observations.removeAll()
            let keyPaths: [PartialKeyPath<WKWebView>] = [
                \.url, \.title, \.isLoading, \.estimatedProgress, \.canGoBack, \.canGoForward, \.hasOnlySecureContent
            ]
            _ = keyPaths
            observations.append(webView.observe(\.url, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor [weak self, weak wv] in
                    guard let self, let wv else { return }
                    self.emitState(from: wv)
                }
            })
            observations.append(webView.observe(\.title, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor [weak self, weak wv] in
                    guard let self, let wv else { return }
                    self.emitState(from: wv)
                }
            })
            observations.append(webView.observe(\.isLoading, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor [weak self, weak wv] in
                    guard let self, let wv else { return }
                    self.emitState(from: wv)
                }
            })
            observations.append(webView.observe(\.estimatedProgress, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor [weak self, weak wv] in
                    guard let self, let wv else { return }
                    self.emitState(from: wv)
                }
            })
            observations.append(webView.observe(\.canGoBack, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor [weak self, weak wv] in
                    guard let self, let wv else { return }
                    self.emitState(from: wv)
                }
            })
            observations.append(webView.observe(\.canGoForward, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor [weak self, weak wv] in
                    guard let self, let wv else { return }
                    self.emitState(from: wv)
                }
            })
            observations.append(webView.observe(\.hasOnlySecureContent, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor [weak self, weak wv] in
                    guard let self, let wv else { return }
                    self.emitState(from: wv)
                }
            })
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            emitState(from: webView)
            if lastDarkWebMode {
                applyDarkWebMode(true, to: webView)
            }
            if autoThemeColorEnabled {
                sampleThemeColor(from: webView)
            }
        }

        func applyDarkWebMode(_ enabled: Bool, to webView: WKWebView) {
            let js: String
            if enabled {
                js = """
                (function() {
                    var id = 'c001-dark-web-style';
                    if (document.getElementById(id)) return;
                    var s = document.createElement('style');
                    s.id = id;
                    s.textContent = ':root { color-scheme: dark !important; } html { filter: invert(0.92) hue-rotate(180deg) !important; background: #111 !important; } img, video, picture, canvas, svg { filter: invert(1) hue-rotate(180deg) !important; }';
                    (document.head || document.documentElement).appendChild(s);
                })();
                """
            } else {
                js = """
                (function() {
                    var s = document.getElementById('c001-dark-web-style');
                    if (s) s.remove();
                })();
                """
            }
            webView.evaluateJavaScript(js, completionHandler: nil)
        }

        func extractPageText(from webView: WKWebView) {
            let js = "document.body ? (document.body.innerText || '') : ''"
            webView.evaluateJavaScript(js) { [weak self] result, _ in
                Task { @MainActor [weak self] in
                    self?.onExtractedTranslationText((result as? String) ?? "")
                }
            }
        }

        private func sampleThemeColor(from webView: WKWebView) {
            let js = """
            (function() {
                var metas = document.querySelectorAll('meta[name="theme-color"]');
                for (var i = 0; i < metas.length; i++) {
                    var c = (metas[i].getAttribute('content') || '').trim();
                    if (c) return c;
                }
                function isVisible(bg) {
                    if (!bg || bg === 'transparent' || bg === 'rgba(0, 0, 0, 0)') return false;
                    var m = bg.match(/rgba\\(\\s*\\d+\\s*,\\s*\\d+\\s*,\\s*\\d+\\s*,\\s*([\\d.]+)\\s*\\)/i);
                    if (m && parseFloat(m[1]) < 0.08) return false;
                    return true;
                }
                var topEl = document.elementFromPoint(Math.floor(window.innerWidth / 2), 8);
                while (topEl) {
                    var bg = window.getComputedStyle(topEl).backgroundColor;
                    if (isVisible(bg)) return bg;
                    topEl = topEl.parentElement;
                }
                if (document.body) {
                    var bodyBg = window.getComputedStyle(document.body).backgroundColor;
                    if (isVisible(bodyBg)) return bodyBg;
                }
                var htmlBg = window.getComputedStyle(document.documentElement).backgroundColor;
                if (isVisible(htmlBg)) return htmlBg;
                return '';
            })();
            """
            webView.evaluateJavaScript(js) { [weak self] result, _ in
                Task { @MainActor [weak self] in
                    guard let self, self.autoThemeColorEnabled else { return }
                    guard let raw = result as? String, !raw.isEmpty,
                          let parsed = Self.parseCSSColor(raw) else {
                        self.onThemeColorSampled(nil, nil)
                        return
                    }
                    self.onThemeColorSampled(Color(uiColor: parsed.color), parsed.isDark)
                }
            }
        }

        private static func parseCSSColor(_ raw: String) -> (color: UIColor, isDark: Bool)? {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if trimmed.hasPrefix("#") {
                let hex = String(trimmed.dropFirst())
                var rgb: UInt64 = 0
                guard Scanner(string: hex).scanHexInt64(&rgb) else { return nil }
                let r, g, b: CGFloat
                if hex.count == 6 {
                    r = CGFloat((rgb >> 16) & 0xFF) / 255.0
                    g = CGFloat((rgb >> 8) & 0xFF) / 255.0
                    b = CGFloat(rgb & 0xFF) / 255.0
                } else if hex.count == 3 {
                    r = CGFloat(((rgb >> 8) & 0xF) * 17) / 255.0
                    g = CGFloat(((rgb >> 4) & 0xF) * 17) / 255.0
                    b = CGFloat((rgb & 0xF) * 17) / 255.0
                } else {
                    return nil
                }
                let luminance = 0.299 * r + 0.587 * g + 0.114 * b
                return (UIColor(red: r, green: g, blue: b, alpha: 1), luminance < 0.52)
            }
            if trimmed.hasPrefix("rgb") {
                let inside = trimmed
                    .replacingOccurrences(of: "rgba(", with: "")
                    .replacingOccurrences(of: "rgb(", with: "")
                    .replacingOccurrences(of: ")", with: "")
                let parts = inside.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                guard parts.count >= 3 else { return nil }
                let r = CGFloat(max(0, min(255, parts[0]))) / 255.0
                let g = CGFloat(max(0, min(255, parts[1]))) / 255.0
                let b = CGFloat(max(0, min(255, parts[2]))) / 255.0
                let a = parts.count >= 4 ? CGFloat(max(0, min(1, parts[3]))) : 1.0
                guard a > 0.05 else { return nil }
                let luminance = 0.299 * r + 0.587 * g + 0.114 * b
                return (UIColor(red: r, green: g, blue: b, alpha: a), luminance < 0.52)
            }
            return nil
        }
    }
}
