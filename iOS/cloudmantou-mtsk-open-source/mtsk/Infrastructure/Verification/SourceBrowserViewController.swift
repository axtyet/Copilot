//
//  SourceBrowserViewController.swift
//  mtsk
//
//  对齐 Android WebViewActivity + WebViewModel
//  内置 WKWebView 浏览器，支持：
//  - 确定按钮：保存验证结果（refetch/outerHTML）并回传给 JS
//  - 取消按钮：取消操作
//  - 禁用/删除书源菜单（对标 Android menu_disable_source / menu_delete_source）
//  - Cloudflare Challenge 自动检测（对标 Android _cf_chl_opt 检测）
//

import Foundation
#if canImport(UIKit)
import UIKit
#endif
#if canImport(WebKit)
import WebKit
#endif

/// 源浏览器 HTTP 请求结果（避免跨文件引用 JSRuntime 内部类型）
struct SourceBrowserHTTPResult {
    let body: String
    let headers: [String: String]
    let statusCode: Int?
    let finalURL: String?
}

/// 源浏览器结果回调类型 —— 对应 Android saveVerificationResult / checkResult
typealias SourceBrowserCompletion = (_ result: String?, _ action: SourceBrowserAction) -> Void

/// 源浏览器用户操作
enum SourceBrowserAction: Sendable {
    case confirm          // 用户点击"确定"，完成验证
    case cancel           // 用户点击"取消"
    case disableSource    // 禁用当前书源
    case deleteSource     // 删除当前书源
}

#if canImport(UIKit) && canImport(WebKit)

/// 内置源浏览器视图控制器 —— 对齐 Android WebViewActivity
///
/// 完整闭环流程：
/// ```
/// JS 调用 startBrowserAwait → 弹出此 VC (WKWebView)
///   → 用户在浏览器中完成验证操作（登录、过验证码等）
///   → 点击"确定" → refetch=true → 用 cookie 重新请求 URL → setResult
///                → refetch=false → 取当前页 outerHTML → setResult
///   → SourceVerificationHelp.setResult() + unpark()
///   → JS 线程唤醒 → 返回 StrResponse(url, body) 给 JS
/// ```
final class SourceBrowserViewController: UIViewController {

    private let url: String
    private let titleText: String
    private let sourceKey: String?
    private let sourceName: String?
    private let verificationEnable: Bool
    private let refetchAfterSuccess: Bool
    private let initialHTML: String?
    private let initialJavaScript: String?
    private let presentationOptions: SourceBrowserOptions
    private var browserTransition: SourceBrowserTransition?
    private let completion: SourceBrowserCompletion
    private let httpHandler: ((String) -> SourceBrowserHTTPResult)?

    private var webView: WKWebView!
    private var toolBar: UIToolbar!
    private var toolBarHeight: NSLayoutConstraint?
    private var isCommentPage = false
    private var originalLeftItem: UIBarButtonItem?
    private var originalRightItem: UIBarButtonItem?
    private var originalStandardAppearance: UINavigationBarAppearance?
    private var originalScrollEdgeAppearance: UINavigationBarAppearance?
    private var supportsCommentAppearance: Bool {
        !verificationEnable && SourceCommentPageAppearance.supports(url: url, sourceKey: sourceKey)
    }
    private var isCloudflareChallenge = false
    private var didRunInitialJavaScript = false
    private var isFinishing = false
    private var hasCompleted = false

