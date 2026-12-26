import Foundation
import Observation

enum CaptchaFlowError: Error, LocalizedError, Sendable {
    case timedOut
    case failed
    case cancelled

    var errorDescription: String? {
        switch self {
        case .timedOut: String(localized: "验证失败，请稍后重试")
        case .failed: String(localized: "验证失败，请稍后重试")
        case .cancelled: String(localized: "已取消验证")
        }
    }
}

@MainActor
@Observable
final class CaptchaFlow {
    enum Phase: Equatable {
        case preparing
        case awaitingInput
        case verifying
        case completed
        case failed(String)
        case cancelled
    }

    private static let queryComponentAllowed: CharacterSet = {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return allowed
    }()

    let plugin: Plugin
    private(set) var phase: Phase = .preparing
    private(set) var captchaImage: Foundation.Data?
    private(set) var log: [String] = []

    private let service: CaptchaVerificationService
    private let keyword: String
    private let onFinished: (String) -> Void
    private var timeoutTask: Task<Void, Never>?
    private var observerTasks: [Task<Void, Never>] = []
    private var isFinalizing = false

    init(
        plugin: Plugin,
        keyword: String,
        service: CaptchaVerificationService = CaptchaVerificationService(),
        onFinished: @escaping (String) -> Void
    ) {
        self.plugin = plugin
        self.keyword = keyword
        self.service = service
        self.onFinished = onFinished
    }

    var searchURL: String {
        plugin.searchURL.replacingOccurrences(of: "@keyword", with: encodeQueryComponent(keyword))
    }

    var captchaType: CaptchaType { plugin.antiCrawlerConfig.captchaType }

    var requiresUserInput: Bool {
        captchaType != .autoClickButton && captchaType != .customJavaScript
    }

    func start() async {
        guard phase == .preparing else { return }
        service.onLog = { [weak self] message in
            self?.appendLog(message)
        }
        observeService()

        let config = plugin.antiCrawlerConfig
        switch config.captchaType {
        case .customJavaScript:
            await service.loadForCustomScript(
                url: searchURL,
                script: config.captchaScript,
                pluginName: plugin.name,
                onVerified: { [weak self] html in self?.handleVerified(html) }
            )
        case .autoClickButton:
            await service.loadForButtonClick(
                url: searchURL,
                buttonXpath: config.captchaButton,
                pluginName: plugin.name,
                onVerified: { [weak self] html in self?.handleVerified(html) }
            )
        default:
            phase = .awaitingInput
            await service.loadForCaptcha(
                searchURL,
                captchaXpath: config.captchaImage,
                inputXpath: config.captchaInput.isEmpty ? nil : config.captchaInput
            )
        }
        if requiresUserInput { phase = .awaitingInput }
    }

    func reload() async {
        guard requiresUserInput else { return }
        phase = .awaitingInput
        captchaImage = nil
        await service.loadForCaptcha(
            searchURL,
            captchaXpath: plugin.antiCrawlerConfig.captchaImage,
            inputXpath: plugin.antiCrawlerConfig.captchaInput.isEmpty ? nil : plugin.antiCrawlerConfig.captchaInput
        )
    }

    func submit(_ code: String) async {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        phase = .verifying
        let config = plugin.antiCrawlerConfig
        await service.submitCaptcha(
            captchaCode: trimmed,
            inputXpath: config.captchaInput,
            buttonXpath: config.captchaButton,
            pluginName: plugin.name,
            onVerified: { [weak self] html in self?.handleVerified(html) },
            onFinalizing: { [weak self] in self?.beginFinalizing() }
        )
        guard !isFinalizing else { return }
        startTimeout(seconds: 8)
    }

    func cancel() async {
        timeoutTask?.cancel()
        timeoutTask = nil
        stopObserving()
        await service.cancelAndSave(pluginName: plugin.name)
        phase = .cancelled
        service.dispose()
    }

    func dispose() {
        timeoutTask?.cancel()
        timeoutTask = nil
        stopObserving()
        service.dispose()
    }

    // MARK: - Internals

    private func observeService() {
        let imageTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.captchaImage != self.service.captchaImageURL {
                    self.captchaImage = self.service.captchaImageURL
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        observerTasks.append(imageTask)
    }

    private func stopObserving() {
        for task in observerTasks { task.cancel() }
        observerTasks.removeAll()
    }

    private func appendLog(_ message: String) {
        log.append(message)
        if log.count > 200 { log.removeFirst(log.count - 200) }
    }

    private func beginFinalizing() {
        isFinalizing = true
        timeoutTask?.cancel()
        timeoutTask = nil
    }

    private func startTimeout(seconds: Double) {
        timeoutTask?.cancel()
        timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled, !self.isFinalizing else { return }
            guard self.phase == .verifying else { return }
            self.stopObserving()
            self.phase = .failed(CaptchaFlowError.timedOut.localizedDescription)
            self.service.dispose()
        }
    }

    private func handleVerified(_ html: String) {
        guard phase != .completed, phase != .cancelled else { return }
        phase = .completed
        timeoutTask?.cancel()
        timeoutTask = nil
        stopObserving()
        onFinished(html)
    }

    private func encodeQueryComponent(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: Self.queryComponentAllowed) ?? value
    }
}
