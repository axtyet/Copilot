import Foundation
import Observation

@MainActor
@Observable
final class CaptchaVerificationService {
    private var webView: CaptchaWebView?
    private var isInitialized = false
    private var isDisposed = false
    private var pageUrl = ""
    private var outcomeClaimed = false
    private var finalizeTask: Task<String, Never>?

    private(set) var captchaImageURL: Data?

    var onLog: ((String) -> Void)?

    private let cookies: PluginCookieStore

    init(cookies: PluginCookieStore = .shared) {
        self.cookies = cookies
    }

    private func ensureInitialized() {
        guard !isInitialized, !isDisposed else { return }
        let view = CaptchaWebView()
        view.onLog = { [weak self] message in
            self?.onLog?(message)
            KazumiLog.plugin.debug("\(message, privacy: .public)")
        }
        view.onCaptchaImageFound = { [weak self] src in
            guard let self else { return }
            KazumiLog.plugin.info("[CaptchaVerificationService] Captcha image found: \(src.prefix(64), privacy: .public)")
            if let comma = src.firstIndex(of: ","), src.hasPrefix("data:") {
                self.captchaImageURL = Foundation.Data(base64Encoded: String(src[src.index(after: comma)...]))
            }
        }
        view.initialize()
        webView = view
        isInitialized = true
        KazumiLog.plugin.info("[CaptchaVerificationService] WebView initialized")
    }

    private func listenForVerification(
        pluginName: String,
        state: CaptchaWebView,
        onVerified: @escaping (String) -> Void,
        logPrefix: String = "",
        onFinalizing: (() -> Void)? = nil
    ) {
        state.onCaptchaDisappeared = { [weak self] in
            guard let self, let view = self.webView else { return }
            guard !self.isDisposed else { return }
            view.onCaptchaDisappeared = nil
            onFinalizing?()
            Task { @MainActor in
                let html = await self.runFinalize(pluginName: pluginName, controller: view, logPrefix: logPrefix, harvestHtml: true)
                guard !self.isDisposed, self.claimOutcome() else { return }
                onVerified(html)
            }
        }
    }

    func loadForCaptcha(_ url: String, captchaXpath: String, inputXpath: String? = nil) async {
        pageUrl = url
        ensureInitialized()
        guard !isDisposed, let view = webView else { return }
        await view.loadPage(url, captchaXpath: captchaXpath, inputXpath: inputXpath)
        KazumiLog.plugin.info("[CaptchaVerificationService] Page loading: \(url, privacy: .public)")
    }

    func submitCaptcha(
        captchaCode: String,
        inputXpath: String,
        buttonXpath: String,
        pluginName: String,
        onVerified: @escaping (String) -> Void,
        onFinalizing: (() -> Void)? = nil
    ) async {
        guard let view = webView else {
            KazumiLog.plugin.warning("[CaptchaVerificationService] submitCaptcha called before init")
            return
        }
        KazumiLog.plugin.info("[CaptchaVerificationService] Submitting captcha code via interact")
        listenForVerification(
            pluginName: pluginName,
            state: view,
            onVerified: onVerified,
            onFinalizing: onFinalizing
        )
        await view.submitCaptcha(captchaCode: captchaCode, inputXpath: inputXpath, buttonXpath: buttonXpath)
    }

    func loadForButtonClick(
        url: String,
        buttonXpath: String,
        pluginName: String,
        onVerified: @escaping (String) -> Void
    ) async {
        pageUrl = url
        ensureInitialized()
        guard !isDisposed, let view = webView else { return }
        listenForVerification(pluginName: pluginName, state: view, onVerified: onVerified, logPrefix: "(type2) ")
        await view.loadPageForButtonClick(url, buttonXpath: buttonXpath)
        KazumiLog.plugin.info("[CaptchaVerificationService] (type2) Page loading for button click: \(url, privacy: .public)")
    }

    func loadForCustomScript(
        url: String,
        script: String,
        pluginName: String,
        onVerified: @escaping (String) -> Void
    ) async {
        pageUrl = url
        ensureInitialized()
        guard !isDisposed, let view = webView else { return }
        listenForVerification(pluginName: pluginName, state: view, onVerified: onVerified, logPrefix: "(type3) ")
        await view.loadPageForCustomScript(url, script: script)
        KazumiLog.plugin.info("[CaptchaVerificationService] (type3) Page loading for custom script: \(url, privacy: .public)")
    }

    func cancelAndSave(pluginName: String) async {
        _ = claimOutcome()
        guard let view = webView, !pageUrl.isEmpty else { return }
        view.onCaptchaDisappeared = nil
        _ = await runFinalize(pluginName: pluginName, controller: view, logPrefix: "on cancel ", harvestHtml: false)
    }

    private func claimOutcome() -> Bool {
        guard !outcomeClaimed else { return false }
        outcomeClaimed = true
        return true
    }

    private func runFinalize(
        pluginName: String,
        controller: CaptchaWebView,
        logPrefix: String,
        harvestHtml: Bool
    ) async -> String {
        if let finalizeTask {
            return await finalizeTask.value
        }
        let url = pageUrl
        let store = cookies
        let task = Task { () -> String in
            var html = ""
            if harvestHtml {
                html = await Self.waitForPageHtml(controller)
                KazumiLog.plugin.info(
                    "[CaptchaVerificationService] \(logPrefix, privacy: .public)Harvested page html length: \(html.count)"
                )
            }
            let cookieString = await controller.cookieString(pageUrl: url)
            let userAgent = await controller.userAgentString()
            KazumiLog.plugin.info(
                "[CaptchaVerificationService] \(logPrefix, privacy: .public)Captured cookies: \(cookieString.count) bytes"
            )
            if !cookieString.isEmpty {
                store.saveFromWebView(
                    pluginName: pluginName,
                    pageUrl: url,
                    cookieString: cookieString,
                    userAgent: userAgent
                )
                KazumiLog.plugin.info(
                    "[CaptchaVerificationService] \(logPrefix, privacy: .public)Cookies saved for plugin: \(pluginName, privacy: .public)"
                )
            }
            await controller.unloadPage()
            return html
        }
        finalizeTask = task
        return await task.value
    }

    private static func waitForPageHtml(_ controller: CaptchaWebView) async -> String {
        let maxAttempts = 10
        for _ in 0..<maxAttempts {
            let html = await controller.pageHtml()
            if !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return html }
            try? await Task.sleep(for: .milliseconds(300))
        }
        return ""
    }

    func dispose() {
        guard !isDisposed else { return }
        isDisposed = true
        webView?.onCaptchaDisappeared = nil
        webView?.dispose()
        webView = nil
        isInitialized = false
        finalizeTask = nil
        KazumiLog.plugin.info("[CaptchaVerificationService] Disposed")
    }
}