    /// 对标 Android WebViewModel
    init(
        url: String,
        title: String,
        sourceKey: String? = nil,
        sourceName: String? = nil,
        verificationEnable: Bool = false,
        refetchAfterSuccess: Bool = true,
        initialHTML: String? = nil,
        initialJavaScript: String? = nil,
        presentationOptions: SourceBrowserOptions = SourceBrowserOptions(),
        httpHandler: @escaping (String) -> SourceBrowserHTTPResult,
        completion: @escaping SourceBrowserCompletion
    ) {
        self.url = url
        self.titleText = title.isEmpty ? url : title
        self.sourceKey = sourceKey
        self.sourceName = sourceName
        self.verificationEnable = verificationEnable
        self.refetchAfterSuccess = refetchAfterSuccess
        self.initialHTML = initialHTML
        self.initialJavaScript = initialJavaScript
        self.presentationOptions = !verificationEnable && !presentationOptions.isCustom
            && SourceCommentPageAppearance.isAggregateComment(url: url, sourceKey: sourceKey)
            ? .commentSheet : presentationOptions
        self.httpHandler = httpHandler
        self.completion = completion
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "legado")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        view.backgroundColor = .systemBackground
        setupToolbar()
        setupWebView()
        if !verificationEnable, SourceCommentPageAppearance.isAggregateComment(url: url, sourceKey: sourceKey) {
            setCommentAppearance(true)
        }
        loadURL()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        navigationController?.presentationController?.delegate = self
    }

    override var preferredStatusBarStyle: UIStatusBarStyle {
        .default
    }

    func present(from presenter: UIViewController) {
        let navigation = UINavigationController(rootViewController: self)
        navigation.isModalInPresentation = !presentationOptions.isHideable
        if presentationOptions.isCustom {
            let transition = SourceBrowserTransition(options: presentationOptions) { [weak self] in self?.cancelTapped() }
            browserTransition = transition
            navigation.modalPresentationStyle = .custom
            navigation.transitioningDelegate = transition
        } else {
            navigation.modalPresentationStyle = .pageSheet
        }
        presenter.present(navigation, animated: true)
    }

    // MARK: - 工具栏（对标 Android WebViewActivity menu）

    private func setupToolbar() {
        navigationItem.title = titleText

        // 右侧按钮组
        let confirmItem = UIBarButtonItem(
            title: "确定",
            style: .done,
            target: self,
            action: #selector(confirmTapped)
        )
        confirmItem.tintColor = .systemBlue

        navigationItem.rightBarButtonItem = confirmItem

        // 左侧关闭按钮
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .close,
            target: self,
            action: #selector(cancelTapped)
        )

        // 底部工具栏
        toolBar = UIToolbar()
        view.addSubview(toolBar)
        toolBar.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            toolBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            toolBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            toolBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            makeToolbarHeightConstraint()
        ])

        let flexSpace = UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)

        // 复制 URL
        let copyURLItem = UIBarButtonItem(
            image: UIImage(systemName: "doc.on.doc"),
            style: .plain,
            target: self,
            action: #selector(copyCurrentURL)
        )
        copyURLItem.accessibilityLabel = "复制链接"

        // 外部打开
        let openInBrowserItem = UIBarButtonItem(
            image: UIImage(systemName: "safari"),
            style: .plain,
            target: self,
            action: #selector(openInExternalBrowser)
        )
        openInBrowserItem.accessibilityLabel = "外部打开"

        // 全屏切换
        let fullscreenItem = UIBarButtonItem(
            image: UIImage(systemName: "arrow.up.left.and.arrow.down.right"),
            style: .plain,
            target: self,
            action: #selector(toggleFullScreen)
        )
        fullscreenItem.accessibilityLabel = "全屏"

        let backItem = UIBarButtonItem(image: UIImage(systemName: "chevron.left"), style: .plain,
                                      target: self, action: #selector(goBack))
        backItem.accessibilityLabel = "后退"
        let forwardItem = UIBarButtonItem(image: UIImage(systemName: "chevron.right"), style: .plain,
                                         target: self, action: #selector(goForward))
        forwardItem.accessibilityLabel = "前进"
        let reloadItem = UIBarButtonItem(barButtonSystemItem: .refresh, target: self, action: #selector(reload))
        var items = [backItem, forwardItem, reloadItem, flexSpace, copyURLItem, openInBrowserItem, fullscreenItem]

        // 如果有书源信息，添加禁用/删除选项
        if sourceKey != nil {
            let disableItem = UIBarButtonItem(
                image: UIImage(systemName: "pause.circle"),
                style: .plain,
                target: self,
                action: #selector(disableSourceTapped)
            )
            disableItem.accessibilityLabel = "禁用书源"
            items.append(disableItem)

            let deleteItem = UIBarButtonItem(
                image: UIImage(systemName: "trash"),
                style: .plain,
                target: self,
                action: #selector(deleteSourceTapped)
            )
            deleteItem.tintColor = .systemRed
            deleteItem.accessibilityLabel = "删除书源"
            items.append(deleteItem)
        }

        toolBar.items = items
    }

    private func makeToolbarHeightConstraint() -> NSLayoutConstraint {
        let constraint = toolBar.heightAnchor.constraint(equalToConstant: 44)
        toolBarHeight = constraint
        return constraint
    }

    private func setCommentAppearance(_ enabled: Bool) {
        guard enabled != isCommentPage else { return }
        isCommentPage = enabled
        if enabled {
            originalLeftItem = navigationItem.leftBarButtonItem
            originalRightItem = navigationItem.rightBarButtonItem
            originalStandardAppearance = navigationItem.standardAppearance
            originalScrollEdgeAppearance = navigationItem.scrollEdgeAppearance
            let appearance = UINavigationBarAppearance()
            appearance.configureWithOpaqueBackground()
            appearance.backgroundColor = .systemBackground
            appearance.shadowColor = .clear
            appearance.titleTextAttributes = [.foregroundColor: UIColor.label,
                .font: UIFont.systemFont(ofSize: 17, weight: .semibold)]
            navigationItem.standardAppearance = appearance
            navigationItem.scrollEdgeAppearance = appearance
            let aggregate = SourceCommentPageAppearance.isAggregateComment(url: url, sourceKey: sourceKey)
            navigationItem.title = aggregate
                ? SourceCommentPageAppearance.defaultTitle(for: url, providedTitle: titleText)
                : "评论"
            let close = UIBarButtonItem(image: UIImage(systemName: "chevron.down"), style: .plain,
                target: self, action: #selector(cancelTapped))
            close.accessibilityLabel = "关闭评论"
            close.tintColor = .label
            navigationItem.leftBarButtonItem = close
            var actions = [
                UIAction(title: "刷新评论", image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in self?.reload() }
            ]
            if !aggregate {
                actions.insert(UIAction(title: "搜索评论", image: UIImage(systemName: "magnifyingglass")) { [weak self] _ in self?.activateCommentControl("btnToggleSearch") }, at: 0)
                actions.insert(UIAction(title: "定位段落", image: UIImage(systemName: "text.alignleft")) { [weak self] _ in self?.activateCommentControl("btnAnchor") }, at: 1)
            }
            let more = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: UIMenu(children: actions))
            more.accessibilityLabel = "评论选项"
            more.tintColor = .label
            navigationItem.rightBarButtonItem = more
            updateCommentTheme()
        } else {
            navigationItem.leftBarButtonItem = originalLeftItem
            navigationItem.rightBarButtonItem = originalRightItem
            navigationItem.title = titleText
            navigationItem.standardAppearance = originalStandardAppearance
            navigationItem.scrollEdgeAppearance = originalScrollEdgeAppearance
        }
        toolBar.isHidden = enabled
        toolBarHeight?.constant = enabled ? 0 : 44
        view.setNeedsLayout()
    }

    private func activateCommentControl(_ identifier: String) {
        guard isCommentPage else { return }
        // Identifiers are fixed host controls, never supplied by page content.
        webView.evaluateJavaScript("document.getElementById('\(identifier)')?.click()", completionHandler: nil)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard isCommentPage, previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle else { return }
        updateCommentTheme()
    }

    private func updateCommentTheme() {
        let theme = traitCollection.userInterfaceStyle == .dark ? "dark" : "light"
        webView.evaluateJavaScript("document.documentElement.dataset.theme='\(theme)'", completionHandler: nil)
    }

    // MARK: - WebView 设置

    private func setupWebView() {
        let config = WKWebViewConfiguration()
        // 本书源自己的网站数据存储；没有书源时是一次性的 nonPersistent。
        config.websiteDataStore = SourceWebsiteDataStoreProvider.shared.dataStore(forSourceKey: sourceKey)
        if supportsCommentAppearance {
            // 页面自带白底，深色样式要到 atDocumentEnd 才注入，中间会闪一帧白屏：
            // 文档开头先铺上与评论样式一致的底色，并补视口声明避免按桌面宽度缩得过小。
            let dark = traitCollection.userInterfaceStyle == .dark
            let background = dark ? "#1c1c1e" : "#ffffff"
            let early = """
            (function() {
              var style = document.createElement('style');
              style.textContent = 'html,body{background:\(background) !important;color-scheme:\(dark ? "dark" : "light")}';
              document.documentElement.appendChild(style);
              document.addEventListener('DOMContentLoaded', function() {
                if (!document.querySelector('meta[name=viewport]')) {
                  var m = document.createElement('meta'); m.name = 'viewport';
                  m.content = 'width=device-width, initial-scale=1';
                  document.head.appendChild(m);
                }
              });
            })();
            """
            config.userContentController.addUserScript(WKUserScript(
                source: early, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            config.userContentController.addUserScript(WKUserScript(
                source: SourceCommentPageAppearance.script(
                    isDark: traitCollection.userInterfaceStyle == .dark,
                    pageURL: url,
                    sourceKey: sourceKey,
                    title: SourceCommentPageAppearance.defaultTitle(for: url, providedTitle: titleText)
                ),
                injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        if let scale = presentationOptions.initialScale {
            let viewport = "var m=document.querySelector('meta[name=viewport]');if(!m){m=document.createElement('meta');m.name='viewport';document.head.appendChild(m);}m.content='width=device-width,initial-scale=\(scale)';"
            config.userContentController.addUserScript(WKUserScript(source: viewport, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        let bridgeScript = """
        (function() {
          var methods = ["toast", "longToast", "copyText", "openUrl", "open", "showPhoto", "startBrowser", "startBrowserDp", "showReadingBrowser", "refreshExplore", "refreshBookInfo", "refreshBookToc", "refreshContent"];
          window.java = window.java || {};
          function call(name, args) {
            try {
              window.webkit.messageHandlers.legado.postMessage({method: name, args: Array.prototype.slice.call(args || [])});
            } catch (_) {}
          }
          methods.forEach(function(name) {
            window.java[name] = function() { call(name, arguments); };
          });
        })();
        """
        config.userContentController.addUserScript(
            WKUserScript(source: bridgeScript, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        )
        webView = WKWebView(frame: .zero, configuration: config)
        if let userAgent = presentationOptions.userAgent {
            webView.customUserAgent = userAgent
        }
        // 页面加载前不要露出 WebKit 默认的白底。
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        webView.scrollView.backgroundColor = .systemBackground
        if #available(iOS 15.0, *) { webView.underPageBackgroundColor = .systemBackground }
        webView.navigationDelegate = self
        webView.uiDelegate = self
        config.userContentController.add(WeakSourceBrowserMessageHandler(self), name: "legado")
        view.addSubview(webView)
        webView.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: toolBar.topAnchor)
        ])
    }

    private func loadURL() {
        if let initialHTML, !initialHTML.isEmpty {
            let baseURL = URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines))
            webView.loadHTMLString(initialHTML, baseURL: baseURL)
            return
        }
        // Aggregate sources return locally generated setting dialogs through
        // startBrowserAwait(data:text/html;base64,..., false). Load the decoded
        // document directly; confirm still returns the edited DOM outerHTML.
        if url.lowercased().hasPrefix("data:text/html") {
            guard let comma = url.firstIndex(of: ",") else {
                showLoadError("本地网页格式无效")
                return
            }
            let metadata = url[..<comma].lowercased()
            let payload = String(url[url.index(after: comma)...])
            let decoded = payload.removingPercentEncoding ?? payload
            let data = metadata.split(separator: ";").contains("base64")
                ? Data(base64Encoded: decoded, options: .ignoreUnknownCharacters) : decoded.data(using: .utf8)
            guard let data, let html = String(data: data, encoding: .utf8) else {
                showLoadError("本地网页内容无法解码")
                return
            }
            webView.loadHTMLString(html, baseURL: nil)
            return
        }
        guard let requestURL = URL(string: url) else {
            showLoadError("无效 URL")
            return
        }
        var request = URLRequest(url: requestURL)
        request.timeoutInterval = 30
        // 恢复原生请求保存的本站会话，再加载网页登录页。
        let cookies = CookieManager.shared.jar(forSourceKey: sourceKey).httpCookies(for: requestURL)
        let group = DispatchGroup()
        for cookie in cookies {
            group.enter()
            webView.configuration.websiteDataStore.httpCookieStore.setCookie(cookie) { group.leave() }
        }
        group.notify(queue: .main) { [weak self] in self?.webView.load(request) }
    }

    // MARK: - 验证结果保存（对标 Android WebViewModel.saveVerificationResult）

    /// 核心方法：保存验证结果
    /// - refetch=true（默认）：使用当前 WebView 的 cookie 重新发起 HTTP GET 请求原始 URL
    /// - refetch=false：取当前页面 outerHTML 作为返回内容
    private func saveVerificationResult() {
        guard !isFinishing, !hasCompleted else { return }
        isFinishing = true
        navigationItem.rightBarButtonItem?.isEnabled = false
        // SPA 登录不会触发 didFinish；确认时必须再采集一次，并等待写回完成。
        syncCookiesToSourceStore(for: webView.url ?? URL(string: url)) { [weak self] in
            guard let self else { return }
            guard self.verificationEnable else {
                self.finish(result: nil, action: .confirm)
                return
            }
            if self.refetchAfterSuccess {
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    guard let self else { return }
                    let response = self.httpHandler?(self.url)
                    let result = response?.body ?? ""
                    DispatchQueue.main.async { self.finish(result: result, action: .confirm) }
                }
            } else {
                self.webView.evaluateJavaScript("document.documentElement.outerHTML") { [weak self] value, _ in
                    self?.finish(result: value as? String ?? "", action: .confirm)
                }
            }
        }
    }

    private func finish(result: String?, action: SourceBrowserAction, afterDismiss: (() -> Void)? = nil) {
        guard !hasCompleted else { return }
        hasCompleted = true
        if presentingViewController != nil {
            dismiss(animated: true) { [completion] in
                completion(result, action)
                afterDismiss?()
            }
        } else {
            completion(result, action)
            afterDismiss?()
        }
    }

    // MARK: - Cloudflare Challenge 自动检测（对标 Android onPageFinished）

    private func detectCloudflareChallenge() {
        let js = "!!window._cf_chl_opt"
        webView.evaluateJavaScript(js) { [weak self] value, error in
            guard let self else { return }
            if let isCF = value as? Bool, isCF {
                if !self.isCloudflareChallenge {
                    self.isCloudflareChallenge = true
                    self.emitLog("[sourceBrowser] 检测到 Cloudflare Challenge")
                }
            } else if self.isCloudflareChallenge && self.verificationEnable {
                self.emitLog("[sourceBrowser] Cloudflare Challenge 完成，自动保存结果")
                self.saveVerificationResult()
            }
        }
    }

    // MARK: - 按钮交互

    /// 确定 —— 对标 Android menu_ok
    @objc private func confirmTapped() {
        saveVerificationResult()
    }

    /// 宿主任务取消或超时时由协调器调用，安全收起未完成的验证弹窗并同步已产生的 Cookie。
    func dismissForHostCancellation() {
        cancelTapped()
    }

    @objc private func cancelTapped() {
        guard !isFinishing, !hasCompleted else { return }
        isFinishing = true
        guard isViewLoaded, let webView else {
            finish(result: nil, action: .cancel)
            return
        }
        syncCookiesToSourceStore(for: webView.url ?? URL(string: url)) { [weak self] in
            self?.finish(result: nil, action: .cancel)
        }
    }

    @objc private func goBack() { if webView.canGoBack { webView.goBack() } }
    @objc private func goForward() { if webView.canGoForward { webView.goForward() } }
    @objc private func reload() { webView.reload() }

    /// 复制当前 URL —— 对标 Android menu_copy_url
    @objc private func copyCurrentURL() {
        if let currentURL = webView.url?.absoluteString {
            UIPasteboard.general.string = currentURL
            showToast("已复制链接")
        }
    }

    /// 在外部浏览器打开 —— 对标 Android menu_open_in_browser
    @objc private func openInExternalBrowser() {
        if let currentURL = webView.url {
            UIApplication.shared.open(currentURL)
        }
    }

    /// 全屏切换 —— 对标 Android toggleFullScreen
    @objc private func toggleFullScreen() {
        navigationController?.isNavigationBarHidden.toggle()
        toolBar.isHidden = navigationController?.isNavigationBarHidden == true
    }

    /// 禁用书源 —— 对标 Android menu_disable_source
    @objc private func disableSourceTapped() {
        finish(result: nil, action: .disableSource)
    }

    /// 删除书源 —— 对标 Android menu_delete_source
    @objc private func deleteSourceTapped() {
        let alert = UIAlertController(
            title: "确认删除",
            message: "确定要删除「\(sourceName ?? "此书源")」吗？\n此操作不可撤销。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "删除", style: .destructive) { [weak self] _ in
            self?.finish(result: nil, action: .deleteSource)
        })
        present(alert, animated: true)
    }

    // MARK: - 辅助

    private func showLoadError(_ message: String) {
        let label = UILabel()
        label.text = "加载失败: \(message)"
        label.textColor = .secondaryLabel
        label.textAlignment = .center
        label.numberOfLines = 0
        webView.addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: webView.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: webView.centerYAnchor)
        ])
    }

    private func showToast(_ message: String) {
        let toast = UIView()
        toast.backgroundColor = UIColor.black.withAlphaComponent(0.75)
        toast.layer.cornerRadius = 8
        toast.clipsToBounds = true

        let label = UILabel()
        label.text = message
        label.textColor = .white
        label.font = .systemFont(ofSize: 13)
        label.textAlignment = .center
        toast.addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(toast)
        toast.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            toast.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toast.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -40),
            label.leadingAnchor.constraint(equalTo: toast.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: toast.trailingAnchor, constant: -12),
            label.topAnchor.constraint(equalTo: toast.topAnchor, constant: 6),
            label.bottomAnchor.constraint(equalTo: toast.bottomAnchor, constant: -6)
        ])

        toast.alpha = 0
        UIView.animate(withDuration: 0.2) { toast.alpha = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            UIView.animate(withDuration: 0.2) {
                toast.alpha = 0
            } completion: { _ in
                toast.removeFromSuperview()
            }
        }
    }

    private func emitLog(_ message: String) {
        #if DEBUG
        print("[SourceBrowserVC] \(message)")
        #endif
    }
}

// MARK: - WKNavigationDelegate（对标 Android WebViewClient）

extension SourceBrowserViewController: WKNavigationDelegate {

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        setCommentAppearance(false)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // 对标 Android onPageFinished:
        // 1. Cookie 同步
        if let pageURL = webView.url {
            emitLog("[sourceBrowser] 页面加载完成 host=\(pageURL.host ?? "local")")
            syncCookiesToSourceStore(for: pageURL)
        }

        // 2. 更新标题
        if !isCommentPage, let pageTitle = webView.title,
           !pageTitle.isEmpty,
           pageTitle != url,
           pageTitle != webView.url?.absoluteString {
            navigationItem.title = pageTitle
        }

        if !didRunInitialJavaScript,
           let initialJavaScript,
           !initialJavaScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            didRunInitialJavaScript = true
            webView.evaluateJavaScript(initialJavaScript) { [weak self] _, error in
                if let error {
                    self?.emitLog("[sourceBrowser] 注入脚本执行失败: \(error.localizedDescription)")
                }
            }
        }

        // 3. Cloudflare Challenge 自动检测（对标 Android）
        detectCloudflareChallenge()
    }

    /// Android WebViewActivity 在每次页面完成后都会把当前站点 Cookie
    /// 写回 CookieStore。startBrowser（非 await 验证）没有确认回调，必须
    /// 在这里同步，否则用户完成登录后返回阅读器仍然没有登录态。
    private func syncCookiesToSourceStore(for pageURL: URL?, completion: @escaping () -> Void = {}) {
        guard let sourceKey, let pageURL, let host = pageURL.host, isViewLoaded, let webView else {
            completion()
            return
        }
        webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
            let matchingCookies = cookies.filter { cookie in
                let domain = cookie.domain
                    .trimmingCharacters(in: CharacterSet(charactersIn: "."))
                    .lowercased()
                let matches = host.lowercased() == domain || host.lowercased().hasSuffix(".\(domain)")
                return matches && (cookie.expiresDate.map { $0 > Date() } ?? true)
            }
            if !matchingCookies.isEmpty {
                CookieManager.shared.jar(forSourceKey: sourceKey).storeCookies(matchingCookies, for: pageURL)
                CookieManager.shared.recordCookieHost(host, writtenBy: sourceKey)
            }
            completion()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        emitLog("[sourceBrowser] 导航失败: \(error.localizedDescription)")
        showLoadError(error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        emitLog("[sourceBrowser] 导航初始失败: \(error.localizedDescription)")
        showLoadError(error.localizedDescription)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .allow }

        switch url.scheme?.lowercased() {
        case "http", "https":
            if navigationAction.navigationType == .linkActivated,
               SourceImportLinkParser.isDirectSourceFileURL(url) {
                presentDirectSourceImportAlert(url)
                return .cancel
            }
            return .allow
        case "legado", "yuedu", "xiangse", "xsreader", "mtsk":
            // 对标 Android shouldOverrideUrlLoading 中的 legado:// yuedu:// 以及香色一键导入协议
            handleLegadoScheme(url)
            return .cancel
        default:
            if let scheme = url.scheme,
               ["tel", "mailto", "sms"].contains(scheme) {
                UIApplication.shared.open(url, options: [:], completionHandler: nil)
                return .cancel
            }
            return .allow
        }
    }

    private func presentDirectSourceImportAlert(_ url: URL) {
        let alert = UIAlertController(
            title: "一键导入书源",
            message: "检测到书源链接（\(url.lastPathComponent)），是否立即导入到书源管理？",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "导入", style: .default) { [weak self] _ in
            self?.forwardSourceImportDeepLink(url)
        })
        present(alert, animated: true)
    }

    private func forwardSourceImportDeepLink(_ url: URL) {
        guard !isFinishing, !hasCompleted else { return }
        isFinishing = true
        finish(result: nil, action: .cancel) {
            Task { @MainActor in
                NotificationCenter.default.post(name: .mtskOpenAppDeepLink, object: url)
            }
        }
    }

    private func handleLegadoScheme(_ url: URL) {
        if VoicePackImportParser.isSupportedVoicePackDeepLink(url) {
            emitLog("[sourceBrowser] 触发语音包导入协议: \(url.absoluteString)")
            guard !isFinishing, !hasCompleted else { return }
            isFinishing = true
            finish(result: nil, action: .cancel) {
                Task { @MainActor in
                    await VoicePackImportCoordinator.shared.importFromDeepLink(url)
                }
            }
            return
        }
        if SourceImportLinkParser.isSupportedDeepLink(url) {
            emitLog("[sourceBrowser] 触发书源一键导入协议: \(url.absoluteString)")
            let alert = UIAlertController(
                title: "一键导入书源",
                message: "检测到书源导入链接，是否立即下载并预览导入？",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            alert.addAction(UIAlertAction(title: "立即导入", style: .default) { [weak self] _ in
                self?.forwardSourceImportDeepLink(url)
            })
            present(alert, animated: true)
            return
        }
        // 兜底：其他未识别的 legado/yuedu 协议仍复制并交给系统
        emitLog("[sourceBrowser] 收到外部协议: \(url.absoluteString)")
        UIPasteboard.general.string = url.absoluteString
        let alert = UIAlertController(
            title: "检测到外部导入链接",
            message: "已复制链接。可以尝试交给系统打开，或回到书源管理页粘贴导入。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "打开链接", style: .default) { _ in
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        })
        present(alert, animated: true)
    }

    private func handleBridgeMessage(_ body: Any) {
        guard let payload = body as? [String: Any],
              let method = payload["method"] as? String,
              let args = payload["args"] as? [Any] else {
            return
        }
        func string(_ index: Int) -> String {
            guard index < args.count else { return "" }
            return String(describing: args[index])
        }
        switch method {
        case "copyText":
            UIPasteboard.general.string = string(0)
            showToast("已复制")
        case "toast", "longToast":
            showToast(string(0))
        case "openUrl", "showPhoto", "startBrowser", "startBrowserDp", "showReadingBrowser":
            openBridgeURL(string(0))
        case "open":
            openBridgeURL(args.count > 1 ? string(1) : string(0))
        case "refreshExplore", "refreshBookInfo", "refreshBookToc", "refreshContent":
            emitLog("[sourceBrowser] JS 请求刷新: \(method)")
        default:
            emitLog("[sourceBrowser] 未处理的 JS bridge: \(method)")
        }
    }

    private func openBridgeURL(_ rawURL: String) {
        guard let url = URL(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              ["http", "https", "legado", "yuedu", "xiangse", "xsreader", "mtsk"].contains(scheme) else {
            return
        }
        if scheme != "http" && scheme != "https" {
            handleLegadoScheme(url)
        } else {
            webView.load(URLRequest(url: url))
        }
    }
}

// MARK: - WKUIDelegate

extension SourceBrowserViewController: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let alert = UIAlertController(title: webView.title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in completionHandler() })
        present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = UIAlertController(title: webView.title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in completionHandler(true) })
        present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        let alert = UIAlertController(title: webView.title, message: prompt, preferredStyle: .alert)
        alert.addTextField { $0.text = defaultText }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in
            completionHandler(alert.textFields?.first?.text)
        })
        present(alert, animated: true)
    }
}

extension SourceBrowserViewController: UIAdaptivePresentationControllerDelegate {
    func presentationControllerShouldDismiss(_ presentationController: UIPresentationController) -> Bool {
        !isFinishing && presentationOptions.isHideable
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        guard !hasCompleted else { return }
        hasCompleted = true
        syncCookiesToSourceStore(for: webView.url ?? URL(string: url)) { [completion] in
            completion(nil, .cancel)
        }
    }
}

private final class WeakSourceBrowserMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var target: SourceBrowserViewController?

    init(_ target: SourceBrowserViewController) { self.target = target }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

extension SourceBrowserViewController: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "legado" else { return }
        if let payload = message.body as? [String: Any], let method = payload["method"] as? String,
           method == "commentAppearanceReady" || method == "commentAppearanceTitle" {
            guard supportsCommentAppearance, message.frameInfo.isMainFrame,
                  let pageURL = message.frameInfo.request.url,
                  let originalURL = URL(string: url),
                  SourceCommentPageAppearance.supports(url: pageURL.absoluteString, sourceKey: sourceKey),
                  pageURL.scheme == originalURL.scheme, pageURL.host == originalURL.host,
                  pageURL.port == originalURL.port,
                  let args = payload["args"] as? [Any] else { return }
            if method == "commentAppearanceReady", let ready = args.first as? Bool {
                setCommentAppearance(ready)
            } else if isCommentPage, let title = args.first as? String, title.count <= 24 {
                navigationItem.title = title
            }
            return
        }
        handleBridgeMessage(message.body)
    }
}

#endif
